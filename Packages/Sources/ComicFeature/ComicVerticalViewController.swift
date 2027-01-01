import SwiftUI
import UIKit

/// 连续纵向（条漫）模式的不可变配置快照。
public struct ComicVerticalConfig: Equatable {
    public let pageCount: Int
    public let spacing: CGFloat
    public let renderOptions: ComicPageRenderOptions
    public let background: ComicBackground
    public let doubleTapZoomEnabled: Bool
    public let doubleZoom: CGFloat

    public init(
        pageCount: Int,
        spacing: CGFloat,
        renderOptions: ComicPageRenderOptions,
        background: ComicBackground,
        doubleTapZoomEnabled: Bool,
        doubleZoom: CGFloat
    ) {
        self.pageCount = pageCount
        self.spacing = spacing
        self.renderOptions = renderOptions
        self.background = background
        self.doubleTapZoomEnabled = doubleTapZoomEnabled
        self.doubleZoom = doubleZoom
    }
}

/// 连续纵向条漫自定义垂直流式布局：预计算所有页的精确几何位置，支持 O(log N) 可见页查询与 1x–3x 缩放。
public final class ComicVerticalLayout: UICollectionViewLayout {
    public var pageCount: Int = 0
    public var spacing: CGFloat = 0
    public var zoomScale: CGFloat = 1.0
    /// 内存中的页高宽比数组（由后台预解析后一次性安装，布局阶段只做纯数值计算，CR-340）。
    public var aspectRatios: [CGFloat] = []

    private var itemAttributes: [UICollectionViewLayoutAttributes] = []
    private var cachedContentSize: CGSize = .zero

    public override var collectionViewContentSize: CGSize {
        cachedContentSize
    }

    public override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        let viewportWidth = collectionView.bounds.width
        guard viewportWidth > 0, pageCount > 0 else {
            itemAttributes = []
            cachedContentSize = .zero
            return
        }
        let scale = max(zoomScale, 1.0)
        let itemWidth = viewportWidth * scale
        var attributes: [UICollectionViewLayoutAttributes] = []
        attributes.reserveCapacity(pageCount)

        var y: CGFloat = 0
        for index in 0..<pageCount {
            let ratio = max(0.1, index < aspectRatios.count ? aspectRatios[index] : 1.4)
            let height = max(1, (itemWidth * ratio).rounded(.toNearestOrAwayFromZero))
            let attr = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: index, section: 0))
            attr.frame = CGRect(x: 0, y: y, width: itemWidth, height: height)
            attributes.append(attr)
            y += height + spacing
        }
        itemAttributes = attributes
        cachedContentSize = CGSize(width: itemWidth, height: max(0, y - spacing))
    }

    public override func layoutAttributesForElements(in rect: CGRect) -> [UICollectionViewLayoutAttributes]? {
        guard !itemAttributes.isEmpty else { return [] }
        let start = firstIndex(maxYAtLeast: rect.minY)
        guard start < itemAttributes.count else { return [] }
        var visible: [UICollectionViewLayoutAttributes] = []
        var i = start
        while i < itemAttributes.count {
            let attr = itemAttributes[i]
            if attr.frame.minY > rect.maxY { break }
            visible.append(attr)
            i += 1
        }
        return visible
    }

    public override func layoutAttributesForItem(at indexPath: IndexPath) -> UICollectionViewLayoutAttributes? {
        guard indexPath.item >= 0, indexPath.item < itemAttributes.count else { return nil }
        return itemAttributes[indexPath.item]
    }

    public override func shouldInvalidateLayout(forBoundsChange newBounds: CGRect) -> Bool {
        guard let collectionView else { return false }
        return abs(newBounds.width - collectionView.bounds.width) > 0.5
    }

    public func frameForPage(_ index: Int) -> CGRect? {
        guard index >= 0, index < itemAttributes.count else { return nil }
        return itemAttributes[index].frame
    }

    public func indexOfPage(atOffsetY y: CGFloat) -> Int {
        guard !itemAttributes.isEmpty else { return 0 }
        let clamped = max(0, y)
        let idx = firstIndex(maxYAtLeast: clamped)
        return min(max(idx, 0), itemAttributes.count - 1)
    }

    private func firstIndex(maxYAtLeast y: CGFloat) -> Int {
        var low = 0
        var high = itemAttributes.count
        while low < high {
            let mid = (low + high) / 2
            if itemAttributes[mid].frame.maxY < y {
                low = mid + 1
            } else {
                high = mid
            }
        }
        return low
    }
}

