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

    func testDominantAreaBeatsSmallHyperSaturatedBadge() throws {
        // 85% 柔和蓝底 + 5% 高饱和小红角标：主色应仍为蓝色而非被红角标抢走。
        let size = CGSize(width: 60, height: 80)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(red: 0.45, green: 0.62, blue: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 1.0, green: 0.08, blue: 0.08, alpha: 1).setFill()
            ctx.fill(CGRect(x: 42, y: 6, width: 12, height: 20))
        }
        let color = try XCTUnwrap(CoverImages.dominantColor(in: image))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertGreaterThan(b, r + 0.25)
    }

    func testTinyColoredLogoOnGrayscaleCoverFallsBackToNeutral() throws {
        // 黑白漫画封面角落只有约 2% 彩色标识时，不应染成鲜艳彩色。
        let size = CGSize(width: 64, height: 64)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(white: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.95, green: 0.1, blue: 0.1, alpha: 1).setFill()
            ctx.fill(CGRect(x: 2, y: 2, width: 8, height: 8))
        }
        let color = try XCTUnwrap(CoverImages.dominantColor(in: image))
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        XCTAssertLessThan(s, 0.12)
    }
}
