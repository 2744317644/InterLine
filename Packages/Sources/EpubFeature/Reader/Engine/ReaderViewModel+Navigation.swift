import Foundation
import ReadiumNavigator
import ReadiumShared
import UIKit
import InterLineCore
import CurlEngine

// MARK: - 翻页、点击、目录、书签与阅读位置

extension ReaderViewModel {
    public func handleTap(at point: CGPoint, in bounds: CGRect) async -> Bool {
        let zones = interaction.layout
        let originYRatio: Float? = bounds.height > 0
            ? Float(min(max(point.y / bounds.height, 0.15), 0.85))
            : nil
        if !settingsStore.settings.scroll {
            if zones.preset == .custom {
                switch zones.action(at: point, in: bounds.size) {
                case .previousPage:
                    hideChrome()
                    _ = await turnPage(forward: false, originYRatio: originYRatio)
                case .nextPage:
                    hideChrome()
                    _ = await turnPage(forward: true, originYRatio: originYRatio)
                case .toggleMenu:
                    isChromeVisible.toggle()
                case .none:
                    break
                }
                return true
            }

            let style = settingsStore.settings.resolvedPageTurnStyle
            // slide 也自管边缘点击：Readium 内置边缘翻页在动画期间会忽略点击，连点会丢。
            if style == .curl || style == .fastFade || style == .slide, bounds.width > 0 {
                let edgeRatio = UserDefaults.standard.object(forKey: AppConfigKeys.readingEdge.rawKey) as? Double ?? AppConfigKeys.readingEdge.defaultValue
                let xRatio = Double(point.x / bounds.width)
                let isRTL = navigator.presentation.readingProgression == .rtl
                if xRatio <= edgeRatio {
                    hideChrome()
                    _ = await turnPage(forward: isRTL, originYRatio: originYRatio)
                    return true
                } else if xRatio >= 1.0 - edgeRatio {
                    hideChrome()
                    _ = await turnPage(forward: !isRTL, originYRatio: originYRatio)
                    return true
                }
            }
        }
        isChromeVisible.toggle()
        return true
    }

    /// 连续点击翻页保留的最大待执行槽位数（委托至 `TurnQueueCoordinator`）。
    public static let maxPendingTurns = TurnQueueCoordinator.maxPendingTurns

    @discardableResult
    public func turnPage(forward: Bool, animated: Bool? = nil, originYRatio: Float? = nil) async -> Bool {
        let pace = turnQueue.recordTap()
        // 串行化 + 单槽覆盖：
        // - 动画时长（`PageTurnPaceTracker`：单次卷页 0.24–0.42s / 滑动 0.22–0.36s）短于一般连点节奏，连翻时收紧到最快约 0.24s / 0.22s；
        // - 若恰逢前一次尚未落定（或跨章加载），立刻把在飞动画无级加速到 45–100ms 收尾，
        //   且待播槽位只保留最新 1 击，确保「最后按下的那一刻就是最后一次翻页」。
        if let active = turnQueue.activeTask {
            let replaced = turnQueue.replacePending(
                TurnQueueCoordinator.Request(
                    forward: forward,
                    animated: animated,
                    originYRatio: originYRatio,
                    pace: pace
                )
            )
            let style = settingsStore.settings.resolvedPageTurnStyle
            DiagnosticsLog.log(
                .turn,
                "queue: forward=\(forward) pending=\(turnQueue.pending.count) replaced=\(replaced) style=\(style) pace=\(String(format: "%.2f", pace.factor))"
            )
            if !settingsStore.settings.scroll {
                if (style == .curl || style == .slide), let pager = curlPager {
                    pager.accelerateActiveTurn(
                        targetDuration: pace.accelerateDuration,
                        handoffThreshold: MetalCurlPager.overlapHandoffThreshold(forPaceFactor: pace.factor)
                    )
                } else if style == .slide {
                    accelerateActiveSlideTransition(targetDuration: pace.accelerateDuration)
                }
            }
            return await active.value
        }
        let runID = turnQueue.beginRun()
        let task = Task { [weak self] () -> Bool in
            guard let self else { return false }
            self.curlSync.healAttempts = 0
            var moved = await self.performTurn(
                forward: forward,
                animated: animated,
                originYRatio: originYRatio,
                pace: pace
            )
            while !Task.isCancelled, let next = self.turnQueue.popNextPending() {
                // 直接使用该次点击记录的 pace，避免跨章稍慢时平滑节奏超时回退到 0.36s 导致最后一页突然变慢。
                moved = await self.performTurn(
                    forward: next.forward,
                    animated: next.animated,
                    originYRatio: next.originYRatio,
                    pace: next.pace
                )
            }
            // 只有当前运行代次才能清理 activeTask 并刷新延迟 UI：取消后新起的任务可能已经接管，
            // 旧任务离场时不得把新任务的 activeTask 清空，也不能抢跑新运行代次的 UI 刷新。
            let ownsRun = self.turnQueue.finishRun(runID)
            guard ownsRun else { return moved }
            self.flushDeferredRapidLocationUIIfNeeded()
            self.flushDeferredPageBackgroundSyncIfIdle()
            // 快翻连点或跨章单页翻页停手后若邻页纹理空缺，立即在后台静默补齐，确保下一次单点或手动拖页 0 延迟起手。
            if let pager = self.curlPager,
               self.settingsStore.settings.resolvedPageTurnStyle == .curl,
               !self.settingsStore.settings.scroll,
               (pager.needsNext || pager.needsPrevious) {
                self.refreshCurlSnapshots(resyncCurrent: false)
            }
            return moved
        }
        turnQueue.activeTask = task
        return await task.value
    }

