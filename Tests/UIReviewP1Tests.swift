import SwiftData
import UIKit
import XCTest
@testable import InterLine

/// UI_REVIEW 第一批（P1，01–10）的回归测试。
@MainActor
final class UIReviewP1Tests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    // MARK: 01 九宫格始终保留菜单入口

    func testLegacyAllNoneGridRestoresMenuEntry() throws {
        let json = #"{"preset":"custom","cells":["none","none","none","none","none","none","none","none","none"]}"#
        let layout = try JSONDecoder().decode(ReaderTapZoneLayout.self, from: Data(json.utf8))
        XCTAssertTrue(layout.cells.contains(.toggleMenu))
        let center = layout.action(at: CGPoint(x: 150, y: 450), in: CGSize(width: 300, height: 900))
        XCTAssertEqual(center, .toggleMenu)
    }

    func testNormalizationKeepsExistingMenuUntouched() {
        let cells: [ReaderTapAction] = [.nextPage, .none, .none, .none, .none, .none, .none, .none, .toggleMenu]
        XCTAssertEqual(ReaderTapZoneLayout.normalized(cells), cells)
    }

    // MARK: 05 恢复排版 / 恢复外观互不影响

    func testResetTypographyPreservesAppearanceAndBehavior() {
        var settings = ReaderSettings()
        settings.fontSize = 1.4
        settings.font = .songti
        settings.lineHeight = 1.8
        settings.pageMargins = 1.6
        settings.theme = .sepia
        settings.customBackgroundHex = "#101010"
        settings.customTextColorHex = "#EEEEEE"
        settings.autoNight = true
        settings.nightStartMinutes = 21 * 60
        settings.scroll = true
        settings.autoTurnEnabled = true
        settings.autoTurnInterval = 15

        settings.resetTypography()

        XCTAssertEqual(settings.fontSize, 1.0)
        XCTAssertEqual(settings.font, .serif)
        XCTAssertNil(settings.lineHeight)
        XCTAssertEqual(settings.pageMargins, 1.0)
        XCTAssertEqual(settings.theme, .sepia)
        XCTAssertEqual(settings.customBackgroundHex, "#101010")
        XCTAssertEqual(settings.customTextColorHex, "#EEEEEE")
        XCTAssertTrue(settings.isAutoNightEnabled)
        XCTAssertEqual(settings.nightStartMinute, 21 * 60)
        XCTAssertTrue(settings.scroll)
        XCTAssertTrue(settings.isAutoTurnEnabled)
        XCTAssertEqual(settings.autoTurnSeconds, 15)
    }

    func testResetAppearancePreservesTypographyAndBehavior() {
        var settings = ReaderSettings()
        settings.fontSize = 1.4
        settings.font = .songti
        settings.lineHeight = 1.8
        settings.theme = .dark
        settings.customBackgroundHex = "#101010"
        settings.customTextColorHex = "#EEEEEE"
        settings.autoNight = true
        settings.autoTurnEnabled = true
        settings.autoTurnInterval = 15

        settings.resetAppearance()

        XCTAssertEqual(settings.theme, .auto)
        XCTAssertNil(settings.customBackgroundHex)
        XCTAssertNil(settings.customTextColorHex)
        XCTAssertFalse(settings.isAutoNightEnabled)
        XCTAssertEqual(settings.fontSize, 1.4)
        XCTAssertEqual(settings.font, .songti)
        XCTAssertEqual(settings.lineHeight, 1.8)
        XCTAssertTrue(settings.isAutoTurnEnabled)
        XCTAssertEqual(settings.autoTurnSeconds, 15)
    }

    // MARK: 06 自动翻页记住上次间隔

    func testAutoTurnRemembersIntervalAcrossToggleAndRestart() throws {
        var settings = ReaderSettings()
        XCTAssertFalse(settings.isAutoTurnEnabled)
        settings.autoTurnEnabled = true
        if settings.autoTurnInterval == nil { settings.autoTurnInterval = 8 }
        XCTAssertEqual(settings.autoTurnSeconds, 8)
        settings.autoTurnInterval = 15
        settings.autoTurnEnabled = false
        XCTAssertFalse(settings.isAutoTurnEnabled)
        XCTAssertEqual(settings.autoTurnSeconds, 15)

        let data = try JSONEncoder().encode(settings)
        var restored = try JSONDecoder().decode(ReaderSettings.self, from: data)
        restored.autoTurnEnabled = true
        XCTAssertTrue(restored.isAutoTurnEnabled)
        XCTAssertEqual(restored.autoTurnSeconds, 15)
    }

    func testLegacyAutoTurnIntervalStillEnables() throws {
        var legacySettings = ReaderSettings()
        legacySettings.autoTurnInterval = 12
        let data = try JSONEncoder().encode(legacySettings)
        let settings = try JSONDecoder().decode(ReaderSettings.self, from: data)
        XCTAssertTrue(settings.isAutoTurnEnabled)
        XCTAssertEqual(settings.autoTurnSeconds, 12)
    }

    func testComicAutoTurnRemembersInterval() throws {
        var settings = ComicReaderSettings()
        settings.autoTurnEnabled = true
        settings.autoTurnInterval = 20
        settings.autoTurnEnabled = false
        XCTAssertFalse(settings.isAutoTurnEnabled)

        let data = try JSONEncoder().encode(settings)
        var restored = try JSONDecoder().decode(ComicReaderSettings.self, from: data)
        restored.autoTurnEnabled = true
        XCTAssertTrue(restored.isAutoTurnEnabled)
        XCTAssertEqual(restored.autoTurnSeconds, 20)

        var legacySettings = ComicReaderSettings()
        legacySettings.autoTurnInterval = 9
        let legacy = try JSONDecoder().decode(ComicReaderSettings.self, from: try JSONEncoder().encode(legacySettings))
        XCTAssertTrue(legacy.isAutoTurnEnabled)
        XCTAssertEqual(legacy.autoTurnSeconds, 9)
    }

    // MARK: 08 漫画剩余页数

    func testComicRemainingPagesExcludesVisibleLastPage() throws {
        let context = ModelContext(try container())
        let book = Book(fileHash: "comic-remaining", title: "漫画", contentKind: "comic")
        context.insert(book)
        let viewModel = ComicReaderViewModel(book: book, source: StubComicSource(count: 10), context: context)
        viewModel.configure(ComicSpread(count: 10, double: false, coverAlone: false))
        XCTAssertEqual(viewModel.remainingPages, 9)
        XCTAssertEqual(viewModel.remainingLabel, "还剩 9 页")

        viewModel.setPage(9)
        XCTAssertEqual(viewModel.remainingPages, 0)
        XCTAssertEqual(viewModel.remainingLabel, "已读完")
    }

    func testComicDoublePageLastSpreadIsFinished() throws {
        let context = ModelContext(try container())
        let book = Book(fileHash: "comic-double", title: "漫画", contentKind: "comic")
        context.insert(book)
        let viewModel = ComicReaderViewModel(book: book, source: StubComicSource(count: 10), context: context)
        viewModel.configure(ComicSpread(count: 10, double: true, coverAlone: false))
        viewModel.setPage(8)
        XCTAssertEqual(viewModel.lastVisible, 9)
        XCTAssertEqual(viewModel.remainingLabel, "已读完")
    }

    func testComicVerticalBottomIsFinished() throws {
        let context = ModelContext(try container())
        let book = Book(fileHash: "comic-vertical", title: "漫画", contentKind: "comic")
        context.insert(book)
        let viewModel = ComicReaderViewModel(book: book, source: StubComicSource(count: 10), context: context)
        viewModel.setBottom(true)
        XCTAssertEqual(viewModel.remainingLabel, "已读完")
    }

    // MARK: 10 统一阅读状态口径

    func testReadingStatusUnifiedAcrossFilterAndBadge() throws {
        let context = ModelContext(try container())
        let book = Book(fileHash: "status", title: "状态")
        context.insert(book)

        XCTAssertEqual(book.readingStatus, .unread)
        XCTAssertTrue(ShelfReadingFilter.unread.matches(book))
        XCTAssertFalse(ShelfReadingFilter.reading.matches(book))

        book.lastOpenedAt = .now
        book.totalProgression = 0.001
        XCTAssertEqual(book.readingStatus, .reading)
        XCTAssertTrue(ShelfReadingFilter.reading.matches(book))
        XCTAssertFalse(ShelfReadingFilter.unread.matches(book))

        book.totalProgression = 0.96
        book.finishedAt = .now
        XCTAssertEqual(book.readingStatus, .finished)
        XCTAssertTrue(ShelfReadingFilter.finished.matches(book))
        XCTAssertFalse(ShelfReadingFilter.reading.matches(book))
    }

    func testFinishedToleranceKeepsStatusWhenFlippingBack() throws {
        let context = ModelContext(try container())
        let book = Book(fileHash: "tolerance", title: "容差")
        context.insert(book)
        let session = ReadingSession()

        try session.save(book: book, context: context, progress: 0.99)
        XCTAssertNotNil(book.finishedAt)
        XCTAssertEqual(book.readingStatus, .finished)

        try session.save(book: book, context: context, progress: 0.96)
        XCTAssertNotNil(book.finishedAt)
        XCTAssertEqual(book.readingStatus, .finished)

        try session.save(book: book, context: context, progress: 0.94)
        XCTAssertNil(book.finishedAt)
        XCTAssertEqual(book.readingStatus, .reading)
    }
}

private final class StubComicSource: ComicPageSource {
    let pageCount: Int
    init(count: Int) { pageCount = count }
    func pageSize(at index: Int) -> CGSize { CGSize(width: 100, height: 150) }
    func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? { nil }
    func prefetch(indices: [Int], targetSize: CGSize, options: ComicPageRenderOptions) {}
    func cachedImage(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? { nil }
}