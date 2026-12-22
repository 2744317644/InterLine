import CoreGraphics
import XCTest
@testable import InterLine

final class ReaderTapZonesTests: XCTestCase {
    func testDefaultCustomLayoutMapsRowsAndColumns() {
        let layout = ReaderTapZoneLayout(preset: .custom)
        let size = CGSize(width: 300, height: 900)
        XCTAssertEqual(layout.action(at: CGPoint(x: 10, y: 10), in: size), .previousPage)
        XCTAssertEqual(layout.action(at: CGPoint(x: 150, y: 450), in: size), .toggleMenu)
        XCTAssertEqual(layout.action(at: CGPoint(x: 290, y: 890), in: size), .nextPage)
    }

    func testCustomGridUsesEditedCell() {
        var layout = ReaderTapZoneLayout(preset: .custom)
        layout.cells[8] = .none
        let action = layout.action(at: CGPoint(x: 299, y: 899), in: CGSize(width: 300, height: 900))
        XCTAssertEqual(action, .none)
    }

    func testStandardPresetKeepsScreenCenterMenu() {
        let layout = ReaderTapZoneLayout()
        XCTAssertEqual(layout.action(at: CGPoint(x: 10, y: 10), in: CGSize(width: 300, height: 900)), .toggleMenu)
    }

    func testNormalizationPadsShortGrid() {
        let normalized = ReaderTapZoneLayout.normalized([.none])
        XCTAssertEqual(normalized.count, 9)
        XCTAssertEqual(normalized[0], .none)
        XCTAssertEqual(Array(normalized[1...]), Array(ReaderTapZoneLayout.defaultCells[1...]))
    }

    func testCustomRowAndColumnSplitRatiosMapHitTargets() {
        var layout = ReaderTapZoneLayout(
            preset: .custom,
            cells: [
                .previousPage, .toggleMenu, .nextPage,
                .none, .toggleMenu, .nextPage,
                .previousPage, .none, .nextPage,
            ],
            rowSplits: [0.20, 0.70],
            columnSplits: [0.25, 0.75]
        )
        let size = CGSize(width: 400, height: 1000)
        // x = 90 (22.5% < 25%) -> col 0; y = 150 (15% < 20%) -> row 0 => .previousPage
        XCTAssertEqual(layout.action(at: CGPoint(x: 90, y: 150), in: size), .previousPage)
        // x = 90 (22.5% < 25%) -> col 0; y = 250 (25% in 20...70%) -> row 1 => .none
        XCTAssertEqual(layout.action(at: CGPoint(x: 90, y: 250), in: size), .none)
        // x = 110 (27.5% in 25...75%) -> col 1; y = 750 (75% >= 70%) -> row 2 => .none
        XCTAssertEqual(layout.action(at: CGPoint(x: 110, y: 750), in: size), .none)
        // x = 310 (77.5% >= 75%) -> col 2; y = 750 -> row 2 => .nextPage
        XCTAssertEqual(layout.action(at: CGPoint(x: 310, y: 750), in: size), .nextPage)
        XCTAssertFalse(layout.isDefaultCustom)

        layout.rowSplits = ReaderTapZoneLayout.defaultSplits
        layout.columnSplits = ReaderTapZoneLayout.defaultSplits
        layout.cells = ReaderTapZoneLayout.defaultCells
        XCTAssertTrue(layout.isDefaultCustom)
    }

    func testSplitNormalizationClampsOutOfRangeAndOverlap() {
        let clamped = ReaderTapZoneLayout.normalizedSplits([-0.2, 0.01])
        XCTAssertEqual(clamped[0], ReaderTapZoneLayout.minBandRatio, accuracy: 0.0001)
        XCTAssertEqual(clamped[1], ReaderTapZoneLayout.minBandRatio + ReaderTapZoneLayout.minMiddleRatio, accuracy: 0.0001)

        let invalid = ReaderTapZoneLayout.normalizedSplits([0.5])
        XCTAssertEqual(invalid, ReaderTapZoneLayout.defaultSplits)
    }

    func testCodableRoundTripAndLegacyDefaultsForSplits() throws {
        let original = ReaderTapZoneLayout(
            preset: .custom,
            rowSplits: [0.15, 0.80],
            columnSplits: [0.20, 0.85]
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ReaderTapZoneLayout.self, from: data)
        XCTAssertEqual(decoded.rowSplits, [0.15, 0.80])
        XCTAssertEqual(decoded.columnSplits, [0.20, 0.85])

        let legacyJSON = #"{"preset":"custom","cells":["previousPage","toggleMenu","nextPage","previousPage","toggleMenu","nextPage","previousPage","toggleMenu","nextPage"]}"#
        let legacy = try JSONDecoder().decode(ReaderTapZoneLayout.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacy.rowSplits, ReaderTapZoneLayout.defaultSplits)
        XCTAssertEqual(legacy.columnSplits, ReaderTapZoneLayout.defaultSplits)
        XCTAssertTrue(legacy.isDefaultCustom)
    }
}
