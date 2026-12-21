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
}
