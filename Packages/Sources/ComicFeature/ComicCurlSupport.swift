import Metal
import UIKit
import CurlEngine

/// 漫画分页模式的 Metal 卷页快照合成器：
/// 直接从 `ComicPageSource` 异步解码单页或双页对开位图并在后台线程完成整屏合成与 `MTLTexture` 上传，
/// 无需 WebView 截图或往返导航，主线程零阻塞喂给 `MetalCurlPager`。
@MainActor
public enum ComicCurlSnapshotComposer {
    private struct SendableDeviceBox: @unchecked Sendable {
        let device: MTLDevice?
        let queue: MTLCommandQueue?
        let executionGuard: MetalExecutionGuard?
    }

    private struct BuiltComicSnapshot: @unchecked Sendable {
        let cgImage: CGImage
        let texture: MTLTexture?
        let isBlank: Bool
    }

    public static func composeView(
        forAnchor anchor: Int,
        source: ComicPageSource,
        config: ComicPagerConfig,
        viewport: CGSize,
        displayScale: CGFloat,
        traitCollection: UITraitCollection,
        metalDevice: MTLDevice? = nil,
        commandQueue: MTLCommandQueue? = nil,
        executionGuard: MetalExecutionGuard? = nil
    ) async -> UIView? {
        guard viewport.width > 1, viewport.height > 1 else { return nil }
        let pages = config.layout.pages(at: anchor)
        guard !pages.isEmpty else { return nil }
        let scale = max(displayScale, 1)
        let isDouble = pages.count > 1

        var rendered: [(index: Int, image: UIImage)] = []
        var renderedByIndex: [Int: UIImage] = [:]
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
                renderedByIndex[index] = image
            }
        }
        guard !rendered.isEmpty, !Task.isCancelled else { return nil }
        // 双页对开必须两页齐全：缺一页时保留原 slot 映射会留白，交给调用方降级而不是把后一页挤到前排。
        if isDouble, rendered.count != pages.count { return nil }

        let bgColor = config.background.uiColor.resolvedColor(with: traitCollection)
        let bgRGBA = MetalCurlPager.rgbaComponents(of: bgColor)
        let bounds = CGRect(origin: .zero, size: viewport)

        // 优先走离主线程单缓冲 CGContext 合成 + Metal 纹理直传（要求所有图方向为 .up 且有 cgImage）。
        var compositeItems: [CurlCompositeItem]? = []
        if isDouble {
            let orderedPages = config.rtl ? Array(pages.reversed()) : pages
            let halfW = viewport.width * 0.5
            for (slot, page) in orderedPages.enumerated() {
                guard let item = renderedByIndex[page],
                      item.imageOrientation == .up, let cgImage = item.cgImage else {
                    compositeItems = nil
                    break
                }
                let slotRect = CGRect(x: CGFloat(slot) * halfW, y: 0, width: halfW, height: viewport.height)
                let drawRect = aspectFitRect(imageSize: item.size, in: slotRect, alignRight: slot == 0, alignLeft: slot == 1)
                compositeItems?.append(CurlCompositeItem(frame: drawRect, cgImage: cgImage, bgColor: bgRGBA))
            }
        } else if let first = rendered.first {
            if first.image.imageOrientation == .up, let cgImage = first.image.cgImage {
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
                compositeItems?.append(CurlCompositeItem(frame: drawRect, cgImage: cgImage, bgColor: bgRGBA))
            } else {
                compositeItems = nil
            }
        }

        if let items = compositeItems, !items.isEmpty {
            let deviceBox = SendableDeviceBox(device: metalDevice, queue: commandQueue, executionGuard: executionGuard)
            let work = Task.detached(priority: .userInitiated) { () -> BuiltComicSnapshot? in
                guard !Task.isCancelled else { return nil }
                guard let result = CurlMetalRenderer.buildCompositeSnapshot(
                    device: deviceBox.device,
                    bounds: bounds,
                    scale: scale,
                    primaryBG: bgRGBA,
                    items: items,
                    fillBandsForMultiple: false,
                    commandQueue: deviceBox.queue,
                    executionGuard: deviceBox.executionGuard
                ) else { return nil }
                return BuiltComicSnapshot(cgImage: result.cgImage, texture: result.texture, isBlank: result.isBlank)
            }
            let built = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard !Task.isCancelled, let built else { return nil }
            let image = UIImage(cgImage: built.cgImage, scale: scale, orientation: .up)
            return CurlSnapshotView(
                image: image,
                frame: bounds,
                prebuiltTexture: built.texture,
                isBlankRejected: built.isBlank
            )
        }

        // 兜底：存在非 .up 方向图片时在后台线程用 UIGraphicsImageRenderer 处理 EXIF 朝向并上传纹理，主线程不再合成。
        let fallbackInput = FallbackComposeInput(
            bounds: bounds,
            scale: scale,
            bgColor: bgColor,
            viewport: viewport,
            fit: config.fit,
            isDouble: isDouble,
            orderedPages: isDouble ? (config.rtl ? Array(pages.reversed()) : pages) : pages,
            renderedByIndex: renderedByIndex,
            source: source,
            firstPage: pages.first,
            device: metalDevice,
            queue: commandQueue,
            executionGuard: executionGuard
        )
        let fallbackWork = Task.detached(priority: .userInitiated) { () -> BuiltComicSnapshot? in
            guard !Task.isCancelled else { return nil }
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = fallbackInput.scale
            format.opaque = true
            let bounds = fallbackInput.bounds
            let composed = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
                fallbackInput.bgColor.setFill()
                UIRectFill(bounds)
                if fallbackInput.isDouble {
                    let halfW = fallbackInput.viewport.width * 0.5
                    for (slot, page) in fallbackInput.orderedPages.enumerated() {
                        guard let image = fallbackInput.renderedByIndex[page] else { continue }
                        let slotRect = CGRect(x: CGFloat(slot) * halfW, y: 0, width: halfW, height: fallbackInput.viewport.height)
                        let drawRect = Self.aspectFitRect(
                            imageSize: image.size,
                            in: slotRect,
                            alignRight: slot == 0,
                            alignLeft: slot == 1
                        )
                        image.draw(in: drawRect)
                    }
                } else if let firstPage = fallbackInput.firstPage, let image = fallbackInput.renderedByIndex[firstPage] {
                    let contentSize = ComicPagedSizing.baseContentSize(
                        for: firstPage,
                        viewport: fallbackInput.viewport,
                        fit: fallbackInput.fit,
                        source: fallbackInput.source,
                        imageSize: image.size
                    )
                    let drawRect = CGRect(
                        x: (fallbackInput.viewport.width - contentSize.width) * 0.5,
                        y: (fallbackInput.viewport.height - contentSize.height) * 0.5,
                        width: contentSize.width,
                        height: contentSize.height
                    )
                    image.draw(in: drawRect)
                }
            }
            guard !Task.isCancelled, let cgImage = composed.cgImage else { return nil }
            let blank = CurlMetalRenderer.isBlank(cgImage)
            let tex: MTLTexture? = (fallbackInput.device != nil)
                ? CurlMetalRenderer.uploadTexture(
                    device: fallbackInput.device!,
                    cgImage: cgImage,
                    commandQueue: fallbackInput.queue,
                    executionGuard: fallbackInput.executionGuard
                )
                : nil
            return BuiltComicSnapshot(cgImage: cgImage, texture: tex, isBlank: blank)
        }
        let built = await withTaskCancellationHandler {
            await fallbackWork.value
        } onCancel: {
            fallbackWork.cancel()
        }
        guard !Task.isCancelled, let built else { return nil }
        let composed = UIImage(cgImage: built.cgImage, scale: scale, orientation: .up)
        if metalDevice != nil {
            return CurlSnapshotView(
                image: composed,
                frame: bounds,
                prebuiltTexture: built.texture,
                isBlankRejected: built.isBlank
            )
        }
        let imageView = UIImageView(image: composed)
        imageView.frame = bounds
        imageView.contentMode = .scaleToFill
        return imageView
    }

    /// 兜底合成参数盒：跨 detached 任务传递（Swift 5 并发检查下显式标注）。
    private struct FallbackComposeInput: @unchecked Sendable {
        let bounds: CGRect
        let scale: CGFloat
        let bgColor: UIColor
        let viewport: CGSize
        let fit: String
        let isDouble: Bool
        let orderedPages: [Int]
        let renderedByIndex: [Int: UIImage]
        let source: ComicPageSource
        let firstPage: Int?
        let device: MTLDevice?
        let queue: MTLCommandQueue?
        let executionGuard: MetalExecutionGuard?
    }

    private nonisolated static func aspectFitRect(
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
