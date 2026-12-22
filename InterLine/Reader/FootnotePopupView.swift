import SwiftUI
import WebKit

/// 弹窗式脚注骨架：展示 Readium 提取的注释 HTML，可一键跳转到注释原文位置。
struct FootnotePopupView: View {
    let footnote: Footnote
    /// 跳转到注释在书中的位置。
    let navigateToNote: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            FootnoteWebView(html: footnote.html)
                .ignoresSafeArea(edges: .bottom)
            .navigationTitle("脚注")
            .navigationBarTitleDisplayMode(.inline)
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
        .presentationDetents([.fraction(0.35), .medium, .large])
        .presentationDragIndicator(.visible)
    }
}

private struct FootnoteWebView: UIViewRepresentable {
    let html: String

    final class Coordinator {
        var lastHTML: String?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let webView = WKWebView()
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
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <style>
            :root { color-scheme: light dark; }
            body {
                font: -apple-system-body;
                line-height: 1.7;
                margin: 16px;
                word-wrap: break-word;
            }
            a { color: inherit; }
        </style>
        </head>
        <body>\(html)</body>
        </html>
        """
    }
}