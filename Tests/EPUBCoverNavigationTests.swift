import ReadiumNavigator
import ReadiumShared
import SwiftData
import UIKit
import XCTest
@testable import InterLine

@MainActor
final class EPUBCoverNavigationTests: XCTestCase {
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
}