/// 原生 UIKit `UICollectionView` 连续纵向条漫视图：
/// 提供 120Hz 单元格复用、原生滚动代理收起工具栏、原生触底检测、`UICollectionViewDataSourcePrefetching` 以及双指/双击焦点缩放。
public struct ComicVerticalRepresentable: UIViewControllerRepresentable {
    public let source: ComicPageSource
    public let pageIndex: Int
    public let initialOffsetFraction: Double
    public let lastChangeAnimated: Bool
    public let config: ComicVerticalConfig
    public let snapshotter: ComicCanvasSnapshotter
    public let onPageChanged: (Int) -> Void
    public let onOffsetChanged: (Double) -> Void
    public let onBottomChanged: (Bool) -> Void
    public let onScrollActivity: (Bool) -> Void
    public let onToggleChrome: () -> Void
    public let onHideChrome: () -> Void

    public func makeUIViewController(context: Context) -> ComicVerticalHostController {
        let controller = ComicVerticalHostController(
            source: source,
            initialPage: pageIndex,
            initialOffsetFraction: initialOffsetFraction,
            config: config,
            onPageChanged: onPageChanged,
            onOffsetChanged: onOffsetChanged,
            onBottomChanged: onBottomChanged,
            onScrollActivity: onScrollActivity,
            onToggleChrome: onToggleChrome,
            onHideChrome: onHideChrome
        )
        snapshotter.attach(
            viewController: controller,
            preparePage: { [weak controller] page in
                controller?.prepareForSnapshot(at: page)
            },
            capturePage: { [weak controller] page, afterUpdates in
                controller?.captureHeroPage(at: page, afterUpdates: afterUpdates)
            }
        )
        return controller
    }

    public func updateUIViewController(_ controller: ComicVerticalHostController, context: Context) {
        snapshotter.attach(
            viewController: controller,
            preparePage: { [weak controller] page in
                controller?.prepareForSnapshot(at: page)
            },
            capturePage: { [weak controller] page, afterUpdates in
                controller?.captureHeroPage(at: page, afterUpdates: afterUpdates)
            }
        )
        controller.update(
            pageIndex: pageIndex,
            lastChangeAnimated: lastChangeAnimated,
            config: config,
            onPageChanged: onPageChanged,
            onOffsetChanged: onOffsetChanged,
            onBottomChanged: onBottomChanged,
            onScrollActivity: onScrollActivity,
            onToggleChrome: onToggleChrome,
            onHideChrome: onHideChrome
        )
    }

    public init(
        source: ComicPageSource,
        pageIndex: Int,
        initialOffsetFraction: Double,
        lastChangeAnimated: Bool,
        config: ComicVerticalConfig,
        snapshotter: ComicCanvasSnapshotter,
        onPageChanged: @escaping (Int) -> Void,
        onOffsetChanged: @escaping (Double) -> Void,
        onBottomChanged: @escaping (Bool) -> Void,
        onScrollActivity: @escaping (Bool) -> Void,
        onToggleChrome: @escaping () -> Void,
        onHideChrome: @escaping () -> Void
    ) {
        self.source = source
        self.pageIndex = pageIndex
        self.initialOffsetFraction = initialOffsetFraction
        self.lastChangeAnimated = lastChangeAnimated
        self.config = config
        self.snapshotter = snapshotter
        self.onPageChanged = onPageChanged
        self.onOffsetChanged = onOffsetChanged
        self.onBottomChanged = onBottomChanged
        self.onScrollActivity = onScrollActivity
        self.onToggleChrome = onToggleChrome
        self.onHideChrome = onHideChrome
    }
}