    public func cancelPendingTurns() {
        turnQueue.cancelAll()
        stopActiveSlideTransition()
        pageTurnOverlay?.removeFromSuperview()
        pageTurnOverlay = nil
        curlSync.invalidateInFlightState(clearSnapshotLocator: true, resetCommitResync: true)
        syncCurlMaskingState()
        curlPager?.reset()
        curlPager?.clearNeighbors()
        curlSync.resumeTurnContinuation(false)
    }

    /// 判断当前翻页是否允许借用快翻纯白占位动画起飞：
    /// 仅在卷页模式下、未到达对应方向全书首/末页边界、确实因快翻/跨章跳过该侧邻页捕获且当前页纹理有效时放行，
    /// 彻底杜绝第一页往回翻或最后一页往前翻空播翻页动画。
    public func canUseRapidCurlPlaceholder(
        forward: Bool,
        style: ReaderPageTurnStyle,
        pace: PageTurnPaceTracker.Pace,
        pager: MetalCurlPager
    ) -> Bool {
        let atBoundary = forward ? isAtLastPageOfBook() : isAtFirstPageOfBook()
        guard !atBoundary else { return false }
        let skippedTarget = forward ? curlSkippedNextForRapid : curlSkippedPreviousForRapid
        let isRapidPace = pace.factor < 0.72 || !pendingTurns.isEmpty
        return style == .curl
            && skippedTarget
            && !pager.needsCurrent
            && (isRapidPace || !pager.canAnimateTurn(forward: forward))
    }

    public func performTurn(
        forward: Bool,
        animated: Bool?,
        originYRatio: Float? = nil,
        pace: PageTurnPaceTracker.Pace = PageTurnPaceTracker.relaxedPace
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let shouldAnimate = (animated ?? settingsStore.settings.isPageTurnAnimated)
            && !UIAccessibility.isReduceMotionEnabled
        let style = settingsStore.settings.resolvedPageTurnStyle

        if shouldAnimate, !settingsStore.settings.scroll, (style == .curl || style == .slide), let pager = curlPager {
            // 先等上一次手势翻页的真实翻页落定（它结束时会启动新一轮预捕获），再等预捕获完成；
            // 两个等待都带超时，避免旧任务永不返回时把新一轮翻页永远堵死。
            let commitFinished = await CurlSyncCoordinator.waitForCompletion(of: curlSync.commitTask, timeout: 2.5)
            if !commitFinished {
                CurlLog.log("turn: wait commit timeout")
                curlSync.commitTask?.cancel()
                curlSync.commitTask = nil
                curlSync.commitNeedsResync = true
            }
            let captureFinished = await CurlSyncCoordinator.waitForCompletion(of: curlSync.captureTask, timeout: 3.0)
            if !captureFinished {
                CurlLog.log("turn: wait capture timeout")
                curlSync.invalidateInFlightState(clearSnapshotLocator: true, resetCommitResync: false)
            }
            guard !Task.isCancelled else { return false }
            // 仅在「上次快翻/跨章确实跳过了对应侧邻页捕获」且「未到达全书首/末页」时才允许占位起飞；
            // 真正停在第一页往回翻或最后一页往前翻时绝不空播任何翻页动画。
            let atBoundary = forward ? isAtLastPageOfBook() : isAtFirstPageOfBook()
            if atBoundary {
                curlSync.setSkippedForRapid(forward: forward, skipped: false)
                pendingTurns.removeAll()
            }
            let isRapidPace = pace.factor < 0.72 || !pendingTurns.isEmpty
            let allowRapidPlaceholder = canUseRapidCurlPlaceholder(
                forward: forward,
                style: style,
                pace: pace,
                pager: pager
            )
            if curlPager === pager, !atBoundary, (pager.canAnimateTurn(forward: forward) || allowRapidPlaceholder) {
                let usingPlaceholder = !pager.canAnimateTurn(forward: forward) && allowRapidPlaceholder
                let ticket = curlSync.beginTurnTicket()
                var animatedTurn = false
                let duration = style == .slide ? pace.slideDuration : pace.curlDuration
                let moved = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    curlSync.turnContinuation = continuation
                    if pager.animateTurn(
                        forward: forward,
                        duration: duration,
                        originYRatio: originYRatio,
                        allowRapidPlaceholder: usingPlaceholder
                    ) {
                        animatedTurn = true
                        beginCurlProgrammaticPrefetch(
                            forward: forward,
                            ticket: ticket,
                            rapidPlaceholder: usingPlaceholder,
                            isRapidPace: isRapidPace
                        )
                    } else {
                        curlSync.resumeTurnContinuation(false, ticket: ticket)
                    }
                }
                if animatedTurn {
                    CurlLog.log("turn: \(style) animate forward=\(forward) dur=\(String(format: "%.3f", duration)) moved=\(moved)")
                    return moved
                }
                // 翻页层暂不可动（系统仍在收尾上一次转场等）：清掉残留动画状态，退回直接翻页并重同步，
                // 避免点击被静默丢弃。
                CurlLog.log("turn: animateTurn refused forward=\(forward) style=\(style)")
                if curlPager === pager { pager.reset() }
            }
            if curlPager === pager {
                // 没有邻居快照（边界 / 捕获失败）：翻页层盖在阅读视图上，
                // 不能在它下面做覆盖层过渡（用户看不到），直接翻页后重新同步快照。
                let moved = await navigatorGoWithTimeout(forward: forward, animated: false)
                CurlLog.log("turn: \(style) no-snapshot direct forward=\(forward) moved=\(moved)")
                if moved { refreshCurlSnapshots(resyncCurrent: true) }
                return moved
            }
        }

