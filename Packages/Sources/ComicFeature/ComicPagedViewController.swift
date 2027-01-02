import SwiftUI
import UIKit
import InterLineCore
import CurlEngine

/// 漫画分页模式的尺寸与解码目标像素计算，确保页面渲染与预取命中同一缓存键。
public enum ComicPagedSizing {
    public static func baseContentSize(
        for index: Int,
        viewport: CGSize,
        fit: String,
        source: ComicPageSource,
        imageSize: CGSize? = nil
    ) -> CGSize {
        let safeW = max(viewport.width, 1)
        let safeH = max(viewport.height, 1)
        let raw = imageSize ?? source.pageSize(at: index)
        let aspect = (raw.width > 0 && raw.height > 0) ? (raw.width / raw.height) : (safeW / safeH)
        switch fit {
        case "适宽":
            return CGSize(width: safeW, height: max(1, safeW / aspect))
        case "适高":
            return CGSize(width: max(1, safeH * aspect), height: safeH)
        default:
            let scale = min(safeW / max(aspect, 0.01), safeH)
            return CGSize(width: max(1, scale * aspect), height: max(1, scale))
        }
    }

    public static func targetPixelSize(
        for index: Int,
        viewport: CGSize,
        isDouble: Bool,
        fit: String,
        displayScale: CGFloat,
        source: ComicPageSource
    ) -> CGSize {
        let scale = max(displayScale, 1)
        if isDouble {
            return CGSize(width: max(1, viewport.width / 2) * scale, height: max(1, viewport.height) * scale)
        }
        let base = baseContentSize(for: index, viewport: viewport, fit: fit, source: source)
        return CGSize(width: max(1, base.width) * scale, height: max(1, base.height) * scale)
    }
}

/// 传给 UIKit 分页宿主的不可变配置快照，用于精确识别需要重建或仅刷新视觉的属性。
public struct ComicPagerConfig: Equatable {
    public let layout: ComicSpread
    public let rtl: Bool
    public let fit: String
    public let doubleTapZoomEnabled: Bool
    public let doubleZoom: CGFloat
    public let renderOptions: ComicPageRenderOptions
    public let background: ComicBackground
    public let pageTurnStyle: ComicPageTurnStyle
    public let edgeRatio: Double
    public let tapZones: ReaderTapZoneLayout
    public var hapticsEnabled: Bool = true
    public var highRefreshEnabled: Bool = true

    public var animatePageTurn: Bool { pageTurnStyle != .none }
    public var usesCurl: Bool { pageTurnStyle == .curl }
    public var usesMetalPager: Bool { pageTurnStyle == .curl || pageTurnStyle == .slide }
    public var canZoom: Bool { !layout.double }

    public init(
        layout: ComicSpread,
        rtl: Bool,
        fit: String,
        doubleTapZoomEnabled: Bool,
        doubleZoom: CGFloat,
        renderOptions: ComicPageRenderOptions,
        background: ComicBackground,
        pageTurnStyle: ComicPageTurnStyle,
        edgeRatio: Double,
        tapZones: ReaderTapZoneLayout,
        hapticsEnabled: Bool = true,
        highRefreshEnabled: Bool = true
    ) {
        self.layout = layout
        self.rtl = rtl
        self.fit = fit
        self.doubleTapZoomEnabled = doubleTapZoomEnabled
        self.doubleZoom = doubleZoom
        self.renderOptions = renderOptions
        self.background = background
        self.pageTurnStyle = pageTurnStyle
        self.edgeRatio = edgeRatio
        self.tapZones = tapZones
        self.hapticsEnabled = hapticsEnabled
        self.highRefreshEnabled = highRefreshEnabled
    }
}

/// 原生 UIKit `UIPageViewController(.scroll)` 漫画分页视图：
/// 与小说阅读器及系统「照片」共享同一套硬件加速分页物理引擎、跟手惯性与原生 `UIScrollView` 缩放手感；
/// 翻页效果选「卷页」时无缝叠加自研 `MetalCurlPager`（空闲透传保留原生 1×–4× 缩放）。
public struct ComicPagedRepresentable: UIViewControllerRepresentable {
    public let source: ComicPageSource
    public let pageIndex: Int
    public let lastChangeAnimated: Bool
    public let config: ComicPagerConfig
    public let snapshotter: ComicCanvasSnapshotter
    public var highRefresh: HighRefreshManager? = nil
    public let onPageChanged: (Int) -> Void
    public let onToggleChrome: () -> Void
    public let onHideChrome: () -> Void

