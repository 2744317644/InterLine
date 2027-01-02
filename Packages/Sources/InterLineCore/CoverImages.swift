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
    private struct InFlight {
        let id: UUID
        let task: Task<UIImage?, Never>
    }
    /// CR-352：每 hash 单调 generation（外加全局 generation）；invalidate 后早先的解码结果不得回填。
    private static var generations: [String: Int] = [:]
    private static var globalGeneration = 0
    private static var inFlight: [String: InFlight] = [:]

    private static func cacheKey(_ hash: String, bookID: UUID?, pixels: Int) -> String {
        "\(hash)-\(bookID?.uuidString ?? "legacy")-\(pixels)"
    }

    private static func colorKey(_ hash: String, bookID: UUID?) -> String {
        "color-\(hash)-\(bookID?.uuidString ?? "legacy")"
    }

    /// CR-351：同一 hash 的不同书各自有封面；缓存键包含书籍 ID。
    public static func cached(_ hash: String, bookID: UUID? = nil, pixels: Int) -> UIImage? {
        cache.object(forKey: cacheKey(hash, bookID: bookID, pixels: pixels) as NSString)
    }

    public static func load(_ hash: String, bookID: UUID? = nil, pixels: Int) async -> UIImage? {
        if let existing = cached(hash, bookID: bookID, pixels: pixels) { return existing }
        guard !Task.isCancelled else { return nil }
        let key = cacheKey(hash, bookID: bookID, pixels: pixels)
        let request: (generation: Int, global: Int, id: UUID, task: Task<UIImage?, Never>) = keyLock.withLock {
            if let existing = inFlight[key] {
                return (generations[hash] ?? 0, globalGeneration, existing.id, existing.task)
            }
            let id = UUID()
            let url = bookID.flatMap { BookStorage.existingCoverURL(forHash: hash, bookID: $0) }
                ?? BookStorage.coverURL(forHash: hash)
            let task = Task.detached(priority: .userInitiated) { () -> UIImage? in
                guard !Task.isCancelled else { return nil }
                return thumbnail(url: url, pixels: pixels)
            }
            inFlight[key] = InFlight(id: id, task: task)
            return (generations[hash] ?? 0, globalGeneration, id, task)
        }
        let image = await request.task.value
        let stillValid: Bool = keyLock.withLock {
            if let entry = inFlight[key], entry.id == request.id {
                inFlight.removeValue(forKey: key)
            }
            return (generations[hash] ?? 0) == request.generation && globalGeneration == request.global
        }
        guard let image, !Task.isCancelled, stillValid else { return nil }
        // CR-352：cost 按实际解码像素（含封面真实高宽比）计费，而不是按请求的方形像素估算。
        let cost = image.cgImage.map { $0.width * $0.height * 4 } ?? (pixels * pixels * 4)
        cache.setObject(image, forKey: key as NSString, cost: cost)
        keyLock.withLock {
            _ = cachedKeysByHash[hash, default: []].insert(key)
        }
        return image
    }

    public static func cachedAccentColor(_ hash: String, bookID: UUID? = nil) -> UIColor? {
        colorCache.object(forKey: colorKey(hash, bookID: bookID) as NSString)
    }

    public static func accentColor(forHash hash: String, bookID: UUID? = nil) async -> UIColor? {
        if let existing = cachedAccentColor(hash, bookID: bookID) { return existing }
        guard let image = await load(hash, bookID: bookID, pixels: 48), !Task.isCancelled,
              let color = dominantColor(in: image)
        else { return nil }
        let key = colorKey(hash, bookID: bookID)
        colorCache.setObject(color, forKey: key as NSString)
        keyLock.withLock {
            _ = cachedKeysByHash[hash, default: []].insert(key)
        }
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
            generations[hash, default: 0] += 1
            inFlight = inFlight.filter { !$0.key.hasPrefix("\(hash)-") }
            let keys = cachedKeysByHash.removeValue(forKey: hash) ?? []
            keyLock.unlock()
            for key in keys {
                cache.removeObject(forKey: key as NSString)
                if key.hasPrefix("color-") { colorCache.removeObject(forKey: key as NSString) }
            }
        } else {
            keyLock.lock()
            globalGeneration += 1
            generations.removeAll()
            inFlight.removeAll()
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
    @State private var loaded: (hash: String, bookID: UUID, image: UIImage)?
    @State private var revision = 0

    public var body: some View {
        let hash = book.fileHash
        let bookID = book.id
        let pixels = Int((width * 1.45 * scale).rounded(.up))
        let key = "\(hash)-\(bookID.uuidString)-\(pixels)-\(book.hasCover)-\(revision)"
        let image = (book.hasCover ? CoverImages.cached(hash, bookID: bookID, pixels: pixels) : nil)
            ?? (book.hasCover && loaded?.hash == hash && loaded?.bookID == bookID ? loaded?.image : nil)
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
            guard book.hasCover, let image = await CoverImages.load(hash, bookID: bookID, pixels: pixels), !Task.isCancelled else { return }
            loaded = (hash, bookID, image)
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
        showsPlaceholderTitle: Bool = true
    ) {
        self.book = book
        self.width = width
        self.icon = icon
        self.showsPlaceholderTitle = showsPlaceholderTitle
    }
}
