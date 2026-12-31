import SwiftUI
import UIKit

/// 漫画分页模式的尺寸与解码目标像素计算，确保页面渲染与预取命中同一缓存键。
enum ComicPagedSizing {
    static func baseContentSize(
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

    static func targetPixelSize(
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
struct ComicPagerConfig: Equatable {
    let layout: ComicSpread
    let rtl: Bool
    let fit: String
    let doubleTapZoomEnabled: Bool
    let doubleZoom: CGFloat
    let renderOptions: ComicPageRenderOptions
    let background: ComicBackground
    let pageTurnStyle: ComicPageTurnStyle
    let edgeRatio: Double
    let tapZones: ReaderTapZoneLayout

    var animatePageTurn: Bool { pageTurnStyle != .none }
    var usesCurl: Bool { pageTurnStyle == .curl }
    var usesMetalPager: Bool { pageTurnStyle == .curl || pageTurnStyle == .slide }
    var canZoom: Bool { !layout.double }
}

/// 原生 UIKit `UIPageViewController(.scroll)` 漫画分页视图：
/// 与小说阅读器及系统「照片」共享同一套硬件加速分页物理引擎、跟手惯性与原生 `UIScrollView` 缩放手感；
/// 翻页效果选「卷页」时无缝叠加自研 `MetalCurlPager`（空闲透传保留原生 1×–4× 缩放）。
struct ComicPagedRepresentable: UIViewControllerRepresentable {
    let source: ComicPageSource
    let pageIndex: Int
    let lastChangeAnimated: Bool
    let config: ComicPagerConfig
    let snapshotter: ComicCanvasSnapshotter
    var highRefresh: HighRefreshManager? = nil
    let onPageChanged: (Int) -> Void
    let onToggleChrome: () -> Void
    let onHideChrome: () -> Void

    func makeUIViewController(context: Context) -> ComicPagerHostController {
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

    func updateUIViewController(_ controller: ComicPagerHostController, context: Context) {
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
}

/// 托管 `UIPageViewController(transitionStyle: .scroll)` 与可选 `MetalCurlPager` 的宿主控制器：
/// 处理 LTR/RTL 数据源、0ms 翻页热区点击、中心区/放大态双击缩放、滑页自动收起工具栏与邻居预取。
final class ComicPagerHostController: UIViewController,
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
    private var curlPager: MetalCurlPager?
    private var curlSnapshotTask: Task<Void, Never>?
    private var curlSyncToken = 0
    private var singleTapGesture: UITapGestureRecognizer!
    private var doubleTapGesture: UITapGestureRecognizer!
    private var isProgrammaticTransition = false
    /// 动画翻页进行中收到的「最新 1 次」待翻目标：等当前动画加速收尾后即刻执行，
    /// 绝不无限叠加多页，确保松手即停。
    private var queuedTurn: (target: Int, animated: Bool, notifySwiftUI: Bool, pace: PageTurnPaceTracker.Pace)?
    private var activeCurlTarget: Int?
    private var paceTracker = PageTurnPaceTracker()
    private var slideAnimator: UIViewPropertyAnimator?
    private weak var slideOverlay: UIView?
    private var activeSlideTargetX: CGFloat = 0
    private var lastViewportSize: CGSize = .zero
    private weak var highRefresh: HighRefreshManager?

    init(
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
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        curlSnapshotTask?.cancel()
    }

    override func viewDidLoad() {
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
        // 仅在启用双击放大且命中中央区域或已放大状态时等待双击；关闭双击放大或翻页热区均 0ms 响应。
        singleTapGesture.require(toFail: doubleTapGesture)
        view.addGestureRecognizer(singleTapGesture)

        if config.layout.count > 0 {
            let initialVC = makeSpreadController(anchor: currentAnchor)
            pageViewController.setViewControllers([initialVC], direction: .forward, animated: false)
            prefetchNeighbors(around: currentAnchor)
        }
        syncCurlPager()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let currentSize = view.bounds.size
        guard currentSize.width > 0, currentSize.height > 0, currentSize != lastViewportSize else { return }
        lastViewportSize = currentSize
        prefetchNeighbors(around: currentAnchor)
        if curlPager != nil {
            refreshCurlSnapshots(resyncCurrent: true)
        }
    }

    // MARK: - 来自 SwiftUI 的同步更新

    func update(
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

        if curlModeChanged {
            syncCurlPager()
        } else if let pager = curlPager {
            pager.isRTL = newConfig.rtl
            pager.canvasColor = newConfig.background.uiColor.resolvedColor(with: traitCollection)
        }

        if structuralChanged {
            currentAnchor = desiredAnchor
            isProgrammaticTransition = false
            queuedTurn = nil
            activeCurlTarget = nil
            curlPager?.reset()
            curlPager?.clearNeighbors()
            let vc = makeSpreadController(anchor: desiredAnchor)
            pageViewController.setViewControllers([vc], direction: .forward, animated: false)
            prefetchNeighbors(around: desiredAnchor)
            if curlPager != nil { refreshCurlSnapshots(resyncCurrent: true) }
            return
        }

        if visualChanged {
            currentSpreadController?.apply(config: newConfig)
            // 清空 UIPageViewController 预缓存的左右相邻 VC，让邻页重新应用新清晰度/适配方式/背景。
            pageViewController.dataSource = nil
            pageViewController.dataSource = self
            prefetchNeighbors(around: currentAnchor)
            if curlPager != nil {
                curlPager?.clearNeighbors()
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
            if shouldAnimate, let pager = curlPager {
                let forward = desiredAnchor == next
                let duration = metalTurnDuration(for: PageTurnPaceTracker.relaxedPace)
                if pager.canAnimateTurn(forward: forward),
                   pager.animateTurn(forward: forward, duration: duration, originYRatio: nil) {
                    activeCurlTarget = desiredAnchor
                    return
                }
            }
            if isProgrammaticTransition {
                // 动画进行中：排队等它结束，避免非动画替换截断进行中的翻页。
                queuedTurn = (target: desiredAnchor, animated: shouldAnimate, notifySwiftUI: false, pace: paceTracker.currentPace)
            } else {
                transition(to: desiredAnchor, direction: direction, animated: shouldAnimate && curlPager == nil, notifySwiftUI: false)
                if curlPager != nil { refreshCurlSnapshots(resyncCurrent: true) }
            }
        }
    }

    /// 退出目录页前同步切到目标页并刷新视图树，确保缩放返回快照直接包含目标页画面。
    func prepareForSnapshot(at page: Int) {
        guard config.layout.count > 0 else { return }
        queuedTurn = nil
        activeCurlTarget = nil
        paceTracker.reset()
        stopActiveSlideTransition()
        curlPager?.setMaskingLiveView(false)
        curlPager?.reset()
        let desiredAnchor = config.layout.pages(at: page).first ?? 0
        if desiredAnchor != currentAnchor {
            transition(to: desiredAnchor, direction: .forward, animated: false, notifySwiftUI: false)
            if curlPager != nil { refreshCurlSnapshots(resyncCurrent: true) }
        }
        view.layoutIfNeeded()
    }

    /// 精确采集当前阅读页（单页或双页对开）在屏幕全局坐标系中的真实显示区域与画面，排除上下留白边。
    func captureHeroPage(at page: Int, afterUpdates: Bool) -> ComicHeroCapture? {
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
            if curlPager == nil,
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

                let duration = paceTracker.currentPace.slideDuration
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
                animator.addCompletion { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.finishSlideOverlay(overlay, animator: animator)
                    }
                }
                isProgrammaticTransition = true
                slideAnimator = animator
                animator.startAnimation()
                return
            }

            isProgrammaticTransition = true
            pageViewController.setViewControllers([targetVC], direction: direction, animated: true) { [weak self] _ in
                guard let self else { return }
                self.isProgrammaticTransition = false
                if self.queuedTurn != nil {
                    // 延后到 completion 回调之外再执行，避免在回调里重入 setViewControllers。
                    DispatchQueue.main.async { [weak self] in
                        self?.drainQueuedTurn()
                    }
                }
            }
        } else {
            stopActiveSlideTransition()
            isProgrammaticTransition = false
            if clearQueuedTurn { queuedTurn = nil }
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
        if queuedTurn != nil {
            DispatchQueue.main.async { [weak self] in
                self?.drainQueuedTurn()
            }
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
        fastAnimator.addCompletion { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finishSlideOverlay(overlay, animator: fastAnimator)
            }
        }
        slideAnimator = fastAnimator
        fastAnimator.startAnimation()
    }

    private func stopActiveSlideTransition() {
        slideAnimator?.stopAnimation(true)
        slideAnimator = nil
        activeSlideTargetX = 0
        slideOverlay?.removeFromSuperview()
        slideOverlay = nil
    }

    /// 动画结束后执行待播的那最后 1 次翻页；目标已不再相邻时不做动画，绝不再续排多页拖尾。
    private func drainQueuedTurn() {
        guard let queued = queuedTurn else { return }
        queuedTurn = nil
        guard config.layout.count > 0, queued.target != currentAnchor else { return }
        let prev = prevAnchor(from: currentAnchor)
        let next = nextAnchor(from: currentAnchor)
        if let pager = curlPager, queued.animated {
            let forward = queued.target > currentAnchor
            let stepTarget = forward ? next : prev
            let duration = metalTurnDuration(for: queued.pace)
            if let stepTarget,
               pager.canAnimateTurn(forward: forward),
               pager.animateTurn(forward: forward, duration: duration, originYRatio: nil) {
                activeCurlTarget = stepTarget
                return
            }
        }
        let left = config.rtl ? next : prev
        let right = config.rtl ? prev : next
        let direction: UIPageViewController.NavigationDirection
        let animated: Bool
        if queued.target == right {
            direction = .forward
            animated = queued.animated && curlPager == nil
        } else if queued.target == left {
            direction = .reverse
            animated = queued.animated && curlPager == nil
        } else {
            direction = .forward
            animated = false
        }
        transition(to: queued.target, direction: direction, animated: animated, notifySwiftUI: queued.notifySwiftUI)
        if curlPager != nil { refreshCurlSnapshots(resyncCurrent: true) }
    }

    private func turnPage(forward: Bool, originYRatio: Float? = nil) {
        onHideChrome()
        let pace = paceTracker.recordTap()
        // 基准页仅取当前在飞目标或当前页，绝不串联 queuedTurn.target 造成松手后多页连续拖尾。
        let baseAnchor = activeCurlTarget ?? currentAnchor
        let target = config.layout.target(from: baseAnchor, forward: forward)
        guard target != baseAnchor else { return }
        if let pager = curlPager {
            let duration = metalTurnDuration(for: pace)
            let styleName = config.pageTurnStyle == .slide ? "slide" : "curl"
            if activeCurlTarget == nil,
               queuedTurn == nil,
               pager.canAnimateTurn(forward: forward),
               pager.animateTurn(forward: forward, duration: duration, originYRatio: originYRatio) {
                activeCurlTarget = target
                DiagnosticsLog.log(.comic, "comicTurn: \(styleName) animate forward=\(forward) dur=\(String(format: "%.3f", duration)) target=\(target)")
                return
            }
            // 上一次翻页动画仍在播放：按当前点击节奏无级加速在飞动画，且只覆盖保留最新 1 击。
            if activeCurlTarget != nil || pager.canAnimateTurn(forward: forward) || queuedTurn != nil {
                pager.accelerateActiveTurn(
                    targetDuration: pace.accelerateDuration,
                    handoffThreshold: MetalCurlPager.overlapHandoffThreshold(forPaceFactor: pace.factor)
                )
                queuedTurn = (target: target, animated: true, notifySwiftUI: true, pace: pace)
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
            queuedTurn = (target: target, animated: config.animatePageTurn, notifySwiftUI: true, pace: pace)
            DiagnosticsLog.log(.comic, "comicTurn: slide queued forward=\(forward) pace=\(String(format: "%.2f", pace.factor)) target=\(target)")
            return
        }
        DiagnosticsLog.log(.comic, "comicTurn: slide forward=\(forward) animated=\(config.animatePageTurn) dur=\(String(format: "%.3f", pace.slideDuration)) target=\(target)")
        transition(to: target, direction: direction, animated: config.animatePageTurn, notifySwiftUI: true)
    }

    // MARK: - 漫画 Metal 卷页 / 推叠滑页引擎协同

    private func metalTurnDuration(for pace: PageTurnPaceTracker.Pace) -> Double {
        config.pageTurnStyle == .slide ? pace.slideDuration : pace.curlDuration
    }

    private func syncCurlPager() {
        let shouldEnable = config.usesMetalPager && !UIAccessibility.isReduceMotionEnabled
        let mode: MetalCurlPager.TransitionMode = config.pageTurnStyle == .slide ? .slide : .curl
        internalScrollView?.isScrollEnabled = !shouldEnable
        if !shouldEnable {
            guard let pager = curlPager else { return }
            curlSyncToken += 1
            curlSnapshotTask?.cancel()
            curlSnapshotTask = nil
            activeCurlTarget = nil
            pager.setMaskingLiveView(false)
            pager.attachGestureHost(nil)
            pager.reset()
            pager.hostController.willMove(toParent: nil)
            pager.hostController.view.removeFromSuperview()
            pager.hostController.removeFromParent()
            curlPager = nil
            return
        }
        if let pager = curlPager {
            pager.transitionMode = mode
            pager.isRTL = config.rtl
            let resolvedBG = config.background.uiColor.resolvedColor(with: traitCollection)
            pager.themePaperColor = resolvedBG
            pager.canvasColor = resolvedBG
            return
        }
        guard let pager = MetalCurlPager.make() else {
            internalScrollView?.isScrollEnabled = true
            return
        }
        pager.transitionMode = mode
        pager.isRTL = config.rtl
        let resolvedBG = config.background.uiColor.resolvedColor(with: traitCollection)
        pager.themePaperColor = resolvedBG
        pager.canvasColor = resolvedBG
        pager.canBeginDrag = { [weak self] in
            self?.currentSpreadController?.isZoomed != true
        }
        pager.onCommitTurn = { [weak self] forward in
            guard let self, let activePager = self.curlPager else { return }
            self.activeCurlTarget = nil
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
        }
        pager.onTurnInterrupted = { [weak self] in
            self?.activeCurlTarget = nil
        }
        pager.onTap = { [weak self] point in
            self?.handleTapLocation(point)
        }
        pager.onFallbackSwipe = { [weak self] forward in
            self?.turnPage(forward: forward)
        }
        addChild(pager.hostController)
        pager.hostController.view.frame = view.bounds
        pager.hostController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(pager.hostController.view)
        pager.hostController.didMove(toParent: self)
        pager.attachGestureHost(view)
        curlPager = pager
        refreshCurlSnapshots(resyncCurrent: true)
    }

    private func refreshCurlSnapshots(resyncCurrent: Bool, releaseMaskWhenReady: Bool = false) {
        guard let pager = curlPager, config.layout.count > 0 else { return }
        let viewport = view.bounds.size
        guard viewport.width > 1, viewport.height > 1 else {
            if releaseMaskWhenReady { pager.setMaskingLiveView(false) }
            return
        }
        let needCurrent = resyncCurrent || pager.needsCurrent
        let needNext = resyncCurrent || pager.needsNext
        let needPrev = resyncCurrent || pager.needsPrevious
        guard needCurrent || needNext || needPrev else {
            if releaseMaskWhenReady { pager.setMaskingLiveView(false) }
            if queuedTurn != nil { drainQueuedTurn() }
            return
        }

        curlSyncToken += 1
        let token = curlSyncToken
        curlSnapshotTask?.cancel()
        let anchor = currentAnchor
        let next = nextAnchor(from: anchor)
        let prev = prevAnchor(from: anchor)
        let snapshotConfig = config
        let scale = view.window?.screen.scale ?? UIScreen.main.scale
        let traits = traitCollection
        let metalDevice = pager.metalDevice
        let commandQueue = pager.metalCommandQueue
        let executionGuard = pager.executionGuard

        curlSnapshotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if releaseMaskWhenReady, self.curlSyncToken == token {
                    self.curlPager?.setMaskingLiveView(false)
                }
            }
            if needCurrent {
                let currentView = await ComicCurlSnapshotComposer.composeView(
                    forAnchor: anchor,
                    source: self.source,
                    config: snapshotConfig,
                    viewport: viewport,
                    displayScale: scale,
                    traitCollection: traits,
                    metalDevice: metalDevice,
                    commandQueue: commandQueue,
                    executionGuard: executionGuard
                )
                guard self.curlSyncToken == token, let activePager = self.curlPager else { return }
                activePager.setCurrent(view: currentView)
            }
            if releaseMaskWhenReady, self.curlSyncToken == token {
                // 目标页底层 VC 已就位，先释放遮罩还原原生缩放交互，再在后台补齐相邻页纹理。
                self.curlPager?.setMaskingLiveView(false)
            }
            if needNext {
                let nextView: UIView?
                if let next {
                    nextView = await ComicCurlSnapshotComposer.composeView(
                        forAnchor: next,
                        source: self.source,
                        config: snapshotConfig,
                        viewport: viewport,
                        displayScale: scale,
                        traitCollection: traits,
                        metalDevice: metalDevice,
                        commandQueue: commandQueue,
                        executionGuard: executionGuard
                    )
                } else {
                    nextView = nil
                }
                guard self.curlSyncToken == token, let activePager = self.curlPager else { return }
                activePager.setNext(nextView)
            }
            if needPrev {
                let prevView: UIView?
                if let prev {
                    prevView = await ComicCurlSnapshotComposer.composeView(
                        forAnchor: prev,
                        source: self.source,
                        config: snapshotConfig,
                        viewport: viewport,
                        displayScale: scale,
                        traitCollection: traits,
                        metalDevice: metalDevice,
                        commandQueue: commandQueue,
                        executionGuard: executionGuard
                    )
                } else {
                    prevView = nil
                }
                guard self.curlSyncToken == token, let activePager = self.curlPager else { return }
                activePager.setPrevious(prevView)
            }
            if self.curlSyncToken == token, self.queuedTurn != nil {
                self.drainQueuedTurn()
            }
        }
    }

    // MARK: - UIPageViewControllerDataSource

    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerBefore viewController: UIViewController
    ) -> UIViewController? {
        guard let current = viewController as? ComicSpreadPageViewController else { return nil }
        let target = config.rtl ? nextAnchor(from: current.anchor) : prevAnchor(from: current.anchor)
        guard let target else { return nil }
        return makeSpreadController(anchor: target)
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        viewControllerAfter viewController: UIViewController
    ) -> UIViewController? {
        guard let current = viewController as? ComicSpreadPageViewController else { return nil }
        let target = config.rtl ? prevAnchor(from: current.anchor) : nextAnchor(from: current.anchor)
        guard let target else { return nil }
        return makeSpreadController(anchor: target)
    }

    // MARK: - UIPageViewControllerDelegate

    func pageViewController(
        _ pageViewController: UIPageViewController,
        willTransitionTo pendingViewControllers: [UIViewController]
    ) {
        queuedTurn = nil
        onHideChrome()
        if let pending = pendingViewControllers.first as? ComicSpreadPageViewController {
            prefetchNeighbors(around: pending.anchor)
        }
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        isProgrammaticTransition = false
        queuedTurn = nil
        guard completed, let visible = currentSpreadController else { return }
        for prev in previousViewControllers {
            (prev as? ComicSpreadPageViewController)?.resetZoom()
        }
        if visible.anchor != currentAnchor {
            currentAnchor = visible.anchor
            onPageChanged(visible.anchor)
        }
        prefetchNeighbors(around: visible.anchor)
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

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if gestureRecognizer === doubleTapGesture {
            guard config.canZoom, config.doubleTapZoomEnabled else { return false }
            if currentSpreadController?.isZoomed == true { return true }
            let location = touch.location(in: view)
            return resolvedTapAction(at: location) == .toggleMenu
        }
        return true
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
            if let nextNext = nextAnchor(from: next) {
                indices.append(contentsOf: config.layout.pages(at: nextNext))
            }
        }
        for index in Set(indices) where index >= 0 && index < count {
            let target = ComicPagedSizing.targetPixelSize(
                for: index,
                viewport: viewport,
                isDouble: config.layout.double,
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
final class ComicSpreadPageViewController: UIViewController, UIScrollViewDelegate {
    let anchor: Int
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

    var isZoomed: Bool {
        scrollView.zoomScale > 1.01
    }

    init(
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
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
    }

    override func viewDidLoad() {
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

    override func viewDidLayoutSubviews() {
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

    func apply(config newConfig: ComicPagerConfig) {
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

    func resetZoom() {
        guard scrollView.zoomScale != 1.0 else { return }
        scrollView.setZoomScale(1.0, animated: false)
        centerScrollContent()
    }

    /// 原生围绕点击坐标双击缩放，再双击平滑还原至 1x。
    func toggleZoom(at pointInView: CGPoint, targetScale: CGFloat) {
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
    func captureHeroPage(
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

    func viewForZooming(in scrollView: UIScrollView) -> UIView? {
        config.canZoom ? singleImageView : nil
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        onHideChrome()
        if isZoomed && panHighRefreshLease == nil {
            panHighRefreshLease = highRefresh?.acquire(reason: .comicZoom)
        }
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        if !decelerate {
            panHighRefreshLease?.release()
            panHighRefreshLease = nil
        }
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        panHighRefreshLease?.release()
        panHighRefreshLease = nil
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        onHideChrome()
        if zoomHighRefreshLease == nil {
            zoomHighRefreshLease = highRefresh?.acquire(reason: .comicZoom)
        }
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        zoomHighRefreshLease?.release()
        zoomHighRefreshLease = nil
    }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        centerScrollContent()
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
            for (slot, index) in pages.enumerated() where slot < doubleImageViews.count {
                let target = ComicPagedSizing.targetPixelSize(
                    for: index,
                    viewport: viewport,
                    isDouble: true,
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
        if loadedSingleImageSize != imageSize {
            loadedSingleImageSize = imageSize
            if scrollView.zoomScale <= 1.01 {
                layoutContent(resetZoomScale: false)
            }
        }
    }
}