    public func makeUIViewController(context: Context) -> ComicPagerHostController {
        let controller = ComicPagerHostController(
            source: source,
            initialPage: pageIndex,
            config: config,
            highRefresh: highRefresh,
            onPageChanged: onPageChanged,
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

    public func updateUIViewController(_ controller: ComicPagerHostController, context: Context) {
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
            onToggleChrome: onToggleChrome,
            onHideChrome: onHideChrome
        )
    }

    public init(
        source: ComicPageSource,
        pageIndex: Int,
        lastChangeAnimated: Bool,
        config: ComicPagerConfig,
        snapshotter: ComicCanvasSnapshotter,
        highRefresh: HighRefreshManager? = nil,
        onPageChanged: @escaping (Int) -> Void,
        onToggleChrome: @escaping () -> Void,
        onHideChrome: @escaping () -> Void
    ) {
        self.source = source
        self.pageIndex = pageIndex
        self.lastChangeAnimated = lastChangeAnimated
        self.config = config
        self.snapshotter = snapshotter
        self.highRefresh = highRefresh
        self.onPageChanged = onPageChanged
        self.onToggleChrome = onToggleChrome
        self.onHideChrome = onHideChrome
    }
}

/// 托管 `UIPageViewController(transitionStyle: .scroll)` 与可选 `MetalCurlPager` 的宿主控制器：
/// 处理 LTR/RTL 数据源、0ms 翻页热区点击、中心区/放大态双击缩放、滑页自动收起工具栏与邻居预取。
public final class ComicPagerHostController: UIViewController,
    UIPageViewControllerDataSource,
    UIPageViewControllerDelegate,
    UIGestureRecognizerDelegate
{
    private let source: ComicPageSource
    private var config: ComicPagerConfig
    private var currentAnchor: Int
    private var onPageChanged: (Int) -> Void
    private var onToggleChrome: () -> Void
    private var onHideChrome: () -> Void

    private let pageViewController: UIPageViewController
    private weak var internalScrollView: UIScrollView?
    private let curlCoordinator = ComicCurlCoordinator()
    private var singleTapGesture: UITapGestureRecognizer!
    private var doubleTapGesture: UITapGestureRecognizer!
    private var isProgrammaticTransition = false
    private var slideAnimator: UIViewPropertyAnimator?
    private weak var slideOverlay: UIView?
    private var activeSlideTargetX: CGFloat = 0
    /// 翻页 / 手势忙时外部 update 只记最新 1 个目标，待提交或中断后再消费，避免替换底层页控制器。
    private var pendingJump: Int?
    private var lastViewportSize: CGSize = .zero
    private weak var highRefresh: HighRefreshManager?

    public init(
        source: ComicPageSource,
        initialPage: Int,
        config: ComicPagerConfig,
        highRefresh: HighRefreshManager? = nil,
        onPageChanged: @escaping (Int) -> Void,
        onToggleChrome: @escaping () -> Void,
        onHideChrome: @escaping () -> Void
    ) {
        self.source = source
        self.config = config
        self.highRefresh = highRefresh
        self.currentAnchor = config.layout.pages(at: initialPage).first ?? 0
        self.onPageChanged = onPageChanged
        self.onToggleChrome = onToggleChrome
        self.onHideChrome = onHideChrome
        self.pageViewController = UIPageViewController(
            transitionStyle: .scroll,
            navigationOrientation: .horizontal,
            options: [.interPageSpacing: CGFloat(16)]
        )
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        internalScrollView?.panGestureRecognizer.removeTarget(self, action: #selector(handleInternalPan(_:)))
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = config.background.uiColor

        addChild(pageViewController)
        pageViewController.view.frame = view.bounds
        pageViewController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        pageViewController.view.backgroundColor = .clear
        view.addSubview(pageViewController.view)
        pageViewController.didMove(toParent: self)

        pageViewController.dataSource = self
        pageViewController.delegate = self

        // 被动监听 UIPageViewController 内部 UIScrollView 的拖动手势，用户刚开始滑页立刻收起悬浮工具栏。
        if let internalScroll = pageViewController.view.subviews.compactMap({ $0 as? UIScrollView }).first {
            internalScrollView = internalScroll
            internalScroll.panGestureRecognizer.addTarget(self, action: #selector(handleInternalPan(_:)))
            if #available(iOS 26.0, *) {
                internalScroll.topEdgeEffect.isHidden = true
                internalScroll.bottomEdgeEffect.isHidden = true
            }
        }

        doubleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTapGesture.numberOfTapsRequired = 2
        doubleTapGesture.delegate = self
        doubleTapGesture.isEnabled = config.canZoom && config.doubleTapZoomEnabled
        view.addGestureRecognizer(doubleTapGesture)

        singleTapGesture = UITapGestureRecognizer(target: self, action: #selector(handleSingleTap(_:)))
        singleTapGesture.numberOfTapsRequired = 1
        singleTapGesture.delegate = self
        // 不再用 require(toFail:) 硬性等待双击；是否延迟由 shouldBeRequiredToFailBy 按是否放大动态决定，
        // 保证双击放大开启时未放大态的单击翻页/菜单 0ms 响应（CR-224）。
        view.addGestureRecognizer(singleTapGesture)

        if config.layout.count > 0 {
            let initialVC = makeSpreadController(anchor: currentAnchor)
            pageViewController.setViewControllers([initialVC], direction: .forward, animated: false)
            prefetchNeighbors(around: currentAnchor)
        }
        syncCurlPager()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let currentSize = view.bounds.size
        guard currentSize.width > 0, currentSize.height > 0, currentSize != lastViewportSize else { return }
        lastViewportSize = currentSize
        prefetchNeighbors(around: currentAnchor)
        if curlCoordinator.isActive {
            refreshCurlSnapshots(resyncCurrent: true)
        }
    }

    // MARK: - 来自 SwiftUI 的同步更新

    public func update(
        pageIndex: Int,
        lastChangeAnimated: Bool,
        config newConfig: ComicPagerConfig,
        onPageChanged: @escaping (Int) -> Void,
        onToggleChrome: @escaping () -> Void,
        onHideChrome: @escaping () -> Void
    ) {
        self.onPageChanged = onPageChanged
        self.onToggleChrome = onToggleChrome
        self.onHideChrome = onHideChrome

        let oldConfig = self.config
        self.config = newConfig
        view.backgroundColor = newConfig.background.uiColor
        doubleTapGesture?.isEnabled = newConfig.canZoom && newConfig.doubleTapZoomEnabled

        let desiredAnchor = newConfig.layout.pages(at: pageIndex).first ?? 0
        let structuralChanged = oldConfig.layout != newConfig.layout || oldConfig.rtl != newConfig.rtl
        let visualChanged = oldConfig.fit != newConfig.fit
            || oldConfig.renderOptions != newConfig.renderOptions
            || oldConfig.background != newConfig.background
        let curlModeChanged = oldConfig.pageTurnStyle != newConfig.pageTurnStyle

        guard newConfig.layout.count > 0 else { return }
        prefetchNeighbors(around: desiredAnchor)

        if curlModeChanged {
            syncCurlPager()
        } else if let pager = curlCoordinator.pager {
            let resolvedBG = newConfig.background.uiColor.resolvedColor(with: traitCollection)
            pager.isRTL = newConfig.rtl
            pager.themePaperColor = resolvedBG
            pager.canvasColor = resolvedBG
        }

        if structuralChanged {
            currentAnchor = desiredAnchor
            isProgrammaticTransition = false
            pendingJump = nil
            curlCoordinator.clearPendingAndResetPager(clearNeighbors: true)
            let vc = makeSpreadController(anchor: desiredAnchor)
            pageViewController.setViewControllers([vc], direction: .forward, animated: false)
            prefetchNeighbors(around: desiredAnchor)
            if curlCoordinator.isActive { refreshCurlSnapshots(resyncCurrent: true) }
            return
        }

        if visualChanged {
            // 背景、清晰度、适配方式变化后，UIPageViewController 预缓存的邻页也需清空并按新配置重建当前对开页。
            for vc in pageViewController.viewControllers ?? [] {
                (vc as? ComicSpreadPageViewController)?.apply(config: newConfig)
            }
            let vc = makeSpreadController(anchor: currentAnchor)
            pageViewController.setViewControllers([vc], direction: .forward, animated: false)
            prefetchNeighbors(around: currentAnchor)
            if let pager = curlCoordinator.pager {
                pager.clearNeighbors()
                refreshCurlSnapshots(resyncCurrent: true)
            }
        }

        if desiredAnchor != currentAnchor {
            let prev = prevAnchor(from: currentAnchor)
            let next = nextAnchor(from: currentAnchor)
            let left = newConfig.rtl ? next : prev
            let right = newConfig.rtl ? prev : next
            let isAdjacent = desiredAnchor == right || desiredAnchor == left
            let direction: UIPageViewController.NavigationDirection = desiredAnchor == left ? .reverse : .forward
            let shouldAnimate = lastChangeAnimated && newConfig.animatePageTurn && isAdjacent
            if curlCoordinator.pager?.isTurnBusy == true {
                if isAdjacent {
                    pendingJump = desiredAnchor
                } else {
                    // 非相邻跳页：先中止在飞的 Metal 拖拽/翻页动画，再一次性切到目标页。
                    pendingJump = nil
                    stopActiveSlideTransition()
                    curlCoordinator.clearPendingAndResetPager(clearNeighbors: false)
                    transition(to: desiredAnchor, direction: direction, animated: false, notifySwiftUI: false)
                    if curlCoordinator.isActive { refreshCurlSnapshots(resyncCurrent: true) }
                }
                return
            }
            if shouldAnimate, let pager = curlCoordinator.pager {
                let forward = desiredAnchor == next
                let duration = curlCoordinator.metalTurnDuration(
                    for: PageTurnPaceTracker.relaxedPace,
                    style: config.pageTurnStyle
                )
                if pager.canAnimateTurn(forward: forward),
                   pager.animateTurn(forward: forward, duration: duration, originYRatio: nil) {
                    curlCoordinator.activeCurlTarget = desiredAnchor
                    return
                }
            }
            if isProgrammaticTransition {
                // 动画进行中：排队等它结束，避免非动画替换截断进行中的翻页。
                curlCoordinator.queuedTurn = .init(
                    target: desiredAnchor,
                    animated: shouldAnimate,
                    notifySwiftUI: false,
                    pace: curlCoordinator.paceTracker.currentPace
                )
            } else {
                transition(to: desiredAnchor, direction: direction, animated: shouldAnimate && !curlCoordinator.isActive, notifySwiftUI: false)
                if curlCoordinator.isActive { refreshCurlSnapshots(resyncCurrent: true) }
            }
        }
    }

    /// 退出目录页前同步切到目标页并刷新视图树，确保缩放返回快照直接包含目标页画面。
    public func prepareForSnapshot(at page: Int) {
        guard config.layout.count > 0 else { return }
        pendingJump = nil
        stopActiveSlideTransition()
        curlCoordinator.clearPendingAndResetPager()
        let desiredAnchor = config.layout.pages(at: page).first ?? 0
        if desiredAnchor != currentAnchor {
            transition(to: desiredAnchor, direction: .forward, animated: false, notifySwiftUI: false)
            if curlCoordinator.isActive { refreshCurlSnapshots(resyncCurrent: true) }
        }
        view.layoutIfNeeded()
    }

    /// 进度条等外部跳页的专用入口：先停在飞转场与交互手势，再一次到位，避免后续 update 覆盖目标。
    public func jumpToPage(_ page: Int) {
        guard config.layout.count > 0 else { return }
        let desiredAnchor = config.layout.pages(at: page).first ?? 0
        guard desiredAnchor != currentAnchor else { return }
        pendingJump = nil
        stopActiveSlideTransition()
        curlCoordinator.clearPendingAndResetPager()
        let direction: UIPageViewController.NavigationDirection = desiredAnchor > currentAnchor ? .forward : .reverse
        transition(to: desiredAnchor, direction: direction, animated: false, notifySwiftUI: false)
        if curlCoordinator.isActive { refreshCurlSnapshots(resyncCurrent: true) }
    }

    private var isTransitionBusy: Bool {
        isProgrammaticTransition
            || curlCoordinator.activeCurlTarget != nil
            || curlCoordinator.pager?.isTurnBusy == true
    }

    private func consumePendingJump() {
        guard let jump = pendingJump else { return }
        pendingJump = nil
        guard config.layout.count > 0, jump != currentAnchor, !isTransitionBusy else { return }
        let prev = prevAnchor(from: currentAnchor)
        let next = nextAnchor(from: currentAnchor)
        let left = config.rtl ? next : prev
        let right = config.rtl ? prev : next
        guard jump == left || jump == right else {
            let direction: UIPageViewController.NavigationDirection = jump > currentAnchor ? .forward : .reverse
            transition(to: jump, direction: direction, animated: false, notifySwiftUI: false)
            if curlCoordinator.isActive { refreshCurlSnapshots(resyncCurrent: true) }
            return
        }
        let direction: UIPageViewController.NavigationDirection = jump == left ? .reverse : .forward
        transition(to: jump, direction: direction, animated: false, notifySwiftUI: false)
        if curlCoordinator.isActive { refreshCurlSnapshots(resyncCurrent: true) }
    }

    /// 精确采集当前阅读页（单页或双页对开）在屏幕全局坐标系中的真实显示区域与画面，排除上下留白边。
    public func captureHeroPage(at page: Int, afterUpdates: Bool) -> ComicHeroCapture? {
        guard config.layout.count > 0, view.window != nil, view.bounds.width > 1, view.bounds.height > 1 else {
            return nil
        }
        if afterUpdates {
            view.layoutIfNeeded()
        }
        return currentSpreadController?.captureHeroPage(
            preferredPage: page,
            afterUpdates: afterUpdates,
            inHost: view
        )
    }

    // MARK: - 邻页计算与工厂

    private var currentSpreadController: ComicSpreadPageViewController? {
        pageViewController.viewControllers?.first as? ComicSpreadPageViewController
    }

    private func prevAnchor(from anchor: Int) -> Int? {
        let target = config.layout.target(from: anchor, forward: false)
        return target == anchor ? nil : target
    }

    private func nextAnchor(from anchor: Int) -> Int? {
        let target = config.layout.target(from: anchor, forward: true)
        return target == anchor ? nil : target
    }

    private func makeSpreadController(anchor: Int) -> ComicSpreadPageViewController {
        ComicSpreadPageViewController(
            source: source,
            anchor: anchor,
            config: config,
            highRefresh: highRefresh,
            onHideChrome: { [weak self] in self?.onHideChrome() }
        )
    }

    private func transition(
        to target: Int,
        direction: UIPageViewController.NavigationDirection,
        animated: Bool,
        notifySwiftUI: Bool,
        clearQueuedTurn: Bool = true
    ) {
        guard config.layout.count > 0 else { return }
        currentAnchor = target
        prefetchNeighbors(around: target)
        if notifySwiftUI {
            onPageChanged(target)
        }
        let targetVC = makeSpreadController(anchor: target)
        if animated {
            // 点击滑动模式使用可控时长的 120Hz UIViewPropertyAnimator 覆盖层，支持随连点速度无级缩放（0.085s–0.30s）与单调加速。
            if !curlCoordinator.isActive,
               view.window != nil,
               pageViewController.view.bounds.width > 1,
               let overlay = pageViewController.view.snapshotView(afterScreenUpdates: false) {
                stopActiveSlideTransition()
                overlay.frame = pageViewController.view.bounds
                overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                overlay.isUserInteractionEnabled = false
                overlay.layer.shadowColor = UIColor.black.cgColor
                overlay.layer.shadowOpacity = 0.14
                overlay.layer.shadowRadius = 10
                overlay.layer.shadowOffset = .zero
                pageViewController.view.addSubview(overlay)
                slideOverlay = overlay
                pageViewController.setViewControllers([targetVC], direction: direction, animated: false)
                pageViewController.view.bringSubviewToFront(overlay)

                let duration = curlCoordinator.paceTracker.currentPace.slideDuration
                highRefresh?.pulse(reason: .pageTurnTransition, duration: duration + 0.12)
                let shiftX = direction == .forward ? -pageViewController.view.bounds.width : pageViewController.view.bounds.width
                activeSlideTargetX = shiftX
                let timing = UICubicTimingParameters(
                    controlPoint1: CGPoint(x: 0.25, y: 0.90),
                    controlPoint2: CGPoint(x: 0.35, y: 1.00)
                )
                let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
                animator.addAnimations {
                    overlay.transform = CGAffineTransform(translationX: shiftX, y: 0)
                }
                animator.addCompletion { [weak self, weak overlay, weak animator] _ in
                    MainActor.assumeIsolated {
                        guard let self, let overlay else { return }
                        self.finishSlideOverlay(overlay, animator: animator)
                    }
                }
                isProgrammaticTransition = true
                slideAnimator = animator
                animator.startAnimation()
                return
            }

            isProgrammaticTransition = true
            pageViewController.setViewControllers([targetVC], direction: direction, animated: true) { [weak self] finished in
                guard let self else { return }
                self.isProgrammaticTransition = false
                if !finished, let visible = self.currentSpreadController, visible.anchor != self.currentAnchor {
                    // 系统动画被外部打断时，以真实可见页回写锚点，避免 currentAnchor 与屏幕不一致。
                    self.currentAnchor = visible.anchor
                    self.onPageChanged(visible.anchor)
                    self.prefetchNeighbors(around: visible.anchor)
                }
                if self.curlCoordinator.queuedTurn != nil {
                    // 延后到 completion 回调之外再执行，避免在回调里重入 setViewControllers。
                    DispatchQueue.main.async { [weak self] in
                        self?.drainQueuedTurn()
                    }
                } else {
                    self.consumePendingJump()
                }
            }
        } else {
            stopActiveSlideTransition()
            isProgrammaticTransition = false
            if clearQueuedTurn { curlCoordinator.queuedTurn = nil }
            pageViewController.setViewControllers([targetVC], direction: direction, animated: false)
        }
    }

    private func finishSlideOverlay(_ overlay: UIView, animator: UIViewPropertyAnimator?) {
        overlay.removeFromSuperview()
        if slideOverlay === overlay { slideOverlay = nil }
        if animator == nil || slideAnimator === animator {
            slideAnimator = nil
            activeSlideTargetX = 0
        }
        isProgrammaticTransition = false
        if curlCoordinator.queuedTurn != nil {
            DispatchQueue.main.async { [weak self] in
                self?.drainQueuedTurn()
            }
        } else {
            consumePendingJump()
        }
    }

    /// 单调加速在飞滑页：从真实 `presentation()` 位置沿原方向收尾，避免换曲线导致的反向回跳。
    private func accelerateActiveSlideTransition(targetDuration: Double) {
        guard let animator = slideAnimator, animator.isRunning, let overlay = slideOverlay else { return }
        let clamped = min(max(targetDuration, 0.045), 0.16)
        let remaining = animator.duration * Double(1.0 - animator.fractionComplete)
        guard remaining > clamped + 0.01 else { return }

        let targetX = activeSlideTargetX
        let rawTx = overlay.layer.presentation()?.affineTransform().tx ?? overlay.transform.tx
        let currentTx: CGFloat = targetX < 0
            ? min(0, max(targetX, rawTx))
            : max(0, min(targetX, rawTx))

        animator.stopAnimation(true)
        slideAnimator = nil
        overlay.transform = CGAffineTransform(translationX: currentTx, y: 0)

        guard abs(targetX - currentTx) > 4 else {
            finishSlideOverlay(overlay, animator: nil)
            return
        }

        let fastAnimator = UIViewPropertyAnimator(
            duration: clamped,
            timingParameters: UICubicTimingParameters(animationCurve: .easeOut)
        )
        fastAnimator.addAnimations {
            overlay.transform = CGAffineTransform(translationX: targetX, y: 0)
        }
        fastAnimator.addCompletion { [weak self, weak overlay, weak fastAnimator] _ in
            MainActor.assumeIsolated {
                guard let self, let overlay else { return }
                self.finishSlideOverlay(overlay, animator: fastAnimator)
            }
        }
        slideAnimator = fastAnimator
        fastAnimator.startAnimation()
    }

    private func stopActiveSlideTransition() {
        let overlay = slideOverlay
        slideAnimator?.stopAnimation(true)
        slideAnimator = nil
        activeSlideTargetX = 0
        if let overlay {
            // UIKit 的 stopAnimation(true) 不会回调 completion，显式收尾并消费排队翻页。
            finishSlideOverlay(overlay, animator: nil)
        }
        slideOverlay = nil
    }

    /// 动画结束后执行待播的那最后 1 次翻页；目标已不再相邻时不做动画，绝不再续排多页拖尾。
    private func drainQueuedTurn() {
        guard let queued = curlCoordinator.queuedTurn else { return }
        curlCoordinator.queuedTurn = nil
        guard config.layout.count > 0, queued.target != currentAnchor else { return }
        let prev = prevAnchor(from: currentAnchor)
        let next = nextAnchor(from: currentAnchor)
        if let pager = curlCoordinator.pager, queued.animated {
            let forward = queued.target > currentAnchor
            let stepTarget = forward ? next : prev
            let duration = curlCoordinator.metalTurnDuration(for: queued.pace, style: config.pageTurnStyle)
            if let stepTarget,
               pager.canAnimateTurn(forward: forward),
               pager.animateTurn(forward: forward, duration: duration, originYRatio: nil) {
                curlCoordinator.activeCurlTarget = stepTarget
                return
            }
        }
        let left = config.rtl ? next : prev
        let right = config.rtl ? prev : next
        let direction: UIPageViewController.NavigationDirection
        let animated: Bool
        if queued.target == right {
            direction = .forward
            animated = queued.animated && !curlCoordinator.isActive
        } else if queued.target == left {
            direction = .reverse
            animated = queued.animated && !curlCoordinator.isActive
        } else {
            direction = .forward
            animated = false
        }
        transition(to: queued.target, direction: direction, animated: animated, notifySwiftUI: queued.notifySwiftUI)
        if curlCoordinator.isActive { refreshCurlSnapshots(resyncCurrent: true) }
        if !isTransitionBusy { consumePendingJump() }
    }

    private func turnPage(forward: Bool, originYRatio: Float? = nil) {
        onHideChrome()
        let pace = curlCoordinator.paceTracker.recordTap()
        // 基准页仅取当前在飞目标或当前页，绝不串联 queuedTurn.target 造成松手后多页连续拖尾。
        let baseAnchor = curlCoordinator.activeCurlTarget ?? currentAnchor
        let target = config.layout.target(from: baseAnchor, forward: forward)
        guard target != baseAnchor else { return }
        if let pager = curlCoordinator.pager {
            let duration = curlCoordinator.metalTurnDuration(for: pace, style: config.pageTurnStyle)
            let styleName = config.pageTurnStyle == .slide ? "slide" : "curl"
            if curlCoordinator.activeCurlTarget == nil,
               curlCoordinator.queuedTurn == nil,
               pager.canAnimateTurn(forward: forward),
               pager.animateTurn(forward: forward, duration: duration, originYRatio: originYRatio) {
                curlCoordinator.activeCurlTarget = target
                DiagnosticsLog.log(.comic, "comicTurn: \(styleName) animate forward=\(forward) dur=\(String(format: "%.3f", duration)) target=\(target)")
                return
            }
            // 上一次翻页动画仍在播放：按当前点击节奏无级加速在飞动画，且只覆盖保留最新 1 击。
            if curlCoordinator.activeCurlTarget != nil || pager.canAnimateTurn(forward: forward) || curlCoordinator.queuedTurn != nil {
                pager.accelerateActiveTurn(
                    targetDuration: pace.accelerateDuration,
                    handoffThreshold: MetalCurlPager.overlapHandoffThreshold(forPaceFactor: pace.factor)
                )
                curlCoordinator.queuedTurn = .init(target: target, animated: true, notifySwiftUI: true, pace: pace)
                DiagnosticsLog.log(.comic, "comicTurn: \(styleName) queued forward=\(forward) pace=\(String(format: "%.2f", pace.factor)) target=\(target)")
                return
            }
            DiagnosticsLog.log(.comic, "comicTurn: fallback-no-anim forward=\(forward) target=\(target)")
            pager.reset()
            transition(to: target, direction: .forward, animated: false, notifySwiftUI: true)
            refreshCurlSnapshots(resyncCurrent: true)
            return
        }
        let direction: UIPageViewController.NavigationDirection
        if config.rtl {
            direction = forward ? .reverse : .forward
        } else {
            direction = forward ? .forward : .reverse
        }
        if isProgrammaticTransition {
            // 动画进行中：单调加速在飞滑页并只保留最新 1 击，松手即停。
            accelerateActiveSlideTransition(targetDuration: pace.accelerateDuration)
            curlCoordinator.queuedTurn = .init(target: target, animated: config.animatePageTurn, notifySwiftUI: true, pace: pace)
            DiagnosticsLog.log(.comic, "comicTurn: slide queued forward=\(forward) pace=\(String(format: "%.2f", pace.factor)) target=\(target)")
            return
        }
        DiagnosticsLog.log(.comic, "comicTurn: slide forward=\(forward) animated=\(config.animatePageTurn) dur=\(String(format: "%.3f", pace.slideDuration)) target=\(target)")
        transition(to: target, direction: direction, animated: config.animatePageTurn, notifySwiftUI: true)
    }

    // MARK: - 漫画 Metal 卷页 / 推叠滑页引擎协同（委托给 ComicCurlCoordinator）

    private func syncCurlPager() {
        curlCoordinator.syncPager(
            in: self,
            internalScrollView: internalScrollView,
            config: config,
            traitCollection: traitCollection,
            canBeginDrag: { [weak self] in
                self?.currentSpreadController?.isZoomed != true
            },
            onCommitTurn: { [weak self] forward in
                guard let self, let activePager = self.curlCoordinator.pager else { return }
                self.curlCoordinator.activeCurlTarget = nil
                self.onHideChrome()
                let target = self.config.layout.target(from: self.currentAnchor, forward: forward)
                guard target != self.currentAnchor else {
                    activePager.setMaskingLiveView(false)
                    activePager.reset()
                    return
                }
                activePager.setMaskingLiveView(true)
                activePager.rotate(forward: forward)
                self.transition(to: target, direction: .forward, animated: false, notifySwiftUI: true, clearQueuedTurn: false)
                self.refreshCurlSnapshots(resyncCurrent: false, releaseMaskWhenReady: true)
                self.consumePendingJump()
            },
            onTap: { [weak self] point in
                self?.handleTapLocation(point)
            },
            onFallbackSwipe: { [weak self] forward in
                self?.turnPage(forward: forward)
            },
            onTurnInterrupted: { [weak self] in
                self?.handleCurlTurnInterrupted()
            },
            onInstalled: { [weak self] in
                self?.refreshCurlSnapshots(resyncCurrent: true)
            }
        )
    }

    private func handleCurlTurnInterrupted() {
        if curlCoordinator.queuedTurn == nil {
            consumePendingJump()
        }
    }

    private func refreshCurlSnapshots(resyncCurrent: Bool, releaseMaskWhenReady: Bool = false) {
        let scale = view.window?.screen.scale ?? UIScreen.main.scale
        curlCoordinator.refreshSnapshots(
            source: source,
            config: config,
            currentAnchor: currentAnchor,
            nextAnchor: nextAnchor(from: currentAnchor),
            prevAnchor: prevAnchor(from: currentAnchor),
            viewport: view.bounds.size,
            scale: scale,
            traitCollection: traitCollection,
            resyncCurrent: resyncCurrent,
            releaseMaskWhenReady: releaseMaskWhenReady,
            onDrainQueuedTurn: { [weak self] in
                self?.drainQueuedTurn()
            }
        )
    }

    // MARK: - UIPageViewControllerDataSource

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        guard let current = viewController as? ComicSpreadPageViewController else { return nil }
        let target = config.rtl ? nextAnchor(from: current.anchor) : prevAnchor(from: current.anchor)
        guard let target else { return nil }
        return makeSpreadController(anchor: target)
    }

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        guard let current = viewController as? ComicSpreadPageViewController else { return nil }
        let target = config.rtl ? prevAnchor(from: current.anchor) : nextAnchor(from: current.anchor)
        guard let target else { return nil }
        return makeSpreadController(anchor: target)
    }

    // MARK: - UIPageViewControllerDelegate

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        willTransitionTo pendingViewControllers: [UIViewController]
    ) {
        curlCoordinator.queuedTurn = nil
        onHideChrome()
        if let pending = pendingViewControllers.first as? ComicSpreadPageViewController {
            prefetchNeighbors(around: pending.anchor)
        }
    }

