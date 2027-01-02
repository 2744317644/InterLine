import PDFKit
import UIKit

/// 基于 PDFKit 的漫画页源：串行 OperationQueue 离屏渲染页面 + NSCache 缓存 + 可取消的前后页预取。
/// 所有页尺寸在初始化时一次性缓存，避免主线程与后台渲染队列并发访问 PDFDocument。
public final class PDFComicPageSource: ComicPageSource, @unchecked Sendable {
    private static let defaultPageSize = CGSize(width: 2, height: 3)
    private static let maxPageSide: CGFloat = 100_000
    private static let maxPageAspectRatio: CGFloat = 100
    private static let maxPixelDimension = 16_384

    private let document: PDFDocument
    private let pageSizes: [CGSize]
    public let documentAttributes: [AnyHashable: Any]?
    private let cache = NSCache<NSString, UIImage>()
    private let thumbCache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: PendingRender] = [:]
    private static let thumbnailBuckets = ImageDirectoryComicPageSource.thumbnailBuckets

    private final class PendingRender: @unchecked Sendable {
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
        queue.name = "com.interline.comic.pdf.render"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()
    public let pageCount: Int

    public init?(fileURL: URL) {
        guard let document = PDFDocument(url: fileURL) else { return nil }
        self.document = document
        self.pageCount = document.pageCount
        self.documentAttributes = document.documentAttributes
        var sizes: [CGSize] = []
        sizes.reserveCapacity(document.pageCount)
        for index in 0 ..< document.pageCount {
            if let page = document.page(at: index) {
                sizes.append(Self.rotatedSize(of: page))
            } else {
                sizes.append(CGSize(width: 2, height: 3))
            }
        }
        self.pageSizes = sizes
        cache.countLimit = 16
        cache.totalCostLimit = 120 * 1024 * 1024
        thumbCache.countLimit = 128
        thumbCache.totalCostLimit = 8 * 1024 * 1024
    }

    deinit {
        operationQueue.cancelAllOperations()
    }

    public func pageSize(at index: Int) -> CGSize {
        guard index >= 0, index < pageSizes.count else { return CGSize(width: 2, height: 3) }
        return pageSizes[index]
    }

    /// 页尺寸在初始化时已一次性缓存，这里直接返回内存数组（CR-340）。
    public func preparePageSizes() async -> [CGSize] {
        pageSizes
    }

    public func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? {
        guard index >= 0, index < pageCount else { return nil }
        let key = cacheKey(index: index, targetSize: targetSize, options: options)
        if let cached = cache.object(forKey: key) { return cached }
        let keyString = key as String
        let waiterRef = ComicWaiterRef<UIImage?>()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                let waiter = ComicContinuationBox<UIImage?>(continuation)
                waiterRef.set(waiter)
                lock.lock()
                let pending: PendingRender
                var shouldStart = false
                if let existing = inFlight[keyString], !existing.operation.isFinished {
                    if existing.isPrefetch, !existing.operation.isExecuting, existing.waiters.isEmpty {
                        existing.operation.cancel()
                        inFlight.removeValue(forKey: keyString)
                        let fresh = PendingRender(key: keyString)
                        fresh.operation.queuePriority = .high
                        fresh.operation.addExecutionBlock { [weak self, weak fresh] in
                            guard let self, let fresh, !fresh.operation.isCancelled else { return }
                            let image = self.render(index: index, targetSize: targetSize, options: options)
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
                        inFlight[keyString] = fresh
                        pending = fresh
                        shouldStart = true
                    } else {
                        pending = existing
                        existing.operation.queuePriority = .high
                    }
                } else {
                    let fresh = PendingRender(key: keyString)
                    fresh.operation.queuePriority = .high
                    fresh.operation.addExecutionBlock { [weak self, weak fresh] in
                        guard let self, let fresh, !fresh.operation.isCancelled else { return }
                        let nsKey = keyString as NSString
                        let image: UIImage?
                        if let cached = self.cache.object(forKey: nsKey) {
                            image = cached
                        } else {
                            image = self.render(index: index, targetSize: targetSize, options: options)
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
                    inFlight[keyString] = fresh
                    pending = fresh
                    shouldStart = true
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

    public func cachedImage(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? {
        cache.object(forKey: cacheKey(index: index, targetSize: targetSize, options: options))
    }

    public func cachedThumbnail(at index: Int) -> UIImage? {
        guard index >= 0, index < pageCount else { return nil }
        for bucket in Self.thumbnailBuckets.reversed() {
            if let image = thumbCache.object(forKey: thumbnailKey(index: index, bucket: bucket)) {
                return image
            }
        }
        return nil
    }

    public func cachedThumbnail(at index: Int, minPixelSize: Int) -> UIImage? {
        guard index >= 0, index < pageCount else { return nil }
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
        guard index >= 0, index < pageCount else { return nil }
        let bucket = Self.thumbnailBucket(for: maxPixelSize)
        if let cached = cachedThumbnail(at: index, minPixelSize: bucket) { return cached }
        let keyString = thumbnailKey(index: index, bucket: bucket) as String
        let limit = CGFloat(bucket)
        let operation = BlockOperation()
        operation.queuePriority = bucket >= 512 ? .high : .low
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                let box = ComicContinuationBox(continuation)
                operation.addExecutionBlock { [weak self, weak operation] in
                    guard let self, let operation, !operation.isCancelled else {
                        box.resume(returning: nil)
                        return
                    }
                    if let cached = self.cachedThumbnail(at: index, minPixelSize: bucket) {
                        box.resume(returning: cached)
                        return
                    }
                    let image = self.renderThumbnail(index: index, maxPixelSize: limit)
                    if let image {
                        let cost = Int(image.size.width * image.size.height * 4)
                        self.thumbCache.setObject(image, forKey: keyString as NSString, cost: cost)
                    }
                    box.resume(returning: image)
                }
                operation.completionBlock = { box.resume(returning: nil) }
                if Task.isCancelled {
                    operation.cancel()
                    box.resume(returning: nil)
                    return
                }
                operationQueue.addOperation(operation)
            }
        } onCancel: {
            operation.cancel()
        }
    }

    public func prefetch(indices: [Int], targetSize: CGSize, options: ComicPageRenderOptions) {
        let validIndices = indices.filter { $0 >= 0 && $0 < pageCount }
        guard !validIndices.isEmpty else { return }
        for index in validIndices {
            let key = cacheKey(index: index, targetSize: targetSize, options: options)
            if cache.object(forKey: key) != nil { continue }
            let keyString = key as String
            lock.lock()
            if let existing = inFlight[keyString], !existing.operation.isFinished {
                lock.unlock()
                continue
            }
            let pending = PendingRender(key: keyString)
            pending.isPrefetch = true
            pending.operation.queuePriority = .low
            pending.operation.addExecutionBlock { [weak self, weak pending] in
                guard let self, let pending, !pending.operation.isCancelled else { return }
                let image = self.render(index: index, targetSize: targetSize, options: options)
                self.lock.lock()
                let waiters = pending.waiters
                pending.waiters.removeAll()
                self.lock.unlock()
                for box in waiters { box.resume(returning: image) }
            }
            pending.operation.completionBlock = { [weak self, weak pending] in
                guard let self, let pending else { return }
                self.lock.lock()
                let waiters: [ComicContinuationBox<UIImage?>]
                if self.inFlight[keyString] === pending {
                    waiters = pending.waiters
                    pending.waiters.removeAll()
                    self.inFlight.removeValue(forKey: keyString)
                } else {
                    waiters = []
                }
                self.lock.unlock()
                for box in waiters { box.resume(returning: nil) }
            }
            inFlight[keyString] = pending
            // 超过缓存上限的旧预取直接取消，防止快速滑动时在串行队列堆积。
            if inFlight.count > cache.countLimit {
                for (existingKey, existingPending) in inFlight where existingKey != keyString {
                    if !existingPending.operation.isExecuting && existingPending.waiters.isEmpty {
                        existingPending.operation.cancel()
                        inFlight.removeValue(forKey: existingKey)
                        if inFlight.count <= cache.countLimit { break }
                    }
                }
            }
            lock.unlock()
            operationQueue.addOperation(pending.operation)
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

    private static func displayBox(for page: PDFPage) -> PDFDisplayBox {
        let crop = page.bounds(for: .cropBox)
        return (crop.width > 0 && crop.height > 0) ? .cropBox : .mediaBox
    }

    private static func rotatedSize(of page: PDFPage) -> CGSize {
        let bounds = page.bounds(for: displayBox(for: page))
        let rotated = page.rotation % 180 != 0
        let width = rotated ? bounds.height : bounds.width
        let height = rotated ? bounds.width : bounds.height
        return clampedSize(CGSize(width: width, height: height))
    }

    /// 过滤非有限/非正尺寸，限制单边与宽高比上限，防止后续缩放与 `Int(...)` 溢出。
    private static func clampedSize(_ raw: CGSize) -> CGSize {
        var width = raw.width
        var height = raw.height
        guard width.isFinite, height.isFinite, width > 0, height > 0 else { return defaultPageSize }
        width = min(width, maxPageSide)
        height = min(height, maxPageSide)
        if width / height > maxPageAspectRatio {
            width = height * maxPageAspectRatio
        } else if height / width > maxPageAspectRatio {
            height = width * maxPageAspectRatio
        }
        return CGSize(width: max(width, 1), height: max(height, 1))
    }

    private static func clampedPixelDimension(_ value: CGFloat) -> Int {
        guard value.isFinite, value > 0 else { return 0 }
        let rounded = value.rounded()
        if rounded >= CGFloat(maxPixelDimension) { return maxPixelDimension }
        return Int(rounded)
    }

    private func cacheKey(index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> NSString {
        let w = Self.clampedPixelDimension(targetSize.width)
        let h = Self.clampedPixelDimension(targetSize.height)
        return "\(index)-\(w)x\(h)-\(options.quality.rawValue)-\(options.trimWhiteBorders ? 1 : 0)" as NSString
    }

    private func render(index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? {
        let key = cacheKey(index: index, targetSize: targetSize, options: options)
        if let cached = cache.object(forKey: key) { return cached }
        guard index >= 0, index < document.pageCount,
              let page = document.page(at: index) else { return nil }
        let box = Self.displayBox(for: page)
        let rotatedSize = Self.rotatedSize(of: page)
        guard rotatedSize.width.isFinite, rotatedSize.height.isFinite,
              rotatedSize.width > 0, rotatedSize.height > 0,
              targetSize.width.isFinite, targetSize.height.isFinite,
              targetSize.width > 0, targetSize.height > 0 else { return nil }

        let multiplier: CGFloat = options.quality == .high ? 1.5 : 1
        let rawScale = min(targetSize.width / rotatedSize.width, targetSize.height / rotatedSize.height) * multiplier
        let projected = max(rotatedSize.width, rotatedSize.height) * rawScale
        guard rawScale.isFinite, rawScale > 0, projected.isFinite, projected > 0 else { return nil }
        let cap: CGFloat = projected > 4096 ? 4096 / projected : 1
        let scale = rawScale * cap
        guard scale.isFinite, scale > 0 else { return nil }
        let renderSize = CGSize(
            width: max(1, floor(rotatedSize.width * scale)),
            height: max(1, floor(rotatedSize.height * scale))
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = true
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: renderSize, format: format)
        var image = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: renderSize))
            let cg = ctx.cgContext
            cg.saveGState()
            cg.translateBy(x: 0, y: renderSize.height)
            cg.scaleBy(x: scale, y: -scale)
            page.draw(with: box, to: cg)
            cg.restoreGState()
        }
        if options.trimWhiteBorders {
            image = ComicImageTrimmer.trimWhiteBorders(image)
        }
        let cost = Int(image.size.width * image.size.height * 4)
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }

    private func renderThumbnail(index: Int, maxPixelSize: CGFloat) -> UIImage? {
        guard index >= 0, index < document.pageCount,
              let page = document.page(at: index) else { return nil }
        let box = Self.displayBox(for: page)
        let rotatedSize = Self.rotatedSize(of: page)
        let longest = max(rotatedSize.width, rotatedSize.height)
        guard longest.isFinite, longest > 0, maxPixelSize.isFinite, maxPixelSize > 0 else { return nil }
        let scale = maxPixelSize / longest
        guard scale.isFinite, scale > 0 else { return nil }
        let renderSize = CGSize(
            width: max(1, floor(rotatedSize.width * scale)),
            height: max(1, floor(rotatedSize.height * scale))
        )
        let format = UIGraphicsImageRendererFormat.default()
        format.opaque = true
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: renderSize, format: format)
        return renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: renderSize))
            let cg = ctx.cgContext
            cg.saveGState()
            cg.translateBy(x: 0, y: renderSize.height)
            cg.scaleBy(x: scale, y: -scale)
            page.draw(with: box, to: cg)
            cg.restoreGState()
        }
    }
}

/// 保证 CheckedContinuation 在正常完成、任务取消和对象释放路径上恰好只 resume 一次。
public final class ComicContinuationBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    public init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    public func resume(returning value: T) {
        lock.lock()
        let current = continuation
        continuation = nil
        lock.unlock()
        current?.resume(returning: value)
    }
}
