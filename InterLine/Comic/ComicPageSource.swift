import UIKit

/// 漫画页面来源抽象：PDF、MOBI、EPUB 图片包均实现该协议。
protocol ComicPageSource: AnyObject {
    var pageCount: Int { get }
    /// 页面像素尺寸（用于计算条漫高度与渲染目标）。
    func pageSize(at index: Int) -> CGSize
    /// 按目标容器尺寸异步获取页面图片（PDF 等矢量源按尺寸离屏渲染）。
    func image(at index: Int, targetSize: CGSize) async -> UIImage?
    /// 预取指定页（前后页预加载）。
    func prefetch(indices: [Int], targetSize: CGSize)
    /// 同步读取已缓存/已解码的页面，避免滚动时先闪黑屏。
    func cachedImage(at index: Int, targetSize: CGSize) -> UIImage?
}

extension ComicPageSource {
    func prefetch(indices: [Int], targetSize: CGSize) {
        for index in indices where index >= 0 && index < pageCount {
            Task { [weak self] in
                _ = await self?.image(at: index, targetSize: targetSize)
            }
        }
    }

    func cachedImage(at index: Int, targetSize: CGSize) -> UIImage? { nil }
}
