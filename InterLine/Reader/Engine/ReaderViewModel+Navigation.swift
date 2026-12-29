import Foundation
import ReadiumNavigator
import ReadiumShared
import UIKit

// MARK: - 翻页、点击、目录、书签与阅读位置

extension ReaderViewModel {
    func handleTap(at point: CGPoint, in bounds: CGRect) async -> Bool {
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
                let edgeRatio = UserDefaults.standard.object(forKey: "reading.edge") as? Double ?? 0.3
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

    /// 连续点击翻页保留逐页无级调速动画的最大队列深度；仅超过此阈值（极端高频狂点）时合并中间页快进。
    static let animatedContinuousTurnLimit = 5

    @discardableResult
    func turnPage(forward: Bool, animated: Bool? = nil, originYRatio: Float? = nil) async -> Bool {
        let pace = pageTurnPace.recordTap()
        // 串行化：翻页动画进行中把点击逐个排队，每次点击都计数并依次翻页，不丢请求。
        // 动画时长随连续点击节奏无级连续缩放（卷页 0.38s→0.10s / 滑动 0.32s→0.10s），同时无级加速在飞的上一页。
        if let active = turnTask {
            pendingTurns.append((forward: forward, animated: animated, originYRatio: originYRatio, pace: pace))
            let style = settingsStore.settings.resolvedPageTurnStyle
            DiagnosticsLog.log(.turn, "queue: forward=\(forward) pending=\(pendingTurns.count) style=\(style) pace=\(String(format: "%.2f", pace.factor))")
            if !settingsStore.settings.scroll {
                if style == .curl {
                    curlPager?.accelerateActiveTurn(targetDuration: pace.accelerateDuration)
                } else if style == .slide {
                    accelerateActiveSlideTransition(targetDuration: pace.accelerateDuration)
                }
            }
            return await active.value
        }
        let task = Task { [weak self] () -> Bool in
            guard let self else { return false }
            self.curlHealAttempts = 0
            var moved = await self.performTurn(
                forward: forward,
                animated: animated,
                originYRatio: originYRatio,
                pace: pace
            )
            var needsCurlResync = false
            while !Task.isCancelled, !self.pendingTurns.isEmpty {
                let style = self.settingsStore.settings.resolvedPageTurnStyle
                if style == .curl, !self.settingsStore.settings.scroll {
                    // 积压不超过阈值时按最新点击节奏逐页播放无级卷页动画；仅极端高频积压时合并快进中间页。
                    if self.pendingTurns.count <= Self.animatedContinuousTurnLimit {
                        let next = self.pendingTurns.removeFirst()
                        moved = await self.performTurn(
                            forward: next.forward,
                            animated: next.animated,
                            originYRatio: next.originYRatio,
                            pace: self.pageTurnPace.currentPace
                        )
                    } else {
                        let batch = self.pendingTurns
                        self.pendingTurns.removeAll()
                        var i = 0
                        while i < batch.count, !Task.isCancelled {
                            let direction = batch[i].forward
                            var j = i
                            while j < batch.count, batch[j].forward == direction { j += 1 }
                            if await self.performCurlBurstTurn(forward: direction, count: j - i) {
                                moved = true
                                needsCurlResync = true
                            }
                            i = j
                        }
                    }
                } else if self.pendingTurns.count <= Self.animatedContinuousTurnLimit {
                    // 滑动 / 淡入淡出模式：按最新点击节奏无级缩放时长，逐页保留平滑动画。
                    let next = self.pendingTurns.removeFirst()
                    moved = await self.performTurn(
                        forward: next.forward,
                        animated: next.animated,
                        originYRatio: next.originYRatio,
                        pace: self.pageTurnPace.currentPace
                    )
                } else {
                    let batch = self.pendingTurns
                    self.pendingTurns.removeAll()
                    let trailing = batch.last
                    let fastForward = batch.dropLast()
                    var i = 0
                    while i < fastForward.count, !Task.isCancelled {
                        let direction = fastForward[i].forward
                        var j = i
                        while j < fastForward.count, fastForward[j].forward == direction { j += 1 }
                        moved = await self.performBurstTurn(forward: direction, count: j - i)
                        i = j
                    }
                    if let trailing, !Task.isCancelled {
                        moved = await self.performTurn(
                            forward: trailing.forward,
                            animated: trailing.animated,
                            originYRatio: trailing.originYRatio,
                            pace: self.pageTurnPace.currentPace
                        )
                    }
                }
            }
            self.turnTask = nil
            if needsCurlResync, !Task.isCancelled {
                // 连点快进不经过 onCommitTurn：方向不匹配时残留的 curlPrefetch 会让 refreshCurlSnapshots
                // 的 guard 挡掉重同步，卷页层会一直隐藏。先等残留预捕获收尾，再重同步最终页快照。
                let stale = self.curlPrefetch
                self.curlPrefetch = nil
                await stale?.task?.value
                if self.curlPrefetch == nil { self.isCurlCapturing = false }
                self.refreshCurlSnapshots(resyncCurrent: true)
            }
            return moved
        }
        turnTask = task
        return await task.value
    }

    func cancelPendingTurns() {
        pendingTurns.removeAll()
        pageTurnPace.reset()
        turnTask?.cancel()
        turnTask = nil
        stopActiveSlideTransition()
        pageTurnOverlay?.removeFromSuperview()
        pageTurnOverlay = nil
        curlCaptureToken += 1
        curlCaptureTask?.cancel()
        curlCaptureTask = nil
        curlResyncTask?.cancel()
        curlResyncTask = nil
        curlSnapshotLocator = nil
        isCurlCapturing = false
        curlPrefetch = nil
        curlCommitNeedsResync = false
        syncCurlMaskingState()
        curlPager?.reset()
        curlPager?.clearNeighbors()
        resumeCurlTurnContinuation(false)
    }

    func performTurn(
        forward: Bool,
        animated: Bool?,
        originYRatio: Float? = nil,
        pace: PageTurnPaceTracker.Pace = PageTurnPaceTracker.relaxedPace
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let shouldAnimate = (animated ?? settingsStore.settings.isPageTurnAnimated)
            && !UIAccessibility.isReduceMotionEnabled
        let style = settingsStore.settings.resolvedPageTurnStyle

        if shouldAnimate, !settingsStore.settings.scroll, style == .curl, let pager = curlPager {
            // 先等上一次手势卷页的真实翻页落定（它结束时会启动新一轮预捕获），再等预捕获完成。
            await curlCommitTask?.value
            await curlCaptureTask?.value
            guard !Task.isCancelled else { return false }
            if curlPager === pager, pager.canAnimateTurn(forward: forward) {
                resumeCurlTurnContinuation(false)
                curlTurnTicket += 1
                let ticket = curlTurnTicket
                activeCurlTurnTicket = ticket
                var animatedTurn = false
                let duration = pace.curlDuration
                let moved = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    curlTurnContinuation = continuation
                    if pager.animateTurn(forward: forward, duration: duration, originYRatio: originYRatio) {
                        animatedTurn = true
                        beginCurlProgrammaticPrefetch(forward: forward, ticket: ticket)
                    } else {
                        resumeCurlTurnContinuation(false, ticket: ticket)
                    }
                }
                if animatedTurn {
                    CurlLog.log("turn: curl animate forward=\(forward) dur=\(String(format: "%.3f", duration)) moved=\(moved)")
                    return moved
                }
                // 卷页层暂不可动（系统仍在收尾上一次转场等）：清掉残留动画状态，退回直接翻页并重同步，
                // 避免点击被静默丢弃。
                CurlLog.log("turn: animateTurn refused forward=\(forward)")
                if curlPager === pager { pager.reset() }
            }
            if curlPager === pager {
                // 没有邻居快照（边界 / 捕获失败）：卷页层盖在阅读视图上，
                // 不能在它下面做覆盖层过渡（用户看不到），直接翻页后重新同步快照。
                let options = NavigatorGoOptions(animated: false)
                let moved = forward
                    ? await navigator.goForward(options: options)
                    : await navigator.goBackward(options: options)
                CurlLog.log("turn: curl no-snapshot direct forward=\(forward) moved=\(moved)")
                if moved { refreshCurlSnapshots(resyncCurrent: true) }
                return moved
            }
        }

        if shouldAnimate, !settingsStore.settings.scroll, style == .slide {
            return await turnPageWithSteplessSlide(forward: forward, duration: pace.slideDuration)
        }

        if shouldAnimate, !settingsStore.settings.scroll, (style == .curl || style == .fastFade) {
            return await turnPageWithSnapshotTransition(forward: forward, style: style, pace: pace)
        }

        let options = NavigatorGoOptions(animated: shouldAnimate)
        CurlLog.log("turn: navigator direct forward=\(forward) animated=\(shouldAnimate) style=\(style) expectedNoAnim=\(!shouldAnimate)")
        return forward
            ? await navigator.goForward(options: options)
            : await navigator.goBackward(options: options)
    }