        if shouldAnimate, !settingsStore.settings.scroll, style == .slide {
            highRefresh?.pulse(reason: .pageTurnTransition, duration: pace.slideDuration + 0.12)
            return await turnPageWithSteplessSlide(forward: forward, duration: pace.slideDuration)
        }

        if shouldAnimate, !settingsStore.settings.scroll, (style == .curl || style == .fastFade) {
            highRefresh?.pulse(reason: .pageTurnTransition, duration: 0.38)
            return await turnPageWithSnapshotTransition(forward: forward, style: style, pace: pace)
        }

        let options = NavigatorGoOptions(animated: shouldAnimate)
        if shouldAnimate {
            highRefresh?.pulse(reason: .pageTurnTransition, duration: 0.35)
        }
        CurlLog.log("turn: navigator direct forward=\(forward) animated=\(shouldAnimate) style=\(style) expectedNoAnim=\(!shouldAnimate)")
        return await navigatorGoWithTimeout(forward: forward, animated: shouldAnimate)
    }

    /// 直接翻页带超时保护：Readium 的 goForward/goBackward 在重建或内容进程异常时可能永不 resolve，
    /// 超时返回 false 并取消底层任务，避免 turnTask 永久挂起阻断后续翻页。
    private func navigatorGoWithTimeout(forward: Bool, animated: Bool, timeout: Double = 2.5) async -> Bool {
        guard !Task.isCancelled else { return false }
        let target = navigator
        let options = NavigatorGoOptions(animated: animated)
        let task = Task { @MainActor in
            forward
                ? await target.goForward(options: options)
                : await target.goBackward(options: options)
        }
        guard let moved = await CurlSyncCoordinator.waitForValue(of: task, timeout: timeout) else {
            task.cancel()
            CurlLog.log("direct go timeout forward=\(forward) animated=\(animated)")
            return false
        }
        return moved
    }

    /// 滑动模式无级调速点击翻页：
    /// 用 120Hz `UIViewPropertyAnimator` 驱动旧页快照按当前点击节奏（0.085s–0.30s）平滑滑出，
    /// 露出底层已提交的新页；连点中途到来时从真实 presentation 坐标单调接管加速，杜绝换曲线倒退回跳。
    private func turnPageWithSteplessSlide(forward: Bool, duration: TimeInterval) async -> Bool {
        let options = NavigatorGoOptions(animated: false)
        guard let view = navigator.view,
              view.window != nil,
              view.bounds.width > 1, view.bounds.height > 1,
              let overlay = view.snapshotView(afterScreenUpdates: false) else {
            // 未上窗（单测等）或截不到旧画面时回退 Readium 原生滑动动画。
            CurlLog.log("turn: slide native fallback forward=\(forward)")
            return await navigatorGoWithTimeout(forward: forward, animated: true)
        }

        stopActiveSlideTransition()
        pageTurnOverlay?.removeFromSuperview()
        pageTurnOverlay = nil

        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.isUserInteractionEnabled = false
        overlay.layer.shadowColor = UIColor.black.cgColor
        overlay.layer.shadowOpacity = 0.14
        overlay.layer.shadowRadius = 10
        overlay.layer.shadowOffset = .zero
        view.addSubview(overlay)
        pageTurnOverlay = overlay

        let navTask = Task { @MainActor [weak self] in
            guard let self else { return false }
            return forward
                ? await self.navigator.goForward(options: options)
                : await self.navigator.goBackward(options: options)
        }
        guard let moved = await CurlSyncCoordinator.waitForValue(of: navTask, timeout: 2.0) else {
            navTask.cancel()
            overlay.removeFromSuperview()
            if pageTurnOverlay === overlay { pageTurnOverlay = nil }
            CurlLog.log("turn: slide navigator go timeout forward=\(forward)")
            return false
        }
        guard moved else {
            overlay.removeFromSuperview()
            if pageTurnOverlay === overlay { pageTurnOverlay = nil }
            return false
        }

        view.layoutIfNeeded()
        if hasLoadingVisibleWebView() {
            let deadline = ContinuousClock.now + .milliseconds(120)
            while ContinuousClock.now < deadline, !Task.isCancelled, hasLoadingVisibleWebView() {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try? await Task.sleep(for: .milliseconds(18))
        guard pageTurnOverlay === overlay, overlay.superview === view else { return true }
        guard !Task.isCancelled else {
            overlay.removeFromSuperview()
            if pageTurnOverlay === overlay { pageTurnOverlay = nil }
            return true
        }

        let isRTL = navigator.presentation.readingProgression == .rtl
        let slideLeft = isRTL ? !forward : forward
        let shiftX = slideLeft ? -view.bounds.width : view.bounds.width
        activeSlideTargetX = shiftX

        let timing = UICubicTimingParameters(
            controlPoint1: CGPoint(x: 0.25, y: 0.90),
            controlPoint2: CGPoint(x: 0.35, y: 1.00)
        )
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        animator.addAnimations {
            overlay.transform = CGAffineTransform(translationX: shiftX, y: 0)
        }
        slideAnimator = animator
        CurlLog.log("turn: slide stepless forward=\(forward) rtl=\(isRTL) shiftX=\(Int(shiftX)) dur=\(String(format: "%.3f", duration))")
        // 动画完成回调若因意外被跳过，看门狗兜底清理覆盖层并恢复等待者，防止点按永久停摆。
        let watchdog = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(Int((duration + 0.9) * 1000)))
            guard let self, !Task.isCancelled,
                  self.pageTurnOverlay === overlay,
                  self.slideTransitionContinuation != nil else { return }
            CurlLog.log("turn: slide completion watchdog forward=\(forward)")
            if let animator = self.slideAnimator { animator.stopAnimation(true) }
            self.slideAnimator = nil
            self.finishSlideOverlay(overlay, animator: nil)
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            slideTransitionContinuation = continuation
            animator.addCompletion { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.finishSlideOverlay(overlay, animator: animator)
                }
            }
            animator.startAnimation()
        }
        watchdog.cancel()
        return true
    }

    private func finishSlideOverlay(_ overlay: UIView, animator: UIViewPropertyAnimator?) {
        overlay.removeFromSuperview()
        if pageTurnOverlay === overlay { pageTurnOverlay = nil }
        if animator == nil || slideAnimator === animator {
            slideAnimator = nil
            activeSlideTargetX = 0
        }
        let cont = slideTransitionContinuation
        slideTransitionContinuation = nil
        cont?.resume()
    }

    /// 单调加速在飞滑页：读取当前屏幕真实 `presentation()` 位置并沿原目标方向收尾，
    /// 绝不调用 `continueAnimation(withTimingParameters:)` 换曲线，彻底杜绝连点时页面倒退闪出反向动画。
    private func accelerateActiveSlideTransition(targetDuration: Double) {
        guard let animator = slideAnimator, animator.isRunning, let overlay = pageTurnOverlay else { return }
        let clamped = min(max(targetDuration, 0.045), 0.16)
        let remaining = animator.duration * Double(1.0 - animator.fractionComplete)
        guard remaining > clamped + 0.01 else { return }

        let targetX = activeSlideTargetX
        let rawTx = overlay.layer.presentation()?.affineTransform().tx ?? overlay.transform.tx
        // 严格钳制在 [0, targetX] 单调区间内，保证视觉位移只进不退。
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
        if let animator = slideAnimator {
            animator.stopAnimation(true)
            slideAnimator = nil
        }
        activeSlideTargetX = 0
        let cont = slideTransitionContinuation
        slideTransitionContinuation = nil
        cont?.resume()
    }

    /// 卷页兜底 / 快速淡入淡出翻页：先把当前画面截成覆盖层盖在阅读视图上，无动画翻页后再让覆盖层按当前节奏退场。
    /// 这样 `UIView.transition` 的「旧状态」一定是翻页前的画面，而不会变成翻页完成后自己过渡到自己。
    private func turnPageWithSnapshotTransition(
        forward: Bool,
        style: ReaderPageTurnStyle,
        pace: PageTurnPaceTracker.Pace
    ) async -> Bool {
        let options = NavigatorGoOptions(animated: false)
        guard let view = navigator.view,
              view.bounds.width > 1, view.bounds.height > 1,
              let overlay = view.snapshotView(afterScreenUpdates: false) else {
            // 截不到旧画面时退回无动画翻页，避免出现空白闪帧。
            return forward
                ? await navigator.goForward(options: options)
                : await navigator.goBackward(options: options)
        }

        // 上一次翻页的覆盖层若还在退场，先移除，避免两层旧画面叠加。
        pageTurnOverlay?.removeFromSuperview()
        pageTurnOverlay = nil

        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.isUserInteractionEnabled = false
        view.addSubview(overlay)
        pageTurnOverlay = overlay

        let moved = forward
            ? await navigator.goForward(options: options)
            : await navigator.goBackward(options: options)
        guard moved else {
            // 已在边界：底下画面没变，直接撤掉覆盖层。
            overlay.removeFromSuperview()
            if pageTurnOverlay === overlay { pageTurnOverlay = nil }
            return false
        }

        // 覆盖层挡住了新页，等 WebView 把新页提交到图层后再开始过渡，
        // 否则过渡的「新状态」仍是旧画面，退场后会再跳一次。
        view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(24))
        guard pageTurnOverlay === overlay, overlay.superview === view else { return true }
        guard !Task.isCancelled else {
            overlay.removeFromSuperview()
            if pageTurnOverlay === overlay { pageTurnOverlay = nil }
            return true
        }

        let transitionOptions: UIView.AnimationOptions = style == .curl
            ? [forward ? .transitionCurlUp : .transitionCurlDown, .curveEaseInOut]
            : [.transitionCrossDissolve, .curveEaseOut]
        let duration: TimeInterval = style == .curl ? pace.curlDuration : pace.fastFadeDuration
        UIView.transition(with: view, duration: duration, options: transitionOptions) {
            overlay.removeFromSuperview()
        } completion: { [weak self] _ in
            if self?.pageTurnOverlay === overlay { self?.pageTurnOverlay = nil }
        }
        // 等过渡播完再返回，让排队的下一次翻页不会打断这次过渡（不依赖 completion，避免悬空）。
        try? await Task.sleep(for: .milliseconds(Int(duration * 1000) + 16))
        return true
    }

    /// 自动翻页与音量键共用：分页模式翻一页；连续滚动按可见屏高前进约一屏
    /// （保留 10% 重叠），到达资源边界后再切换资源，书末返回 false 停止。
    @discardableResult
    public func advance(forward: Bool) async -> Bool {
        hideChrome()
        guard settingsStore.settings.scroll, publication.metadata.layout != .fixed else {
            // 分页模式交给 turnPage 的 turnTask / pendingTurn 串行合并，连续按音量键不会被挡掉。
            return await turnPage(forward: forward)
        }
        guard !advancing else { return false }
        advancing = true
        defer { advancing = false }
        return await scrollByScreen(forward: forward)
    }

    private func scrollByScreen(forward: Bool) async -> Bool {
        guard let resource = navigator.viewport?.resources.first,
              let current = navigator.currentLocation ?? currentLocator,
              current.href.isEquivalentTo(resource.href) else { return false }
        let range = resource.progression
        let screen = range.upperBound - range.lowerBound
        // 章节切换、重排期间可能尚未收到有效视口。此时调用 goForward 会跳过整章。
        guard screen > 0 else { return false }
        let height = max(1, navigator.view.bounds.height)
        let inset = navigatorContentInset(navigator) ?? .zero
        let step = screen * 0.9 * Double(max(0.2, 1 - (inset.top + inset.bottom) / height))
        let target: Double
        if forward {
            if range.upperBound >= 1 - screen * 0.001 { return await turnPage(forward: true) }
            target = range.upperBound + step >= 1 ? 1 : range.lowerBound + step
        } else {
            if range.lowerBound <= screen * 0.001 { return await turnPage(forward: false) }
            target = max(0, range.lowerBound - step)
        }
        let destination = current.copy(locations: {
            $0.progression = target
            $0.position = nil
            $0.fragments = []
        }, text: {
            $0.highlight = nil
        })
        navigationTask?.cancel()
        scrollNavigationTask?.cancel()
        let activeNavigator = navigator
        let task = Task { @MainActor in await activeNavigator.go(to: destination) }
        scrollNavigationTask = task
        guard let moved = await CurlSyncCoordinator.waitForValue(of: task, timeout: 2.5) else {
            task.cancel()
            CurlLog.log("scroll: go(to:) timeout forward=\(forward)")
            return false
        }
        return moved
    }

    // MARK: - 阅读位置与书签

    public func loadPositionCount() async {
        guard positionCount == 0, let positions = try? await publication.positions().get() else { return }
        guard positionCount == 0 else { return }
        publicationPositions = positions
        positionCount = positions.count
        var starts: [Double] = []
        var lastHref: String?
        for position in positions {
            guard let total = position.locations.totalProgression else { continue }
            if position.href.string != lastHref {
                if total > 0 { starts.append(total) }
                lastHref = position.href.string
            }
        }
        chapterStarts = starts
        positionTotalProgressions = positions.map { $0.locations.totalProgression ?? -1 }
        if tocEntries.isEmpty {
            tocEntries = await tableOfContents()
        }
        guard !Task.isCancelled else { return }
        let points = positions.map { position in
            ReadingPositionPoint(
                resourcePath: Self.resourcePath(position.href.string),
                fragments: position.locations.fragments.map { ReadingPositionIndex.normalizedFragment($0) },
                position: position.locations.position,
                totalProgression: position.locations.totalProgression
            )
        }
        let tocRefs = tocEntries.map {
            ReadingTOCReference(key: $0.id.uuidString, title: $0.title, href: $0.link.url().string)
        }
        // 目录→位置匹配是 O(目录条目×位置数)，大书一次性预处理放主线程外。
        let built = await Task.detached(priority: .utility) {
            () -> (chapters: [ReadingChapterStart], starts: [String: Int], byResource: [String: [Int]]) in
            let byResource = ReadingPositionIndex.positionsByResource(points)
            let starts = ReadingPositionIndex.startingPositions(points: points, toc: tocRefs)
            let chapters = ReadingPositionIndex.chapterIndex(points: points, toc: tocRefs)
            return (chapters, starts, byResource)
        }.value
        guard !Task.isCancelled else { return }
        positionsByResourcePath = built.byResource
        tocStartingPositions = Dictionary(uniqueKeysWithValues: built.starts.compactMap { key, value in
            UUID(uuidString: key).map { ($0, value) }
        })
        chapterIndex = built.chapters.map { ($0.title, $0.start) }
        updateChapterRemaining()
    }

    public func refreshPagination() {
        let enabled = settingsStore.settings.resolvedProgressUnit == .chapterPage
            && !settingsStore.settings.scroll
            && publication.metadata.layout != .fixed
        canvasCoordinator.refreshPagination(
            enabled: enabled,
            navigator: navigator,
            currentLocator: currentLocator,
            isCurrentNavigator: { [weak self] nav in self?.navigator === nav },
            onUpdate: { [weak self] computed in
                guard let self else { return }
                if self.pagination != computed {
                    self.pagination = computed
                }
            }
        )
    }

    /// 提取当前可见页面的正文片段，供「自定义主题」顶部预览区实时渲染（与 Apple Books 一致）。
    public func currentPagePreviewText() async -> String? {
        guard publication.metadata.layout != .fixed else { return nil }
        let script = """
        (() => {
          const vw = window.innerWidth || 0;
          const vh = window.innerHeight || 0;
          if (!vw || !vh) return '';
          const intersects = (r) => r.width > 0 && r.height > 0 && r.right > 2 && r.left < vw - 2 && r.bottom > 2 && r.top < vh - 2;
          const blocks = document.querySelectorAll('p, blockquote, li, h1, h2, h3, h4, div');
          const lines = [];
          let total = 0;
          for (const el of blocks) {
            if (el.tagName === 'DIV' && el.querySelector('p, blockquote, li, div, h1, h2, h3, h4')) continue;
            const raw = (el.innerText || '').replace(/[ \\t]+/g, ' ').replace(/\\n+/g, '\\n').trim();
            if (!raw) continue;
            const rects = el.getClientRects();
            let anyVisible = false;
            for (const r of rects) { if (intersects(r)) { anyVisible = true; break; } }
            if (!anyVisible) continue;
            if (lines.length === 0 && rects.length > 1 && !intersects(rects[0])) {
              const range = document.createRange();
              const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
              let slice = '';
              let node;
              while ((node = walker.nextNode())) {
                if (node.nodeType === 1) {
                  if (node.tagName === 'BR' && slice.length > 0 && !slice.endsWith('\\n')) {
                    slice += '\\n';
                  }
                  continue;
                }
                const str = node.nodeValue || '';
                if (!str.trim()) continue;
                range.selectNodeContents(node);
                const nr = range.getClientRects();
                let nodeVis = false;
                for (const r of nr) { if (intersects(r)) { nodeVis = true; break; } }
                if (!nodeVis) continue;
                let lo = 0, hi = str.length;
                range.setStart(node, 0);
                range.setEnd(node, Math.min(1, str.length));
                if (!intersects(range.getBoundingClientRect())) {
                  while (lo < hi) {
                    const mid = (lo + hi) >> 1;
                    range.setStart(node, mid);
                    range.setEnd(node, Math.min(mid + 1, str.length));
                    const b = range.getBoundingClientRect();
                    if (b.right <= 2 || b.bottom <= 2) lo = mid + 1; else hi = mid;
                  }
                }
                slice += str.slice(lo);
                if (slice.length >= 320) break;
              }
              const cleaned = slice.replace(/[ \\t]+/g, ' ').replace(/\\n[ \\t]+/g, '\\n').replace(/\\n+/g, '\\n').trim();
              if (cleaned) {
                lines.push(cleaned);
                total += cleaned.length;
              }
            } else {
              lines.push(raw);
              total += raw.length;
            }
            if (total >= 320) break;
          }
          if (lines.length > 0) return lines.join('\\n');
          return (document.body ? (document.body.innerText || '') : '').replace(/[ \\t]+/g, ' ').trim().slice(0, 320);
        })()
        """
        guard case let .success(result) = await navigator.evaluateJavaScript(script),
              let raw = result as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    public func updateChapterRemaining() {
        guard let current = currentLocator else { chapterRemainingPages = 0; return }
        let resource = Self.resourcePath(current.href.string)
        guard let indices = positionsByResourcePath[resource] else { chapterRemainingPages = 0; return }
        // 同一资源的位置在位置表内连续且按位置递增，二分找第一个 > 当前。
        if let position = current.locations.position {
            var low = 0, high = indices.count - 1, answer = indices.count
            while low <= high {
                let mid = (low + high) / 2
                let candidate = publicationPositions[indices[mid]].locations.position ?? Int.min
                if candidate > position {
                    answer = mid
                    high = mid - 1
                } else {
                    low = mid + 1
                }
            }
            chapterRemainingPages = indices.count - answer
            return
        }
        let progression = current.locations.progression ?? 0
        var low = 0, high = indices.count - 1, answer = indices.count
        while low <= high {
            let mid = (low + high) / 2
            let candidate = publicationPositions[indices[mid]].locations.progression ?? 0
            if candidate > progression {
                answer = mid
                high = mid - 1
            } else {
                low = mid + 1
            }
        }
        chapterRemainingPages = indices.count - answer
    }

    public var chapterRemainingLabel: String {
        if let pagination { return "本章还剩 \(pagination.count - pagination.page) 页" }
        return chapterRemainingPages > 0 ? "本章还剩 \(chapterRemainingPages) 个位置" : ""
    }

    public var progressUnit: ReaderProgressUnit {
        let preferred = settingsStore.settings.resolvedProgressUnit
        if preferred == .chapterPage, pagination != nil { return .chapterPage }
        return preferred != .percent && positionCount > 0 ? .position : .percent
    }

    public func progressLabel() -> String {
        if progressUnit == .chapterPage, let pagination {
            return "本章 \(pagination.page)/\(pagination.count) 页"
        }
        if progressUnit == .position {
            let estimate = min(positionCount, Int(min(1, max(0, totalProgression)) * Double(positionCount)) + 1)
            return "位置 \(currentLocator?.locations.position ?? estimate)/\(positionCount)"
        }
        return totalProgression.formatted(.percent.precision(.fractionLength(1)))
    }

    /// 紧凑单行底栏下方使用的精简页码（如「20/246」或「73.6%」）。
    public func compactProgressLabel() -> String {
        if progressUnit == .chapterPage, let pagination {
            return "\(pagination.page)/\(pagination.count)"
        }
        if progressUnit == .position {
            let estimate = min(positionCount, Int(min(1, max(0, totalProgression)) * Double(positionCount)) + 1)
            return "\(currentLocator?.locations.position ?? estimate)/\(positionCount)"
        }
        return totalProgression.formatted(.percent.precision(.fractionLength(1)))
    }

    public func seek(number: Int, unit: ReaderProgressUnit) {
        switch unit {
        case .position:
            guard (1...max(1, positionCount)).contains(number), number <= publicationPositions.count else { return }
            seek(to: publicationPositions[number - 1])
        case .chapterPage:
            guard let pagination, (1...pagination.count).contains(number), let current = currentLocator else { return }
            let target = current.copy(locations: {
                $0.progression = pagination.progression(for: number)
                $0.position = nil
                $0.fragments = []
                $0.totalProgression = nil
            }, text: { $0.highlight = nil })
            seek(to: target, forceReturn: abs(number - pagination.page) > 1)
        case .percent: break
        }
    }

    private func seek(to target: Locator, forceReturn: Bool = false) {
        let origin = currentLocator
        clearJumpBack()
        navigationTask?.cancel()
        navigationTask = Task { [weak self, navigator] in
            let goTask = Task { @MainActor in await navigator.go(to: target) }
            let moved = await CurlSyncCoordinator.waitForValue(of: goTask, timeout: 3.0)
            if moved == nil {
                goTask.cancel()
                CurlLog.log("seek: go(to:) timeout")
                if let self, self.navigator === navigator {
                    self.rebuildNavigator()
                }
                return
            }
            guard !Task.isCancelled, moved == true, !Task.isCancelled,
                  let self, let origin else { return }
            if forceReturn || origin.href != target.href ||
                abs((origin.locations.totalProgression ?? 0) - (target.locations.totalProgression ?? self.totalProgression)) > 0.02 {
                self.offerJumpBack(to: origin)
            }
        }
    }

    /// 拖动预览第一行：目标章节名。
    public func scrubPreviewChapterTitle(_ progression: Double) -> String? {
        chapterTitle(atProgression: min(1, max(0, progression)))
    }

    /// 拖动预览第二行：目标位置（与底栏页码同一口径）。
    public func scrubPreviewPositionLabel(_ progression: Double) -> String {
        let value = min(1, max(0, progression))
        guard positionCount > 0 else { return value.formatted(.percent.precision(.fractionLength(1))) }
        return "位置 \(scrubPreviewPosition(value))/\(positionCount)"
    }

    /// 目标进度对应的位置编号：按阅读位置表就近取整，位置表缺失时按比例估算。
    private func scrubPreviewPosition(_ progression: Double) -> Int {
        let estimate = max(1, min(positionCount, Int(progression * Double(positionCount)) + 1))
        guard let index = ReadingPositionIndex.lastIndex(atOrBefore: progression, in: positionTotalProgressions) else {
            return estimate
        }
        return publicationPositions[index].locations.position ?? estimate
    }

    /// 拖动预览的章节名：优先按目录条目的起始进度定位所在章节，任何位置都能命中；
    /// 目录不可用时回退到位置自身、所在资源首个位置或目录匹配。
    private func chapterTitle(atProgression progression: Double) -> String? {
        let value = min(1, max(0, progression))
        if !chapterIndex.isEmpty {
            let starts = chapterIndex.map(\.start)
            if let index = ReadingPositionIndex.lastIndex(atOrBefore: value, in: starts) {
                return chapterIndex[index].title
            }
            return chapterIndex[0].title
        }
        guard !publicationPositions.isEmpty else { return nil }
        let matchedIndex = ReadingPositionIndex.lastIndex(atOrBefore: value, in: positionTotalProgressions) ?? 0
        let locator = publicationPositions[matchedIndex]
        let title = locator.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !title.isEmpty { return title }
        // 同一资源（章节文件）的首个位置常带资源标题。
        let resource = Self.resourcePath(locator.href.string)
        if let first = publicationPositions.first(where: { Self.resourcePath($0.href.string) == resource }),
           let firstTitle = first.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !firstTitle.isEmpty {
            return firstTitle
        }
        return ReaderContentsIndex.currentEntry(in: tocEntries, locator: locator)?.title
    }

    /// 目录条目 → 起始进度：取条目所在资源（带锚点时要求命中锚点）的首个位置。
    private func buildChapterIndex() -> [(title: String, start: Double)] {
        guard !publicationPositions.isEmpty, !tocEntries.isEmpty else { return [] }
        let points = publicationPositions.map { position in
            ReadingPositionPoint(
                resourcePath: Self.resourcePath(position.href.string),
                fragments: position.locations.fragments.map { ReadingPositionIndex.normalizedFragment($0) },
                position: position.locations.position,
                totalProgression: position.locations.totalProgression
            )
        }
        let tocRefs = tocEntries.map {
            ReadingTOCReference(key: $0.id.uuidString, title: $0.title, href: $0.link.url().string)
        }
        return ReadingPositionIndex.chapterIndex(points: points, toc: tocRefs).map { ($0.title, $0.start) }
    }

    /// 返回目录条目对应的起始页码/位置编号（用于章节列表右侧页码显示）。
    public func startingPosition(for entry: TOCEntry) -> Int? {
        if let cached = tocStartingPositions[entry.id] { return cached }
        guard !publicationPositions.isEmpty else { return nil }
        let points = publicationPositions.map { position in
            ReadingPositionPoint(
                resourcePath: Self.resourcePath(position.href.string),
                fragments: position.locations.fragments.map { ReadingPositionIndex.normalizedFragment($0) },
                position: position.locations.position,
                totalProgression: position.locations.totalProgression
            )
        }
        let tocRefs = tocEntries.map {
            ReadingTOCReference(key: $0.id.uuidString, title: $0.title, href: $0.link.url().string)
        }
        return ReadingPositionIndex.startingPositions(points: points, toc: tocRefs)[entry.id.uuidString]
    }

    /// 目录顶部副标题（如「第 268/347 页」；位置表未就绪时回退百分比）。
    public var headerPageSummary: String {
        if positionCount > 0 {
            let estimate = max(1, min(positionCount, Int(min(1, max(0, totalProgression)) * Double(positionCount)) + 1))
            let current = currentLocator?.locations.position ?? estimate
            return "第 \(current)/\(positionCount) 页"
        }
        return totalProgression.formatted(.percent.precision(.fractionLength(1)))
    }

    private static func resourcePath(_ href: String) -> String {
        ReadingPositionIndex.resourcePath(href)
    }

    private static func fragment(of href: String) -> String? {
        ReadingPositionIndex.fragment(of: href)
    }

    public var visibleBookmark: Locator? {
        guard let currentLocator else { return nil }
        return bookmarks.first { mark in
            guard mark.href.isEquivalentTo(currentLocator.href) else { return false }
            let point = mark.locations.progression ?? 0
            let start = currentLocator.locations.progression ?? 0
            if abs(point - start) < 0.000001 { return true }
            // 字号变化后，同一个书签可能已经不在屏幕的第一行。
            guard let range = navigator.viewport?.resources.first(where: { $0.href.isEquivalentTo(mark.href) })?.progression else { return false }
            return point >= range.lowerBound && point < range.upperBound
        }
    }

    public func toggleBookmark() {
        guard let currentLocator else { return }
        var updated = bookmarks
        if let mark = visibleBookmark {
            updated.removeAll { $0 == mark }
        } else {
            updated.append(currentLocator)
            updated.sort { ($0.locations.totalProgression ?? 0) < ($1.locations.totalProgression ?? 0) }
        }
        saveBookmarks(updated)
    }

    public func deleteBookmark(_ mark: Locator) {
        saveBookmarks(bookmarks.filter { $0 != mark })
    }

    private func saveBookmarks(_ updated: [Locator]) {
        guard canSaveBookmarks else {
            bookmarkError = "原有书签无法完整读取，暂时无法修改。"
            return
        }
        let previous = book.bookmarkData
        let previousTombstones = book.bookmarkTombstones
        do {
            let encoded = try JSONEncoder().encode(updated.map { try $0.jsonData() })
            book.bookmarkData = encoded
            book.bookmarkTombstones = BookmarkSync.recordEdits(
                kind: "book",
                previous: previous,
                updated: encoded,
                existingTombstones: previousTombstones
            )
            try context.save()
            bookmarks = updated
        } catch {
            book.bookmarkData = previous
            book.bookmarkTombstones = previousTombstones
            bookmarkError = "无法保存书签，请稍后重试。"
        }
    }

    // MARK: - 目录

    public func tableOfContents() async -> [TOCEntry] {
        let links = (try? await publication.tableOfContents().get()) ?? []
        var entries: [TOCEntry] = []
        func flatten(_ links: [Link], depth: Int) {
            for link in links {
                entries.append(TOCEntry(
                    title: link.title ?? link.url().string,
                    link: link,
                    depth: depth
                ))
                flatten(link.children, depth: depth + 1)
            }
        }
        flatten(links, depth: 0)

        // 没有目录时回退到 spine（readingOrder）。
        if entries.isEmpty {
            entries = publication.readingOrder.enumerated().map { index, link in
                TOCEntry(
                    title: link.title ?? "第 \(index + 1) 节",
                    link: link,
                    depth: 0
                )
            }
        }
        return entries
    }

    public func go(to link: Link) {
        clearJumpBack()
        navigationTask?.cancel()
        navigationTask = Task { [navigator] in _ = await navigator.go(to: link) }
    }

    public func go(to locator: Locator) {
        clearJumpBack()
        navigationTask?.cancel()
        navigationTask = Task { [navigator] in _ = await navigator.go(to: locator) }
    }

    public func seek(toProgression progression: Double) {
        clearJumpBack()
        let origin = currentLocator
        let target = min(1, max(0, progression))
        navigationTask?.cancel()
        navigationTask = Task { [weak self, navigator, publication] in
            if let locator = await publication.locate(progression: target), !Task.isCancelled {
                let moved = await navigator.go(to: locator)
                if moved, !Task.isCancelled, let self, let origin,
                   abs((origin.locations.totalProgression ?? 0) - target) > 0.02 {
                    self.offerJumpBack(to: origin)
                }
            }
        }
    }

    /// 大幅跳转后 6 秒内可一键回到原章节原位置。
    public func offerJumpBack(to locator: Locator) {
        jumpBackTask?.cancel()
        jumpBackLocator = locator
        jumpBackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.jumpBackLocator = nil
        }
    }

    public func jumpBack() {
        guard let locator = jumpBackLocator else { return }
        clearJumpBack()
        navigationTask?.cancel()
        navigationTask = Task { [navigator] in _ = await navigator.go(to: locator) }
    }

    public func clearJumpBack() {
        jumpBackTask?.cancel()
        jumpBackLocator = nil
        // 任何新的导航（进度条跳转、目录、书签、返回原位置）都要取消进行中的滚动导航与排队翻页。
        scrollNavigationTask?.cancel()
        cancelPendingTurns()
    }
}
