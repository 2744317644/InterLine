import SwiftData
import XCTest
@testable import InterLine

@MainActor
final class UIReviewRemainingTests: XCTestCase {
    func testPaginationUsesSettledScreensOnly() throws {
        let pages = try XCTUnwrap(ChapterPagination(width: 390, content: 3900, offset: -780))
        XCTAssertEqual(pages.count, 10)
        XCTAssertEqual(pages.page, 3)
        XCTAssertEqual(Int(pages.progression(for: 7) * Double(pages.count)), 6)
        XCTAssertNil(ChapterPagination(width: 0, content: 3900, offset: 0))
        XCTAssertNil(ChapterPagination(width: 390, content: 3900, offset: 450))
        XCTAssertNil(ChapterPagination(width: 390, content: 3900, offset: 3900))
    }

    func testTypographyAndColorsPreserveLegacyValuesThroughRestart() throws {
        var old = ReaderSettings()
        old.lineHeight = 1.95
        old.paragraphSpacing = 0
        old.customBackgroundHex = "#171717"
        old.customTextColorHex = "#EAEAEA"
        var settings = try JSONDecoder().decode(ReaderSettings.self, from: JSONEncoder().encode(old))
        XCTAssertTrue(settings.isParagraphSpacingEnabled)
        XCTAssertTrue(settings.isLineHeightEnabled)
        XCTAssertTrue(settings.customColorsEnabled)
        settings.isParagraphSpacingEnabled = false
        settings.isLineHeightEnabled = false
        settings.customColorsEnabled = false
        var restored = try JSONDecoder().decode(ReaderSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertNil(restored.activeLineHeight)
        XCTAssertNil(restored.resolvedParagraphSpacing)
        XCTAssertFalse(restored.isDarkAppearance(systemIsDark: false))
        restored.isLineHeightEnabled = true
        restored.isParagraphSpacingEnabled = true
        restored.customColorsEnabled = true
        XCTAssertEqual(restored.activeLineHeight, 1.95)
        XCTAssertEqual(restored.resolvedParagraphSpacing, 0)
        XCTAssertEqual(restored.customTextColorHex, "#EAEAEA")
        XCTAssertTrue(restored.isDarkAppearance(systemIsDark: false))
        restored.resetTypography()
        XCTAssertFalse(restored.isLineHeightEnabled)
        XCTAssertFalse(restored.isParagraphSpacingEnabled)
        XCTAssertTrue(restored.customColorsEnabled)
    }

    func testComicGridCopiesAndMergesWithoutOverwritingReader() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let interaction = ReaderInteractionStore(defaults: defaults)
        interaction.layout.preset = .custom
        XCTAssertFalse(interaction.hasComicOverride)
        interaction.setComicOverride(true)
        XCTAssertEqual(interaction.comicLayout, interaction.layout)
        interaction.comicLayout.cells[0] = .nextPage
        let reloaded = ReaderInteractionStore(defaults: defaults)
        XCTAssertEqual(reloaded.layout.cells[0], .previousPage)
        XCTAssertEqual(reloaded.comicLayout.cells[0], .nextPage)
        reloaded.setComicOverride(false)
        XCTAssertEqual(reloaded.comicLayout, reloaded.layout)
        XCTAssertFalse(ReaderInteractionStore(defaults: defaults).hasComicOverride)
    }

    func testSpreadProgressFollowsLastPageWithOrWithoutCover() {
        for count in 1...15 {
            for cover in [false, true] {
                let spread = ComicSpread(count: count, double: true, coverAlone: cover)
                for i in 0..<count {
                    let pages = spread.pages(at: i)
                    let value = spread.progress(at: i)
                    XCTAssertEqual(value, spread.progress(at: pages.first ?? i))
                    XCTAssertEqual(value, spread.progress(at: pages.last ?? i))
                    XCTAssertEqual(value == 1, pages.contains(count - 1))
                }
            }
        }
    }

    func testMonthlyChartsExcludeOtherMonthsAndInactiveDaysFromAverage() throws {
        let calendar = Calendar(identifier: .gregorian)
        let month = try XCTUnwrap(calendar.date(from: DateComponents(year: 2020, month: 2, day: 1)))
        let records = try [-1, 0, 0, 2, 29].map { offset in
            ReadingRecord(bookID: UUID(), bookTitle: "测试",
                          day: try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: month)),
                          duration: 120)
        }
        let data = ReadingChartData(records: records, month: month, calendar: calendar)
        XCTAssertEqual(data.daily.count, 29)
        XCTAssertEqual(data.daily.first?.minutes, 4)
        XCTAssertEqual(data.cumulative.last?.minutes, 6)
        XCTAssertEqual(data.average, 3)
        let summary = ReadingSummary(records: records, month: month, calendar: calendar)
        XCTAssertEqual(summary.monthTotal, 360)
        XCTAssertEqual(summary.total, 600)
    }

    func testCloudSizeSeparatesUnknownFiles() {
        let size = CloudSelectionSize(sizes: [0, 24, -1, 100])
        XCTAssertEqual(size.known, 124)
        XCTAssertEqual(size.unknown, 2)
    }

    func testRetryOnlyIncludesAccessibleFailuresAndKeepsSections() {
        let list = (0..<8).map { index in
            ShelfModel.ImportFailure(name: "\(index).epub", reason: "模拟失败",
                item: .init(source: .local(URL(fileURLWithPath: "/\(index).epub")),
                            section: index == 1 ? .comics : .books),
                needsReselection: index == 0)
        }
        let report = ShelfModel.ImportReport(summary: "", failures: list)
        XCTAssertEqual(report.failures.count, 8)
        XCTAssertEqual(report.retryItems.count, 7)
        XCTAssertEqual(report.retryItems.first?.section, .comics)
    }
}
