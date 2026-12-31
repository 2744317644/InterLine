import SwiftUI
import WebKit
import InterLineCore
import CurlEngine

/// 弹窗式脚注骨架：展示 Readium 提取的注释 HTML，可一键跳转到注释原文位置。
public struct FootnotePopupView: View {
    public let footnote: Footnote
    /// 跳转到注释在书中的位置。
    public let navigateToNote: () -> Void

    @Environment(\.dismiss) private var dismiss

    public var body: some View {
        NavigationStack {
            FootnoteWebView(html: footnote.html)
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
    }

    public init(
        footnote: Footnote,
        navigateToNote: @escaping () -> Void
    ) {
        self.footnote = footnote
        self.navigateToNote = navigateToNote
    }
}

private struct FootnoteWebView: UIViewRepresentable {
    let html: String

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML: String?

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
        webView.loadHTMLString(wrappedHTML, baseURL: nil)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        guard context.coordinator.lastHTML != html else { return }
        context.coordinator.lastHTML = html
        uiView.loadHTMLString(wrappedHTML, baseURL: nil)
    }

    private var wrappedHTML: String {
        """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; img-src data:;">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
            :root { color-scheme: light dark; }
            body {
                font: -apple-system-body;
                line-height: 1.7;
                margin: 16px;
                word-wrap: break-word;
            }
            a { color: inherit; text-decoration: none; pointer-events: none; }
        </style>
        </head>
        <body>\(html)</body>
        </html>
        """
    }
}