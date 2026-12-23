import WebKit
import XCTest
@testable import InterLine

@MainActor
final class PublisherPanelTests: XCTestCase, WKNavigationDelegate {
    private var loaded: XCTestExpectation?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loaded?.fulfill()
    }

    private func render(
        _ content: String,
        theme: String = "night",
        cjk: Bool = true,
        title: String = "",
        bodyAttributes: String = "",
        onCanvas: ((PageCanvasBackground?) -> Void)? = nil
    ) async throws -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let scripts = configuration.userContentController
        var expectations: [XCTestExpectation] = []
        if let onCanvas {
            let canvasReady = expectation(description: "WKWebView reported page canvas background")
            expectations.append(canvasReady)
            scripts.add(
                PublisherPanelMessageBridge { message in
                    onCanvas(PageCanvasBackground(messageBody: message.body))
                    canvasReady.fulfill()
                },
                name: PublisherPanel.backgroundMessageName
            )
        }
        if cjk { scripts.addUserScript(EastAsianCSS.userScript()) }
        scripts.addUserScript(PublisherPanel.userScript())
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 680), configuration: configuration)
        web.navigationDelegate = self
        let ready = expectation(description: "WKWebView finished loading the test page")
        loaded = ready
        expectations.insert(ready, at: 0)
        let attrs = bodyAttributes.isEmpty ? "" : " " + bodyAttributes
        web.loadHTMLString("""
        <!doctype html>
        <html lang="zh" style="--USER__appearance:readium-\(theme)-on;--USER__advancedSettings:readium-advanced-on;--USER__colCount:1">
        <head><meta name="viewport" content="width=device-width, initial-scale=1"/>
        <title>\(title)</title>
        <style>
        html {font-size:16px; color:#111; background-color:#fff}
        .card {background:#303030; display:flex; font-family:monospace}
        .card > section {background:#fafafa;transform:skewY(4deg)}
        .card p {text-indent:0; margin:0; line-height:1}
        .card .heading {font-size:2em}
        .band {background:#444; color:white}
        :root[style*="readium-night-on"] {color:white; background-color:#000 !important}
        :root[style*="readium-sepia-on"] {background-color:#faf4e8 !important}
        :root[style*="readium-night-on"] *, :root[style*="readium-sepia-on"] * {
            color:inherit !important; background-color:transparent !important
        }
        :root[style*="readium-advanced-on"] p {font-size:1rem !important}
        </style></head><body\(attrs)>\(content)</body></html>
        """, baseURL: nil)
        await fulfillment(of: expectations, timeout: 20)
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
            "<div class='message'><p id='prose'>正文</p></div>",
            "<section role='doc-colophon'><p id='prose'>没有色块</p></section>",
            "<div class='card'><section><p>题图</p></section></div><p id='prose'>正文</p>"
        ] {
            let web = try await render(body)
            let result = try await web.evaluateJavaScript("""
            (() => {
                const text = getComputedStyle(document.querySelector('#prose'));
                return [text.textIndent, text.color, document.documentElement.style.getPropertyValue('--USER__appearance')];
            })()
            """)
            XCTAssertEqual(result as? [String], ["32px", "rgb(255, 255, 255)", "readium-night-on"])
            if body.contains("class='card'") {
                let caption = try await web.evaluateJavaScript("""
                (() => {
                    const text = getComputedStyle(document.querySelector('.card p'));
                    return [text.textIndent, text.color, getComputedStyle(document.querySelector('.card')).backgroundColor];
                })()
                """)
                XCTAssertEqual(caption as? [String], ["0px", "rgb(255, 255, 255)", "rgba(0, 0, 0, 0)"])
            }
        }
    }

    func testTitleAndContentsUseBookTypographyInsteadOfParagraphIndent() async throws {
        let web = try await render("""
        <style>
        .title-main p {text-indent:0; margin:0; font-family:serif}
        .title-main .name {font-size:2em}
        .title-main .credit {font-size:0.75em}
        .toc p {text-indent:0; margin:0; line-height:1.1}
        </style>
        <div class="title-main"><p class="name">书名</p><p class="credit">作者</p></div>
        <div class="toc"><a href="#one"><p>第一章</p></a></div>
        """, theme: "sepia")
        let result = try await web.evaluateJavaScript("""
        (() => {
            const css = selector => getComputedStyle(document.querySelector(selector));
            return [css('.name').fontSize, css('.credit').fontSize, css('.credit').textIndent,
                    css('.toc p').marginTop, css('.toc p').textIndent, css('.name').fontFamily];
        })()
        """)
        XCTAssertEqual(result as? [String], ["32px", "12px", "0px", "0px", "0px", "serif"])
    }

    func testColoredHeadingResizesWithReaderAndKeepsProseIndependent() async throws {
        let web = try await render("""
        <style>
        h4 {font-size:1.5em; color:#235488}
        h4 span {color:#a10000; background:#ffff99}
        .biaoti2 {font-size:1.25em; text-indent:0; margin:1em 0}
        :root[style*="readium-advanced-on"] h4 {font-size:1rem !important}
        </style>
        <h4><span>第一章</span> 标题</h4><p class="biaoti2">副标题</p><p id="prose">普通正文</p>
        """)
        let result = try await web.evaluateJavaScript("""
        (() => {
            const root = document.documentElement;
            const css = sel => getComputedStyle(document.querySelector(sel));
            const night = css('h4').color;
            root.style.setProperty('--USER__appearance', 'readium-sepia-on');
            root.style.fontSize = '20px';
            return [css('h4').fontSize, css('span').color, css('span').backgroundColor, css('.biaoti2').fontSize,
                    css('.biaoti2').textIndent, css('#prose').textIndent, css('#prose').fontSize,
                    String(night !== css('h4').color), String(document.querySelector('#prose').hasAttribute('style'))];
        })()
        """)
        XCTAssertEqual(result as? [String], ["30px", "rgb(161, 0, 0)", "rgb(255, 255, 153)", "25px",
                                             "0px", "40px", "20px", "true", "false"])
    }

    func testCreditsAndDialogueKeepTheirOwnStyles() async throws {
        let web = try await render("""
        <style>
        .meg {font-size:1.25em; text-indent:0}
        .message {text-indent:0; margin-top:0.25em}
        .dialog {color:white; background:#235488}
        </style>
        <div><p class="meg">制作信息</p><p class="message">作者</p></div>
        <div class="dialog"><span>对话内容</span></div>
        """)
        let result = try await web.evaluateJavaScript("""
        (() => {
            const css = sel => getComputedStyle(document.querySelector(sel));
            return [css('.meg').fontSize, css('.message').textIndent, css('.message').marginTop,
                    css('.dialog').backgroundColor, css('.dialog span').color];
        })()
        """)
        XCTAssertEqual(result as? [String], ["20px", "0px", "4px", "rgb(35, 84, 136)", "rgb(255, 255, 255)"])
    }

    func testStandaloneChapterAndIllustratedDialogueUseNestedStyles() async throws {
        let chapter = try await render("""
        <style>
        .cont2 {font-size:0.875em}
        .cont2 .lh {font-size:2em}
        .cont2 .credit {font-size:0.75em}
        :root[style*="readium-advanced-on"] div {font-size:1rem !important}
        </style>
        <div class="cont2"><p class="zin lh">章名</p><div class="credit"><p>署名</p></div></div>
        """)
        let sizes = try await chapter.evaluateJavaScript("""
        Array.from(document.querySelectorAll('p'), p => getComputedStyle(p).fontSize)
        """)
        XCTAssertEqual(sizes as? [String], ["28px", "10.5px"])

        let dialogue = try await render("""
        <style>.jbox03 {background:#235488; color:white}</style>
        <div class="illus2"><div><img class="jp" alt="头像"/></div><div class="fl jbox03">对话</div></div>
        """)
        let background = try await dialogue.evaluateJavaScript("getComputedStyle(document.querySelector('.jbox03')).backgroundColor")
        XCTAssertEqual(background as? String, "rgb(35, 84, 136)")
    }

    func testNoteAndRubyRetainRelativeSizesAndHangingIndent() async throws {
        let web = try await render("""
        <style>
        ruby rt {font-size:0.625em}
        aside li {font-size:0.875em}
        aside p {text-indent:-2em; margin-left:2em}
        .em14 {font-size:1.4em}
        </style>
        <p><ruby>字<rt>音</rt></ruby></p>
        <aside role="doc-footnote"><ol><li><p>注释</p></li></ol></aside>
        <p class="em14">强调</p>
        """)
        let result = try await web.evaluateJavaScript("""
        (() => {
            const p = getComputedStyle(document.querySelector('aside p'));
            return [getComputedStyle(document.querySelector('rt')).fontSize, p.fontSize, p.textIndent, p.marginLeft,
                    String(Math.round(parseFloat(getComputedStyle(document.querySelector('.em14')).fontSize) * 10))];
        })()
        """)
        XCTAssertEqual(result as? [String], ["10px", "14px", "-28px", "28px", "224"])
    }

    func testProtectionDoesNotRequireCJKEnhancement() async throws {
        let web = try await render("<div class='card'><section><p class='heading'>Title</p></section></div>",
                                   theme: "sepia", cjk: false)
        let result = try await web.evaluateJavaScript("getComputedStyle(document.querySelector('p')).fontSize")
        XCTAssertEqual(result as? String, "32px")
    }

    func testBodyBackgroundPagePreservesCanvasAndTextColorAcrossThemes() async throws {
        for theme in ["default", "sepia", "night"] {
            var reported: PageCanvasBackground?
            var receivedMessage = false
            let web = try await render("""
            <style>
            .bodycolor { background-color: #781c1d; }
            .colorin { color: #fff3f3; }
            </style>
            <div>
                <h4 class="colorin">简介</h4>
                <p class="colorin">「也就是说，士道你想跟我去约会罗？」</p>
            </div>
            """, theme: theme, title: "简介", bodyAttributes: #"class="bodycolor""#, onCanvas: {
                receivedMessage = true
                reported = $0
            })
            let result = try await web.evaluateJavaScript("""
            (() => {
                const css = sel => getComputedStyle(document.querySelector(sel));
                return [
                    getComputedStyle(document.documentElement).backgroundColor,
                    getComputedStyle(document.body).backgroundColor,
                    css('h4').color,
                    css('p').color
                ];
            })()
            """)
            XCTAssertEqual(result as? [String], [
                "rgb(120, 28, 29)",
                "rgb(120, 28, 29)",
                "rgb(255, 243, 243)",
                "rgb(255, 243, 243)"
            ])
            XCTAssertTrue(receivedMessage)
            XCTAssertEqual(reported, PageCanvasBackground(red: 120, green: 28, blue: 29))
            XCTAssertEqual(reported?.isDark, true)
        }
    }

    func testBlackFlyleafPreservesLightTextInsteadOfInheritingDarkInk() async throws {
        var reported: PageCanvasBackground?
        let web = try await render("""
        <style>
        .bodycolorf { background-color: #000000; }
        .colorf1 { color: #eeeeee; }
        </style>
        <div><p class="colorf1">精灵</p></div>
        """, theme: "default", title: "扉页", bodyAttributes: #"class="bodycolorf""#, onCanvas: {
            reported = $0
        })
        let result = try await web.evaluateJavaScript("""
        (() => [
            getComputedStyle(document.documentElement).backgroundColor,
            getComputedStyle(document.body).backgroundColor,
            getComputedStyle(document.querySelector('p')).color
        ])()
        """)
        XCTAssertEqual(result as? [String], ["rgb(0, 0, 0)", "rgb(0, 0, 0)", "rgb(238, 238, 238)"])
        XCTAssertEqual(reported, PageCanvasBackground(red: 0, green: 0, blue: 0))
    }

    func testBoilerplateWhiteBodyResetStillFollowsReaderThemes() async throws {
        var reported: PageCanvasBackground? = PageCanvasBackground(red: 1, green: 2, blue: 3)
        let web = try await render("""
        <style>body { background-color: #ffffff; }</style>
        <p id="prose">正文</p>
        """, theme: "night", onCanvas: {
            reported = $0
        })
        let result = try await web.evaluateJavaScript("""
        (() => [
            getComputedStyle(document.documentElement).backgroundColor,
            getComputedStyle(document.querySelector('#prose')).color
        ])()
        """)
        XCTAssertEqual(result as? [String], ["rgb(0, 0, 0)", "rgb(255, 255, 255)"])
        XCTAssertNil(reported)
    }

    func testCalibreTintedBodyClassStillFollowsDarkTheme() async throws {
        var reported: PageCanvasBackground? = PageCanvasBackground(red: 1, green: 2, blue: 3)
        let web = try await render("""
        <style>.calibre { background-color: #f4f4f4; }</style>
        <p id="prose">普通正文段落</p>
        """, theme: "night", bodyAttributes: #"class="calibre""#, onCanvas: {
            reported = $0
        })
        let result = try await web.evaluateJavaScript("""
        (() => [
            getComputedStyle(document.documentElement).backgroundColor,
            getComputedStyle(document.querySelector('#prose')).color
        ])()
        """)
        XCTAssertEqual(result as? [String], ["rgb(0, 0, 0)", "rgb(255, 255, 255)"])
        XCTAssertNil(reported)
    }

    func testHrefMatchingAndCanvasBackgroundParsing() {
        let order = [
            "OEBPS/Text/cover.xhtml",
            "OEBPS/Text/introduction.xhtml",
            "OEBPS/Text/简介.xhtml"
        ]
        XCTAssertEqual(
            PublisherPanel.matchedHref(forWebViewPath: "/8f2a1/OEBPS/Text/introduction.xhtml", readingOrderHrefs: order),
            "OEBPS/Text/introduction.xhtml"
        )
        XCTAssertEqual(
            PublisherPanel.matchedHref(forWebViewPath: "/8f2a1/OEBPS/Text/%E7%AE%80%E4%BB%8B.xhtml#top", readingOrderHrefs: order),
            "OEBPS/Text/简介.xhtml"
        )
        XCTAssertNil(PublisherPanel.matchedHref(forWebViewPath: "/other/unknown.xhtml", readingOrderHrefs: order))

        XCTAssertEqual(PageCanvasBackground(messageBody: ["r": 120, "g": 28, "b": 29])?.isDark, true)
        XCTAssertEqual(PageCanvasBackground(messageBody: ["r": 255, "g": 240, "b": 245])?.isDark, false)
        XCTAssertNil(PageCanvasBackground(messageBody: ["href": "/OEBPS/Text/chapter01.xhtml"]))
        XCTAssertNil(PageCanvasBackground(red: 300, green: 0, blue: 0))
    }
}
