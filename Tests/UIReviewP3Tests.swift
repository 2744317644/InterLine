import ReadiumShared
import XCTest
@testable import InterLine

/// UI_REVIEW 第三批（P2，19–22）中可单测部分的回归测试。
@MainActor
final class UIReviewP3Tests: XCTestCase {
    private func entry(_ title: String, depth: Int) -> TOCEntry {
        TOCEntry(title: title, link: Link(href: "\(title).xhtml", title: title), depth: depth)
    }

    // MARK: 21 进度单位

    func testProgressUnitDefaultsToPosition() {
        XCTAssertEqual(ReaderSettings().resolvedProgressUnit, .position)
    }

    func testProgressUnitPercentRoundTrip() throws {
        var settings = ReaderSettings()
        settings.progressUnit = .percent
        let data = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(ReaderSettings.self, from: data)
        XCTAssertEqual(restored.resolvedProgressUnit, .percent)
    }

    func testLegacySettingsDecodeWithoutProgressUnit() throws {
        let data = try JSONEncoder().encode(ReaderSettings())
        let restored = try JSONDecoder().decode(ReaderSettings.self, from: data)
        XCTAssertNil(restored.progressUnit)
        XCTAssertEqual(restored.resolvedProgressUnit, .position)
    }

    func testResetTypographyKeepsProgressUnit() {
        var settings = ReaderSettings()
        settings.progressUnit = .percent
        settings.resetTypography()
        XCTAssertEqual(settings.resolvedProgressUnit, .percent)
    }

    // MARK: 22 目录折叠与定位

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
}