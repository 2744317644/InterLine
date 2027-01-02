import ImageIO
import UIKit

/// 从缓存目录按文件名顺序读取解包后的漫画图片（MOBI / EPUB 图片包）。
/// 按展示尺寸用 ImageIO 下采样解码，显著降低单页解码耗时与内存，滚动更顺滑。
public final class ImageDirectoryComicPageSource: ComicPageSource, @unchecked Sendable {
    private static let activeLock = NSLock()
    private static var activeDirectoryNames: Set<String> = []

    /// 当前仍被页面源引用的缓存目录名（即 hash），清理缓存时需要跳过（CR-345）。
    public static var activeComicCacheDirectories: Set<String> {
        activeLock.lock()
        defer { activeLock.unlock() }
        return activeDirectoryNames
    }

    public let pageCount: Int
    private let fileURLs: [URL]
    private let cache = NSCache<NSString, UIImage>()
    private let thumbCache = NSCache<NSString, UIImage>()
    private let sizeCache = NSCache<NSNumber, NSValue>()
    private let lock = NSLock()
    private let cacheDirectoryName: String
    private var inFlight: [String: PendingImageDecode] = [:]
    static let thumbnailBuckets = [64, 128, 256, 512, 1024, 2048]

    private final class PendingImageDecode: @unchecked Sendable {
        let key: String
        let operation = BlockOperation()
        var waiters: [ComicContinuationBox<UIImage?>] = []
        var isPrefetch = false

