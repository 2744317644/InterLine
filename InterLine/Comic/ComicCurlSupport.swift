import UIKit

/// 漫画分页模式的 Metal 卷页快照合成器：
/// 直接从 `ComicPageSource` 异步解码单页或双页对开位图并按当前适配/背景合成整屏快照视图，
/// 无需 WebView 截图或往返导航，零延迟喂给 `MetalCurlPager`。
@MainActor
enum ComicCurlSnapshotComposer {
    static func composeView(
        forAnchor anchor: Int,
        source: ComicPageSource,
        config: ComicPagerConfig,
        viewport: CGSize,
        displayScale: CGFloat,
        traitCollection: UITraitCollection
    ) async -> UIView? {
        guard viewport.width > 1, viewport.height > 1 else { return nil }
        let pages = config.layout.pages(at: anchor)
        guard !pages.isEmpty else { return nil }
        let scale = max(displayScale, 1)
        let isDouble = pages.count > 1

        var rendered: [(index: Int, image: UIImage)] = []
        rendered.reserveCapacity(pages.count)
        for index in pages {
            guard !Task.isCancelled else { return nil }
            let target = ComicPagedSizing.targetPixelSize(
                for: index,
                viewport: viewport,
                isDouble: isDouble,
                fit: config.fit,
                displayScale: scale,
                source: source
            )
            if let image = await source.image(at: index, targetSize: target, options: config.renderOptions) {
                rendered.append((index, image))
            }
        }
        guard !rendered.isEmpty, !Task.isCancelled else { return nil }

        let bgColor = config.background.uiColor.resolvedColor(with: traitCollection)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = scale
        format.opaque = true
        let bounds = CGRect(origin: .zero, size: viewport)
        let composed = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
            bgColor.setFill()
            UIRectFill(bounds)

            if isDouble {
                // 双页对开：RTL 将靠前页放右侧，与 ComicSpreadPageViewController 视觉完全一致。
                let ordered = config.rtl ? rendered.reversed() : rendered
                let halfW = viewport.width * 0.5
                for (slot, item) in ordered.enumerated() {
                    let slotRect = CGRect(x: CGFloat(slot) * halfW, y: 0, width: halfW, height: viewport.height)
                    let drawRect = aspectFitRect(imageSize: item.image.size, in: slotRect, alignRight: slot == 0, alignLeft: slot == 1)
                    item.image.draw(in: drawRect)
                }
            } else if let first = rendered.first {
                let contentSize = ComicPagedSizing.baseContentSize(
                    for: first.index,
                    viewport: viewport,
                    fit: config.fit,
                    source: source,
                    imageSize: first.image.size
                )
                let drawRect = CGRect(
                    x: (viewport.width - contentSize.width) * 0.5,
                    y: (viewport.height - contentSize.height) * 0.5,
                    width: contentSize.width,
                    height: contentSize.height
                )
                first.image.draw(in: drawRect)
            }
        }
        let imageView = UIImageView(image: composed)
        imageView.frame = bounds
        imageView.contentMode = .scaleToFill
        return imageView
    }

    private static func aspectFitRect(
        imageSize: CGSize,
        in container: CGRect,
        alignRight: Bool,
        alignLeft: Bool
    ) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0, container.width > 0, container.height > 0 else {
            return container
        }
        let scale = min(container.width / imageSize.width, container.height / imageSize.height)
        let w = imageSize.width * scale
        let h = imageSize.height * scale
        let y = container.minY + (container.height - h) * 0.5
        let x: CGFloat
        if alignRight {
            x = container.maxX - w
        } else if alignLeft {
            x = container.minX
        } else {
            x = container.minX + (container.width - w) * 0.5
        }
        return CGRect(x: x, y: y, width: w, height: h)
    }
}
