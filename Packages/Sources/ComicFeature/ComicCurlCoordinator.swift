import UIKit
import InterLineCore
import CurlEngine

/// 漫画分页模式的 Metal 卷页 / 推叠滑页协同调度器（从 `ComicPagerHostController` 抽离）：
/// 独占管理 `MetalCurlPager` 生命周期、后台快照同步令牌与取消任务、单槽最新待播队列以及翻页节奏追踪器，
/// 让 `ComicPagerHostController` 专注 `UIPageViewController` 视图生命周期与交互转场。
@MainActor
final class ComicCurlCoordinator {
    struct QueuedTurn {
        let target: Int
        let animated: Bool
        let notifySwiftUI: Bool
        let pace: PageTurnPaceTracker.Pace

        init(
            target: Int,
            animated: Bool,
            notifySwiftUI: Bool,
            pace: PageTurnPaceTracker.Pace
        ) {
            self.target = target
            self.animated = animated
            self.notifySwiftUI = notifySwiftUI
            self.pace = pace
        }
    }

    private(set) var pager: MetalCurlPager?
    private var snapshotTask: Task<Void, Never>?
    private var drainQueuedTurnHandler: (() -> Void)?
    private var syncToken = 0
    /// 动画翻页进行中收到的「最新 1 次」待翻目标：等当前动画加速收尾后即刻执行，确保松手即停。
    var queuedTurn: QueuedTurn?
    var activeCurlTarget: Int?
    var paceTracker = PageTurnPaceTracker()

    init() {}

    deinit {
        snapshotTask?.cancel()
    }

    var isActive: Bool {
        pager != nil
    }

    func metalTurnDuration(for pace: PageTurnPaceTracker.Pace, style: ComicPageTurnStyle) -> Double {
        style == .slide ? pace.slideDuration : pace.curlDuration
    }

    func clearPendingAndResetPager(clearNeighbors: Bool = false) {
        queuedTurn = nil
        activeCurlTarget = nil
        paceTracker.reset()
        pager?.setMaskingLiveView(false)
        pager?.reset()
        if clearNeighbors {
            pager?.clearNeighbors()
        }
    }

    func cancelSnapshotTask() {
        syncToken += 1
        snapshotTask?.cancel()
        snapshotTask = nil
    }

    /// 同步安装、更新或卸载宿主控制器上的 `MetalCurlPager`。
    func syncPager(
        in host: UIViewController,
        internalScrollView: UIScrollView?,
        config: ComicPagerConfig,
        traitCollection: UITraitCollection,
        canBeginDrag: @escaping () -> Bool,
        onCommitTurn: @escaping (Bool) -> Void,
        onTap: @escaping (CGPoint) -> Void,
        onFallbackSwipe: @escaping (Bool) -> Void,
        onTurnInterrupted: @escaping () -> Void,
        onInstalled: () -> Void
    ) {
        let shouldEnable = config.usesMetalPager && !UIAccessibility.isReduceMotionEnabled
        let mode: MetalCurlPager.TransitionMode = config.pageTurnStyle == .slide ? .slide : .curl
        internalScrollView?.isScrollEnabled = !shouldEnable
        if !shouldEnable {
            guard let existing = pager else { return }
            cancelSnapshotTask()
            activeCurlTarget = nil
            existing.setMaskingLiveView(false)
            existing.attachGestureHost(nil)
            existing.reset()
            existing.hostController.willMove(toParent: nil)
            existing.hostController.view.removeFromSuperview()
            existing.hostController.removeFromParent()
            pager = nil
            return
        }
        let resolvedBG = config.background.uiColor.resolvedColor(with: traitCollection)
        if let existing = pager {
            existing.transitionMode = mode
            existing.isRTL = config.rtl
            existing.themePaperColor = resolvedBG
            existing.canvasColor = resolvedBG
            existing.hapticsEnabled = config.hapticsEnabled
            existing.highRefreshEnabled = config.highRefreshEnabled
            return
        }
        guard let created = MetalCurlPager.make() else {
            internalScrollView?.isScrollEnabled = true
            return
        }
        created.transitionMode = mode
        created.isRTL = config.rtl
        created.themePaperColor = resolvedBG
        created.canvasColor = resolvedBG
        created.hapticsEnabled = config.hapticsEnabled
        created.highRefreshEnabled = config.highRefreshEnabled
        created.canBeginDrag = canBeginDrag
        created.onCommitTurn = onCommitTurn
        created.onTurnInterrupted = { [weak self] in
            guard let self else { return }
            self.activeCurlTarget = nil
            onTurnInterrupted()
            if self.queuedTurn != nil {
                let handler = self.drainQueuedTurnHandler
                DispatchQueue.main.async {
                    handler?()
                }
            }
        }
        created.onTap = onTap
        created.onFallbackSwipe = onFallbackSwipe
        host.addChild(created.hostController)
        created.hostController.view.frame = host.view.bounds
        created.hostController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(created.hostController.view)
        created.hostController.didMove(toParent: host)
        created.attachGestureHost(host.view)
        pager = created
        onInstalled()
    }

