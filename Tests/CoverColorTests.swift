import UIKit
import XCTest
@testable import InterLine

final class CoverColorTests: XCTestCase {
    private func solidImage(color: UIColor, size: CGSize = CGSize(width: 40, height: 60)) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }

    func testDominantColorExtractsHueFromVibrantCoverWithWhiteBackground() throws {
        let size = CGSize(width: 60, height: 80)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.25, green: 0.30, blue: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 40, width: 60, height: 40))
        }
        let color = try XCTUnwrap(CoverImages.dominantColor(in: image))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertGreaterThan(b, r + 0.3)
        XCTAssertGreaterThan(b, g + 0.3)
    }

    func testDominantColorFallsBackCleanlyOnGrayscaleCover() throws {
        let image = solidImage(color: UIColor(white: 0.4, alpha: 1))
        let color = try XCTUnwrap(CoverImages.dominantColor(in: image))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, g, accuracy: 0.05)
        XCTAssertEqual(g, b, accuracy: 0.05)
    }
}