    public func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        isProgrammaticTransition = false
        curlCoordinator.queuedTurn = nil
        guard let visible = currentSpreadController else { return }
        if completed {
            for prev in previousViewControllers {
                (prev as? ComicSpreadPageViewController)?.resetZoom()
            }
        }
        if visible.anchor != currentAnchor {
            currentAnchor = visible.anchor
            onPageChanged(visible.anchor)
        }
        prefetchNeighbors(around: visible.anchor)
        consumePendingJump()
    }

    // MARK: - 手势处理

    @objc private func handleInternalPan(_ recognizer: UIPanGestureRecognizer) {
        if recognizer.state == .began {
            onHideChrome()
        } else if recognizer.state == .changed {
            let t = recognizer.translation(in: view)
            if hypot(t.x, t.y) > 6 {
                onHideChrome()
            }
        }
    }

    @objc private func handleSingleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        handleTapLocation(recognizer.location(in: view))
    }

    private func handleTapLocation(_ location: CGPoint) {
        if currentSpreadController?.isZoomed == true {
            onToggleChrome()
            return
        }
        let originYRatio: Float? = view.bounds.height > 0
            ? Float(min(max(location.y / view.bounds.height, 0.15), 0.85))
            : nil
        switch resolvedTapAction(at: location) {
        case .previousPage:
            turnPage(forward: false, originYRatio: originYRatio)
        case .nextPage:
            turnPage(forward: true, originYRatio: originYRatio)
        case .toggleMenu:
            onToggleChrome()
        case .none:
            break
        }
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
        guard recognizer.state == .ended, config.canZoom, config.doubleTapZoomEnabled,
              let current = currentSpreadController else { return }
        onHideChrome()
        let point = recognizer.location(in: current.view)
        current.toggleZoom(at: point, targetScale: config.doubleZoom)
    }

    private func resolvedTapAction(at location: CGPoint) -> ReaderTapAction {
        let size = view.bounds.size
        if config.tapZones.preset == .custom {
            return config.tapZones.action(at: location, in: size)
        }
        let width = max(size.width, 1)
        let edgeWidth = width * CGFloat(min(max(config.edgeRatio, 0.15), 0.45))
        if location.x < edgeWidth {
            return config.rtl ? .nextPage : .previousPage
        }
        if location.x > width - edgeWidth {
            return config.rtl ? .previousPage : .nextPage
        }
        return .toggleMenu
    }

    // MARK: - UIGestureRecognizerDelegate

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === singleTapGesture {
            // Metal 卷页覆盖层自带点击手势：其覆盖区域内的单击交给 pager.onTap 统一处理，避免双层触发。
            if let pager = curlCoordinator.pager, let touched = touch.view,
               touched === pager.hostController.view || touched.isDescendant(of: pager.hostController.view) {
                return false
            }
            return true
        }
        if gestureRecognizer === doubleTapGesture {
            guard config.canZoom, config.doubleTapZoomEnabled else { return false }
            if currentSpreadController?.isZoomed == true { return true }
            let location = touch.location(in: view)
            return resolvedTapAction(at: location) == .toggleMenu
        }
        return true
    }

    /// 仅当页面处于放大态时才让单指单击等待双击（双击用于缩回）；未放大态单击立即响应翻页或菜单。
    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === singleTapGesture, otherGestureRecognizer === doubleTapGesture else {
            return false
        }
        return currentSpreadController?.isZoomed == true
    }

    // MARK: - 预取

    private func prefetchNeighbors(around anchor: Int) {
        let count = config.layout.count
        guard count > 0 else { return }
        let viewport = view.bounds.size
        guard viewport.width > 0, viewport.height > 0 else { return }
        let displayScale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3

        var indices = config.layout.pages(at: anchor)
        if let prev = prevAnchor(from: anchor) {
            indices.append(contentsOf: config.layout.pages(at: prev))
        }
        if let next = nextAnchor(from: anchor) {
            indices.append(contentsOf: config.layout.pages(at: next))
        }
        for index in Set(indices) where index >= 0 && index < count {
            let target = ComicPagedSizing.targetPixelSize(
                for: index,
                viewport: viewport,
                isDouble: config.layout.pages(at: index).count > 1,
                fit: config.fit,
                displayScale: displayScale,
                source: source
            )
            source.prefetch(indices: [index], targetSize: target, options: config.renderOptions)
        }
    }
}