public final class ComicVerticalHostController: UIViewController,
    UICollectionViewDataSource,
    UICollectionViewDelegate,
    UICollectionViewDataSourcePrefetching,
    UIGestureRecognizerDelegate
{
    private let source: ComicPageSource
    private var config: ComicVerticalConfig
    private var currentPage: Int
    private let initialOffsetFraction: Double
    private var lastReportedBottom = false
    private var onPageChanged: (Int) -> Void
    private var onOffsetChanged: (Double) -> Void
    private var onBottomChanged: (Bool) -> Void
    private var onScrollActivity: (Bool) -> Void
    private var onToggleChrome: () -> Void
    private var onHideChrome: () -> Void

    private let layout = ComicVerticalLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: layout)
    private var doubleTapGesture: UITapGestureRecognizer?
    private weak var singleTapGesture: UITapGestureRecognizer?
    private var hasPositionedInitialPage = false
    private var lastViewportWidth: CGFloat = 0
    private var isApplyingProgrammaticScroll = false
    private var pinchStartScale: CGFloat = 1.0
    private var pinchAnchorContent: CGPoint = .zero
    private let maxZoomScale: CGFloat = 3.0
    private var aspectRatios: [CGFloat] = []
    private var sizePreparationTask: Task<Void, Never>?

    public init(
        source: ComicPageSource,
        initialPage: Int,
        initialOffsetFraction: Double,
        config: ComicVerticalConfig,
        onPageChanged: @escaping (Int) -> Void,
        onOffsetChanged: @escaping (Double) -> Void,
        onBottomChanged: @escaping (Bool) -> Void,
        onScrollActivity: @escaping (Bool) -> Void,
        onToggleChrome: @escaping () -> Void,
        onHideChrome: @escaping () -> Void
    ) {
        self.source = source
        self.config = config
        self.currentPage = min(max(initialPage, 0), max(config.pageCount - 1, 0))
        self.initialOffsetFraction = max(0, min(initialOffsetFraction, 1))
        self.onPageChanged = onPageChanged
        self.onOffsetChanged = onOffsetChanged
        self.onBottomChanged = onBottomChanged
        self.onScrollActivity = onScrollActivity
        self.onToggleChrome = onToggleChrome
        self.onHideChrome = onHideChrome
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = config.background.uiColor

        layout.pageCount = config.pageCount
        layout.spacing = config.spacing
        layout.aspectRatios = aspectRatios
        startSizePreparation()

        collectionView.frame = view.bounds
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        collectionView.backgroundColor = config.background.uiColor
        collectionView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 26.0, *) {
            collectionView.topEdgeEffect.isHidden = true
            collectionView.bottomEdgeEffect.isHidden = true
        }
        collectionView.showsHorizontalScrollIndicator = false
        collectionView.showsVerticalScrollIndicator = true
        collectionView.alwaysBounceVertical = true
        collectionView.alwaysBounceHorizontal = false
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.register(ComicVerticalPageCell.self, forCellWithReuseIdentifier: ComicVerticalPageCell.reuseID)
        view.addSubview(collectionView)

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.isEnabled = config.doubleTapZoomEnabled
        doubleTapGesture = doubleTap
        collectionView.addGestureRecognizer(doubleTap)

        let singleTap = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.delegate = self
        doubleTap.delegate = self
        singleTapGesture = singleTap
        collectionView.addGestureRecognizer(singleTap)

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
        collectionView.addGestureRecognizer(pinch)
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let width = collectionView.bounds.width
        guard width > 0 else { return }
        if !hasPositionedInitialPage {
            lastViewportWidth = width
            layout.invalidateLayout()
            collectionView.layoutIfNeeded()
            if initialOffsetFraction > 0.01 {
                restoreInitialOffsetFraction()
            } else {
                scrollToPage(currentPage, animated: false)
            }
            hasPositionedInitialPage = true
            updateBottomState()
        } else if abs(width - lastViewportWidth) > 0.5 {
            lastViewportWidth = width
            let anchorPage = currentPage
            layout.zoomScale = 1.0
            layout.invalidateLayout()
            collectionView.layoutIfNeeded()
            scrollToPage(anchorPage, animated: false)
            // 宽度变了：仍留在屏幕上的 cell 要按新尺寸重新取图，否则旧尺寸位图被拉宽会发虚。
            for cell in collectionView.visibleCells {
                guard let pageCell = cell as? ComicVerticalPageCell,
                      let indexPath = collectionView.indexPath(for: cell) else { continue }
                configure(cell: pageCell, at: indexPath.item)
            }
        }
    }

    deinit {
        sizePreparationTask?.cancel()
    }

    /// 后台一次性解析全部页尺寸并安装到内存数组，主线程布局阶段只读数组（CR-340）。
    private func startSizePreparation() {
        sizePreparationTask?.cancel()
        let count = config.pageCount
        guard count > 0 else { return }
        sizePreparationTask = Task { [weak self] in
            let sizes = await self?.source.preparePageSizes() ?? []
            guard !Task.isCancelled, let self else { return }
            var ratios = [CGFloat](repeating: 1.4, count: count)
            for index in 0..<min(count, sizes.count) {
                let size = sizes[index]
                if size.width > 0, size.height > 0, size.width.isFinite, size.height.isFinite {
                    ratios[index] = max(0.1, min(size.height / size.width, 100))
                }
            }
            self.aspectRatios = ratios
            self.layout.aspectRatios = ratios
            self.layout.invalidateLayout()
            self.collectionView.layoutIfNeeded()
            if self.hasPositionedInitialPage {
                if self.initialOffsetFraction > 0.01, !self.hasRestoredInitialOffset {
                    self.restoreInitialOffsetFraction()
                } else {
                    self.scrollToPage(self.currentPage, animated: false)
                }
            }
        }
    }

    private var hasRestoredInitialOffset = false

    private func restoreInitialOffsetFraction() {
        guard let frame = layout.frameForPage(currentPage), frame.height > 1 else { return }
        let maxY = max(0, layout.collectionViewContentSize.height - collectionView.bounds.height)
        let desired = frame.minY + CGFloat(initialOffsetFraction) * frame.height - collectionView.bounds.height * 0.5
        isApplyingProgrammaticScroll = true
        collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: min(max(desired, 0), maxY)), animated: false)
        collectionView.layoutIfNeeded()
        isApplyingProgrammaticScroll = false
        hasRestoredInitialOffset = true
        syncCurrentPageFromScroll()
        updateBottomState()
    }

    // MARK: - SwiftUI 状态同步

    public func update(
        pageIndex: Int,
        lastChangeAnimated: Bool,
        config newConfig: ComicVerticalConfig,
        onPageChanged: @escaping (Int) -> Void,
        onOffsetChanged: @escaping (Double) -> Void,
        onBottomChanged: @escaping (Bool) -> Void,
        onScrollActivity: @escaping (Bool) -> Void,
        onToggleChrome: @escaping () -> Void,
        onHideChrome: @escaping () -> Void
    ) {
        self.onPageChanged = onPageChanged
        self.onOffsetChanged = onOffsetChanged
        self.onBottomChanged = onBottomChanged
        self.onScrollActivity = onScrollActivity
        self.onToggleChrome = onToggleChrome
        self.onHideChrome = onHideChrome

        let oldConfig = self.config
        self.config = newConfig
        let bgColor = newConfig.background.uiColor
        view.backgroundColor = bgColor
        collectionView.backgroundColor = bgColor
        doubleTapGesture?.isEnabled = newConfig.doubleTapZoomEnabled

        let clampedPage = min(max(pageIndex, 0), max(newConfig.pageCount - 1, 0))
        let countChanged = oldConfig.pageCount != newConfig.pageCount
        let spacingChanged = abs(oldConfig.spacing - newConfig.spacing) > 0.01
        let visualChanged = oldConfig.renderOptions != newConfig.renderOptions
            || oldConfig.background != newConfig.background

        if countChanged {
            layout.pageCount = newConfig.pageCount
            layout.spacing = newConfig.spacing
            collectionView.reloadData()
            startSizePreparation()
        } else if spacingChanged {
            // 间距变化会让前面所有页的高度累加位移（越靠后偏移越大）：
            // 记录当前页在内容坐标里的位置，布局后按差值平移 contentOffset，保持阅读位置与页码同步。
            let anchorPage = currentPage
            let beforeMinY = layout.frameForPage(anchorPage)?.minY
            let offsetBefore = collectionView.contentOffset.y
            layout.spacing = newConfig.spacing
            layout.invalidateLayout()
            collectionView.layoutIfNeeded()
            if let beforeMinY, let afterMinY = layout.frameForPage(anchorPage)?.minY {
                let maxY = max(0, layout.collectionViewContentSize.height - collectionView.bounds.height)
                isApplyingProgrammaticScroll = true
                collectionView.contentOffset.y = min(max(offsetBefore + (afterMinY - beforeMinY), 0), maxY)
                isApplyingProgrammaticScroll = false
            } else {
                scrollToPage(anchorPage, animated: false)
            }
            updateBottomState()
        }

        if visualChanged {
            for cell in collectionView.visibleCells {
                guard let pageCell = cell as? ComicVerticalPageCell,
                      let indexPath = collectionView.indexPath(for: cell) else { continue }
                configure(cell: pageCell, at: indexPath.item)
            }
        }

        if hasPositionedInitialPage, clampedPage != currentPage {
            currentPage = clampedPage
            scrollToPage(clampedPage, animated: lastChangeAnimated)
        }
    }

    /// 退出目录页前同步定位到目标页并强制实例化所有可见单元格，避免转场动画时只渲染出一页。
    public func prepareForSnapshot(at page: Int) {
        guard config.pageCount > 0 else { return }
        let clamped = min(max(page, 0), config.pageCount - 1)
        currentPage = clamped
        if hasPositionedInitialPage {
            scrollToPage(clamped, animated: false)
        }
        collectionView.layoutIfNeeded()
        for cell in collectionView.visibleCells {
            guard let pageCell = cell as? ComicVerticalPageCell,
                  let indexPath = collectionView.indexPath(for: cell) else { continue }
            configure(cell: pageCell, at: indexPath.item)
        }
    }

    /// 精确采集指定页在屏幕全局坐标系中的区域与图像（不含上下相邻页），用于目录双向浮窗转场。
    public func captureHeroPage(at page: Int, afterUpdates: Bool) -> ComicHeroCapture? {
        guard config.pageCount > 0, view.window != nil, view.bounds.width > 1, view.bounds.height > 1 else {
            return nil
        }
        let clamped = min(max(page, 0), config.pageCount - 1)
        if afterUpdates {
            view.layoutIfNeeded()
            collectionView.layoutIfNeeded()
        }

        let hostRectInWindow = view.convert(view.bounds, to: nil)
        let indexPath = IndexPath(item: clamped, section: 0)
        let cell = collectionView.cellForItem(at: indexPath) as? ComicVerticalPageCell

        let rawRectInWindow: CGRect
        if let cell {
            rawRectInWindow = cell.convert(cell.bounds, to: nil)
        } else if let layoutFrame = layout.frameForPage(clamped) {
            rawRectInWindow = collectionView.convert(layoutFrame, to: nil)
        } else {
            return nil
        }

        guard rawRectInWindow.width > 1, rawRectInWindow.height > 1 else { return nil }

        let resolvedImage = cell?.renderedImage
            ?? source.cachedImage(at: clamped, targetSize: targetPixelSize(for: clamped), options: config.renderOptions)
            ?? source.cachedThumbnail(at: clamped)

        // 超长条漫（高度超过视口 1.35 倍）优先截取当前可见切片，避免浮窗初始比例过长。
        if rawRectInWindow.height > hostRectInWindow.height * 1.35 {
            let visibleRect = rawRectInWindow.intersection(hostRectInWindow)
            if visibleRect.width > 1, visibleRect.height > 1 {
                if let cell, let slice = renderSlice(of: cell, windowRect: visibleRect, afterUpdates: afterUpdates) {
                    return ComicHeroCapture(
                        image: slice,
                        windowFrame: visibleRect,
                        matchedPages: [clamped],
                        cropAlignment: .top
                    )
                }
                if let resolvedImage {
                    return ComicHeroCapture(
                        image: resolvedImage,
                        windowFrame: visibleRect,
                        matchedPages: [clamped],
                        cropAlignment: .top
                    )
                }
            }
        }

        if let resolvedImage {
            return ComicHeroCapture(
                image: resolvedImage,
                windowFrame: rawRectInWindow,
                matchedPages: [clamped],
                cropAlignment: .center
            )
        }

        if let cell, let rendered = renderSlice(of: cell, windowRect: rawRectInWindow, afterUpdates: afterUpdates) {
            return ComicHeroCapture(
                image: rendered,
                windowFrame: rawRectInWindow,
                matchedPages: [clamped],
                cropAlignment: .center
            )
        }
        return nil
    }

    private func renderSlice(of cell: UIView, windowRect: CGRect, afterUpdates: Bool) -> UIImage? {
        let localRect = cell.convert(windowRect, from: nil)
        guard localRect.width > 1, localRect.height > 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = view.traitCollection.displayScale > 0 ? view.traitCollection.displayScale : 2
        let renderer = UIGraphicsImageRenderer(size: localRect.size, format: format)
        return renderer.image { context in
            context.cgContext.translateBy(x: -localRect.minX, y: -localRect.minY)
            cell.drawHierarchy(in: cell.bounds, afterScreenUpdates: afterUpdates)
        }
    }

    // MARK: - 滚动与缩放

    private func scrollToPage(_ page: Int, animated: Bool) {
        guard let frame = layout.frameForPage(page) else { return }
        let maxY = max(0, layout.collectionViewContentSize.height - collectionView.bounds.height)
        let targetY = min(frame.minY, maxY)
        let targetOffset = CGPoint(x: collectionView.contentOffset.x, y: targetY)
        if abs(targetOffset.y - collectionView.contentOffset.y) < 0.5 {
            isApplyingProgrammaticScroll = false
            syncCurrentPageFromScroll()
            updateBottomState()
            return
        }
        isApplyingProgrammaticScroll = true
        collectionView.setContentOffset(targetOffset, animated: animated)
        if !animated {
            collectionView.layoutIfNeeded()
            isApplyingProgrammaticScroll = false
            syncCurrentPageFromScroll()
            updateBottomState()
        }
    }

    private func applyZoomScale(_ newScale: CGFloat, anchorInView: CGPoint, animated: Bool) {
        let clamped = min(max(newScale, 1.0), maxZoomScale)
        let oldScale = layout.zoomScale
        guard abs(clamped - oldScale) > 0.001 else { return }

        let oldOffset = collectionView.contentOffset
        let contentX = oldOffset.x + anchorInView.x
        let contentY = oldOffset.y + anchorInView.y
        let ratio = clamped / max(oldScale, 0.01)

        let updateBlock = {
            self.layout.zoomScale = clamped
            self.layout.invalidateLayout()
            self.collectionView.layoutIfNeeded()
            let size = self.layout.collectionViewContentSize
            let bounds = self.collectionView.bounds.size
            let maxX = max(0, size.width - bounds.width)
            let maxY = max(0, size.height - bounds.height)
            let targetX = clamped <= 1.001 ? 0 : min(max(contentX * ratio - anchorInView.x, 0), maxX)
            let targetY = min(max(contentY * ratio - anchorInView.y, 0), maxY)
            self.collectionView.contentOffset = CGPoint(x: targetX, y: targetY)
        }

        if animated, !UIAccessibility.isReduceMotionEnabled {
            UIView.animate(
                withDuration: 0.22, delay: 0, options: [.curveEaseInOut, .allowUserInteraction],
                animations: updateBlock,
                completion: { [weak self] _ in self?.refreshVisibleImageTargets() }
            )
        } else {
            updateBlock()
            refreshVisibleImageTargets()
        }
    }

    /// 缩放结束后按新目标尺寸重新配置可见 cell，避免只拉伸低清位图（CR-341）。
    private func refreshVisibleImageTargets() {
        collectionView.layoutIfNeeded()
        for cell in collectionView.visibleCells {
            guard let pageCell = cell as? ComicVerticalPageCell,
                  let indexPath = collectionView.indexPath(for: cell) else { continue }
            configure(cell: pageCell, at: indexPath.item)
        }
    }

    @objc private func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        onToggleChrome()
    }

    // MARK: - UIGestureRecognizerDelegate

    /// 未放大态单击（切换工具栏）立即响应；仅在放大态才等待双击用于缩回（CR-224）。
    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === singleTapGesture, otherGestureRecognizer === doubleTapGesture else {
            return false
        }
        return layout.zoomScale > 1.05
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, config.doubleTapZoomEnabled else { return }
        onHideChrome()
        let anchor = recognizer.location(in: view)
        let target: CGFloat = layout.zoomScale > 1.05 ? 1.0 : min(max(config.doubleZoom, 1.5), maxZoomScale)
        applyZoomScale(target, anchorInView: anchor, animated: true)
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
        let anchorInView = recognizer.location(in: view)
        switch recognizer.state {
        case .began:
            onHideChrome()
            pinchStartScale = layout.zoomScale
            pinchAnchorContent = CGPoint(
                x: collectionView.contentOffset.x + anchorInView.x,
                y: collectionView.contentOffset.y + anchorInView.y
            )
        case .changed:
            let proposed = min(max(pinchStartScale * recognizer.scale, 1.0), maxZoomScale)
            let ratio = proposed / max(pinchStartScale, 0.01)
            layout.zoomScale = proposed
            layout.invalidateLayout()
            collectionView.layoutIfNeeded()
            let size = layout.collectionViewContentSize
            let bounds = collectionView.bounds.size
            let maxX = max(0, size.width - bounds.width)
            let maxY = max(0, size.height - bounds.height)
            let targetX = proposed <= 1.001 ? 0 : min(max(pinchAnchorContent.x * ratio - anchorInView.x, 0), maxX)
            let targetY = min(max(pinchAnchorContent.y * ratio - anchorInView.y, 0), maxY)
            collectionView.contentOffset = CGPoint(x: targetX, y: targetY)
        case .ended, .cancelled:
            if layout.zoomScale < 1.04 {
                applyZoomScale(1.0, anchorInView: anchorInView, animated: true)
            } else {
                refreshVisibleImageTargets()
            }
        default:
            break
        }
    }

    // MARK: - UIScrollViewDelegate

    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        isApplyingProgrammaticScroll = false
        onScrollActivity(true)
        onHideChrome()
    }

    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            onScrollActivity(false)
            syncCurrentPageFromScroll()
            updateBottomState()
        }
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        onScrollActivity(false)
        syncCurrentPageFromScroll()
        updateBottomState()
    }

    public func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isApplyingProgrammaticScroll = false
        syncCurrentPageFromScroll()
        updateBottomState()
    }

    public func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard hasPositionedInitialPage, !isApplyingProgrammaticScroll, config.pageCount > 0 else { return }
        syncCurrentPageFromScroll()
        updateBottomState()
    }

    /// 统一的页码口径（CR-338/339/342）：触底上报末页；其余以视口中心所在页为准，
    /// 并把页内偏移比例同步给 ViewModel。任何滚动/跳转结束后都以最终 contentOffset 校准。
    private func syncCurrentPageFromScroll() {
        guard hasPositionedInitialPage, config.pageCount > 0 else { return }
        let contentHeight = layout.collectionViewContentSize.height
        let viewportHeight = collectionView.bounds.height
        guard viewportHeight > 1, contentHeight > 0 else { return }
        let reachedBottom = (collectionView.contentOffset.y + viewportHeight) >= (contentHeight - 2)
        let page: Int
        if reachedBottom {
            page = max(config.pageCount - 1, 0)
        } else {
            page = layout.indexOfPage(atOffsetY: collectionView.contentOffset.y + viewportHeight * 0.5)
        }
        if page != currentPage {
            currentPage = page
            onPageChanged(page)
        }
        onOffsetChanged(offsetFraction(for: page, atBottom: reachedBottom))
    }

    private func offsetFraction(for page: Int, atBottom: Bool) -> Double {
        if atBottom { return 1.0 }
        guard let frame = layout.frameForPage(page), frame.height > 1 else { return 0 }
        let focusY = collectionView.contentOffset.y + collectionView.bounds.height * 0.5
        return Double(min(max((focusY - frame.minY) / frame.height, 0), 1))
    }

    private func updateBottomState() {
        let contentHeight = layout.collectionViewContentSize.height
        let viewportHeight = collectionView.bounds.height
        guard viewportHeight > 1, contentHeight > 0 else { return }
        let reached = (collectionView.contentOffset.y + viewportHeight) >= (contentHeight - 2)
        if reached != lastReportedBottom {
            lastReportedBottom = reached
            onBottomChanged(reached)
        }
    }

    // MARK: - UICollectionViewDataSource & Prefetching

    public func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        config.pageCount
    }

    public func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: ComicVerticalPageCell.reuseID,
            for: indexPath
        ) as! ComicVerticalPageCell
        configure(cell: cell, at: indexPath.item)
        return cell
    }

    public func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        guard collectionView.bounds.width > 0 else { return }
        for indexPath in indexPaths where indexPath.item >= 0 && indexPath.item < config.pageCount {
            let target = targetPixelSize(for: indexPath.item)
            source.prefetch(indices: [indexPath.item], targetSize: target, options: config.renderOptions)
        }
    }

    public func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        source.cancelPrefetch(indices: indexPaths.map(\.item))
    }

    // MARK: - 辅助

    private func configure(cell: ComicVerticalPageCell, at index: Int) {
        cell.configure(
            source: source,
            index: index,
            targetSize: targetPixelSize(for: index),
            options: config.renderOptions,
            background: config.background,
            onImageLoaded: { [weak self] index, size in
                self?.updateTrimmedAspect(index: index, size: size)
            }
        )
    }

    /// 裁白边后实际图像比例变窄：更新对应页的内存比例并只失效布局（CR-340）。
    private func updateTrimmedAspect(index: Int, size: CGSize) {
        guard index >= 0, index < aspectRatios.count,
              config.renderOptions.trimWhiteBorders,
              size.width > 1, size.height > 1 else { return }
        let ratio = max(0.1, min(size.height / size.width, 100))
        guard abs(ratio - aspectRatios[index]) > 0.005 else { return }
        aspectRatios[index] = ratio
        layout.aspectRatios = aspectRatios
        layout.invalidateLayout()
    }

    private func pageAspect(_ index: Int) -> CGFloat {
        guard index >= 0, index < aspectRatios.count else { return 1.4 }
        return aspectRatios[index]
    }

    private func targetPixelSize(for index: Int) -> CGSize {
        let zoom = max(layout.zoomScale, 1.0)
        let width = max(collectionView.bounds.width, 1) * zoom
        let scale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        let aspect = pageAspect(index)
        return CGSize(width: width * scale, height: width * aspect * scale)
    }
}

