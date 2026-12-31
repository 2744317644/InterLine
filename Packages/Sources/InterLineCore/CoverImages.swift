import Combine
import SwiftUI
import ImageIO

public enum CoverImages {
    public static let didInvalidate = Notification.Name("CoverImages.didInvalidate")
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()

    private static let colorCache = NSCache<NSString, UIColor>()
    private static let keyLock = NSLock()
    private static var cachedKeysByHash: [String: Set<String>] = [:]

    public static func cached(_ hash: String, pixels: Int) -> UIImage? {
        cache.object(forKey: "\(hash)-\(pixels)" as NSString)
    }

    public static func load(_ hash: String, pixels: Int) async -> UIImage? {
        if let existing = cached(hash, pixels: pixels) { return existing }
        guard !Task.isCancelled, let image = thumbnail(url: BookStorage.coverURL(forHash: hash), pixels: pixels)
        else { return nil }
        let key = "\(hash)-\(pixels)"
        cache.setObject(image, forKey: key as NSString, cost: pixels * pixels * 4)
        keyLock.withLock {
            _ = cachedKeysByHash[hash, default: []].insert(key)
        }
        return image
    }

    public static func cachedAccentColor(_ hash: String) -> UIColor? {
        colorCache.object(forKey: hash as NSString)
    }

    public static func accentColor(forHash hash: String) async -> UIColor? {
        if let existing = cachedAccentColor(hash) { return existing }
        guard let image = await load(hash, pixels: 48), !Task.isCancelled,
              let color = dominantColor(in: image)
        else { return nil }
        colorCache.setObject(color, forKey: hash as NSString)
        return color
    }

    /// 从封面提取主色调：面积优先、温和饱和度加权并用 36 桶环形窗口聚合，
    /// 避免小面积高饱和角标/徽章抢占主色，且防止红色在 0°/360° 边界被劈裂；近黑白封面回退均色。
    public static func dominantColor(in image: UIImage) -> UIColor? {
        guard let cgImage = image.cgImage else { return nil }
        let sampleSize = 32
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

        let bucketCount = 36
        var bucketPixels = [Int](repeating: 0, count: bucketCount)
        var bucketWeight = [Double](repeating: 0, count: bucketCount)
        var bucketR = [Double](repeating: 0, count: bucketCount)
        var bucketG = [Double](repeating: 0, count: bucketCount)
        var bucketB = [Double](repeating: 0, count: bucketCount)

        var validPixels = 0
        var fallbackR = 0.0
        var fallbackG = 0.0
        var fallbackB = 0.0

        for y in 0..<sampleSize {
            for x in 0..<sampleSize {
                let i = (y * sampleSize + x) * bytesPerPixel
                let a = Double(pixels[i + 3]) / 255.0
                guard a > 0.5 else { continue }
                let r = min(1, Double(pixels[i]) / 255.0 / a)
                let g = min(1, Double(pixels[i + 1]) / 255.0 / a)
                let b = min(1, Double(pixels[i + 2]) / 255.0 / a)

                validPixels += 1
                fallbackR += r
                fallbackG += g
                fallbackB += b

                var h: CGFloat = 0
                var s: CGFloat = 0
                var v: CGFloat = 0
                UIColor(red: r, green: g, blue: b, alpha: 1).getHue(&h, saturation: &s, brightness: &v, alpha: nil)

                let sat = Double(s)
                let val = Double(v)
                guard sat >= 0.12, val >= 0.10, !(sat < 0.18 && val > 0.90) else { continue }

                let isBorder = x < 6 || x >= sampleSize - 6 || y < 6 || y >= sampleSize - 6
                let spatialWeight = isBorder ? 1.2 : 1.0
                let chromaWeight = 0.45 + 0.55 * sqrt(sat)
                let lumWeight = val < 0.25 ? (0.65 + val * 1.4) : 1.0
                let weight = spatialWeight * chromaWeight * lumWeight

                let bucket = min(bucketCount - 1, max(0, Int(Double(h) * Double(bucketCount)) % bucketCount))
                bucketPixels[bucket] += 1
                bucketWeight[bucket] += weight
                bucketR[bucket] += r * weight
                bucketG[bucket] += g * weight
                bucketB[bucket] += b * weight
            }
        }

        guard validPixels > 0 else { return nil }

        // 3 桶环形滑动窗口（30°）：让主色相自然聚合且跨 0°/360° 的红色不丢票。
        var bestCenter = -1
        var bestWindowWeight = 0.0
        var bestWindowPixels = 0
        for center in 0..<bucketCount {
            let prev = (center + bucketCount - 1) % bucketCount
            let next = (center + 1) % bucketCount
            let w = bucketWeight[prev] + bucketWeight[center] + bucketWeight[next]
            if w > bestWindowWeight {
                bestWindowWeight = w
                bestCenter = center
                bestWindowPixels = bucketPixels[prev] + bucketPixels[center] + bucketPixels[next]
            }
        }

        let minChromaticPixels = max(20, Int(Double(validPixels) * 0.04))
        if bestCenter >= 0, bestWindowPixels >= minChromaticPixels, bestWindowWeight > 0 {
            let prev = (bestCenter + bucketCount - 1) % bucketCount
            let next = (bestCenter + 1) % bucketCount
            let r = (bucketR[prev] + bucketR[bestCenter] + bucketR[next]) / bestWindowWeight
            let g = (bucketG[prev] + bucketG[bestCenter] + bucketG[next]) / bestWindowWeight
            let b = (bucketB[prev] + bucketB[bestCenter] + bucketB[next]) / bestWindowWeight
            return UIColor(red: r, green: g, blue: b, alpha: 1)
        }

        return UIColor(
            red: fallbackR / Double(validPixels),
            green: fallbackG / Double(validPixels),
            blue: fallbackB / Double(validPixels),
            alpha: 1
        )
    }