/// 单个分页槽位控制器：单页采用原生 `UIScrollView` 实现 Apple Photos 级围绕焦点缩放、惯性拖动与适配滚动；
/// 双页对开按 LTR/RTL 并排展示两页。
public final class ComicSpreadPageViewController: UIViewController, UIScrollViewDelegate {
    public let anchor: Int
    private let source: ComicPageSource
    private var config: ComicPagerConfig
    private weak var highRefresh: HighRefreshManager?
    private let onHideChrome: () -> Void
    private var zoomHighRefreshLease: HighRefreshManager.Lease?
    private var panHighRefreshLease: HighRefreshManager.Lease?

    private let scrollView = UIScrollView()
    private let singleImageView = UIImageView()
    private let doubleStackView = UIStackView()
    private var doubleImageViews: [UIImageView] = []
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let errorImageView = UIImageView(image: UIImage(systemName: "photo"))

    private var loadTask: Task<Void, Never>?
    private var lastLayoutSize: CGSize = .zero
    private var loadedSingleImageSize: CGSize?

    public var isZoomed: Bool {
        scrollView.zoomScale > 1.01
    }

    public init(
        source: ComicPageSource,
        anchor: Int,
        config: ComicPagerConfig,
        highRefresh: HighRefreshManager? = nil,
        onHideChrome: @escaping () -> Void
    ) {
        self.source = source
        self.anchor = anchor
        self.config = config
        self.highRefresh = highRefresh
        self.onHideChrome = onHideChrome
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        scrollView.delegate = self
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        if #available(iOS 26.0, *) {
            scrollView.topEdgeEffect.isHidden = true
            scrollView.bottomEdgeEffect.isHidden = true
        }
        scrollView.bouncesZoom = true
        scrollView.alwaysBounceHorizontal = false
        scrollView.alwaysBounceVertical = false
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = config.canZoom ? 4.0 : 1.0
        scrollView.backgroundColor = .clear
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(scrollView)

