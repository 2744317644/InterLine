import WebKit
import XCTest
@testable import InterLine

@MainActor
final class PublisherPanelTests: XCTestCase, WKNavigationDelegate {
    private var loaded: XCTestExpectation?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.fulfill()
    }

    private func render(_ content: String, theme: String = "night", cjk: Bool = true) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let scripts = configuration.userContentController
        if cjk { scripts.addUserScript(EastAsianCSS.userScript()) }
        scripts.addUserScript(PublisherPanel.userScript())
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 680), configuration: configuration)
        web.navigationDelegate = self
        let ready = expectation(description: "WKWebView finished loading the test page")
        loaded = ready
        web.loadHTMLString("""
        <!doctype html>
        <html lang="zh" style="--USER__appearance:readium-\(theme)-on;--USER__advancedSettings:readium-advanced-on;--USER__colCount:1">
        <head><meta name="viewport" content="width=device-width, initial-scale=1"/>
        <style>
        html {font-size:16px; color:#111}
        .card {background:#303030; display:flex; font-family:monospace}
        .card > section {background:#fafafa;transform:skewY(4deg)}
        .card p {text-indent:0; margin:0; line-height:1}
        .card .heading {font-size:2em}
        .band {background:#444; color:white}
        :root[style*="readium-night-on"] {color:white}
        :root[style*="readium-night-on"] *, :root[style*="readium-sepia-on"] * {
            color:inherit !important; background-color:transparent !important
        }
        :root[style*="readium-advanced-on"] p {font-size:1rem !important}
        </style></head><body>\(content)</body></html>
        """, baseURL: nil)
        await fulfillment(of: [ready], timeout: 20)
        loaded = nil
        return web
    }

    func testDecorativePageKeepsItsPaletteAndHierarchyAcrossThemes() async throws {
        let web = try await render("""
        <div class="card"><section><p class="heading">标题</p><div class="band"><p>职务</p></div>
        <p class="name">姓名</p></section></div>
        """)
        for theme in ["night", "sepia", "default"] {
            let result = try await web.evaluateJavaScript("""
            (() => {
                const root = document.documentElement;
                const css = selector => getComputedStyle(document.querySelector(selector));
                const original = root.style.getPropertyValue('--USER__appearance');
                root.style.setProperty('--USER__appearance', 'readium-\(theme)-on');
                return [original, root.style.getPropertyValue('--USER__colCount'), css('.card').backgroundColor,
                        css('section').backgroundColor, css('.heading').fontSize, css('.band p').color,
                        css('.name').color, css('.name').textIndent, css('.name').fontFamily];
            })()
            """)
            let values = try XCTUnwrap(result as? [String])
            if theme == "night" { XCTAssertEqual(values.first, "readium-night-on") }
            XCTAssertEqual(Array(values.dropFirst()), ["1", "rgb(48, 48, 48)", "rgb(250, 250, 250)",
                                                       "32px", "rgb(255, 255, 255)", "rgb(17, 17, 17)",
                                                       "0px", "monospace"])
        }
    }

    func testUnpaintedOrMixedContentRetainsReadingPreferences() async throws {
        for body in [
            "<div class='message'><p>正文</p></div>",
            "<section role='doc-colophon'><p>没有色块</p></section>",
            "<div class='card'><section><p>题图</p></section></div><p>正文</p>"
        ] {
            let web = try await render(body)
            let result = try await web.evaluateJavaScript("""
            (() => {
                const text = getComputedStyle(document.querySelector('p'));
                return [text.textIndent, text.color, document.documentElement.style.getPropertyValue('--USER__appearance')];
            })()
            """)
            XCTAssertEqual(result as? [String], ["32px", "rgb(255, 255, 255)", "readium-night-on"])
        }
    }

    func testProtectionDoesNotRequireCJKEnhancement() async throws {
        let web = try await render("<div class='card'><section><p class='heading'>Title</p></section></div>",
                                   theme: "sepia", cjk: false)
        let result = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('p')).fontSize")
        XCTAssertEqual(result as? String, "32px")
    }
}
