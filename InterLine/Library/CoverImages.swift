import Combine
import SwiftUI
import ImageIO

enum CoverImages {
    static let didInvalidate = Notification.Name("CoverImages.didInvalidate")
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()

    private static let colorCache = NSCache<NSString, UIColor>()

    static func cached(_ hash: String, pixels: Int) -> UIImage? {
        cache.object(forKey: "\(hash)-\(pixels)" as NSString)
    }

    static func load(_ hash: String, pixels: Int) async -> UIImage? {
        if let existing = cached(hash, pixels: pixels) { return existing }
        guard !Task.isCancelled, let image = thumbnail(url: BookStorage.coverURL(forHash: hash), pixels: pixels)
        else { return nil }
        cache.setObject(image, forKey: "\(hash)-\(pixels)" as NSString, cost: pixels * pixels * 4)
        return image
    }

    static func cachedAccentColor(_ hash: String) -> UIColor? {
        colorCache.object(forKey: hash as NSString)
    }

    static func accentColor(forHash hash: String) async -> UIColor? {
        if let existing = cachedAccentColor(hash) { return existing }
        guard let image = await load(hash, pixels: 48), !Task.isCancelled,
              let color = dominantColor(in: image)
        else { return nil }
        colorCache.setObject(color, forKey: hash as NSString)
        return color
    }

    /// 从封面提取主色调：按色相分桶并以饱和度加权，避免大面积白底把主题色冲灰；黑白封面回退均色。
    static func dominantColor(in image: UIImage) -> UIColor? {
        guard let cgImage = image.cgImage else { return nil }
        let sampleSize = 24
        let bytesPerPixel = 4
        let bytesPerRow = sampleSize * bytesPerPixel
        var pixels = [UInt8](repeating: 0, count: sampleSize * bytesPerRow)
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                data: &pixels,
                width: sampleSize,
                height: sampleSize,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
              )
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: sampleSize, height: sampleSize))

        let bucketCount = 12
        var bucketWeight = [Double](repeating: 0, count: bucketCount)
        var bucketR = [Double](repeating: 0, count: bucketCount)
        var bucketG = [Double](repeating: 0, count: bucketCount)
        var bucketB = [Double](repeating: 0, count: bucketCount)

        var fallbackWeight = 0.0
        var fallbackR = 0.0
        var fallbackG = 0.0
        var fallbackB = 0.0

        for i in stride(from: 0, to: pixels.count, by: bytesPerPixel) {
            let a = Double(pixels[i + 3]) / 255.0
            guard a > 0.5 else { continue }
            let r = min(1, Double(pixels[i]) / 255.0 / a)
            let g = min(1, Double(pixels[i + 1]) / 255.0 / a)
            let b = min(1, Double(pixels[i + 2]) / 255.0 / a)

            fallbackWeight += 1
            fallbackR += r
            fallbackG += g
            fallbackB += b

            var h: CGFloat = 0
            var s: CGFloat = 0
            var v: CGFloat = 0
            UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: nil)

            let sat = Double(s)
            let val = Double(v)
            guard sat >= 0.14, val >= 0.12, !(sat < 0.20 && val > 0.90) else { continue }

            let weight = sat * sat * (0.35 + 0.65 * val)
            let bucket = min(bucketCount - 1, max(0, Int(Double(h) * Double(bucketCount)) % bucketCount))
            bucketWeight[bucket] += weight
            bucketR[bucket] += r * weight
            bucketG[bucket] += g * weight
            bucketB[bucket] += b * weight
        }

        if let best = (0..<bucketCount).max(by: { bucketWeight[$0] < bucketWeight[$1] }),
           bucketWeight[best] > 0.5 {
            let w = bucketWeight[best]
            return UIColor(red: bucketR[best] / w, green: bucketG[best] / w, blue: bucketB[best] / w, alpha: 1)
        }
        guard fallbackWeight > 0 else { return nil }
        return UIColor(
            red: fallbackR / fallbackWeight,
            green: fallbackG / fallbackWeight,
            blue: fallbackB / fallbackWeight,
            alpha: 1
        )
    }

    static func invalidate() {
        cache.removeAllObjects()
        colorCache.removeAllObjects()
        if Thread.isMainThread {
            NotificationCenter.default.post(name: didInvalidate, object: nil)
        } else {
            DispatchQueue.main.async { NotificationCenter.default.post(name: didInvalidate, object: nil) }
        }
    }

    static func thumbnail(data: Data) -> UIImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { thumbnail(source: $0, pixels: 900) }
    }

    static func thumbnail(url: URL, pixels: Int) -> UIImage? {
        CGImageSourceCreateWithURL(url as CFURL, nil).flatMap { thumbnail(source: $0, pixels: pixels) }
    }

    private static func thumbnail(source: CGImageSource, pixels: Int) -> UIImage? {
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceShouldCacheImmediately: true,
                                        kCGImageSourceThumbnailMaxPixelSize: pixels]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct ShelfCover: View {
    let book: Book
    let width: CGFloat
    let icon: String
    var showsPlaceholderTitle = true
    @Environment(\.displayScale) private var scale
    @State private var loaded: (key: String, image: UIImage)?
    @State private var revision = 0

    var body: some View {
        let hash = book.fileHash
        let pixels = Int((width * 1.45 * scale).rounded(.up))
        let key = "\(hash)-\(pixels)-\(book.hasCover)-\(revision)"
        let image = (loaded?.key == key ? loaded?.image : nil)
            ?? (book.hasCover ? CoverImages.cached(hash, pixels: pixels) : nil)
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Rectangle().fill(Color(.secondarySystemBackground))
                VStack(spacing: 8) {
                    Image(systemName: icon).font(.title).foregroundStyle(.secondary)
                    if showsPlaceholderTitle {
                        Text(book.title).font(.caption2).multilineTextAlignment(.center).lineLimit(4)
                    }
                }.padding(.horizontal, 6)
            }
        }
        .task(id: key) {
            guard book.hasCover, let image = await CoverImages.load(hash, pixels: pixels), !Task.isCancelled else { return }
            loaded = (key, image)
        }
        .onReceive(NotificationCenter.default.publisher(for: CoverImages.didInvalidate)) { _ in
            revision += 1
        }
    }
}