    /// 滑动模式无级调速点击翻页：
    /// 用 120Hz `UIViewPropertyAnimator` 驱动旧页快照按当前点击节奏（0.10s–0.32s）平滑滑出，
    /// 露出底层已提交的新页；连点中途到来时平滑压缩剩余时长，手势拖页仍完全由 Readium 原生惯性接管。
    private func turnPageWithSteplessSlide(forward: Bool, duration: TimeInterval) async -> Bool {
        let options = NavigatorGoOptions(animated: false)
        guard let view = navigator.view,
              view.window != nil,
              view.bounds.width > 1, view.bounds.height > 1,
              let overlay = view.snapshotView(afterScreenUpdates: false) else {
            // 未上窗（单测等）或截不到旧画面时回退 Readium 原生滑动动画。
            let nativeOptions = NavigatorGoOptions(animated: true)
            CurlLog.log("turn: slide native fallback forward=\(forward)")
            return forward
                ? await navigator.goForward(options: nativeOptions)
                : await navigator.goBackward(options: nativeOptions)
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

        let moved = forward
            ? await navigator.goForward(options: options)
            : await navigator.goBackward(options: options)
        guard moved else {
            overlay.removeFromSuperview()
            if pageTurnOverlay === overlay { pageTurnOverlay = nil }
            return false
        }

        view.layoutIfNeeded()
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
        let timing = UICubicTimingParameters(
            controlPoint1: CGPoint(x: 0.22, y: 1.0),
            controlPoint2: CGPoint(x: 0.36, y: 1.0)
        )
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        animator.addAnimations {
            overlay.transform = CGAffineTransform(translationX: shiftX, y: 0)
        }
        slideAnimator = animator
        CurlLog.log("turn: slide stepless forward=\(forward) dur=\(String(format: "%.3f", duration))")
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            slideTransitionContinuation = continuation
            animator.addCompletion { [weak self] _ in
                Task { @MainActor in
                    overlay.removeFromSuperview()
                    if self?.pageTurnOverlay === overlay { self?.pageTurnOverlay = nil }
                    if self?.slideAnimator === animator { self?.slideAnimator = nil }
                    let cont = self?.slideTransitionContinuation
                    self?.slideTransitionContinuation = nil
                    cont?.resume()
                }
            }
            animator.startAnimation()
        }
        return true
    }