private final class ComicVerticalPageCell: UICollectionViewCell {
    static let reuseID = "ComicVerticalPageCell"

    private let imageView = UIImageView()
    var renderedImage: UIImage? { imageView.image }
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let errorImageView = UIImageView(image: UIImage(systemName: "photo"))
    private var loadTask: Task<Void, Never>?
    private var currentKey: String?
    private var isFullResLoaded = false
    private var onImageLoaded: ((Int, CGSize) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        imageView.contentMode = .scaleAspectFit
        imageView.clipsToBounds = true
        imageView.frame = contentView.bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        contentView.addSubview(imageView)

        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(spinner)

        errorImageView.contentMode = .scaleAspectFit
        errorImageView.isHidden = true
        errorImageView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(errorImageView)

        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            errorImageView.centerXAnchor.constraint(equalTo: contentView.centerXAnchor),
            errorImageView.centerYAnchor.constraint(equalTo: contentView.centerYAnchor),
            errorImageView.widthAnchor.constraint(equalToConstant: 44),
            errorImageView.heightAnchor.constraint(equalToConstant: 44)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        loadTask?.cancel()
        loadTask = nil
        currentKey = nil
        isFullResLoaded = false
        imageView.image = nil
        spinner.stopAnimating()
        errorImageView.isHidden = true
    }

