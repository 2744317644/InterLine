import Foundation
import Metal
import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit
import InterLineCore
import CurlEngine

// MARK: - 交互式横向卷页协同

extension ReaderViewModel {
    public func updateCurlPager(active: Bool, mode: MetalCurlPager.TransitionMode = .curl) {
        if !active {
            guard curlPager != nil else { return }
            curlSync.invalidateInFlightState(clearSnapshotLocator: false, resetCommitResync: true)
            curlSync.resumeTurnContinuation(false)
            removeCurlPager()
            setInternalPagingScrollEnabled(true)
            flushDeferredPageBackgroundSyncIfIdle()
            return
        }
        if let pager = curlPager {
            pager.transitionMode = mode
            pager.isRTL = navigator.presentation.readingProgression == .rtl
            pager.themePaperColor = themeCanvasUIColor
            pager.canvasColor = effectiveCanvasUIColor
            pager.hapticsEnabled = hapticsEnabled
            pager.highRefreshEnabled = highRefresh?.isEnabled ?? true
            if navigator.parent != nil, pager.hostController.parent === navigator.parent { return }
            removeCurlPager()
        }
        guard let host = navigator.parent, let view = navigator.view else { return }
        guard let pager = MetalCurlPager.make() else {
            CurlLog.log("pager: MetalCurlPager unavailable, fallback to snapshot transition")
            return
        }
        pager.transitionMode = mode
        pager.isRTL = navigator.presentation.readingProgression == .rtl
        pager.themePaperColor = themeCanvasUIColor
        pager.canvasColor = effectiveCanvasUIColor
        pager.hapticsEnabled = hapticsEnabled
        pager.highRefreshEnabled = highRefresh?.isEnabled ?? true
        // 安装阶段处于 SwiftUI makeUIViewController 期间、视图尚未上窗，不能用强制提交截图
        // （会走临时窗口路径触发 UIKit 控制器层级检查异常导致闪退）；初始快照稍后由刷新任务重截。
        pager.setCurrent(view: nil)
        pager.bindHighRefresh(highRefresh)
        pager.onWillCommitTurn = { [weak self] forward in
            guard let self else { return }
            self.hideChrome()
            let pace = self.turnQueue.recordTap()
            // 手势松手进入提交弹簧瞬间立即并行执行真实翻页与邻页预捕获，
            // 将 150–350ms 跨章加载与快照耗时藏进弹簧飞行窗口，消除松手后的邻页空窗；
            // 快速连滑时跳过邻页往返捕获，防止跨章阻塞。
            guard !self.curlSync.isSuppressingLocationCallbacks,
                  self.curlSync.commitTask == nil else { return }
            self.beginCurlProgrammaticPrefetch(
                forward: forward,
                ticket: -1,
                isRapidPace: pace.factor < 0.72
            )
        }
        pager.onCommitTurn = { [weak self] forward in
            guard let self else { return }
            CurlLog.log("commit: forward=\(forward) prefetch=\(self.curlSync.prefetch != nil)")
            self.hideChrome()
            self.curlSync.turnGeneration += 1
            // 轮转前先锁定遮罩态，防止 rotate 把 progress 归零瞬间 Metal 层隐藏而闪出尚未翻页的旧 WKWebView。
            pager.setMaskingLiveView(true)
            self.curlPager?.rotate(forward: forward)
            if let prefetch = self.curlSync.prefetch, prefetch.forward == forward {
                self.curlSync.isFinishingPrefetch = true
                self.curlSync.prefetch = nil
                self.finishCurlPrefetch(prefetch, pager: pager, generation: self.curlSync.turnGeneration)
                return
            }
            // 新提交绕过旧预取收尾（例如连滑中途反向切入）：清掉旧预取的收尾标记，
            // 避免旧 finishCurlPrefetch 因 generation 过期跳过 defer 而永久锁死遮罩。
            self.curlSync.isFinishingPrefetch = false
            // 手势卷页兜底串行提交（例如前一笔预捕获尚未结束时立刻反向滑页）：
            // 同时等待前一笔提交任务与在途预捕获退出后再操作 navigator，杜绝并发抢占。
            let previousCommit = self.curlSync.commitTask
            let previousCapture = self.curlSync.lastCaptureTask
            self.curlSync.commitID += 1
            let commitID = self.curlSync.commitID
            self.curlSync.commitTask = Task { @MainActor [weak self] in
                let previousCommitFinished = await CurlSyncCoordinator.waitForCompletion(of: previousCommit, timeout: 2.5)
                if !previousCommitFinished {
                    CurlLog.log("commit: previous commit wait timeout forward=\(forward)")
                    previousCommit?.cancel()
                }
                let previousCaptureFinished = await CurlSyncCoordinator.waitForCompletion(of: previousCapture, timeout: 3.0)
                if !previousCaptureFinished {
                    CurlLog.log("commit: previous capture wait timeout forward=\(forward)")
                    previousCapture?.cancel()
                }
                guard let self else { return }
                guard !Task.isCancelled else {
                    self.curlSync.resumeTurnContinuation(false)
                    if self.curlSync.commitID == commitID {
                        self.curlSync.commitTask = nil
                    }
                    self.syncCurlMaskingState()
                    return
                }
                let beforeAnchor = self.currentCurlScrollAnchor()
                let options = NavigatorGoOptions(animated: false)
                let navTask = Task { @MainActor [weak self] in
                    guard let self else { return false }
                    return forward
                        ? await self.navigator.goForward(options: options)
                        : await self.navigator.goBackward(options: options)
                }
                guard let moved = await CurlSyncCoordinator.waitForValue(of: navTask, timeout: 2.0) else {
                    navTask.cancel()
                    CurlLog.log("commit: navigator go timeout forward=\(forward)")
                    self.curlSync.commitNeedsResync = true
                    self.curlSync.resumeTurnContinuation(false)
                    if self.curlSync.commitID == commitID {
                        self.curlSync.commitTask = nil
                    }
                    self.syncCurlMaskingState()
                    return
                }
                if moved {
                    if self.hasLoadingVisibleWebView() {
                        await self.waitCurlRender(sameChapterFast: false)
                    } else {
                        let changed = await self.waitUntilCurlAnchorChanges(from: beforeAnchor, timeoutMs: 120)
                        if !changed {
                            CurlLog.log("commit: anchor unchanged after gesture go forward=\(forward)")
                            self.curlSync.commitNeedsResync = true
                        }
                    }
                } else {
                    self.curlSync.commitNeedsResync = true
                }
                self.curlSync.resumeTurnContinuation(moved)
                // 仅在自己是最新一笔提交时才触发快照刷新：避免连续手势翻页时前一次提交刚完成
                // 就启动往返预捕获，与排在后面的下一次真实翻页并发抢占 navigator。
                guard self.curlSync.commitID == commitID else { return }
                self.curlSync.commitTask = nil
                let needsResync = self.curlSync.commitNeedsResync
                self.curlSync.commitNeedsResync = false
                if !needsResync {
                    self.curlSync.settlingTurnUntil = CACurrentMediaTime() + 0.60
                }
                self.refreshCurlSnapshots(resyncCurrent: needsResync)
                self.syncCurlMaskingState()
            }
            self.syncCurlMaskingState()
        }
        pager.onTurnInterrupted = { [weak self] in
            guard let self else { return }
            guard self.curlSync.prefetch != nil else {
                self.syncCurlMaskingState()
                self.curlSync.resumeTurnContinuation(false)
                return
            }
            // 程序化预取已启动（可能已推进/位移 navigator）：作废旧任务并等它退出，
            // 再回到被中断前的确认位置（预取可能停在往返中的邻页），最后按真实画面重同步。
            self.curlSync.invalidateInFlightState(clearSnapshotLocator: true, resetCommitResync: false)
            let token = self.curlSync.captureToken
            self.syncCurlMaskingState()
            let previous = self.curlSync.lastCaptureTask
            let restore = self.currentLocator
            Task { @MainActor [weak self] in
                let exited = await CurlSyncCoordinator.waitForCompletion(of: previous, timeout: 2.5)
                if !exited {
                    CurlLog.log("restore: previous capture wait timeout")
                    previous?.cancel()
                }
                guard let self, self.curlSync.captureToken == token else { return }
                if let restore,
                   !Self.isSameCurlPosition(self.navigator.currentLocation ?? restore, restore) {
                    guard await self.curlNavigatorGo(timeout: 2.5, { nav in await nav.go(to: restore) }) != nil else {
                        self.healAfterNavigationTimeout(log: "restore: navigator go timeout", token: token, clearSnapshotLocator: true)
                        return
                    }
                    await self.waitCurlRender()
                }
                guard self.curlSync.captureToken == token else { return }
                self.refreshCurlSnapshots(resyncCurrent: true)
            }
            self.curlSync.resumeTurnContinuation(false)
        }
        pager.onTap = { [weak self] point in
            guard let self, let bounds = self.navigator.view?.bounds else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 遮罩期间（如预捕获途中）卷页层收到点击时，非翻页热区仍先探测可交互元素。
                if await self.activateInteractiveElementIfNeeded(at: point, in: bounds) { return }
                _ = await self.handleTap(at: point, in: bounds)
            }
        }
        pager.onFallbackSwipe = { [weak self] forward in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.hideChrome()
                _ = await self.turnPage(forward: forward)
            }
        }
        pager.onAnimationSettled = { [weak self] in
            self?.flushDeferredPageBackgroundSyncIfIdle()
        }
        host.addChild(pager.hostController)
        pager.hostController.view.frame = view.frame
        pager.hostController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(pager.hostController.view)
        pager.hostController.didMove(toParent: host)
        pager.attachGestureHost(host.view)
        curlPager = pager
        CurlLog.log("pager: installed MetalCurlPager mode=\(mode)")
        refreshCurlSnapshots()
    }

    /// 阅读宿主上窗后重捕卷页快照：安装阶段视图未上窗不截图，由此钩子补第一帧。
    public func curlPagerDidAppear() {
        CurlLog.log("pager: host appeared")
        refreshCurlSnapshots(resyncCurrent: true)
    }

    public func removeCurlPager() {
        guard let pager = curlPager else { return }
        // 先收尾再摘除：Metal 引擎的显示链接与在飞的提交弹簧只认 pager 自己，
        // 不 reset 会让迟到的 onCommitTurn 对 navigator 发一次无动画的真实翻页。
        pager.setMaskingLiveView(false)
        pager.attachGestureHost(nil)
        pager.reset()
        pager.hostController.willMove(toParent: nil)
        pager.hostController.view.removeFromSuperview()
        pager.hostController.removeFromParent()
        curlPager = nil
    }

    /// 统一同步卷页遮罩态：仅在后台往返预捕获、手势提交翻页、程序化预取或收尾落定期间持续遮罩真实页面，
    /// 静止阅读及 `resyncCurrent` 重捕当前页前保持透传，避免把旧页快照闪现到新页面上或提前露出未回正的 WebView。
    public func syncCurlMaskingState() {
        let masking = curlSync.shouldMaskLiveView
        curlPager?.setMaskingLiveView(masking)
        if !masking {
            flushDeferredPageBackgroundSyncIfIdle()
        }
    }

    /// 主题色、字号、排版、上下边距或单页装帧底色变化时调用：
    /// 立即收起旧快照露出实时 WebView（用户在设置面板里调整样式时 0 延迟看到最新画面），
    /// 并防抖 220ms 等连续拖动与重排结束后重新捕获三页快照。
    public func invalidateCurlSnapshotsForVisualChange() {
        guard let pager = curlPager else { return }
        CurlLog.log("visualChange: invalidate snapshots & schedule resync")
        curlSync.invalidateInFlightState(clearSnapshotLocator: true, resetCommitResync: false)
        pager.setMaskingLiveView(false)
        pager.themePaperColor = themeCanvasUIColor
        pager.canvasColor = effectiveCanvasUIColor
        pager.reset()
        pager.clearNeighbors()
        pager.setCurrent(view: nil)
        curlSync.resyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard let self, !Task.isCancelled else { return }
            guard self.turnTask == nil, self.curlSync.commitTask == nil else { return }
            self.curlSync.resyncTask = nil
            self.refreshCurlSnapshots(resyncCurrent: true)
        }
    }

    /// 程序化卷页开始播放时调用：动画期间下层 navigator 被快照页盖住，
    /// 立即并行执行真实翻页并预捕获同方向下一侧快照，动画结束时结果基本就绪；
    /// 只要处于快翻节奏（`isRapidPace`）或连点排队中，彻底跳过 150–340ms 邻页往返捕获（避免跨章往返阻塞 200ms 与
    /// 以超时包装一次 Readium 导航：底层 promise 永不 resolve 时不让调用方永久挂起。
    /// 超时返回 nil 并取消底层任务，由调用方作废在途状态并按需重建导航器自愈。
    @MainActor
    private func curlNavigatorGo(
        timeout: Double,
        _ body: @escaping @MainActor (EPUBNavigatorViewController) async -> Bool
    ) async -> Bool? {
        let target = navigator
        let task = Task { @MainActor in await body(target) }
        let result = await CurlSyncCoordinator.waitForValue(of: task, timeout: timeout)
        if result == nil {
            task.cancel()
        }
        return result
    }

    /// 导航超时后的自愈：作废在途捕获/预取状态并重建 navigator（回到 currentLocator 重新加载）。
    @MainActor
    private func healAfterNavigationTimeout(log: String, token: Int? = nil, clearSnapshotLocator: Bool) {
        CurlLog.log("nav timeout: \(log)")
        if let token, token != curlSync.captureToken { return }
        curlSync.invalidateInFlightState(clearSnapshotLocator: clearSnapshotLocator, resetCommitResync: true)
        rebuildNavigator()
    }

    /// 主线程 takeSnapshot 掉帧），快翻占位模式仅做一次 ~30ms 单向当前页热切，停手后再静默补齐邻页缓存。
    public func beginCurlProgrammaticPrefetch(
        forward: Bool,
        ticket: Int,
        rapidPlaceholder: Bool = false,
        isRapidPace: Bool = false
    ) {
        let token = curlSync.captureToken
        let startGeneration = curlSync.turnGeneration
        curlSync.isCapturing = true
        curlSync.isDeferringMaskForResync = false
        let prefetch = CurlSyncCoordinator.Prefetch(forward: forward, token: token, ticket: ticket, rapidPlaceholder: rapidPlaceholder)
        let task = Task { @MainActor [weak self, weak prefetch] in
            var result = CurlSyncCoordinator.PrefetchResult()
            defer {
                prefetch?.result = result
                if let self, token == self.curlSync.captureToken {
                    self.curlSync.isCapturing = false
                    self.curlSync.isDeferringMaskForResync = false
                    self.curlSync.captureTask = nil
                    self.syncCurlMaskingState()
                    self.refreshPagination()
                }
            }
            guard let self else { return }
            let beforeTurnAnchor = self.currentCurlScrollAnchor()
            let beforeHref = beforeTurnAnchor?.href ?? self.currentVisibleWebViewHref()
            let beforeTurnLocator = self.navigator.currentLocation ?? self.currentLocator
            let options = NavigatorGoOptions(animated: false)
            guard let moved = await self.curlNavigatorGo(timeout: 2.5, { nav in
                forward
                    ? await nav.goForward(options: options)
                    : await nav.goBackward(options: options)
            }) else {
                self.healAfterNavigationTimeout(log: "prefetch go timeout forward=\(forward)", token: token, clearSnapshotLocator: false)
                return
            }
            result.moved = moved
            guard moved, token == self.curlSync.captureToken else { return }

            let afterHref = self.currentVisibleWebViewHref()
            let loadingNewChapter = self.hasLoadingVisibleWebView()
            let crossedChapter = loadingNewChapter || (beforeHref != nil && afterHref != nil && beforeHref != afterHref)
            let isCurlMode = self.settingsStore.settings.resolvedPageTurnStyle == .curl
            let isRapidBurst = !self.pendingTurns.isEmpty && isCurlMode

            // 路径 0（快翻跨章零卡顿穿透）：连点队列还有后续点击时，不在过渡章节（如黑底扉页/独立插图章）
            // 上死等 900ms 渲染和拍高清截图：仅给新章极短的就绪窗口（≤120ms，防止 Readium 半加载误跳整章），
            // 随即跳过 takeSnapshot 与 200ms 邻页往返，让下一张纯白过渡页立刻接力起飞。
            if isRapidBurst {
                if loadingNewChapter {
                    let deadline = ContinuousClock.now + .milliseconds(120)
                    while ContinuousClock.now < deadline, !Task.isCancelled, token == self.curlSync.captureToken, self.hasLoadingVisibleWebView() {
                        try? await Task.sleep(for: .milliseconds(16))
                    }
                    guard token == self.curlSync.captureToken else { return }
                } else {
                    _ = await self.waitUntilCurlAnchorChanges(from: beforeTurnAnchor, timeoutMs: 60)
                    guard token == self.curlSync.captureToken else { return }
                }
                if let currentAfterGo = self.navigator.currentLocation,
                   beforeTurnLocator == nil || !Self.isSameCurlPosition(currentAfterGo, beforeTurnLocator!) {
                    result.committedLocator = currentAfterGo
                }
                result.skippedNeighborForRapid = true
                return
            }

            // 停手落定页（或正常单页翻页）：确保目标页完全渲染并在滚动锚点上落稳，绝不露出空白加载帧。
            if loadingNewChapter {
                await self.waitCurlRender(sameChapterFast: false)
                guard token == self.curlSync.captureToken else { return }
            } else {
                let anchorChanged = await self.waitUntilCurlAnchorChanges(from: beforeTurnAnchor, timeoutMs: 120)
                guard token == self.curlSync.captureToken else { return }
                if !anchorChanged {
                    CurlLog.log("prefetch: anchor unchanged after go forward=\(forward), skip neighbor")
                    result.moved = false
                    return
                }
            }
            let currentAfterGo = self.navigator.currentLocation
            // 仅当 Readium 已经把 currentLocation 推进到新页时才记为 committedLocator，
            // 避免滞留在旧页的 currentLocation 在后续被误当成目标页恢复从而把画面跳回原页。
            let committed: Locator?
            if let currentAfterGo,
               beforeTurnLocator == nil || !Self.isSameCurlPosition(currentAfterGo, beforeTurnLocator!) {
                committed = currentAfterGo
            } else {
                committed = nil
            }
            result.committedLocator = committed

            // 路径 A：快翻纯白占位模式的停手落定页 — 单向拍下刚刚落定的真实目标页（~30ms，无往返导航），
            // 趁纸卷还在飞行时热切进 pager，确保落定瞬间 100% 呈现高清目标页。
            if rapidPlaceholder {
                let rapidSnap = await self.captureCurlPageView()
                guard token == self.curlSync.captureToken else { return }
                result.rapidCurrentView = rapidSnap
                result.skippedNeighborForRapid = true
                if let rapidSnap,
                   let pager = self.curlPager,
                   self.curlSync.turnGeneration == startGeneration {
                    if forward {
                        pager.setNext(rapidSnap)
                    } else {
                        pager.setPrevious(rapidSnap)
                    }
                }
                return
            }

            // 路径 B：处于快翻节奏（isRapidPace）、中途有新一击连点到达，或本次已经发生跨章：
            // 绝不在翻页动画期间发起 150–340ms 的 captureCurlNeighbor 往返截图（实机日志证实这是快翻
            // 掉帧 25–65ms 和临近章尾跨入黑底章冻住 200ms 的元凶），改为停手后后台补齐邻页缓存。
            if (isRapidPace || !self.pendingTurns.isEmpty || crossedChapter), isCurlMode {
                result.skippedNeighborForRapid = true
                return
            }

            let neighbor = await self.captureCurlNeighbor(forward: forward, token: token)
            result.neighborView = neighbor.view
            result.displaced = neighbor.displaced
            // 返程失败且未被跳转接管时，仅在持有已确认推进后的新位置时才执行 go(to:)，绝不用旧页位置覆盖。
            if neighbor.displaced, token == self.curlSync.captureToken, let committed {
                guard await self.curlNavigatorGo(timeout: 2.5, { nav in await nav.go(to: committed) }) != nil else {
                    self.healAfterNavigationTimeout(log: "prefetch restore committed timeout forward=\(forward)", token: token, clearSnapshotLocator: false)
                    return
                }
                await self.waitCurlRender(sameChapterFast: false)
            }
        }
        prefetch.task = task
        curlSync.captureTask = task
        curlSync.lastCaptureTask = task
        curlSync.prefetch = prefetch
        syncCurlMaskingState()
    }

    /// 动画结束（onCommitTurn 已触发并轮转）后应用预取结果：补位置状态并挂上下一侧邻居快照，
    /// 完成后才释放翻页串行化 continuation 与 Metal 遮罩，保证底层 WebView 已稳稳停在目标页，
    /// 且紧随其后的点击能直接开始下一次卷页。
    func finishCurlPrefetch(_ prefetch: CurlSyncCoordinator.Prefetch, pager: MetalCurlPager, generation: Int) {
        Task { @MainActor [weak self] in
            let prefetchFinished = await CurlSyncCoordinator.waitForCompletion(of: prefetch.task, timeout: 3.0)
            guard let self else { return }
            defer {
                if generation == self.curlSync.turnGeneration {
                    self.curlSync.isFinishingPrefetch = false
                }
                self.syncCurlMaskingState()
            }
            guard prefetchFinished else {
                CurlLog.log("prefetch: wait timeout forward=\(prefetch.forward) token=\(prefetch.token)")
                prefetch.task?.cancel()
                self.curlSync.invalidateInFlightState(clearSnapshotLocator: true, resetCommitResync: true)
                self.curlSync.resumeTurnContinuation(false, ticket: prefetch.ticket)
                return
            }
            guard prefetch.token == self.curlSync.captureToken, self.curlPager === pager else {
                self.curlSync.resumeTurnContinuation(false, ticket: prefetch.ticket)
                return
            }
            // 预取落地前已有新的卷页提交接管：不再覆盖当前状态。
            guard generation == self.curlSync.turnGeneration else {
                self.curlSync.resumeTurnContinuation(false, ticket: prefetch.ticket)
                return
            }
            let result = prefetch.result
            if result.moved {
                // 预取期间位置回调被抑制；设置短窗口吸收 Readium 随后异步回报的新位置，
                // 避免把本次刚翻完的页误判成外部跳转而触发 500ms 三页全量重捕。
                self.curlSync.settlingTurnUntil = CACurrentMediaTime() + 0.60
                if let locator = result.committedLocator ?? self.navigator.currentLocation ?? self.currentLocator {
                    self.applyLocationChange(locator, allowCurlResync: false)
                    self.curlSync.snapshotLocator = locator
                }
                if let rapidCurrent = result.rapidCurrentView {
                    pager.applyRapidCurrentIfNeeded(rapidCurrent)
                    let atBoundary = prefetch.forward ? self.isAtLastPageOfBook() : self.isAtFirstPageOfBook()
                    self.curlSync.setSkippedForRapid(forward: prefetch.forward, skipped: !atBoundary)
                } else if !result.skippedNeighborForRapid {
                    if prefetch.forward {
                        pager.setNext(result.neighborView)
                    } else {
                        pager.setPrevious(result.neighborView)
                    }
                    self.curlSync.setSkippedForRapid(forward: prefetch.forward, skipped: false)
                } else {
                    let atBoundary = prefetch.forward ? self.isAtLastPageOfBook() : self.isAtFirstPageOfBook()
                    self.curlSync.setSkippedForRapid(forward: prefetch.forward, skipped: !atBoundary)
                }
            } else {
                // 翻页失败（已到书首/书尾边界）或锚点未移动：清除占位放行与剩余排队点击，按真实画面重同步。
                self.curlSync.skippedNextForRapid = false
                self.curlSync.skippedPreviousForRapid = false
                self.pendingTurns.removeAll()
                self.curlSync.settlingTurnUntil = 0
                self.refreshCurlSnapshots(resyncCurrent: true)
            }
            self.curlSync.resumeTurnContinuation(result.moved, ticket: prefetch.ticket)
        }
    }

    /// 卷页模式下同时禁用 Readium 跨章 UICollectionView 与同章 WKWebView.scrollView 的手势分页滚动，
    /// 让横向拖动手势完全归 MetalCurlPager 接管；程序化翻页（JS scrollTo）与选字交互不受影响。
    public func setInternalPagingScrollEnabled(_ enabled: Bool) {
        guard let root = navigator.view else { return }
        func walk(_ view: UIView) {
            if let collectionView = view as? UICollectionView {
                collectionView.isScrollEnabled = enabled
            } else if let webView = view as? WKWebView {
                webView.scrollView.isScrollEnabled = enabled
            }
            for child in view.subviews { walk(child) }
        }
        walk(root)
    }

    /// 空闲时预捕获缺失的上/下一页快照：先截当前页盖住画面，再静默往返相邻页截图，
    /// 全程抑制位置保存，结束后回到原页并刷新邻居。翻页轮转后仍有效的一侧直接复用，
    /// 两侧都有效时完全跳过，避免每次翻页都做整轮往返导航。
    /// `resyncCurrent`：位置或视觉样式在卷页引擎之外变化过（跳转 / 调主题字号 / 兜底翻页 / 重排 / 视口变化），
    /// 先在不亮起旧快照遮罩的情况下重截当前页，再亮起新当前页遮罩去重捕两侧，彻底杜绝旧页闪现。
    public func refreshCurlSnapshots(resyncCurrent: Bool = false) {
        // curlSync.prefetch != nil 表示程序化卷页动画仍在进行：此时不能动 pager / 往返导航，
        // 否则会清掉正在卷曲动画里的快照页或与预取导航交错。
        guard let pager = curlPager, !curlSync.isCapturing, curlSync.prefetch == nil, isSceneActive else {
            CurlLog.log("refresh: skip pager=\(curlPager != nil) capturing=\(curlSync.isCapturing) prefetch=\(curlSync.prefetch != nil) scene=\(isSceneActive)")
            return
        }
        setInternalPagingScrollEnabled(false)
        let needNext = resyncCurrent || pager.needsNext
        let needPrevious = resyncCurrent || pager.needsPrevious
        guard needNext || needPrevious else { return }
        CurlLog.log("refresh: start resync=\(resyncCurrent) next=\(needNext) prev=\(needPrevious)")
        curlSync.captureTask?.cancel()
        curlSync.resyncTask?.cancel()
        curlSync.resyncTask = nil
        let token = curlSync.captureToken
        let startGeneration = curlSync.turnGeneration
        let previousCapture = curlSync.lastCaptureTask
        curlSync.isCapturing = true
        // resyncCurrent 时旧 currentTexture 已过期，先保持透传露出真实新页，等截完新当前页再开启遮罩做邻页往返。
        curlSync.isDeferringMaskForResync = resyncCurrent
        syncCurlMaskingState()
        // 仅挂起本次需要重捕的一侧：已有效的反方向纹理保持温热可用，避免后台跨章捕获期间反向滑页撞空。
        let retained = pager.suspendNeighbors(next: needNext, previous: needPrevious)
        let task = Task { @MainActor [weak self] in
            // 被跳转取消的上一轮可能还卡在 await 导航上，等它退出再开始往返，避免两轮导航交错。
            let previousExited = await CurlSyncCoordinator.waitForCompletion(of: previousCapture, timeout: 3.0)
            if !previousExited {
                CurlLog.log("refresh: previous capture wait timeout")
                previousCapture?.cancel()
            }
            guard let self else { return }
            defer {
                // 被跳转取消时状态已由 cancelPendingTurns 接管，避免清掉新任务。
                if token == self.curlSync.captureToken {
                    self.curlSync.isCapturing = false
                    self.curlSync.isDeferringMaskForResync = false
                    self.curlSync.captureTask = nil
                    self.syncCurlMaskingState()
                    // 切后台中断的预捕获：回前台时的刷新会因仍在捕获而被跳过，这里补一次，
                    // 否则邻居快照一直为空。
                    if Task.isCancelled, self.isSceneActive, self.curlPager === pager {
                        DispatchQueue.main.async { [weak self] in self?.refreshCurlSnapshots() }
                    }
                    // 当前页快照仍缺失（未上窗 / 渲染未完成 / 栅格化失败）：退避自愈重捕，
                    // 超过 8 次放弃，避免无限循环；用户翻页 / 回前台会重置计数。
                    if !Task.isCancelled, self.isSceneActive, self.curlPager === pager, pager.needsCurrent {
                        self.curlSync.healAttempts += 1
                        if self.curlSync.healAttempts <= 8 {
                            let delay = 0.3 * Double(self.curlSync.healAttempts)
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                                self?.refreshCurlSnapshots(resyncCurrent: true)
                            }
                        } else {
                            CurlLog.log("refresh: heal gave up after \(self.curlSync.healAttempts) attempts")
                        }
                    }
                }
                self.refreshPagination()
            }
            guard token == self.curlSync.captureToken else { return }
            let origin = self.navigator.currentLocation ?? self.currentLocator
            if resyncCurrent {
                await self.waitCurlRender()
                let currentView = await self.captureCurlPageView()
                guard token == self.curlSync.captureToken,
                      startGeneration == self.curlSync.turnGeneration,
                      self.curlPager === pager else { return }
                pager.setCurrent(view: currentView)
                // 新当前页纹理已与屏幕像素对齐，此时再开启遮罩盖住即将进行的邻页往返导航，全程零旧页闪现。
                self.curlSync.isDeferringMaskForResync = false
                self.syncCurlMaskingState()
            }
            var displaced = false
            var nextView: UIView?
            var previousView: UIView?
            // 降级模式（当前页纹理缺失、Metal 层隐藏露出真实页）：不做往返导航，
            // 否则捕获循环会把真实页面来回翻动，看起来像「界面一直切换」。
            let degraded = pager.needsCurrent
            if degraded {
                CurlLog.log("refresh: degraded, skip neighbor round-trips")
            } else {
                if needNext {
                    let next = await self.captureCurlNeighbor(forward: true, token: token)
                    displaced = next.displaced
                    nextView = next.view
                }
                if needPrevious, !displaced {
                    let previous = await self.captureCurlNeighbor(forward: false, token: token)
                    displaced = previous.displaced
                    previousView = previous.view
                }
                // 被跳转取消时导航归跳转所有；其余取消或期间被新一轮手势翻页接管仍先回到原页，
                // 确保排队等待 previousCapture 的下一笔导航从准确位置起步。
                if displaced, token == self.curlSync.captureToken, let origin {
                    guard await self.curlNavigatorGo(timeout: 2.5, { nav in await nav.go(to: origin) }) != nil else {
                        self.healAfterNavigationTimeout(log: "refresh return origin timeout", token: token, clearSnapshotLocator: true)
                        return
                    }
                    await self.waitCurlRender()
                }
            }
            // 若捕获期间已有新一轮翻页提交（turnGeneration 递增），绝不拿过期快照覆盖新页的槽位。
            guard token == self.curlSync.captureToken,
                  startGeneration == self.curlSync.turnGeneration,
                  self.curlPager === pager else { return }
            if !resyncCurrent && (pager.needsCurrent || displaced) {
                await self.waitCurlRender()
                let currentView = await self.captureCurlPageView()
                guard token == self.curlSync.captureToken,
                      startGeneration == self.curlSync.turnGeneration,
                      self.curlPager === pager else { return }
                pager.setCurrent(view: currentView)
            }
            if !pager.needsCurrent { self.curlSync.healAttempts = 0 }
            // 仅写回本次挂起并重捕的一侧；未重捕的一侧全程保持温热可用，不再覆写。
            if needNext {
                pager.setNext(!degraded ? nextView : retained.next)
                if !degraded {
                    self.curlSync.skippedNextForRapid = false
                }
            }
            if needPrevious {
                pager.setPrevious(!degraded ? previousView : retained.previous)
                if !degraded {
                    self.curlSync.skippedPreviousForRapid = false
                }
            }
            self.curlSync.snapshotLocator = origin
        }
        curlSync.captureTask = task
        curlSync.lastCaptureTask = task
    }

    private struct RawCurlCapture: @unchecked Sendable {
        let bounds: CGRect
        let scale: CGFloat
        let primaryBG: SIMD4<Float>
        let items: [CurlCompositeItem]
        let primaryHref: String
    }

    private struct BuiltCurlSnapshot: @unchecked Sendable {
        let cgImage: CGImage
        let texture: MTLTexture?
        let isBlank: Bool
    }

    private struct SendableDeviceBox: @unchecked Sendable {
        let device: MTLDevice?
        let queue: MTLCommandQueue?
        let executionGuard: MetalExecutionGuard?
    }

    /// 可见 WKWebView 的原生同步滚动锚点（零 JS IPC 开销）：
    /// 结合最大交集面积 WebView 的章节路径、滚动偏移与当前定位键，
    /// 用于在往返邻页前后核对底层页面是否真正发生了位移以及返程是否准确归位，
    /// 彻底避免「前进一步被吞步但返程把真实页面退回原页」的错位回跳。
    public struct CurlScrollAnchor: Equatable {
        public let href: String
        public let offsetX: Int
        public let offsetY: Int
        public let locatorKey: String

        /// 比较两个锚点是否处于同一渲染视口（仅比 WebView 路径与 ±2px 滚动偏移，
        /// 避免 Readium 异步滞后的 `currentLocation` 误判返程归位失败）。
        public func sameViewport(as other: CurlScrollAnchor) -> Bool {
            href == other.href
                && abs(offsetX - other.offsetX) <= 2
                && abs(offsetY - other.offsetY) <= 2
        }

        public static func hasChanged(from before: CurlScrollAnchor?, to after: CurlScrollAnchor?) -> Bool {
            guard let before, let after else { return true }
            return !after.sameViewport(as: before) || after.locatorKey != before.locatorKey
        }

    public init(
        href: String,
        offsetX: Int,
        offsetY: Int,
        locatorKey: String
    ) {
        self.href = href
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.locatorKey = locatorKey
    }
    }

    /// 往返一页截图。只要 token 变了（跳转接管了导航）就不再做任何返程导航，
    /// 否则返程会把跳转目标再挪一页。`displaced` 表示结束时 navigator 可能没回到原页。
    /// 拍完邻页原始截图后，立即在后台线程并发执行整屏合成与 GPU 纹理上传，同时主线程直接发起返程导航，
    /// 并核对返程后的原生滚动锚点确保底层 WebView 精准回到原页后再释放遮罩。
    public func captureCurlNeighbor(forward: Bool, token: Int) async -> (view: UIView?, displaced: Bool) {
        guard !Task.isCancelled, token == curlSync.captureToken else { return (nil, false) }
        let baseAnchor = currentCurlScrollAnchor()
        let beforeHref = baseAnchor?.href ?? currentVisibleWebViewHref()
        let options = NavigatorGoOptions(animated: false)
        guard let moved = await curlNavigatorGo(timeout: 2.5, { nav in
            forward
                ? await nav.goForward(options: options)
                : await nav.goBackward(options: options)
        }) else {
            healAfterNavigationTimeout(log: "neighbor go timeout forward=\(forward)", token: token, clearSnapshotLocator: true)
            return (nil, false)
        }
        guard moved else {
            CurlLog.log("neighbor: forward=\(forward) move failed")
            return (nil, false)
        }
        let afterHref = currentVisibleWebViewHref()
        let sameChapter = beforeHref != nil && beforeHref == afterHref && !hasLoadingVisibleWebView()
        if sameChapter {
            let movedAnchor = await waitUntilCurlAnchorChanges(from: baseAnchor, timeoutMs: 100)
            guard token == curlSync.captureToken else { return (nil, true) }
            if !movedAnchor {
                // Readium 返回 true 但同章滚动偏移原地未动：绝不能执行返程导航，否则会把当前页硬退回上一页！
                CurlLog.log("neighbor: forward=\(forward) anchor unchanged, skip return")
                return (nil, false)
            }
            await waitCurlRender(sameChapterFast: true)
        } else {
            await waitCurlRender(sameChapterFast: false)
        }
        guard token == curlSync.captureToken else { return (nil, true) }

        if let baseAnchor, let nowAnchor = currentCurlScrollAnchor(), nowAnchor.sameViewport(as: baseAnchor) {
            CurlLog.log("neighbor: forward=\(forward) still at base anchor, skip return")
            return (nil, false)
        }

        let raw = await captureCurlPageRaw()
        guard token == curlSync.captureToken else { return (nil, true) }

        // 后台线程立即开始合成 + GPU 纹理上传 + Blit Mipmap 生成，与主线程返程导航完全并行。
        let deviceBox = SendableDeviceBox(
            device: curlPager?.metalDevice,
            queue: curlPager?.metalCommandQueue,
            executionGuard: curlPager?.executionGuard
        )
        let buildTask: Task<BuiltCurlSnapshot?, Never>? = raw.map { capture in
            Task.detached(priority: .userInitiated) {
                guard let built = CurlMetalRenderer.buildCompositeSnapshot(
                    device: deviceBox.device,
                    bounds: capture.bounds,
                    scale: capture.scale,
                    primaryBG: capture.primaryBG,
                    items: capture.items,
                    fillBandsForMultiple: true,
                    commandQueue: deviceBox.queue,
                    executionGuard: deviceBox.executionGuard
                ) else { return nil }
                return BuiltCurlSnapshot(cgImage: built.cgImage, texture: built.texture, isBlank: built.isBlank)
            }
        }

        guard let returned = await curlNavigatorGo(timeout: 2.5, { nav in
            forward
                ? await nav.goBackward(options: options)
                : await nav.goForward(options: options)
        }) else {
            buildTask?.cancel()
            healAfterNavigationTimeout(log: "neighbor return timeout forward=\(forward)", token: token, clearSnapshotLocator: true)
            return (nil, true)
        }
        var anchorRestored = true
        if returned {
            if let baseAnchor {
                if sameChapter {
                    anchorRestored = await waitUntilCurlAnchorMatches(baseAnchor, timeoutMs: 120)
                    await waitCurlRender(sameChapterFast: true)
                } else {
                    // 跨章返程回到刚离开的原章 WebView（通常仍在集合视图内存中无需重载）：
                    // 先轮询原生视口锚点归位，仅在目标仍在加载或未归位时才走完整加载等待。
                    anchorRestored = await waitUntilCurlAnchorMatches(baseAnchor, timeoutMs: 180)
                    if hasLoadingVisibleWebView() || !anchorRestored {
                        await waitCurlRender(sameChapterFast: false)
                        if let afterReturn = currentCurlScrollAnchor() {
                            anchorRestored = afterReturn.sameViewport(as: baseAnchor)
                        }
                    } else {
                        await waitCurlRender(sameChapterFast: true)
                    }
                }
            } else {
                await waitCurlRender(sameChapterFast: sameChapter)
            }
        } else {
            anchorRestored = false
        }
        let built = await buildTask?.value
        let view: UIView?
        if let raw, let built {
            view = Self.wrapBuiltSnapshot(built, raw: raw)
        } else {
            view = nil
        }
        CurlLog.log("neighbor: forward=\(forward) view=\(view != nil) returned=\(returned) restored=\(anchorRestored) fast=\(sameChapter)")
        return (view, !returned || !anchorRestored)
    }

    /// 判断当前是否已停在全书第一页（处于 readingOrder 首项资源且主可见 WKWebView 已到达水平最起点）。
    public func isAtFirstPageOfBook() -> Bool {
        guard let firstResourceHref = publication.readingOrder.first?.url().string else { return false }
        let normalizedFirst = PublisherPanel.normalizedHref(firstResourceHref)
        let currentHref: String? = currentVisibleWebViewHref().flatMap { matchedReadingOrderHref(forWebViewPath: $0) }
            ?? (navigator.currentLocation ?? currentLocator).map { PublisherPanel.normalizedHref($0.href.string) }
        guard currentHref == normalizedFirst else { return false }
        guard let root = navigator.view else { return false }
        let webViews = Self.collectWebViews(in: root)
        var primary: WKWebView?
        var bestArea: CGFloat = 0
        for webView in webViews {
            let intersection = root.bounds.intersection(webView.convert(webView.bounds, to: root))
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                primary = webView
            }
        }
        guard let webView = primary, !webView.isLoading else { return false }
        let sv = webView.scrollView
        guard sv.bounds.width > 1, sv.contentSize.width >= sv.bounds.width - 1 else { return false }
        let isRTL = navigator.presentation.readingProgression == .rtl
        if isRTL {
            return sv.contentOffset.x + sv.bounds.width >= sv.contentSize.width - 2
        } else {
            return sv.contentOffset.x <= 2
        }
    }

    /// 判断当前是否已停在全书最后一页（处于 readingOrder 最后一项资源且主可见 WKWebView 已到达水平最末端）。
    /// 零 JS IPC 同步判定，用于在快翻连点冲向书尾时精准拦截，杜绝末页继续播纯白占位翻页动画。
    public func isAtLastPageOfBook() -> Bool {
        guard let lastResourceHref = publication.readingOrder.last?.url().string else { return false }
        let normalizedLast = PublisherPanel.normalizedHref(lastResourceHref)
        let currentHref: String? = currentVisibleWebViewHref().flatMap { matchedReadingOrderHref(forWebViewPath: $0) }
            ?? (navigator.currentLocation ?? currentLocator).map { PublisherPanel.normalizedHref($0.href.string) }
        guard currentHref == normalizedLast else { return false }
        guard let root = navigator.view else { return false }
        let webViews = Self.collectWebViews(in: root)
        var primary: WKWebView?
        var bestArea: CGFloat = 0
        for webView in webViews {
            let intersection = root.bounds.intersection(webView.convert(webView.bounds, to: root))
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                primary = webView
            }
        }
        guard let webView = primary, !webView.isLoading else { return false }
        let sv = webView.scrollView
        guard sv.bounds.width > 1, sv.contentSize.width >= sv.bounds.width - 1 else { return false }
        let isRTL = navigator.presentation.readingProgression == .rtl
        if isRTL {
            return sv.contentOffset.x <= 2
        } else {
            return sv.contentOffset.x + sv.bounds.width >= sv.contentSize.width - 2
        }
    }

    /// 读取当前屏幕主体可见 WKWebView（按交集面积最大选取，避免被边缘 1px 邻章干扰）的滚动偏移与定位键。
    public func currentCurlScrollAnchor() -> CurlScrollAnchor? {
        guard let root = navigator.view else { return nil }
        let webViews = Self.collectWebViews(in: root)
        var primary: WKWebView?
        var bestArea: CGFloat = 0
        for webView in webViews {
            let intersection = root.bounds.intersection(webView.convert(webView.bounds, to: root))
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                primary = webView
            }
        }
        guard let webView = primary else { return nil }
        let href = webView.url?.path ?? ""
        let offset = webView.scrollView.contentOffset
        let locKey: String
        if let loc = navigator.currentLocation {
            let prog = Int(round((loc.locations.progression ?? -1) * 10000))
            locKey = "\(loc.href.string)|\(prog)"
        } else {
            locKey = ""
        }
        return CurlScrollAnchor(
            href: href,
            offsetX: Int(round(offset.x)),
            offsetY: Int(round(offset.y)),
            locatorKey: locKey
        )
    }

    /// 等待可见 WebView 滚动锚点离开 `before`（同章通常 0–16ms 立即满足，最多等 `timeoutMs`）。
    private func waitUntilCurlAnchorChanges(from before: CurlScrollAnchor?, timeoutMs: Int) async -> Bool {
        guard let before else { return true }
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        while !Task.isCancelled {
            if let current = currentCurlScrollAnchor(), CurlScrollAnchor.hasChanged(from: before, to: current) {
                return true
            }
            if ContinuousClock.now >= deadline { break }
            try? await Task.sleep(for: .milliseconds(8))
        }
        return CurlScrollAnchor.hasChanged(from: before, to: currentCurlScrollAnchor())
    }

    /// 等待返程后的可见 WebView 渲染视口回到 `expected`（只比路径与像素偏移，不受异步滞后 `currentLocation` 干扰）。
    private func waitUntilCurlAnchorMatches(_ expected: CurlScrollAnchor, timeoutMs: Int) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        while !Task.isCancelled {
            if let current = currentCurlScrollAnchor(), current.sameViewport(as: expected) {
                return true
            }
            if ContinuousClock.now >= deadline { break }
            try? await Task.sleep(for: .milliseconds(8))
        }
        guard let current = currentCurlScrollAnchor() else { return true }
        return current.sameViewport(as: expected)
    }

    /// 阅读位置在卷页引擎之外发生变化（目录 / 进度条 / 书签跳转、重排后的位置修正等）时，
    /// 防抖后重新同步卷页快照。卷页提交、翻页任务与预捕获自身引起的变化不在这里处理。
    public func scheduleCurlResyncIfNeeded(for locator: Locator) {
        guard curlPager != nil, turnTask == nil, curlSync.commitTask == nil, !curlSync.isCapturing else { return }
        if let snapshot = curlSync.snapshotLocator, Self.isSameCurlPosition(snapshot, locator) { return }
        curlSync.resyncTask?.cancel()
        curlSync.resyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled else { return }
            guard self.turnTask == nil, self.curlSync.commitTask == nil else { return }
            self.curlSync.resyncTask = nil
            self.refreshCurlSnapshots(resyncCurrent: true)
        }
    }

    public static func isSameCurlPosition(_ lhs: Locator, _ rhs: Locator) -> Bool {
        guard lhs.href.isEquivalentTo(rhs.href) else { return false }
        let l = lhs.locations.progression ?? -1
        let r = rhs.locations.progression ?? -1
        return abs(l - r) < 0.0001
    }

    public func hasLoadingVisibleWebView() -> Bool {
        guard let root = navigator.view else { return false }
        return Self.collectWebViews(in: root).contains { webView in
            guard webView.isLoading else { return false }
            let intersection = root.bounds.intersection(webView.convert(webView.bounds, to: root))
            return !intersection.isNull && intersection.width > 4 && intersection.height > 4
        }
    }

    public func currentVisibleWebViewHref() -> String? {
        guard let root = navigator.view else { return nil }
        var primary: WKWebView?
        var bestArea: CGFloat = 0
        for webView in Self.collectWebViews(in: root) {
            let intersection = root.bounds.intersection(webView.convert(webView.bounds, to: root))
            guard !intersection.isNull, !intersection.isEmpty else { continue }
            let area = intersection.width * intersection.height
            if area > bestArea {
                bestArea = area
                primary = webView
            }
        }
        return primary?.url?.path
    }

    public func waitCurlRender(sameChapterFast: Bool = false) async {
        // 章节切换等场景新 WebView 异步加载，等可见 WebView 不再 loading 再留一小段合成时间；
        // 同章已加载的 WebView 仅平移列偏移（且 takeSnapshot 默认 afterScreenUpdates=true），只需 1 帧缓冲。
        if !sameChapterFast {
            let deadline = ContinuousClock.now + .milliseconds(900)
            while ContinuousClock.now < deadline, !Task.isCancelled, hasLoadingVisibleWebView() {
                try? await Task.sleep(for: .milliseconds(20))
            }
            try? await Task.sleep(for: .milliseconds(32))
        } else {
            try? await Task.sleep(for: .milliseconds(16))
        }
        navigator.view?.layoutIfNeeded()
    }

    /// 仅在主线程调用 `WKWebView.takeSnapshot` 采集原始位图与画布底色，不做整屏 CPU 合成。
    private func captureCurlPageRaw() async -> RawCurlCapture? {
        guard let view = navigator.view, view.bounds.width > 1, view.bounds.height > 1 else {
            CurlLog.log("capture: no navigator view")
            return nil
        }
        guard view.window != nil else {
            CurlLog.log("capture: skip, not in window")
            return nil
        }
        let visible = Self.collectWebViews(in: view).filter { webView in
            view.bounds.intersects(webView.convert(webView.bounds, to: view))
        }
        guard !visible.isEmpty else {
            CurlLog.log("capture: no visible webview")
            return nil
        }
        // 仍在加载时截到的是加载态帧（白页+spinner），视为无效：露出真实页等自愈重捕。
        guard !visible.contains(where: { $0.isLoading }) else {
            CurlLog.log("capture: webview loading, skip")
            return nil
        }
        var items: [CurlCompositeItem] = []
        items.reserveCapacity(visible.count)
        var primaryHref = ""
        for webView in visible {
            guard let image = try? await webView.takeSnapshot(configuration: nil),
                  let cgImage = image.cgImage else { continue }
            let bgColor = CurlGeometry.rgbaComponents(of: self.canvasColor(for: webView))
            if items.isEmpty {
                primaryHref = webView.url?.lastPathComponent ?? ""
            }
            items.append(CurlCompositeItem(
                frame: webView.convert(webView.bounds, to: view),
                cgImage: cgImage,
                bgColor: bgColor
            ))
        }
        guard let first = items.first else {
            CurlLog.log("capture: takeSnapshot failed")
            return nil
        }
        let scale = view.window?.screen.scale ?? UIScreen.main.scale
        return RawCurlCapture(
            bounds: view.bounds,
            scale: scale,
            primaryBG: first.bgColor,
            items: items,
            primaryHref: primaryHref
        )
    }

    private static func wrapBuiltSnapshot(_ built: BuiltCurlSnapshot, raw: RawCurlCapture) -> UIView {
        let fillComp = raw.primaryBG
        DiagnosticsLog.log(.canvas, "captureCanvas: href=\(raw.primaryHref) fill=(\(Int(fillComp.x*255)),\(Int(fillComp.y*255)),\(Int(fillComp.z*255))) count=\(raw.items.count)")
        CurlLog.log("capture: composite \(raw.items.count) webviews px=\(built.cgImage.width)x\(built.cgImage.height) bgTex=\(built.texture != nil)")
        let image = UIImage(cgImage: built.cgImage, scale: raw.scale, orientation: .up)
        return CurlSnapshotView(
            image: image,
            frame: raw.bounds,
            prebuiltTexture: built.texture,
            isBlankRejected: built.isBlank
        )
    }

    /// 用 WKWebView 官方 takeSnapshot 合成当前页快照：snapshotView / drawHierarchy
    /// 都拿不到远程渲染层的新帧（白图或定格加载帧），takeSnapshot 是唯一可靠路径；
    /// 整屏像素合成、纯白检测与 GPU 纹理上传全部在后台线程完成，不阻塞 120Hz 主线程。
    public func captureCurlPageView() async -> UIView? {
        guard let raw = await captureCurlPageRaw() else { return nil }
        let deviceBox = SendableDeviceBox(
            device: curlPager?.metalDevice,
            queue: curlPager?.metalCommandQueue,
            executionGuard: curlPager?.executionGuard
        )
        let built = await Task.detached(priority: .userInitiated) { () -> BuiltCurlSnapshot? in
            guard let result = CurlMetalRenderer.buildCompositeSnapshot(
                device: deviceBox.device,
                bounds: raw.bounds,
                scale: raw.scale,
                primaryBG: raw.primaryBG,
                items: raw.items,
                fillBandsForMultiple: true,
                commandQueue: deviceBox.queue,
                executionGuard: deviceBox.executionGuard
            ) else { return nil }
            return BuiltCurlSnapshot(cgImage: result.cgImage, texture: result.texture, isBlank: result.isBlank)
        }.value
        guard let built else { return nil }
        return Self.wrapBuiltSnapshot(built, raw: raw)
    }

    public func resumeCurlTurnContinuation(_ moved: Bool, ticket: Int? = nil) {
        curlSync.resumeTurnContinuation(moved, ticket: ticket)
    }

    /// 卷页层吞掉了全部触摸，正文链接与脚注引用无法响应。
    /// 只在「这次点击不会翻页」时探测点击处的可交互元素，命中则派发 click 并吃掉这次点击；
    /// 翻页热区不探测，保证点击翻页仍是 0ms。
    public func activateInteractiveElementIfNeeded(at point: CGPoint, in bounds: CGRect) async -> Bool {
        guard !curlTapWouldTurnPage(at: point, in: bounds) else { return false }
        guard let root = navigator.view else { return false }
        let webViews = Self.collectWebViews(in: root).filter { root.bounds.intersects($0.convert($0.bounds, to: root)) }
        for webView in webViews {
            let local = webView.convert(point, from: root)
            guard webView.bounds.contains(local) else { continue }
            let zoom = webView.scrollView.zoomScale
            let script = """
            (function () {
                var e = document.elementFromPoint(\(local.x / zoom), \(local.y / zoom));
                if (!e) return null;
                var t = e.closest('a[href], [epub\\:type="noteref"], [role="doc-noteref"], [role="link"]');
                if (!t) return null;
                t.click();
                return t.tagName;
            })()
            """
            guard let result = try? await webView.evaluateJavaScript(script), !(result is NSNull) else { continue }
            CurlLog.log("tap: activated \(result)")
            return true
        }
        return false
    }

    /// 这次点击是否会翻页（判定与 handleTap 的热区逻辑保持一致）。
    private func curlTapWouldTurnPage(at point: CGPoint, in bounds: CGRect) -> Bool {
        guard !settingsStore.settings.scroll, bounds.width > 0 else { return false }
        let zones = interaction.layout
        if zones.preset == .custom {
            switch zones.action(at: point, in: bounds.size) {
            case .previousPage, .nextPage: return true
            case .toggleMenu, .none: return false
            }
        }
        let edgeRatio = defaults.object(forKey: AppConfigKeys.readingEdge.rawKey) as? Double ?? AppConfigKeys.readingEdge.defaultValue
        let xRatio = Double(point.x / bounds.width)
        return xRatio <= edgeRatio || xRatio >= 1.0 - edgeRatio
    }

    #if DEBUG
    public var debugCurlPager: MetalCurlPager? { curlPager }
    public var debugHasCurlResyncTask: Bool { curlSync.resyncTask != nil }
    public func debugInstallCurlPager(_ pager: MetalCurlPager) {
        curlPager = pager
    }
    #endif
}