    /// 传入 `hash` 时仅失效对应一本书的缓存并定向广播，避免批量导入新书时导致其他已展示封面与主色闪烁。
    public static func invalidate(hash: String? = nil) {
        if let hash {
            keyLock.lock()
            let keys = cachedKeysByHash.removeValue(forKey: hash) ?? []
            keyLock.unlock()
            for key in keys { cache.removeObject(forKey: key as NSString) }
            colorCache.removeObject(forKey: hash as NSString)
        } else {
            keyLock.lock()
            cachedKeysByHash.removeAll()
            keyLock.unlock()
            cache.removeAllObjects()
            colorCache.removeAllObjects()
        }
        if Thread.isMainThread {
            NotificationCenter.default.post(name: didInvalidate, object: hash)
        } else {
            DispatchQueue.main.async { NotificationCenter.default.post(name: didInvalidate, object: hash) }
        }
    }

    public static func thumbnail(data: Data) -> UIImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { thumbnail(source: $0, pixels: 900) }
    }

    public static func thumbnail(url: URL, pixels: Int) -> UIImage? {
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

public struct ShelfCover: View {
    public let book: Book
    public let width: CGFloat
    public let icon: String
    public var showsPlaceholderTitle = true
    @Environment(\.displayScale) private var scale
    @State private var loaded: (hash: String, image: UIImage)?
    @State private var revision = 0

    public var body: some View {
        let hash = book.fileHash
        let pixels = Int((width * 1.45 * scale).rounded(.up))
        let key = "\(hash)-\(pixels)-\(book.hasCover)-\(revision)"
        let image = (book.hasCover ? CoverImages.cached(hash, pixels: pixels) : nil)
            ?? (book.hasCover && loaded?.hash == hash ? loaded?.image : nil)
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
            loaded = (hash, image)
        }
        .onReceive(NotificationCenter.default.publisher(for: CoverImages.didInvalidate)) { note in
            if let changed = note.object as? String, changed != hash { return }
            revision += 1
        }
    }

    public init(
        book: Book,
        width: CGFloat,
        icon: String,
        showsPlaceholderTitle: Bool = true,
        loaded: (hash: String, image: UIImage)? = nil
    ) {
        self.book = book
        self.width = width
        self.icon = icon
        self.showsPlaceholderTitle = showsPlaceholderTitle
        self.loaded = loaded
    }
}