    func configure(
        source: ComicPageSource,
        index: Int,
        targetSize: CGSize,
        options: ComicPageRenderOptions,
        background: ComicBackground,
        onImageLoaded: ((Int, CGSize) -> Void)? = nil
    ) {
        self.onImageLoaded = onImageLoaded
        contentView.backgroundColor = background.uiColor
        spinner.color = .secondaryLabel
        errorImageView.tintColor = .secondaryLabel

        let key = "\(index)-\(Int(targetSize.width))x\(Int(targetSize.height))-\(options.quality.rawValue)-\(options.trimWhiteBorders ? 1 : 0)"
        if key == currentKey, isFullResLoaded, imageView.image != nil {
            spinner.stopAnimating()
            errorImageView.isHidden = true
            return
        }
        loadTask?.cancel()
        currentKey = key

        if let cached = source.cachedImage(at: index, targetSize: targetSize, options: options) {
            isFullResLoaded = true
            imageView.image = cached
            onImageLoaded?(index, cached.size)
            spinner.stopAnimating()
            errorImageView.isHidden = true
            return
        }

        isFullResLoaded = false
        errorImageView.isHidden = true
        if let thumb = source.cachedThumbnail(at: index) {
            imageView.image = thumb
            spinner.stopAnimating()
        } else {
            imageView.image = nil
            spinner.startAnimating()
        }
        loadTask = Task { [weak self] in
            let loaded = await source.image(at: index, targetSize: targetSize, options: options)
            guard !Task.isCancelled, let self, self.currentKey == key else { return }
            self.spinner.stopAnimating()
            if let loaded {
                self.isFullResLoaded = true
                self.imageView.image = loaded
                self.errorImageView.isHidden = true
                self.onImageLoaded?(index, loaded.size)
            } else {
                self.errorImageView.isHidden = self.imageView.image != nil
            }
        }
    }
}
