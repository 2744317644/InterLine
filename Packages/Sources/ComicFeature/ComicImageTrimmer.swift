import UIKit
import InterLineCore
import CurlEngine

/// 通过低分辨率像素扫描定位页面内容边界，再按比例裁掉四周接近纯白（或透明）的边缘。
public enum ComicImageTrimmer {
    private static let maxDetectionDimension = 512
    public static let defaultThreshold: UInt8 = 242

    public static func trimWhiteBorders(_ image: UIImage, threshold: UInt8 = defaultThreshold) -> UIImage {
        guard let cg = image.cgImage else { return image }
        let width = cg.width
        let height = cg.height
        guard width > 4, height > 4 else { return image }
        guard let bounds = contentBounds(of: cg, threshold: threshold) else { return image }
        let detectionWidth = bounds.detectionWidth
        let detectionHeight = bounds.detectionHeight
        let rect = bounds.rect
        if rect.minX <= 0, rect.minY <= 0,
           rect.maxX >= CGFloat(detectionWidth), rect.maxY >= CGFloat(detectionHeight) {
            return image
        }
        let scaleX = CGFloat(width) / CGFloat(detectionWidth)
        let scaleY = CGFloat(height) / CGFloat(detectionHeight)
        let x0 = max(0, Int(floor(rect.minX * scaleX)))
        let y0 = max(0, Int(floor(rect.minY * scaleY)))
        let x1 = min(width, Int(ceil(rect.maxX * scaleX)))
        let y1 = min(height, Int(ceil(rect.maxY * scaleY)))
        guard x1 > x0, y1 > y0 else { return image }
        if x0 == 0, y0 == 0, x1 == width, y1 == height { return image }
        guard let cropped = cg.cropping(to: CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)) else {
            return image
        }
        return UIImage(cgImage: cropped, scale: image.scale, orientation: image.imageOrientation)
    }

    private struct Bounds {
        let rect: CGRect
        let detectionWidth: Int
        let detectionHeight: Int
    }

    private static func contentBounds(of cg: CGImage, threshold: UInt8) -> Bounds? {
        let sourceWidth = cg.width
        let sourceHeight = cg.height
        let longest = max(sourceWidth, sourceHeight)
        let scale = longest > maxDetectionDimension ? CGFloat(maxDetectionDimension) / CGFloat(longest) : 1
        let width = max(1, Int((CGFloat(sourceWidth) * scale).rounded(.down)))
        let height = max(1, Int((CGFloat(sourceHeight) * scale).rounded(.down)))
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: height * bytesPerRow)
        let result: Bounds? = pixels.withUnsafeMutableBytes { raw -> Bounds? in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                    data: base,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else { return nil }
            context.interpolationQuality = .low
            // 先铺白底再合成，避免半透明白边在 premultiplied alpha 下被误判为暗色内容。
            context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
            let ptr = base.assumingMemoryBound(to: UInt8.self)
            let limit = Int(threshold)

            func rowHasContent(_ y: Int) -> Bool {
                var x = 0
                let row = ptr + y * bytesPerRow
                while x < width {
                    let p = row + x * 4
                    if Int(p[0]) < limit || Int(p[1]) < limit || Int(p[2]) < limit {
                        return true
                    }
                    x += 1
                }
                return false
            }
            func columnHasContent(_ x: Int) -> Bool {
                var y = 0
                let offset = x * 4
                while y < height {
                    let p = ptr + y * bytesPerRow + offset
                    if Int(p[0]) < limit || Int(p[1]) < limit || Int(p[2]) < limit {
                        return true
                    }
                    y += 1
                }
                return false
            }

            var top = 0
            while top < height && !rowHasContent(top) { top += 1 }
            guard top < height else { return nil }
            var bottom = height - 1
            while bottom > top && !rowHasContent(bottom) { bottom -= 1 }
            var left = 0
            while left < width && !columnHasContent(left) { left += 1 }
            guard left < width else { return nil }
            var right = width - 1
            while right > left && !columnHasContent(right) { right -= 1 }
            let rect = CGRect(
                x: CGFloat(left),
                y: CGFloat(top),
                width: CGFloat(right - left + 1),
                height: CGFloat(bottom - top + 1)
            )
            return Bounds(rect: rect, detectionWidth: width, detectionHeight: height)
        }
        return result
    }
}
