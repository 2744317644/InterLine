import UIKit

/// 单页解码选项：清晰度与白边裁剪。
public struct ComicPageRenderOptions: Equatable, Hashable, Sendable {
    public var quality: ComicImageQuality = .standard
    public var trimWhiteBorders: Bool = false

    public init(
        quality: ComicImageQuality = .standard,
        trimWhiteBorders: Bool = false
    ) {
        self.quality = quality
        self.trimWhiteBorders = trimWhiteBorders
    }
}

/// 漫画页面来源抽象：PDF、MOBI、EPUB 图片包均实现该协议。
public protocol ComicPageSource: AnyObject {
    var pageCount: Int { get }
    /// 页面像素尺寸（用于计算条漫高度与渲染目标）。
    func pageSize(at index: Int) -> CGSize
    /// 一次性在后台解析全部页面尺寸，供条漫布局异步安装（不阻塞主线程，CR-340）。
    func preparePageSizes() async -> [CGSize]
    /// 按目标容器尺寸异步获取页面图片（PDF 等矢量源按尺寸离屏渲染）。
    func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage?
    /// 预取指定页（前后页预加载）。
    func prefetch(indices: [Int], targetSize: CGSize, options: ComicPageRenderOptions)
    /// 取消不再需要的预取任务（由 collectionView 的 cancelPrefetching 回调驱动，CR-341）。
    func cancelPrefetch(indices: [Int])
    /// 同步读取已缓存/已解码的页面，避免滚动时先闪黑屏。
    func cachedImage(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage?
    /// 同步读取底部缩略图条已缓存的小图，避免工具栏展开时闪烁。
    func cachedThumbnail(at index: Int) -> UIImage?
    /// 同步读取不小于指定像素尺寸的缩略图（胶片条小图不会顶替预览大图）。
    func cachedThumbnail(at index: Int, minPixelSize: Int) -> UIImage?
    /// 低优先级异步解码底部缩略图条用小图，独立缓存不挤占正文大图缓存。
    func thumbnail(at index: Int, maxPixelSize: Int) async -> UIImage?
}

extension ComicPageSource {
    public func preparePageSizes() async -> [CGSize] {
        let count = pageCount
        return await Task.detached(priority: .utility) { [weak self] in
            guard let self else { return [] }
            var sizes: [CGSize] = []
            sizes.reserveCapacity(count)
            for index in 0..<count where !Task.isCancelled {
                sizes.append(self.pageSize(at: index))
            }
            return sizes
        }.value
    }

    public func cancelPrefetch(indices: [Int]) {}

    public func image(at index: Int, targetSize: CGSize) async -> UIImage? {
        await image(at: index, targetSize: targetSize, options: ComicPageRenderOptions())
    }

    public func prefetch(indices: [Int], targetSize: CGSize) {
        prefetch(indices: indices, targetSize: targetSize, options: ComicPageRenderOptions())
    }

    public func cachedImage(at index: Int, targetSize: CGSize) -> UIImage? {
        cachedImage(at: index, targetSize: targetSize, options: ComicPageRenderOptions())
    }

    public func prefetch(indices: [Int], targetSize: CGSize, options: ComicPageRenderOptions) {
        for index in indices where index >= 0 && index < pageCount {
            Task { [weak self] in
                _ = await self?.image(at: index, targetSize: targetSize, options: options)
            }
        }
    }

    public func cachedImage(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? { nil }

    public func cachedThumbnail(at index: Int) -> UIImage? { nil }

    public func cachedThumbnail(at index: Int, minPixelSize: Int) -> UIImage? {
        minPixelSize <= 0 ? cachedThumbnail(at: index) : nil
    }

    public func thumbnail(at index: Int, maxPixelSize: Int) async -> UIImage? {
        let side = CGFloat(max(48, maxPixelSize))
        return await image(at: index, targetSize: CGSize(width: side, height: side))
    }
}

/// 让取消路径能够安全地 resume 仍未完成的等待者（ComicContinuationBox 自身保证只 resume 一次）。
final class ComicWaiterRef<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var box: ComicContinuationBox<T>?

    func set(_ box: ComicContinuationBox<T>) {
        lock.lock()
        self.box = box
        lock.unlock()
    }

    func resumeIfPending(returning value: T) {
        lock.lock()
        let box = self.box
        self.box = nil
        lock.unlock()
        box?.resume(returning: value)
    }
}