        if config.layout.double {
            setupDoublePageViews()
        } else {
            setupSinglePageView()
        }

        spinner.hidesWhenStopped = true
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)

        errorImageView.contentMode = .scaleAspectFit
        errorImageView.isHidden = true
        errorImageView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(errorImageView)

        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorImageView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            errorImageView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorImageView.widthAnchor.constraint(equalToConstant: 44),
            errorImageView.heightAnchor.constraint(equalToConstant: 44)
        ])

        applyAppearance()
    }

    public override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let boundsSize = view.bounds.size
        guard boundsSize.width > 0, boundsSize.height > 0 else { return }
        if boundsSize != lastLayoutSize {
            lastLayoutSize = boundsSize
            layoutContent(resetZoomScale: true)
            loadImages()
        } else {
            centerScrollContent()
        }
    }

    public func apply(config newConfig: ComicPagerConfig) {
        let needsReload = config.fit != newConfig.fit || config.renderOptions != newConfig.renderOptions
        let fitChanged = config.fit != newConfig.fit
        config = newConfig
        scrollView.maximumZoomScale = config.canZoom ? 4.0 : 1.0
        applyAppearance()
        if fitChanged {
            layoutContent(resetZoomScale: true)
        }
        if needsReload {
            loadImages()
        }
    }

    public func resetZoom() {
        guard scrollView.zoomScale != 1.0 else { return }
        scrollView.setZoomScale(1.0, animated: false)
        centerScrollContent()
    }

    /// 原生围绕点击坐标双击缩放，再双击平滑还原至 1x。
    public func toggleZoom(at pointInView: CGPoint, targetScale: CGFloat) {
        guard config.canZoom else { return }
        if scrollView.zoomScale > 1.01 {
            scrollView.setZoomScale(1.0, animated: true)
            return
        }
        let scale = min(max(targetScale, 1.5), scrollView.maximumZoomScale)
        let pointInImage = view.convert(pointInView, to: singleImageView)
        let width = scrollView.bounds.width / scale
        let height = scrollView.bounds.height / scale
        let rect = CGRect(
            x: pointInImage.x - width * 0.5,
            y: pointInImage.y - height * 0.5,
            width: width,
            height: height
        )
        scrollView.zoom(to: rect, animated: true)
    }

    /// 提取当前页或当前对开在全局窗口坐标系中的精确画面与显示矩形（剔除上下留白边）。
    public func captureHeroPage(
        preferredPage: Int,
        afterUpdates: Bool,
        inHost hostView: UIView
    ) -> ComicHeroCapture? {
        if afterUpdates {
            view.layoutIfNeeded()
        }
        let hostRectInWindow = hostView.convert(hostView.bounds, to: nil)
        guard hostRectInWindow.width > 1, hostRectInWindow.height > 1 else { return nil }

        if config.layout.double {
            let pages = config.layout.pages(at: anchor)
            guard !pages.isEmpty else { return nil }

            let slotRects: [(page: Int, imageView: UIImageView, rectInWindow: CGRect, image: UIImage?)] = pages.enumerated().compactMap { slot, page in
                guard slot < doubleImageViews.count else { return nil }
                let imageView = doubleImageViews[slot]
                let img = imageView.image ?? source.cachedThumbnail(at: page)
                let size = img?.size ?? source.pageSize(at: page)
                let fittedLocal = ComicHeroGeometry.aspectFitRect(imageSize: size, in: imageView.bounds)
                let rectInWindow = imageView.convert(fittedLocal, to: nil)
                guard rectInWindow.width > 1, rectInWindow.height > 1 else { return nil }
                return (page, imageView, rectInWindow, img)
            }

            guard !slotRects.isEmpty else { return nil }

            if slotRects.count == 1, let single = slotRects.first {
                guard let image = single.image ?? renderRegion(of: hostView, windowRect: single.rectInWindow, afterUpdates: afterUpdates) else {
                    return nil
                }
                return ComicHeroCapture(
                    image: image,
                    windowFrame: single.rectInWindow,
                    matchedPages: [single.page],
                    cropAlignment: .center
                )
            }

            let unionRect = slotRects.reduce(CGRect.null) { $0.union($1.rectInWindow) }
            let primarySlot = slotRects.first(where: { $0.page == preferredPage }) ?? slotRects[0]
            let fallback: ComicHeroCapture.SinglePageFallback? = primarySlot.image.map {
                ComicHeroCapture.SinglePageFallback(
                    page: primarySlot.page,
                    image: $0,
                    windowFrame: primarySlot.rectInWindow
                )
            }

            if !unionRect.isNull,
               unionRect.width > 1,
               unionRect.height > 1,
               let spreadImage = renderRegion(of: hostView, windowRect: unionRect, afterUpdates: afterUpdates) {
                return ComicHeroCapture(
                    image: spreadImage,
                    windowFrame: unionRect,
                    matchedPages: slotRects.map(\.page),
                    cropAlignment: .center,
                    singlePageFallback: fallback
                )
            }

            if let fallback {
                return ComicHeroCapture(
                    image: fallback.image,
                    windowFrame: fallback.windowFrame,
                    matchedPages: [fallback.page],
                    cropAlignment: .center
                )
            }
            return nil
        }

        let displayScale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        let target = ComicPagedSizing.targetPixelSize(
            for: anchor,
            viewport: view.bounds.size,
            isDouble: false,
            fit: config.fit,
            displayScale: displayScale,
            source: source
        )
        let resolvedImage = singleImageView.image
            ?? source.cachedImage(at: anchor, targetSize: target, options: config.renderOptions)
            ?? source.cachedThumbnail(at: anchor)
        let aspectSize = resolvedImage?.size ?? source.pageSize(at: anchor)
        let fittedLocal = ComicHeroGeometry.aspectFitRect(imageSize: aspectSize, in: singleImageView.bounds)
        let rawRectInWindow = singleImageView.convert(fittedLocal, to: nil)
        guard rawRectInWindow.width > 1, rawRectInWindow.height > 1 else { return nil }

        // 放大态或适宽/适高超出视口时，直接截取屏幕内可见画幅，确保起飞瞬间与画面零跳变。
        if scrollView.zoomScale > 1.01
            || rawRectInWindow.width > hostRectInWindow.width + 2
            || rawRectInWindow.height > hostRectInWindow.height + 2 {
            let visibleRect = rawRectInWindow.intersection(hostRectInWindow)
            if visibleRect.width > 1,
               visibleRect.height > 1,
               let clippedImage = renderRegion(of: hostView, windowRect: visibleRect, afterUpdates: afterUpdates) {
                return ComicHeroCapture(
                    image: clippedImage,
                    windowFrame: visibleRect,
                    matchedPages: [anchor],
                    cropAlignment: .center
                )
            }
        }

        if let resolvedImage {
            return ComicHeroCapture(
                image: resolvedImage,
                windowFrame: rawRectInWindow,
                matchedPages: [anchor],
                cropAlignment: .center
            )
        }
        if let rendered = renderRegion(of: hostView, windowRect: rawRectInWindow, afterUpdates: afterUpdates) {
            return ComicHeroCapture(
                image: rendered,
                windowFrame: rawRectInWindow,
                matchedPages: [anchor],
                cropAlignment: .center
            )
        }
        return nil
    }

    private func renderRegion(of hostView: UIView, windowRect: CGRect, afterUpdates: Bool) -> UIImage? {
        let localRect = hostView.convert(windowRect, from: nil)
        guard localRect.width > 1, localRect.height > 1 else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = hostView.traitCollection.displayScale > 0 ? hostView.traitCollection.displayScale : 2
        let renderer = UIGraphicsImageRenderer(size: localRect.size, format: format)
        return renderer.image { context in
            context.cgContext.translateBy(x: -localRect.minX, y: -localRect.minY)
            hostView.drawHierarchy(in: hostView.bounds, afterScreenUpdates: afterUpdates)
        }
    }

    // MARK: - 布局

    private func setupSinglePageView() {
        singleImageView.contentMode = .scaleAspectFit
        singleImageView.clipsToBounds = true
        singleImageView.backgroundColor = .clear
        scrollView.addSubview(singleImageView)
    }

    private func setupDoublePageViews() {
        doubleStackView.axis = .horizontal
        doubleStackView.alignment = .fill
        doubleStackView.distribution = .fillEqually
        doubleStackView.spacing = 2
        doubleStackView.semanticContentAttribute = config.rtl ? .forceRightToLeft : .forceLeftToRight
        scrollView.addSubview(doubleStackView)

        let pages = config.layout.pages(at: anchor)
        doubleImageViews = pages.map { _ in
            let imageView = UIImageView()
            imageView.contentMode = .scaleAspectFit
            imageView.clipsToBounds = true
            imageView.backgroundColor = .clear
            doubleStackView.addArrangedSubview(imageView)
            return imageView
        }
    }

    private func applyAppearance() {
        spinner.color = .secondaryLabel
        errorImageView.tintColor = .secondaryLabel
    }

    private func layoutContent(resetZoomScale: Bool) {
        let boundsSize = scrollView.bounds.size
        guard boundsSize.width > 0, boundsSize.height > 0 else { return }
        if resetZoomScale {
            scrollView.zoomScale = 1.0
        }
        if config.layout.double {
            doubleStackView.frame = CGRect(origin: .zero, size: boundsSize)
            scrollView.contentSize = boundsSize
            scrollView.contentInset = .zero
            return
        }
        let baseSize = ComicPagedSizing.baseContentSize(
            for: anchor,
            viewport: boundsSize,
            fit: config.fit,
            source: source,
            imageSize: loadedSingleImageSize
        )
        singleImageView.frame = CGRect(origin: .zero, size: baseSize)
        scrollView.contentSize = baseSize
        centerScrollContent()
        if config.fit == "适宽" {
            scrollView.contentOffset = CGPoint(x: -scrollView.contentInset.left, y: -scrollView.contentInset.top)
        } else if config.fit == "适高" {
            let initialX: CGFloat = config.rtl
                ? max(-scrollView.contentInset.left, baseSize.width - boundsSize.width)
                : -scrollView.contentInset.left
            scrollView.contentOffset = CGPoint(x: initialX, y: -scrollView.contentInset.top)
        }
    }

    private func centerScrollContent() {
        guard !config.layout.double else { return }
        let boundsSize = scrollView.bounds.size
        let contentSize = scrollView.contentSize
        let insetX = max(0, (boundsSize.width - contentSize.width) * 0.5)
        let insetY = max(0, (boundsSize.height - contentSize.height) * 0.5)
        scrollView.contentInset = UIEdgeInsets(top: insetY, left: insetX, bottom: insetY, right: insetX)
    }

    // MARK: - UIScrollViewDelegate

    public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        config.canZoom ? singleImageView : nil
    }

    public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        onHideChrome()
        if isZoomed && panHighRefreshLease == nil {
            panHighRefreshLease = highRefresh?.acquire(reason: .comicZoom)
        }
    }

    public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            panHighRefreshLease?.release()
            panHighRefreshLease = nil
        }
    }

    public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        panHighRefreshLease?.release()
        panHighRefreshLease = nil
    }

    public func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        onHideChrome()
        if zoomHighRefreshLease == nil {
            zoomHighRefreshLease = highRefresh?.acquire(reason: .comicZoom)
        }
    }

    public func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        zoomHighRefreshLease?.release()
        zoomHighRefreshLease = nil
    }

    public func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerScrollContent()
        panHighRefreshLease?.renew()
        zoomHighRefreshLease?.renew()
    }

    // MARK: - 同步缓存命中 + 异步解码

    private func loadImages() {
        loadTask?.cancel()
        let viewport = view.bounds.size
        guard viewport.width > 0, viewport.height > 0 else { return }
        let displayScale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        let options = config.renderOptions
        let pages = config.layout.pages(at: anchor)

        if config.layout.double {
            var missing: [(slot: Int, index: Int, target: CGSize)] = []
            let isDoubleSpread = pages.count > 1
            for (slot, index) in pages.enumerated() where slot < doubleImageViews.count {
                let target = ComicPagedSizing.targetPixelSize(
                    for: index,
                    viewport: viewport,
                    isDouble: isDoubleSpread,
                    fit: config.fit,
                    displayScale: displayScale,
                    source: source
                )
                if let cached = source.cachedImage(at: index, targetSize: target, options: options) {
                    doubleImageViews[slot].image = cached
                } else {
                    if let thumb = source.cachedThumbnail(at: index) {
                        doubleImageViews[slot].image = thumb
                    }
                    missing.append((slot, index, target))
                }
            }
            if missing.isEmpty {
                spinner.stopAnimating()
                errorImageView.isHidden = true
                return
            }
            errorImageView.isHidden = true
            if doubleImageViews.contains(where: { $0.image == nil }) {
                spinner.startAnimating()
            } else {
                spinner.stopAnimating()
            }
            loadTask = Task { [weak self] in
                guard let self else { return }
                var anyLoaded = false
                for item in missing {
                    guard !Task.isCancelled else { return }
                    if let loaded = await source.image(at: item.index, targetSize: item.target, options: options) {
                        guard !Task.isCancelled else { return }
                        if item.slot < doubleImageViews.count {
                            doubleImageViews[item.slot].image = loaded
                            anyLoaded = true
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                spinner.stopAnimating()
                errorImageView.isHidden = anyLoaded || doubleImageViews.contains { $0.image != nil }
            }
            return
        }

        let target = ComicPagedSizing.targetPixelSize(
            for: anchor,
            viewport: viewport,
            isDouble: false,
            fit: config.fit,
            displayScale: displayScale,
            source: source
        )
        if let cached = source.cachedImage(at: anchor, targetSize: target, options: options) {
            applySingleImage(cached)
            return
        }
        errorImageView.isHidden = true
        if let thumb = source.cachedThumbnail(at: anchor) {
            applySingleImage(thumb)
        } else {
            spinner.startAnimating()
        }
        loadTask = Task { [weak self] in
            guard let self else { return }
            let loaded = await source.image(at: anchor, targetSize: target, options: options)
            guard !Task.isCancelled else { return }
            spinner.stopAnimating()
            if let loaded {
                applySingleImage(loaded)
            } else {
                errorImageView.isHidden = singleImageView.image != nil
            }
        }
    }

    private func applySingleImage(_ image: UIImage) {
        spinner.stopAnimating()
        errorImageView.isHidden = true
        singleImageView.image = image
        let imageSize = image.size
        let oldAspect = loadedSingleImageSize.flatMap { $0.height > 0 ? $0.width / $0.height : nil }
        let newAspect: CGFloat? = imageSize.height > 0 ? imageSize.width / imageSize.height : nil
        if loadedSingleImageSize != imageSize {
            loadedSingleImageSize = imageSize
            // 仅当占位图换成正式图后宽高比发生变化时才重排内容，同比例替换保持当前滚动/缩放偏移。
            if let oldAspect, let newAspect, abs(newAspect - oldAspect) <= 0.005 {
                // 保持原布局与滚动位置
            } else if scrollView.zoomScale <= 1.01 {
                layoutContent(resetZoomScale: false)
            }
        }
    }
}