        init(key: String) {
            self.key = key
        }
    }
    private let operationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.interline.comic.images"
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let prefetchQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.interline.comic.prefetch"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .utility
        return queue
    }()
    private let thumbQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.interline.comic.thumbs"
        queue.maxConcurrentOperationCount = 2
        queue.qualityOfService = .utility
        return queue
    }()

    public init(directory: URL) {
        cacheDirectoryName = directory.lastPathComponent
        Self.activeLock.lock()
        Self.activeDirectoryNames.insert(cacheDirectoryName)
        Self.activeLock.unlock()
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp"]
        fileURLs = urls
            .filter { imageExtensions.contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        pageCount = fileURLs.count
        cache.countLimit = 32
        cache.totalCostLimit = 160 * 1024 * 1024
        thumbCache.countLimit = 128
        thumbCache.totalCostLimit = 8 * 1024 * 1024
        sizeCache.countLimit = 2048
    }

    deinit {
        Self.activeLock.lock()
        Self.activeDirectoryNames.remove(cacheDirectoryName)
        Self.activeLock.unlock()
        operationQueue.cancelAllOperations()
        prefetchQueue.cancelAllOperations()
        thumbQueue.cancelAllOperations()
    }

    public func preparePageSizes() async -> [CGSize] {
        let urls = fileURLs
        return await Task.detached(priority: .utility) { [self] in
            var sizes: [CGSize] = []
            sizes.reserveCapacity(urls.count)
            var index = 0
            for url in urls {
                if Task.isCancelled { break }
                let size = Self.readPixelSize(url: url) ?? CGSize(width: 2, height: 3)
                sizeCache.setObject(NSValue(cgSize: size), forKey: NSNumber(value: index))
                sizes.append(size)
                index += 1
            }
            return sizes
        }.value
    }

    public func pageSize(at index: Int) -> CGSize {
        guard index >= 0, index < fileURLs.count else { return CGSize(width: 2, height: 3) }
        let key = NSNumber(value: index)
        if let cached = sizeCache.object(forKey: key)?.cgSizeValue { return cached }
        let size = Self.readPixelSize(url: fileURLs[index]) ?? CGSize(width: 2, height: 3)
        sizeCache.setObject(NSValue(cgSize: size), forKey: key)
        return size
    }

    public func cachedImage(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? {
        guard index >= 0, index < fileURLs.count else { return nil }
        return cache.object(forKey: cacheKey(index: index, targetSize: targetSize, options: options))
    }

    public func cachedThumbnail(at index: Int) -> UIImage? {
        guard index >= 0, index < fileURLs.count else { return nil }
        for bucket in Self.thumbnailBuckets.reversed() {
            if let image = thumbCache.object(forKey: thumbnailKey(index: index, bucket: bucket)) {
                return image
            }
        }
        return nil
    }

    public func cachedThumbnail(at index: Int, minPixelSize: Int) -> UIImage? {
        guard index >= 0, index < fileURLs.count else { return nil }
        let minBucket = Self.thumbnailBucket(for: minPixelSize)
        for bucket in Self.thumbnailBuckets where bucket >= minBucket {
            if let image = thumbCache.object(forKey: thumbnailKey(index: index, bucket: bucket)) {
                return image
            }
        }
        return nil
    }

    private func thumbnailKey(index: Int, bucket: Int) -> NSString {
        "\(index)-\(bucket)" as NSString
    }

    static func thumbnailBucket(for maxPixelSize: Int) -> Int {
        let clamped = min(max(maxPixelSize, 64), 2048)
        return thumbnailBuckets.first { $0 >= clamped } ?? 2048
    }

    public func thumbnail(at index: Int, maxPixelSize: Int) async -> UIImage? {
        guard index >= 0, index < fileURLs.count else { return nil }
        let limit = Self.thumbnailBucket(for: maxPixelSize)
        if let cached = cachedThumbnail(at: index, minPixelSize: limit) { return cached }
        let keyString = thumbnailKey(index: index, bucket: limit) as String
        let url = fileURLs[index]
        let operation = BlockOperation()
        // 大尺寸预览走独立高优先级，胶片条小图保持低优先级，互不阻塞。
        operation.queuePriority = limit >= 512 ? .high : .low
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                let box = ComicContinuationBox(continuation)
                operation.addExecutionBlock { [weak self, weak operation] in
                    guard let self, let operation, !operation.isCancelled else {
                        box.resume(returning: nil)
                        return
                    }
                    if let cached = self.cachedThumbnail(at: index, minPixelSize: limit) {
                        box.resume(returning: cached)
                        return
                    }
                    let image = Self.downsample(url: url, maxPixelSize: limit)
                    if let image {
                        self.thumbCache.setObject(image, forKey: keyString as NSString, cost: Self.cacheCost(of: image))
                    }
                    box.resume(returning: image)
                }
                operation.completionBlock = { box.resume(returning: nil) }
                if Task.isCancelled {
                    operation.cancel()
                    box.resume(returning: nil)
                    return
                }
                thumbQueue.addOperation(operation)
            }
        } onCancel: {
            operation.cancel()
        }
    }

    public func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? {
        guard index >= 0, index < fileURLs.count else { return nil }
        let key = cacheKey(index: index, targetSize: targetSize, options: options)
        if let cached = cache.object(forKey: key) { return cached }
        let keyString = key as String
        let url = fileURLs[index]
        let maxPixel = maxPixelSize(at: index, targetSize: targetSize, quality: options.quality)
        let trim = options.trimWhiteBorders
        let waiterRef = ComicWaiterRef<UIImage?>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                let waiter = ComicContinuationBox<UIImage?>(continuation)
                waiterRef.set(waiter)
                lock.lock()
                let pending: PendingImageDecode
                var shouldStart = false
                if let existing = inFlight[keyString], !existing.operation.isFinished {
                    if existing.isPrefetch, !existing.operation.isExecuting, existing.waiters.isEmpty {
                        existing.operation.cancel()
                        inFlight.removeValue(forKey: keyString)
                        let fresh = makeDecode(key: keyString, url: url, maxPixel: maxPixel, trim: trim, isPrefetch: false)
                        fresh.operation.queuePriority = .high
                        pending = fresh
                    } else {
                        pending = existing
                        existing.operation.queuePriority = .high
                    }
                } else {
                    let fresh = makeDecode(key: keyString, url: url, maxPixel: maxPixel, trim: trim, isPrefetch: false)
                    fresh.operation.queuePriority = .high
                    pending = fresh
                    shouldStart = true
                }
                if shouldStart {
                    pending.operation.queuePriority = .high
                    inFlight[keyString] = pending
                }
                pending.waiters.append(waiter)
                let cancelled = Task.isCancelled
                if cancelled, inFlight[keyString] === pending {
                    inFlight.removeValue(forKey: keyString)
                }
                lock.unlock()
                if cancelled {
                    waiter.resume(returning: nil)
                    pending.operation.cancel()
                    return
                }
                if shouldStart {
                    operationQueue.addOperation(pending.operation)
                }
            }
        } onCancel: {
            waiterRef.resumeIfPending(returning: nil)
        }
    }

    public func prefetch(indices: [Int], targetSize: CGSize, options: ComicPageRenderOptions) {
        for index in indices where index >= 0 && index < pageCount {
            let key = cacheKey(index: index, targetSize: targetSize, options: options)
            if cache.object(forKey: key) != nil { continue }
            let keyString = key as String
            let url = fileURLs[index]
            let maxPixel = maxPixelSize(at: index, targetSize: targetSize, quality: options.quality)
            let trim = options.trimWhiteBorders
            lock.lock()
            if let existing = inFlight[keyString], !existing.operation.isFinished {
                lock.unlock()
                continue
            }
            let pending = makeDecode(key: keyString, url: url, maxPixel: maxPixel, trim: trim, isPrefetch: true)
            pending.operation.queuePriority = .low
            inFlight[keyString] = pending
            if inFlight.count > 16 {
                for (existingKey, existingPending) in inFlight where existingKey != keyString {
                    if !existingPending.operation.isExecuting && existingPending.waiters.isEmpty {
                        existingPending.operation.cancel()
                        inFlight.removeValue(forKey: existingKey)
                        if inFlight.count <= 16 { break }
                    }
                }
            }
            lock.unlock()
            prefetchQueue.addOperation(pending.operation)
        }
    }

    public func cancelPrefetch(indices: [Int]) {
        guard !indices.isEmpty else { return }
        let wanted = Set(indices)
        lock.lock()
        for (key, pending) in inFlight {
            guard pending.isPrefetch, !pending.operation.isExecuting, pending.waiters.isEmpty,
                  !pending.operation.isFinished,
                  let indexPart = key.split(separator: "-").first, let index = Int(indexPart),
                  wanted.contains(index) else { continue }
            pending.operation.cancel()
            inFlight.removeValue(forKey: key)
        }
        lock.unlock()
    }

    /// 构造一次共享解码任务：主路径（随点随解）与预取路径都通过它创建，保证命中同一 inFlight 表。
    private func makeDecode(
        key keyString: String,
        url: URL,
        maxPixel: Int,
        trim: Bool,
        isPrefetch: Bool
    ) -> PendingImageDecode {
        let fresh = PendingImageDecode(key: keyString)
        fresh.isPrefetch = isPrefetch
        fresh.operation.addExecutionBlock { [weak self, weak fresh] in
            guard let self, let fresh, !fresh.operation.isCancelled else { return }
            let image: UIImage?
            let nsKey = keyString as NSString
            if let cached = self.cache.object(forKey: nsKey) {
                image = cached
            } else {
                image = Self.decode(url: url, maxPixelSize: maxPixel, trimWhiteBorders: trim)
                if let image {
                    self.cache.setObject(image, forKey: nsKey, cost: Self.cacheCost(of: image))
                }
            }
            self.lock.lock()
            let waiters = fresh.waiters
            fresh.waiters.removeAll()
            self.lock.unlock()
            for box in waiters { box.resume(returning: image) }
        }
        fresh.operation.completionBlock = { [weak self, weak fresh] in
            guard let self, let fresh else { return }
            self.lock.lock()
            let waiters: [ComicContinuationBox<UIImage?>]
            if self.inFlight[keyString] === fresh {
                waiters = fresh.waiters
                fresh.waiters.removeAll()
                self.inFlight.removeValue(forKey: keyString)
            } else {
                waiters = []
            }
            self.lock.unlock()
            for box in waiters { box.resume(returning: nil) }
        }
        return fresh
    }

    // MARK: - 下采样解码

    private func cacheKey(index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> NSString {
        let maxPixel = maxPixelSize(at: index, targetSize: targetSize, quality: options.quality)
        return "\(index)-\(maxPixel)-\(options.quality.rawValue)-\(options.trimWhiteBorders ? 1 : 0)" as NSString
    }

    private func maxPixelSize(at index: Int, targetSize: CGSize, quality: ComicImageQuality) -> Int {
        if quality == .high {
            let native = max(pageSize(at: index).width, pageSize(at: index).height)
            guard native.isFinite, native > 0 else { return 2048 }
            return min(max(Int(native.rounded(.up)), 256), 4096)
        }
        let longest = max(targetSize.width, targetSize.height)
        guard longest.isFinite, longest > 0 else { return 1024 }
        return min(max(Int(longest.rounded(.up)), 256), 4096)
    }

    private static func cacheCost(of image: UIImage) -> Int {
        let scale = image.scale
        return Int(image.size.width * scale * image.size.height * scale * 4)
    }

    private static func decode(url: URL, maxPixelSize: Int, trimWhiteBorders: Bool) -> UIImage? {
        guard let image = downsample(url: url, maxPixelSize: maxPixelSize) else { return nil }
        return trimWhiteBorders ? ComicImageTrimmer.trimWhiteBorders(image) : image
    }

    private static func downsample(url: URL, maxPixelSize: Int) -> UIImage? {
        let srcOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, srcOptions) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    private static func readPixelSize(url: URL) -> CGSize? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        if orientation >= 5 && orientation <= 8 {
            return CGSize(width: height, height: width)
        }
        return CGSize(width: width, height: height)
    }
}
