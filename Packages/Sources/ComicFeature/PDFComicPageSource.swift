import PDFKit
import UIKit
import InterLineCore
import CurlEngine

/// 基于 PDFKit 的漫画页源：串行 OperationQueue 离屏渲染页面 + NSCache 缓存 + 可取消的前后页预取。
/// 所有页尺寸在初始化时一次性缓存，避免主线程与后台渲染队列并发访问 PDFDocument。
public final class PDFComicPageSource: ComicPageSource, @unchecked Sendable {
    private let document: PDFDocument
    private let pageSizes: [CGSize]
    public let documentAttributes: [AnyHashable: Any]?
    private let cache = NSCache<NSString, UIImage>()
    private let thumbCache = NSCache<NSNumber, UIImage>()
    private let lock = NSLock()
    private var prefetchOperations: [String: Operation] = [:]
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

    public func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? {
        guard index >= 0, index < pageCount else { return nil }
        let key = cacheKey(index: index, targetSize: targetSize, options: options)
        if let cached = cache.object(forKey: key) { return cached }

        let operation = BlockOperation()
        operation.queuePriority = .high
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                let box = ComicContinuationBox(continuation)
                operation.addExecutionBlock { [weak self, weak operation] in
                    guard let self, let operation, !operation.isCancelled else {
                        box.resume(returning: nil)
                        return
                    }
                    box.resume(returning: self.render(index: index, targetSize: targetSize, options: options))
                }
                operation.completionBlock = {
                    box.resume(returning: nil)
                }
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

    public func cachedImage(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? {
        cache.object(forKey: cacheKey(index: index, targetSize: targetSize, options: options))
    }

    public func cachedThumbnail(at index: Int) -> UIImage? {
        guard index >= 0, index < pageCount else { return nil }
        return thumbCache.object(forKey: NSNumber(value: index))
    }

    public func thumbnail(at index: Int, maxPixelSize: Int) async -> UIImage? {
        guard index >= 0, index < pageCount else { return nil }
        let key = NSNumber(value: index)
        if let cached = thumbCache.object(forKey: key) { return cached }
        let limit = CGFloat(max(48, min(maxPixelSize, 240)))
        let operation = BlockOperation()
        operation.queuePriority = .low
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
                let box = ComicContinuationBox(continuation)
                operation.addExecutionBlock { [weak self, weak operation] in
                    guard let self, let operation, !operation.isCancelled else {
                        box.resume(returning: nil)
                        return
                    }
                    if let cached = self.thumbCache.object(forKey: key) {
                        box.resume(returning: cached)
                        return
                    }
                    let image = self.renderThumbnail(index: index, maxPixelSize: limit)
                    if let image {
                        let cost = Int(image.size.width * image.size.height * 4)
                        self.thumbCache.setObject(image, forKey: key, cost: cost)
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
            if prefetchOperations[keyString] != nil {
                lock.unlock()
                continue
            }
            let op = BlockOperation()
            op.queuePriority = .low
            op.addExecutionBlock { [weak self, weak op] in
                guard let self, let op, !op.isCancelled else { return }
                _ = self.render(index: index, targetSize: targetSize, options: options)
            }
            op.completionBlock = { [weak self] in
                self?.lock.lock()
                self?.prefetchOperations.removeValue(forKey: keyString)
                self?.lock.unlock()
            }
            prefetchOperations[keyString] = op
            // 超过缓存上限的旧预取直接取消，防止快速滑动时在串行队列堆积。
            if prefetchOperations.count > cache.countLimit {
                for (existingKey, existingOp) in prefetchOperations where existingKey != keyString {
                    if !existingOp.isExecuting {
                        existingOp.cancel()
                        prefetchOperations.removeValue(forKey: existingKey)
                        if prefetchOperations.count <= cache.countLimit { break }
                    }
                }
            }
            lock.unlock()
            operationQueue.addOperation(op)
        }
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
        return CGSize(width: max(width, 1), height: max(height, 1))
    }

    private func cacheKey(index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> NSString {
        let w = Int(targetSize.width.rounded())
        let h = Int(targetSize.height.rounded())
        return "\(index)-\(w)x\(h)-\(options.quality.rawValue)-\(options.trimWhiteBorders ? 1 : 0)" as NSString
    }

    private func render(index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? {
        let key = cacheKey(index: index, targetSize: targetSize, options: options)
        if let cached = cache.object(forKey: key) { return cached }
        guard index >= 0, index < document.pageCount,
              let page = document.page(at: index) else { return nil }
        let box = Self.displayBox(for: page)
        let rotatedSize = Self.rotatedSize(of: page)
        guard rotatedSize.width > 0, rotatedSize.height > 0,
              targetSize.width > 0, targetSize.height > 0 else { return nil }

        let multiplier: CGFloat = options.quality == .high ? 1.5 : 1
        let rawScale = min(targetSize.width / rotatedSize.width, targetSize.height / rotatedSize.height) * multiplier
        let projected = max(rotatedSize.width, rotatedSize.height) * rawScale
        let cap: CGFloat = projected > 4096 ? 4096 / projected : 1
        let scale = rawScale * cap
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
        guard longest > 0 else { return nil }
        let scale = maxPixelSize / longest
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