    private func accelerateActiveSlideTransition(targetDuration: Double) {
        guard let animator = slideAnimator, animator.isRunning else { return }
        let clamped = min(max(targetDuration, 0.06), 0.20)
        let remaining = animator.duration * Double(1.0 - animator.fractionComplete)
        guard remaining > clamped + 0.015 else { return }
        animator.pauseAnimation()
        let factor = CGFloat(min(max(clamped / max(animator.duration, 0.01), 0.15), 1.0))
        animator.continueAnimation(
            withTimingParameters: UICubicTimingParameters(animationCurve: .easeOut),
            durationFactor: factor
        )
    }

    private func stopActiveSlideTransition() {
        if let animator = slideAnimator {
            animator.stopAnimation(true)
            slideAnimator = nil
        }
        let cont = slideTransitionContinuation
        slideTransitionContinuation = nil
        cont?.resume()
    }

    /// 非卷页连点批量翻页：逐页快闪，间隔随请求数收紧——连点越多翻得越快，松手即停。
    private func performBurstTurn(forward: Bool, count: Int) async -> Bool {
        CurlLog.log("burst: forward=\(forward) count=\(count)")
        let options = NavigatorGoOptions(animated: false)
        var moved = false
        let interval = max(0.03, 0.3 / Double(count))
        for i in 0..<count {
            guard !Task.isCancelled else { break }
            moved = forward
                ? await navigator.goForward(options: options)
                : await navigator.goBackward(options: options)
            if !moved { break }
            if i < count - 1 {
                try? await Task.sleep(for: .seconds(interval))
            }
        }
        return moved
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
    func advance(forward: Bool) async -> Bool {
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
              current.href == resource.href else { return false }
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
        let task = Task { [navigator] in await navigator.go(to: destination) }
        scrollNavigationTask = task
        return await task.value
    }

    // MARK: - 阅读位置与书签

    func loadPositionCount() async {
        guard positionCount == 0, let positions = try? await publication.positions().get() else { return }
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
        if tocEntries.isEmpty {
            tocEntries = await tableOfContents()
        }
        chapterIndex = buildChapterIndex()
        updateChapterRemaining()
    }

    func refreshPagination() {
        paginationTask?.cancel()
        guard settingsStore.settings.resolvedProgressUnit == .chapterPage,
              !settingsStore.settings.scroll, publication.metadata.layout != .fixed,
              let current = currentLocator else {
            if pagination != nil { pagination = nil }
            paginationHref = nil
            return
        }
        let href = current.href.string
        // 同章翻页保留旧页码直到异步测量返回，避免 HUD 在“本章页码”和“位置”间闪烁。
        if paginationHref != href, pagination != nil {
            pagination = nil
            paginationHref = nil
        }
        paginationTask = Task { [weak self, navigator] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            let script = """
            (() => {
              const root = document.scrollingElement;
              if (!root || getComputedStyle(document.documentElement)
                  .getPropertyValue('--USER__view').trim() === 'readium-scroll-on') return [];
              return [window.innerWidth, root.scrollWidth, Math.abs(window.scrollX)];
            })()
            """
            guard case let .success(result) = await navigator.evaluateJavaScript(script),
                  let values = result as? [NSNumber],
                  values.count == 3, !Task.isCancelled, let self, self.navigator === navigator,
                  navigator.viewport?.resources.first?.href == current.href else { return }
            let computed = ChapterPagination(width: values[0].doubleValue, content: values[1].doubleValue,
                                             offset: values[2].doubleValue)
            self.pagination = computed
            self.paginationHref = computed != nil ? href : nil
        }
    }

    /// 提取当前可见页面的正文片段，供「自定义主题」顶部预览区实时渲染（与 Apple Books 一致）。
    func currentPagePreviewText() async -> String? {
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

    func updateChapterRemaining() {
        guard let current = currentLocator else { chapterRemainingPages = 0; return }
        chapterRemainingPages = publicationPositions.lazy.filter {
            guard $0.href == current.href else { return false }
            if let position = current.locations.position { return ($0.locations.position ?? 0) > position }
            return ($0.locations.progression ?? 0) > (current.locations.progression ?? 0)
        }.count
    }

    var chapterRemainingLabel: String {
        if let pagination { return "本章还剩 \(pagination.count - pagination.page) 页" }
        return chapterRemainingPages > 0 ? "本章还剩 \(chapterRemainingPages) 个位置" : ""
    }

    var progressUnit: ReaderProgressUnit {
        let preferred = settingsStore.settings.resolvedProgressUnit
        if preferred == .chapterPage, pagination != nil { return .chapterPage }
        return preferred != .percent && positionCount > 0 ? .position : .percent
    }

    func progressLabel() -> String {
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
    func compactProgressLabel() -> String {
        if progressUnit == .chapterPage, let pagination {
            return "\(pagination.page)/\(pagination.count)"
        }
        if progressUnit == .position {
            let estimate = min(positionCount, Int(min(1, max(0, totalProgression)) * Double(positionCount)) + 1)
            return "\(currentLocator?.locations.position ?? estimate)/\(positionCount)"
        }
        return totalProgression.formatted(.percent.precision(.fractionLength(1)))
    }

    func seek(number: Int, unit: ReaderProgressUnit) {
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
            guard !Task.isCancelled, await navigator.go(to: target), !Task.isCancelled,
                  let self, let origin else { return }
            if forceReturn || origin.href != target.href ||
                abs((origin.locations.totalProgression ?? 0) - (target.locations.totalProgression ?? self.totalProgression)) > 0.02 {
                self.offerJumpBack(to: origin)
            }
        }
    }

    /// 拖动预览：目标章节名 + 百分比，章节名按阅读位置表就近匹配。
    func scrubPreviewLabel(_ progression: Double) -> String {
        let value = min(1, max(0, progression))
        let percent = value.formatted(.percent.precision(.fractionLength(1)))
        if let title = chapterTitle(atProgression: value), !title.isEmpty {
            return "\(title) · \(percent)"
        }
        return percent
    }

    /// 拖动预览第一行：目标章节名。
    func scrubPreviewChapterTitle(_ progression: Double) -> String? {
        chapterTitle(atProgression: min(1, max(0, progression)))
    }

    /// 拖动预览第二行：目标位置（与底栏页码同一口径）。
    func scrubPreviewPositionLabel(_ progression: Double) -> String {
        let value = min(1, max(0, progression))
        guard positionCount > 0 else { return value.formatted(.percent.precision(.fractionLength(1))) }
        return "位置 \(scrubPreviewPosition(value))/\(positionCount)"
    }

    /// 目标进度对应的位置编号：按阅读位置表就近取整，位置表缺失时按比例估算。
    private func scrubPreviewPosition(_ progression: Double) -> Int {
        let estimate = max(1, min(positionCount, Int(progression * Double(positionCount)) + 1))
        var match: Locator?
        for position in publicationPositions {
            guard let total = position.locations.totalProgression else { continue }
            if total <= progression { match = position } else { break }
        }
        return match?.locations.position ?? estimate
    }

    /// 拖动预览的章节名：优先按目录条目的起始进度定位所在章节，任何位置都能命中；
    /// 目录不可用时回退到位置自身、所在资源首个位置或目录匹配。
    private func chapterTitle(atProgression progression: Double) -> String? {
        let value = min(1, max(0, progression))
        if let hit = chapterIndex.last(where: { $0.start <= value }) ?? chapterIndex.first {
            return hit.title
        }
        guard !publicationPositions.isEmpty else { return nil }
        var match: Locator?
        for position in publicationPositions {
            guard let total = position.locations.totalProgression else { continue }
            if total <= value { match = position } else { break }
        }
        guard let locator = match ?? publicationPositions.first else { return nil }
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
        var result: [(title: String, start: Double)] = []
        for entry in tocEntries {
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let href = entry.link.url().string
            let resource = Self.resourcePath(href)
            let anchor = Self.fragment(of: href)
            var start: Double?
            for position in publicationPositions {
                guard Self.resourcePath(position.href.string) == resource else { continue }
                if let anchor, !position.locations.fragments.contains(anchor) { continue }
                start = position.locations.totalProgression
                break
            }
            guard let start else { continue }
            result.append((title, start))
        }
        return result.sorted { $0.start < $1.start }
    }

    /// 返回目录条目对应的起始页码/位置编号（用于章节列表右侧页码显示）。
    func startingPosition(for entry: TOCEntry) -> Int? {
        guard !publicationPositions.isEmpty else { return nil }
        let href = entry.link.url().string
        let resource = Self.resourcePath(href)
        let anchor = Self.fragment(of: href)
        if let anchor,
           let exact = publicationPositions.first(where: {
               Self.resourcePath($0.href.string) == resource && $0.locations.fragments.contains(anchor)
           }),
           let pos = exact.locations.position {
            return pos
        }
        if let first = publicationPositions.first(where: { Self.resourcePath($0.href.string) == resource }),
           let pos = first.locations.position {
            return pos
        }
        return nil
    }

    /// 目录顶部副标题（如「第 268/347 页」；位置表未就绪时回退百分比）。
    var headerPageSummary: String {
        if positionCount > 0 {
            let estimate = max(1, min(positionCount, Int(min(1, max(0, totalProgression)) * Double(positionCount)) + 1))
            let current = currentLocator?.locations.position ?? estimate
            return "第 \(current)/\(positionCount) 页"
        }
        return totalProgression.formatted(.percent.precision(.fractionLength(1)))
    }

    private static func resourcePath(_ href: String) -> String {
        let value = href.components(separatedBy: "#").first ?? ""
        return value.removingPercentEncoding ?? value
    }

    private static func fragment(of href: String) -> String? {
        guard let index = href.firstIndex(of: "#") else { return nil }
        let value = String(href[href.index(after: index)...])
        return value.removingPercentEncoding ?? value
    }

    /// 按 EPUB 阅读顺序定位相邻章节，也能到达目录未列出的插图和番外。
    func adjacentSection(_ offset: Int) -> Link? {
        let order = publication.readingOrder
        guard let currentLocator, let index = order.firstIndexWithHREF(currentLocator.href),
              order.indices.contains(index + offset) else { return nil }
        return order[index + offset]
    }

    var visibleBookmark: Locator? {
        guard let currentLocator else { return nil }
        return bookmarks.first { mark in
            guard mark.href == currentLocator.href else { return false }
            let point = mark.locations.progression ?? 0
            let start = currentLocator.locations.progression ?? 0
            if abs(point - start) < 0.000001 { return true }
            // 字号变化后，同一个书签可能已经不在屏幕的第一行。
            guard let range = navigator.viewport?.resources.first(where: { $0.href == mark.href })?.progression else { return false }
            return point >= range.lowerBound && point < range.upperBound
        }
    }

    func toggleBookmark() {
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

    func deleteBookmark(_ mark: Locator) {
        saveBookmarks(bookmarks.filter { $0 != mark })
    }

    private func saveBookmarks(_ updated: [Locator]) {
        guard canSaveBookmarks else {
            bookmarkError = "原有书签无法完整读取，暂时无法修改。"
            return
        }
        let previous = book.bookmarkData
        do {
            book.bookmarkData = try JSONEncoder().encode(updated.map { try $0.jsonData() })
            try context.save()
            bookmarks = updated
        } catch {
            book.bookmarkData = previous
            bookmarkError = "无法保存书签，请稍后重试。"
        }
    }

    // MARK: - 目录

    func tableOfContents() async -> [TOCEntry] {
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

    func go(to link: Link) {
        clearJumpBack()
        navigationTask?.cancel()
        navigationTask = Task { [navigator] in _ = await navigator.go(to: link) }
    }

    func go(to locator: Locator) {
        clearJumpBack()
        navigationTask?.cancel()
        navigationTask = Task { [navigator] in _ = await navigator.go(to: locator) }
    }

    func seek(toProgression progression: Double) {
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
    func offerJumpBack(to locator: Locator) {
        jumpBackTask?.cancel()
        jumpBackLocator = locator
        jumpBackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.jumpBackLocator = nil
        }
    }

    func jumpBack() {
        guard let locator = jumpBackLocator else { return }
        clearJumpBack()
        navigationTask?.cancel()
        navigationTask = Task { [navigator] in _ = await navigator.go(to: locator) }
    }

    func clearJumpBack() {
        jumpBackTask?.cancel()
        jumpBackLocator = nil
        // 任何新的导航（进度条跳转、目录、书签、返回原位置）都要取消进行中的滚动导航与排队翻页。
        scrollNavigationTask?.cancel()
        cancelPendingTurns()
    }
}
