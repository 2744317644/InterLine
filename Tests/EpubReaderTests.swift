import ReadiumNavigator
import ReadiumShared
import SwiftData
import UIKit
import WebKit
import XCTest
@testable import InterLine
@testable import InterLineCore
@testable import EpubFeature

/// EPUB 阅读引擎、彩底装帧保护、阅读方向、分页测算、目录索引与画布浮层保护测试（对应 InterLine/Reader/Engine/）。
@MainActor
final class EpubReaderTests: XCTestCase, WKNavigationDelegate {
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
        // CI 上 WebContent 进程冷启动可能需要 20s 以上，给首屏加载留足余量，避免超时后 DOM 为空。
        await fulfillment(of: expectations, timeout: 90)
        loaded = nil
        return web
    }
    private func entry(_ href: String, _ title: String, depth: Int = 0) throws -> TOCEntry {
        TOCEntry(title: title, link: Link(href: href, title: title), depth: depth)
    }
    private func entry(_ title: String, depth: Int) -> TOCEntry {
        TOCEntry(title: title, link: Link(href: "\(title).xhtml", title: title), depth: depth)
    }
    // MARK: - 封面导航与繁中阅读方向
    func testTraditionalChineseNovelTurnsRightFromCoverAndBack() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        defer { try? FileManager.default.removeItem(at: file) }
        try EPUBFixture.writeNovel(at: file)
        let publication = try await ReadiumService.shared.open(fileURL: file)
        let container = try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let book = Book(fileHash: "cover-test", title: "Novel")
        book.readingPreferences = try JSONEncoder().encode(ReaderSettings())
        container.mainContext.insert(book)
        let settings = ReaderSettingsStore(book: book, shared: ReaderSettingsStore())
        let reader = try ReaderViewModel(book: book, publication: publication, context: container.mainContext,
                                         settingsStore: settings, systemIsDark: true)
        let navigator = reader.navigator
        XCTAssertEqual(navigator.presentation.readingProgression, .ltr)
        XCTAssertFalse(navigator.settings.verticalText)
        XCTAssertFalse(navigator.presentation.scroll)

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = navigator
        window.isHidden = false
        defer { window.isHidden = true }

        func waitForPage(_ filename: String) async throws {
            let deadline = ContinuousClock.now + .seconds(45)
            while ContinuousClock.now < deadline {
                if reader.currentLocator?.href.string.hasSuffix(filename) == true { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            XCTFail("等待 \(filename) 超时，当前位置为 \(reader.currentLocator?.href.string ?? "未知")")
        }
        try await waitForPage("cover.xhtml")
        let metrics = await navigator.evaluateJavaScript("""
        (() => {
            const image = document.querySelector('img.interline-art');
            if (!image || !image.naturalWidth) return false;
            const rect = image.getBoundingClientRect();
            return document.scrollingElement.scrollWidth === innerWidth &&
                rect.width > 0 && rect.left >= 0 && rect.right <= innerWidth &&
                rect.height > 0 && rect.top >= 0 && rect.bottom <= innerHeight &&
                getComputedStyle(image).objectFit === 'contain';
        })()
        """)
        XCTAssertEqual(try metrics.get() as? Bool, true)
        guard await navigator.goRight(options: .none) else { return XCTFail("封面无法向右翻页") }
        try await waitForPage("chapter.xhtml")
        XCTAssertTrue(reader.isChromeVisible)
        let movedBack = await reader.advance(forward: false)
        XCTAssertTrue(movedBack)
        XCTAssertFalse(reader.isChromeVisible)
        try await waitForPage("cover.xhtml")

        reader.isChromeVisible = true
        reader.hideChrome()
        XCTAssertFalse(reader.isChromeVisible)

        settings.settings.scroll = true
        reader.applyPreferences()
        XCTAssertTrue(navigator.presentation.scroll)
        XCTAssertFalse(navigator.settings.verticalText)
    }
    func testTraditionalChineseRespectsExplicitSpineDirection() async throws {
        let settings = ReaderSettingsStore()
        for rtl in [false, true] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
            defer { try? FileManager.default.removeItem(at: file) }
            try EPUBFixture.writeNovel(at: file, language: "zh-Hant", rtl: rtl)
            let publication = try await ReadiumService.shared.open(fileURL: file)
            let preferences = settings.preferences(for: publication, systemIsDark: false)
            XCTAssertEqual(preferences.readingProgression, rtl ? nil : .ltr)
            let navigator = try EPUBNavigatorViewController(publication: publication, initialLocation: nil,
                                                            config: .init(preferences: preferences))
            XCTAssertEqual(navigator.presentation.readingProgression, rtl ? .rtl : .ltr)
        }
    }
    func testTraditionalChineseRegionalSubtagsDefaultToHorizontal() async throws {
        let settings = ReaderSettingsStore()
        for lang in ["zh-Hant-TW", "zh-HK"] {
            let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
            defer { try? FileManager.default.removeItem(at: file) }
            try EPUBFixture.writeNovel(at: file, language: lang, rtl: false)
            let publication = try await ReadiumService.shared.open(fileURL: file)
            let preferences = settings.preferences(for: publication, systemIsDark: false)
            XCTAssertEqual(preferences.readingProgression, .ltr, "Expected LTR default for \(lang)")
        }
    }
    // MARK: - 出版商彩底与装帧保护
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

    // MARK: - 分页测算、目录索引与画布背景保护
    func testPaginationUsesSettledScreensOnly() throws {
        let pages = try XCTUnwrap(ChapterPagination(width: 390, content: 3900, offset: -780))
        XCTAssertEqual(pages.count, 10)
        XCTAssertEqual(pages.page, 3)
        XCTAssertEqual(Int(pages.progression(for: 7) * Double(pages.count)), 6)
        XCTAssertNil(ChapterPagination(width: 0, content: 3900, offset: 0))
        XCTAssertNil(ChapterPagination(width: 390, content: 3900, offset: 450))
        XCTAssertNil(ChapterPagination(width: 390, content: 3900, offset: 3900))
    }
    func testContentsSelectOnlyOneChapterAndPreferFragment() throws {
        let parent = try entry("chapter.xhtml", "第一章")
        let child = try entry("chapter.xhtml#second", "第二节", depth: 1)
        let encoded = try entry("next%20chapter.xhtml", "下一章")
        let entries = [parent, child, encoded]
        let locator = Locator(href: try XCTUnwrap(AnyURL(string: "chapter.xhtml")), mediaType: .xhtml,
                              title: "第一章", locations: .init(fragments: ["second"]))
        XCTAssertEqual(ReaderContentsIndex.currentEntry(in: entries, locator: locator)?.id, child.id)
        let byTitle = Locator(href: try XCTUnwrap(AnyURL(string: "chapter.xhtml")), mediaType: .xhtml, title: "第二节")
        XCTAssertEqual(ReaderContentsIndex.currentEntry(in: entries, locator: byTitle)?.id, child.id)
        let byPath = Locator(href: try XCTUnwrap(AnyURL(string: "next%20chapter.xhtml")), mediaType: .xhtml)
        XCTAssertEqual(ReaderContentsIndex.currentEntry(in: entries, locator: byPath)?.id, encoded.id)
        XCTAssertNil(ReaderContentsIndex.currentEntry(in: entries, locator: nil))
        XCTAssertNil(ReaderContentsIndex.currentEntry(in: [], locator: locator))
    }
    func testTOCParentIDs() {
        let a = entry("卷一", depth: 0)
        let b = entry("第一章", depth: 1)
        let c = entry("第二章", depth: 1)
        let d = entry("卷二", depth: 0)
        let parents = ReaderContentsIndex.parentIDs(in: [a, b, c, d])
        XCTAssertEqual(parents, [a.id])
    }
    func testTOCDisplayEntriesHidesCollapsedChildren() {
        let a = entry("卷一", depth: 0)
        let b = entry("第一章", depth: 1)
        let c = entry("第二章", depth: 1)
        let d = entry("卷二", depth: 0)
        let entries = [a, b, c, d]

        XCTAssertEqual(ReaderContentsIndex.displayEntries(entries, collapsed: []).count, 4)
        let collapsed = ReaderContentsIndex.displayEntries(entries, collapsed: [a.id])
        XCTAssertEqual(collapsed.map(\.id), [a.id, d.id])
    }
    func testTOCCollapseNestedKeepsSiblings() {
        let a = entry("卷一", depth: 0)
        let b = entry("第一章", depth: 1)
        let c = entry("第一节", depth: 2)
        let d = entry("第二章", depth: 1)
        let e = entry("卷二", depth: 0)
        let entries = [a, b, c, d, e]

        let collapsed = ReaderContentsIndex.displayEntries(entries, collapsed: [b.id])
        XCTAssertEqual(collapsed.map(\.id), [a.id, b.id, d.id, e.id])
    }
    func testTOCAncestorsForLocateCurrent() {
        let a = entry("卷一", depth: 0)
        let b = entry("第一章", depth: 1)
        let c = entry("第一节", depth: 2)
        let d = entry("卷二", depth: 0)
        let entries = [a, b, c, d]

        XCTAssertEqual(ReaderContentsIndex.ancestors(of: c.id, in: entries), [b.id, a.id])
        XCTAssertEqual(ReaderContentsIndex.ancestors(of: a.id, in: entries), [])
        XCTAssertEqual(ReaderContentsIndex.ancestors(of: d.id, in: entries), [])
    }
    func testApplyCanvasColorDoesNotPaintOverlaySiblings() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let paginationScroll = UIScrollView(frame: root.bounds)
        let spreadContainer = UIView(frame: root.bounds)
        let webView = WKWebView(frame: root.bounds)
        let overlaySiblingInsideScroll = UIView(frame: root.bounds)
        overlaySiblingInsideScroll.backgroundColor = nil
        let overlaySiblingInsideSpread = UIView(frame: root.bounds)
        overlaySiblingInsideSpread.backgroundColor = .clear

        spreadContainer.addSubview(webView)
        spreadContainer.addSubview(overlaySiblingInsideSpread)
        paginationScroll.addSubview(spreadContainer)
        paginationScroll.addSubview(overlaySiblingInsideScroll)
        root.addSubview(paginationScroll)

        let targetColor = UIColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1)
        let found = ReaderViewModel.applyCanvasColor(targetColor, in: root, preservesPublisherCanvas: false)

        XCTAssertTrue(found)
        XCTAssertEqual(paginationScroll.backgroundColor, targetColor)
        XCTAssertEqual(spreadContainer.backgroundColor, targetColor)
        XCTAssertEqual(webView.scrollView.backgroundColor, targetColor)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        XCTAssertTrue(webView.underPageBackgroundColor?.getRed(&r, green: &g, blue: &b, alpha: &a) == true)
        XCTAssertEqual(r, 0.96, accuracy: 0.01)
        XCTAssertEqual(g, 0.94, accuracy: 0.01)
        XCTAssertEqual(b, 0.90, accuracy: 0.01)
        XCTAssertEqual(a, 1.0, accuracy: 0.01)
        // 绝不涂抹 WKWebView 兄弟/浮层视图，防止 iOS 26 内部浮层变不透明白屏。
        XCTAssertNil(overlaySiblingInsideScroll.backgroundColor)
        XCTAssertEqual(overlaySiblingInsideSpread.backgroundColor, .clear)
    }

    func testApplyCanvasColorRespectsPerWebViewBackgroundWithoutCrossPageBleed() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let paginationScroll = UIScrollView(frame: root.bounds)
        let whiteSpread = UIView(frame: root.bounds)
        let whiteWeb = WKWebView(frame: root.bounds)
        let blackSpread = UIView(frame: root.bounds)
        let blackWeb = WKWebView(frame: root.bounds)

        whiteSpread.addSubview(whiteWeb)
        blackSpread.addSubview(blackWeb)
        paginationScroll.addSubview(whiteSpread)
        paginationScroll.addSubview(blackSpread)
        root.addSubview(paginationScroll)

        let whiteColor = UIColor.white
        let blackColor = UIColor.black
        let found = ReaderViewModel.applyCanvasColor(
            blackColor,
            in: root,
            preservesPublisherCanvas: true,
            webViewColor: { $0 === blackWeb ? blackColor : whiteColor }
        )

        XCTAssertTrue(found)
        XCTAssertEqual(paginationScroll.backgroundColor, blackColor)
        XCTAssertEqual(blackSpread.backgroundColor, blackColor)
        XCTAssertEqual(blackWeb.scrollView.backgroundColor, blackColor)
        // 相邻白页必须保留自身主题底色而非透明，防止从黑页切白页时上下露黑边。
        XCTAssertEqual(whiteSpread.backgroundColor, whiteColor)
        XCTAssertEqual(whiteWeb.scrollView.backgroundColor, whiteColor)
    }

    func testDarkFullBleedChapterTitlePanelDetectedWithoutSpecialFilename() async throws {
        var reported: PageCanvasBackground?
        let web = try await render(
            """
            <div style="background-color:#000000; color:#ffffff; margin:0; padding:24px">
                <p>烟火大会四糸乃</p>
                <p>Fireworks YOSHINO</p>
                <p>DATE A LIVE ENCORE 1</p>
            </div>
            """,
            theme: "day",
            title: "Chapter 1",
            onCanvas: { reported = $0 }
        )
        XCTAssertEqual(reported, PageCanvasBackground(red: 0, green: 0, blue: 0))
        let bodyBG = try await web.evaluateJavaScript("getComputedStyle(document.body).backgroundColor") as? String
        XCTAssertEqual(bodyBG, "rgb(0, 0, 0)")
    }

    func testTrailingBlankPageGuardTrimsEmptyTrailingNodesAndLastBlockSpacing() async throws {
        let configuration = WKWebViewConfiguration()
        configuration.userContentController.addUserScript(TrailingBlankPageGuard.userScript())
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 390, height: 680), configuration: configuration)
        web.navigationDelegate = self
        let ready = expectation(description: "WKWebView finished loading trailing blank guard page")
        loaded = ready
        web.loadHTMLString("""
        <!doctype html>
        <html lang="zh">
        <head><style>
        p { margin-bottom: 24px; }
        #last-real { break-after: page; margin-bottom: 40px; padding-bottom: 30px; }
        </style></head>
        <body>
            <p id="p1">第一段正文。</p>
            <p id="mid-blank"><br/></p>
            <p id="last-real">章末最后一句。</p>
            <p id="trail-br"><br/></p>
            <p id="trail-nbsp">&nbsp;</p>
            <p id="trail-ideographic">　</p>
        </body>
        </html>
        """, baseURL: nil)
        // CI 模拟器首次拉起 WebContent 进程可能较慢，放宽等待时间避免把启动耗时判成回归。
        await fulfillment(of: [ready], timeout: 30)

        let midDisplay = try await web.evaluateJavaScript("getComputedStyle(document.getElementById('mid-blank')).display") as? String
        let trailBrDisplay = try await web.evaluateJavaScript("getComputedStyle(document.getElementById('trail-br')).display") as? String
        let trailNbspDisplay = try await web.evaluateJavaScript("getComputedStyle(document.getElementById('trail-nbsp')).display") as? String
        let trailIdeographicDisplay = try await web.evaluateJavaScript("getComputedStyle(document.getElementById('trail-ideographic')).display") as? String
        let lastMarginEnd = try await web.evaluateJavaScript("getComputedStyle(document.getElementById('last-real')).marginBlockEnd") as? String
        let lastBreakAfter = try await web.evaluateJavaScript("getComputedStyle(document.getElementById('last-real')).breakAfter") as? String

        XCTAssertNotEqual(midDisplay, "none", "正文段间空行不可被误删")
        XCTAssertEqual(trailBrDisplay, "none", "章尾空 <br> 段落应被隐藏")
        XCTAssertEqual(trailNbspDisplay, "none", "章尾 &nbsp; 空段落应被隐藏")
        XCTAssertEqual(trailIdeographicDisplay, "none", "章尾全角空格段落应被隐藏")
        XCTAssertEqual(lastMarginEnd, "0px", "章末最后可见块的逻辑尾距应归零，避免顶出空白页")
        XCTAssertEqual(lastBreakAfter, "auto", "章末最后可见块的强制换页应重置为 auto")
    }

    func testScrollBoundaryMetricsDetectsBottomAndTopOverscrollForLongAndShortChapters() {
        // 1. 长章节（content=2400, bounds=800, insets top=40 bottom=30 -> minY=-40, maxY=1630）
        let middle = ScrollBoundaryMetrics.measure(
            contentOffsetY: 500, contentHeight: 2400, boundsHeight: 800, topInset: 40, bottomInset: 30
        )
        XCTAssertEqual(middle.bottomOverscroll, 0, accuracy: 0.01)
        XCTAssertEqual(middle.topOverscroll, 0, accuracy: 0.01)

        let bottomPulled = ScrollBoundaryMetrics.measure(
            contentOffsetY: 1700, contentHeight: 2400, boundsHeight: 800, topInset: 40, bottomInset: 30
        )
        XCTAssertEqual(bottomPulled.bottomOverscroll, 70, accuracy: 0.01)
        XCTAssertEqual(bottomPulled.topOverscroll, 0, accuracy: 0.01)

        let topPulled = ScrollBoundaryMetrics.measure(
            contentOffsetY: -110, contentHeight: 2400, boundsHeight: 800, topInset: 40, bottomInset: 30
        )
        XCTAssertEqual(topPulled.topOverscroll, 70, accuracy: 0.01)
        XCTAssertEqual(topPulled.bottomOverscroll, 0, accuracy: 0.01)

        // 2. 不足一屏的短章节（如扉页/插图页 content=400 <= bounds=800 -> maxY == minY == -40）
        let shortPulledUp = ScrollBoundaryMetrics.measure(
            contentOffsetY: 30, contentHeight: 400, boundsHeight: 800, topInset: 40, bottomInset: 30
        )
        XCTAssertEqual(shortPulledUp.bottomOverscroll, 70, accuracy: 0.01, "不足一屏的短章继续上拉必须正常计入底部越界")

        // 3. 越界状态机：低于显示门槛返回 nil、中段未武装、超过阈值武装、无目标章返回 nil
        XCTAssertNil(ScrollBoundaryMetrics.pullState(overscroll: 8, forward: true, hasTarget: true, targetTitle: "第二章"))
        XCTAssertNil(ScrollBoundaryMetrics.pullState(overscroll: 80, forward: true, hasTarget: false, targetTitle: nil))
        let midState = ScrollBoundaryMetrics.pullState(overscroll: 37, forward: true, hasTarget: true, targetTitle: "第二章")
        XCTAssertEqual(midState?.armed, false)
        XCTAssertEqual(midState?.progress ?? 0, 0.5, accuracy: 0.01)
        XCTAssertEqual(midState?.targetTitle, "第二章")
        let armedState = ScrollBoundaryMetrics.pullState(overscroll: 68, forward: false, hasTarget: true, targetTitle: "第一章")
        XCTAssertEqual(armedState?.armed, true)
        XCTAssertEqual(armedState?.progress ?? 0, 1.0, accuracy: 0.01)
        XCTAssertEqual(armedState?.forward, false)
    }

    func testPageCanvasCoordinatorHrefMatchingDeferAndVisibleWebViewPriority() throws {
        let coordinator = PageCanvasCoordinator(readingOrderHrefs: [
            "OEBPS/Text/Section004.xhtml",
            "OEBPS/Text/Section004-1.xhtml"
        ])
        let black = try XCTUnwrap(PageCanvasBackground(red: 0, green: 0, blue: 0))
        let matched = coordinator.recordPublisherBackground(black, forWebViewPath: "/assets/OEBPS/Text/Section004.xhtml")
        XCTAssertEqual(matched, "OEBPS/Text/Section004.xhtml")

        let blackLocator = Locator(href: try XCTUnwrap(AnyURL(string: "OEBPS/Text/Section004.xhtml")), mediaType: .xhtml)

        // 1. 动画期 deferSync=true 时必须推迟 currentBackground 变更，直到 forceImmediate=true。
        XCTAssertFalse(coordinator.syncCurrentBackground(
            visibleWebViewPath: "/assets/OEBPS/Text/Section004.xhtml",
            currentLocator: blackLocator,
            deferSync: true
        ))
        XCTAssertNil(coordinator.currentBackground)
        XCTAssertTrue(coordinator.hasDeferredBackgroundSync)

        XCTAssertTrue(coordinator.syncCurrentBackground(
            visibleWebViewPath: "/assets/OEBPS/Text/Section004.xhtml",
            currentLocator: blackLocator,
            deferSync: true,
            forceImmediate: true
        ))
        XCTAssertEqual(coordinator.currentBackground, black)
        XCTAssertFalse(coordinator.hasDeferredBackgroundSync)

        // 2. 即使 currentLocator 异步滞后在黑底章 Section004，只要主可见 WKWebView 已在白底章 Section004-1，
        //    必须以可见 WKWebView URL 为准立即切回白底，杜绝白底章闪黑 300ms。
        XCTAssertTrue(coordinator.syncCurrentBackground(
            visibleWebViewPath: "/assets/OEBPS/Text/Section004-1.xhtml",
            currentLocator: blackLocator,
            deferSync: false
        ))
        XCTAssertNil(coordinator.currentBackground)

        // 3. reset 清空所有缓存与状态。
        coordinator.reset()
        XCTAssertNil(coordinator.currentBackground)
        XCTAssertFalse(coordinator.hasDeferredBackgroundSync)
    }

    func testTurnQueueCoordinatorSingleSlotOverwriteAndAppDependenciesAssembly() throws {
        // 1. 单槽最新覆盖：连点排队至多保留最新 1 击，确保停手即停、不积压拖尾。
        let queue = TurnQueueCoordinator()
        XCTAssertFalse(queue.isActive)
        XCTAssertFalse(queue.hasPendingTurns)

        let p1 = queue.recordTap()
        let firstReplaced = queue.replacePending(.init(forward: true, animated: true, originYRatio: 0.7, pace: p1))
        XCTAssertFalse(firstReplaced)
        XCTAssertEqual(queue.pending.count, 1)

        let p2 = queue.recordTap()
        let secondReplaced = queue.replacePending(.init(forward: false, animated: true, originYRatio: 0.3, pace: p2))
        XCTAssertTrue(secondReplaced, "再次排队必须覆盖旧待播槽位而非无限堆积")
        XCTAssertEqual(queue.pending.count, 1)

        let popped = try XCTUnwrap(queue.popNextPending())
        XCTAssertFalse(popped.forward)
        XCTAssertEqual(popped.originYRatio ?? 0, 0.3, accuracy: 1e-4)
        XCTAssertFalse(queue.hasPendingTurns)

        queue.replacePending(.init(forward: true, animated: true, originYRatio: nil, pace: p1))
        queue.cancelAll()
        XCTAssertFalse(queue.hasPendingTurns)
        XCTAssertFalse(queue.isActive)

        // 2. 根装配容器 AppDependencies 内存工厂可一次性装配全部 Store 与版本化 SwiftData 容器。
        let deps = try AppDependencies.makeInMemory()
        XCTAssertNotNil(deps.modelContainer)
        XCTAssertTrue(deps.highRefresh.isEnabled)
    }

    func testTurnQueueRunOwnershipPreventsStaleTaskFromClearingNewRun() throws {
        let queue = TurnQueueCoordinator()
        let firstRun = queue.beginRun()
        queue.activeTask = Task { true }
        let secondRun = queue.beginRun()
        XCTAssertNotEqual(firstRun, secondRun)
        XCTAssertFalse(queue.finishRun(firstRun), "旧运行离场不得清掉新运行的 activeTask")
        XCTAssertTrue(queue.isActive)
        XCTAssertTrue(queue.isCurrentRun(secondRun))
        XCTAssertTrue(queue.finishRun(secondRun))
        XCTAssertNil(queue.activeTask)
        XCTAssertFalse(queue.isActive)
        XCTAssertFalse(queue.finishRun(firstRun))

        let thirdRun = queue.beginRun()
        queue.activeTask = Task { true }
        queue.cancelAll()
        XCTAssertNil(queue.activeTask)
        XCTAssertNil(queue.activeRunID)
        XCTAssertFalse(queue.finishRun(thirdRun))
    }
}
