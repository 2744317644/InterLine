import PDFKit
import UIKit

/// 基于 PDFKit 的漫画页源：串行队列离屏渲染页面 + NSCache 缓存 + 前后页预取。
final class PDFComicPageSource: ComicPageSource {
    private let document: PDFDocument
    private let cache = NSCache<NSString, UIImage>()
    private let queue = DispatchQueue(label: "com.interline.comic.pdf.render", qos: .userInitiated)
    let pageCount: Int

    init?(fileURL: URL) {
        guard let document = PDFDocument(url: fileURL) else { return nil }
        self.document = document
        self.pageCount = document.pageCount
        cache.countLimit = 6
        cache.totalCostLimit = 120 * 1024 * 1024
    }

    func pageSize(at index: Int) -> CGSize {
        guard let page = document.page(at: index) else { return CGSize(width: 2, height: 3) }
        let bounds = page.bounds(for: .mediaBox)
        let rotated = page.rotation % 180 != 0
        let width = rotated ? bounds.height : bounds.width
        let height = rotated ? bounds.width : bounds.height
        return CGSize(width: max(width, 1), height: max(height, 1))
    }

    func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? {
        await withCheckedContinuation { (continuation: CheckedContinuation<UIImage?, Never>) in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: self.render(index: index, targetSize: targetSize, options: options))
            }
        }
    }

    func cachedImage(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? {
        cache.object(forKey: cacheKey(index: index, targetSize: targetSize, options: options))
    }

    func prefetch(indices: [Int], targetSize: CGSize, options: ComicPageRenderOptions) {
        for index in indices where index >= 0 && index < pageCount {
            let key = cacheKey(index: index, targetSize: targetSize, options: options)
            if cache.object(forKey: key) != nil { continue }
            queue.async { [weak self] in
                _ = self?.render(index: index, targetSize: targetSize, options: options)
            }
        }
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
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0,
              targetSize.width > 0, targetSize.height > 0 else { return nil }

        let multiplier: CGFloat = options.quality == .high ? 1.5 : 1
        let rawScale = min(targetSize.width / bounds.width, targetSize.height / bounds.height) * multiplier
        let projected = max(bounds.width, bounds.height) * rawScale
        let cap: CGFloat = projected > 4096 ? 4096 / projected : 1
        let scale = rawScale * cap
        let renderSize = CGSize(
            width: max(1, floor(bounds.width * scale)),
            height: max(1, floor(bounds.height * scale))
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
            page.draw(with: .mediaBox, to: cg)
            cg.restoreGState()
        }
        if options.trimWhiteBorders {
            image = ComicImageTrimmer.trimWhiteBorders(image)
        }
        let cost = Int(image.size.width * image.size.height * 4)
        cache.setObject(image, forKey: key, cost: cost)
        return image
    }
}