    /// 异步合成并上传当前页 / 下一页 / 上一页的带 Mipmap GPU 纹理，完成后若存在排队翻页自动接力。
    func refreshSnapshots(
        source: ComicPageSource,
        config: ComicPagerConfig,
        currentAnchor: Int,
        nextAnchor: Int?,
        prevAnchor: Int?,
        viewport: CGSize,
        scale: CGFloat,
        traitCollection: UITraitCollection,
        resyncCurrent: Bool,
        releaseMaskWhenReady: Bool = false,
        onDrainQueuedTurn: @escaping () -> Void
    ) {
        guard let activePager = pager, config.layout.count > 0 else { return }
        drainQueuedTurnHandler = onDrainQueuedTurn
        guard viewport.width > 1, viewport.height > 1 else {
            if releaseMaskWhenReady { activePager.setMaskingLiveView(false) }
            return
        }
        let needCurrent = resyncCurrent || activePager.needsCurrent
        let needNext = resyncCurrent || activePager.needsNext
        let needPrev = resyncCurrent || activePager.needsPrevious
        guard needCurrent || needNext || needPrev else {
            if releaseMaskWhenReady { activePager.setMaskingLiveView(false) }
            if queuedTurn != nil { onDrainQueuedTurn() }
            return
        }

        syncToken += 1
        let token = syncToken
        snapshotTask?.cancel()
        let metalDevice = activePager.metalDevice
        let commandQueue = activePager.metalCommandQueue
        let executionGuard = activePager.executionGuard

        snapshotTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if releaseMaskWhenReady, self.syncToken == token {
                    self.pager?.setMaskingLiveView(false)
                }
            }
            if needCurrent {
                let currentView = await ComicCurlSnapshotComposer.composeView(
                    forAnchor: currentAnchor,
                    source: source,
                    config: config,
                    viewport: viewport,
                    displayScale: scale,
                    traitCollection: traitCollection,
                    metalDevice: metalDevice,
                    commandQueue: commandQueue,
                    executionGuard: executionGuard
                )
                guard self.syncToken == token, let currentPager = self.pager else { return }
                currentPager.setCurrent(view: currentView)
            }
            if releaseMaskWhenReady, self.syncToken == token {
                // 目标页底层 VC 已就位，先释放遮罩还原原生缩放交互，再在后台补齐相邻页纹理。
                self.pager?.setMaskingLiveView(false)
            }
            if needNext {
                let nextView: UIView?
                if let nextAnchor {
                    nextView = await ComicCurlSnapshotComposer.composeView(
                        forAnchor: nextAnchor,
                        source: source,
                        config: config,
                        viewport: viewport,
                        displayScale: scale,
                        traitCollection: traitCollection,
                        metalDevice: metalDevice,
                        commandQueue: commandQueue,
                        executionGuard: executionGuard
                    )
                } else {
                    nextView = nil
                }
                guard self.syncToken == token, let currentPager = self.pager else { return }
                currentPager.setNext(nextView)
            }
            if needPrev {
                let prevView: UIView?
                if let prevAnchor {
                    prevView = await ComicCurlSnapshotComposer.composeView(
                        forAnchor: prevAnchor,
                        source: source,
                        config: config,
                        viewport: viewport,
                        displayScale: scale,
                        traitCollection: traitCollection,
                        metalDevice: metalDevice,
                        commandQueue: commandQueue,
                        executionGuard: executionGuard
                    )
                } else {
                    prevView = nil
                }
                guard self.syncToken == token, let currentPager = self.pager else { return }
                currentPager.setPrevious(prevView)
            }
            if self.syncToken == token, self.queuedTurn != nil {
                onDrainQueuedTurn()
            }
        }
    }
}
