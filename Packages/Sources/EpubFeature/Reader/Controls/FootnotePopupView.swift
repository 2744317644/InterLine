import SwiftUI
import WebKit
import ReadiumShared
import InterLineCore

/// 弹窗式脚注骨架：展示 Readium 提取的注释 HTML，可一键跳转到注释原文位置。
public struct FootnotePopupView: View {
    public let footnote: Footnote
    /// 当前出版物的资源容器，用于把脚注内的相对图片内联为 data URI（CR-408）。
    public let publication: Publication?
    /// 弹窗跟随阅读器当前控件配色，而不是系统深浅色。
    public let colorSchemePreference: ColorScheme
    /// 跳转到注释在书中的位置。
    public let navigateToNote: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var preparedHTML: String

    public var body: some View {
        NavigationStack {
            FootnoteWebView(html: preparedHTML, colorScheme: colorSchemePreference)
                .ignoresSafeArea(edges: .bottom)
            .navigationTitle("脚注")
            .navigationBarTitleDisplayMode(.inline)
            .glassNavigationContainer()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("查看原文") {
                        navigateToNote()
                        dismiss()
                    }
                }
            }
        }
        .adaptiveSheetDetents(collapsed: .medium, includeCompact: .fraction(0.35))
        .presentationDragIndicator(.visible)
        .task(id: footnote.id) {
            preparedHTML = await FootnoteHTMLPreparer.prepare(
                footnote: footnote,
                publication: publication
            )
        }
    }

    public init(
        footnote: Footnote,
        publication: Publication? = nil,
        colorScheme: ColorScheme,
        navigateToNote: @escaping () -> Void
    ) {
        self.footnote = footnote
        self.publication = publication
        self.colorSchemePreference = colorScheme
        self.navigateToNote = navigateToNote
        _preparedHTML = State(initialValue: footnote.html)
    }
}

/// 把脚注 HTML 中的相对资源图片读取为 data URI（CR-408）。
/// 只处理能成功解码为受支持图片格式且不超过大小预算的资源；任何失败都保留原始标签，
/// 绝不发起网络请求（弹窗 CSP 仍为纯离线）。
@MainActor
enum FootnoteHTMLPreparer {
    private static let maxEmbeddedImageBytes = 8 * 1024 * 1024
    private static let srcRegex = try? NSRegularExpression(
        pattern: #"\bsrc\s*=\s*("([^"]*)"|'([^']*)')"#,
        options: [.caseInsensitive]
    )

    static func prepare(footnote: Footnote, publication: Publication?) async -> String {
        guard let publication, let srcRegex else { return footnote.html }
        let source = footnote.html as NSString
        let matches = srcRegex.matches(
            in: footnote.html,
            range: NSRange(location: 0, length: source.length)
        )
        guard !matches.isEmpty else { return footnote.html }

        var replacements: [(NSRange, String)] = []
        for match in matches {
            let quotedRange = match.range(at: 1)
            let innerRange = match.range(at: 2).location != NSNotFound
                ? match.range(at: 2)
                : match.range(at: 3)
            guard innerRange.location != NSNotFound else { continue }
            let rawSource = source.substring(with: innerRange)
            let decoded = rawSource.replacingOccurrences(of: "&amp;", with: "&")
            if let dataURI = await dataURI(
                for: decoded,
                footnote: footnote,
                publication: publication
            ) {
                replacements.append((quotedRange, "\"\(dataURI)\""))
            }
        }
        guard !replacements.isEmpty else { return footnote.html }
        var result = footnote.html
        for (range, replacement) in replacements.reversed() {
            guard let swiftRange = Range(range, in: result) else { continue }
            result.replaceSubrange(swiftRange, with: replacement)
        }
        return result
    }

    private static func dataURI(
        for source: String,
        footnote: Footnote,
        publication: Publication
    ) async -> String? {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        guard !lower.hasPrefix("data:"),
              !lower.hasPrefix("http://"),
              !lower.hasPrefix("https://"),
              !lower.hasPrefix("//") else { return nil }

        let reference = trimmed.hasPrefix("/")
            ? RelativeURL(epubHREF: String(trimmed.dropFirst()))
            : RelativeURL(epubHREF: trimmed)
        guard let reference else { return nil }
        let noteURL = footnote.link.url(relativeTo: publication.baseURL).removingFragment()
        guard let resolved = noteURL.resolve(reference) else { return nil }
        let target = resolved.removingQuery().removingFragment()
        guard let resource = publication.get(target) else { return nil }
        guard let data = try? await resource.read().get(),
              !data.isEmpty,
              data.count <= maxEmbeddedImageBytes,
              let mime = imageMIME(of: data) else { return nil }
        return "data:\(mime);base64,\(data.base64EncodedString())"
    }

    private static func imageMIME(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47,
           bytes[4] == 0x0D, bytes[5] == 0x0A, bytes[6] == 0x1A, bytes[7] == 0x0A {
            return "image/png"
        }
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "image/jpeg"
        }
        if bytes.count >= 6 {
            let header = String(bytes: bytes[0..<6], encoding: .ascii)
            if header == "GIF87a" || header == "GIF89a" { return "image/gif" }
        }
        if bytes.count >= 12,
           String(bytes: bytes[0..<4], encoding: .ascii) == "RIFF",
           String(bytes: bytes[8..<12], encoding: .ascii) == "WEBP" {
            return "image/webp"
        }
        if let text = String(data: data.prefix(512), encoding: .utf8)?.lowercased(),
           text.contains("<svg") {
            return "image/svg+xml"
        }
        return nil
    }
}

private struct FootnoteWebView: UIViewRepresentable {
    let html: String
    let colorScheme: ColorScheme

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String?
        var lastScheme: ColorScheme?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            // 纯离线弹窗：只放行初始 loadHTMLString，拦截所有外链与点击跳转。
            if navigationAction.navigationType == .other, navigationAction.request.url?.scheme == "about" {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        context.coordinator.lastHTML = html
        context.coordinator.lastScheme = colorScheme
        webView.loadHTMLString(wrappedHTML, baseURL: nil)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        guard context.coordinator.lastHTML != html
                || context.coordinator.lastScheme != colorScheme else { return }
        context.coordinator.lastHTML = html
        context.coordinator.lastScheme = colorScheme
        uiView.loadHTMLString(wrappedHTML, baseURL: nil)
    }

    private var wrappedHTML: String {
        let isDark = colorScheme == .dark
        let textColor = isDark ? "#F2F2F7" : "#1C1C1E"
        let backgroundColor = isDark ? "#1C1C1E" : "#FFFFFF"
        let mode = isDark ? "dark" : "light"
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:;">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
            :root { color-scheme: \(mode); }
            html, body { background-color: \(backgroundColor); color: \(textColor); }
            body {
                font: -apple-system-body;
                line-height: 1.7;
                margin: 16px;
                word-wrap: break-word;
            }
            a { color: inherit; text-decoration: none; pointer-events: none; }
            img { max-width: 100%; height: auto; }
        </style>
        </head>
        <body>\(html)</body>
        </html>
        """
    }
}
