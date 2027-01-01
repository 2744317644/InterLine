import Foundation
import InterLineCore
import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit

/// 下滑阅读模式（`scroll = true`）触底/触顶越界拉动状态，用于驱动底部/顶部原生切章提示胶囊。
public struct ScrollChapterPullState: Equatable {
    /// true = 章尾继续上拉进入下一章；false = 章首继续下拉返回上一章。
    public let forward: Bool
    /// 0...1 越界拉动进度（到达 1.0 表示已触发武装，松手即切换）。
    public let progress: Double
    /// 是否已超过松手切章阈值。
    public let armed: Bool
    /// 目标章节名称（可选，从目录或 spine 解析）。
    public let targetTitle: String?

    public init(
        forward: Bool,
        progress: Double,
        armed: Bool,
        targetTitle: String? = nil
    ) {
        self.forward = forward
        self.progress = progress
        self.armed = armed
        self.targetTitle = targetTitle
    }
}

/// 纵向滚动边界越界纯计算工具（无状态，便于单测直接覆盖长章与不足一屏的短章）。
public struct ScrollBoundaryMetrics: Equatable {
    /// 底部越界量（> 0 表示已滑过章尾并继续上拉）。
    public let bottomOverscroll: CGFloat
    /// 顶部越界量（> 0 表示已滑过章首并继续下拉）。
    public let topOverscroll: CGFloat

    /// 开始显示提示胶囊的最小越界距离（pt）。
    public static let revealThreshold: CGFloat = 12
    /// 武装松手切章的越界阈值（pt）。
    public static let triggerThreshold: CGFloat = 62

    public static func measure(
        contentOffsetY: CGFloat,
        contentHeight: CGFloat,
        boundsHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat
    ) -> ScrollBoundaryMetrics {
        let minY = -topInset
        let maxY = max(minY, contentHeight - boundsHeight + bottomInset)
        let topOver = max(0, minY - contentOffsetY)
        let bottomOver = max(0, contentOffsetY - maxY)
        return ScrollBoundaryMetrics(bottomOverscroll: bottomOver, topOverscroll: topOver)
    }

    public static func pullState(
        overscroll: CGFloat,
        forward: Bool,
        hasTarget: Bool,
        targetTitle: String?
    ) -> ScrollChapterPullState? {
        guard hasTarget, overscroll >= revealThreshold else { return nil }
        let span = max(triggerThreshold - revealThreshold, 1)
        let progress = min(max(Double((overscroll - revealThreshold) / span), 0), 1)
        return ScrollChapterPullState(
            forward: forward,
            progress: progress,
            armed: overscroll >= triggerThreshold,
            targetTitle: targetTitle
        )
    }

    public init(
        bottomOverscroll: CGFloat,
        topOverscroll: CGFloat
    ) {
        self.bottomOverscroll = bottomOverscroll
        self.topOverscroll = topOverscroll
    }
}

// MARK: - 下滑阅读章尾上拉 / 章首下拉垂直切章

extension ReaderViewModel {
    private static var isScrollChapterHapticsEnabled: Bool {
        UserDefaults.standard.object(forKey: AppConfigKeys.appHaptics.rawKey) as? Bool ?? AppConfigKeys.appHaptics.defaultValue
    }

    /// 滚动模式下确保可见 WKWebView 始终允许纵向橡皮筋回弹（即便是不足一屏的扉页/插图章也能顺手拉动切章）。
    public func syncVerticalScrollBounceIfNeeded() {
        guard settingsStore.settings.scroll,
              publication.metadata.layout != .fixed,
              let root = navigator.view else { return }
        for webView in Self.collectWebViews(in: root) {
            if !webView.scrollView.alwaysBounceVertical {
                webView.scrollView.alwaysBounceVertical = true
            }
        }
    }

    /// 被动监听宿主容器的拖动手势：仅在下滑阅读模式、手指主动拖过章尾/章首越界时驱动切章胶囊，
    /// 惯性飞滚撞底绝不会误触切章；松手达阈值时以垂直平滑过渡进入相邻章节。
    public func handleScrollChapterPan(_ recognizer: UIPanGestureRecognizer) {
        guard settingsStore.settings.scroll,
              publication.metadata.layout != .fixed,
              !isScrollChapterTransitioning else {
            if scrollChapterPull != nil { scrollChapterPull = nil }
            scrollPullBoundaryOriginY = nil
            return
        }

        switch recognizer.state {
        case .began:
            syncVerticalScrollBounceIfNeeded()
            scrollPullBoundaryOriginY = nil
            if scrollChapterPull != nil { scrollChapterPull = nil }
            if Self.isScrollChapterHapticsEnabled {
                scrollChapterHaptic.prepare()
            }

        case .changed:
            guard let webView = primaryVisibleWebView() else {
                if scrollChapterPull != nil { scrollChapterPull = nil }
                return
            }
            if !webView.scrollView.alwaysBounceVertical {
                webView.scrollView.alwaysBounceVertical = true
            }
            let translation = recognizer.translation(in: recognizer.view)
            // 横滑手势为主时让位给横向交互，不误出纵向切章胶囊。
            if abs(translation.x) > abs(translation.y) * 1.15 && scrollChapterPull == nil {
                return
            }

            let sv = webView.scrollView
            let insets = sv.adjustedContentInset
            let metrics = ScrollBoundaryMetrics.measure(
                contentOffsetY: sv.contentOffset.y,
                contentHeight: sv.contentSize.height,
                boundsHeight: sv.bounds.height,
                topInset: insets.top,
                bottomInset: insets.bottom
            )

            // 兼容某些短页/禁用回弹场景：已贴边且手指继续沿越界方向拖动时按 0.45 阻尼兜底估算越界量。
            let minY = -insets.top
            let maxY = max(minY, sv.contentSize.height - sv.bounds.height + insets.bottom)
            let atBottom = sv.contentOffset.y >= maxY - 2
            let atTop = sv.contentOffset.y <= minY + 2
            var bottomOver = metrics.bottomOverscroll
            var topOver = metrics.topOverscroll

            if atBottom && translation.y < 0 {
                if scrollPullBoundaryOriginY == nil { scrollPullBoundaryOriginY = translation.y }
                let extraUp = max(0, (scrollPullBoundaryOriginY ?? translation.y) - translation.y)
                bottomOver = max(bottomOver, extraUp * 0.45)
            } else if atTop && translation.y > 0 {
                if scrollPullBoundaryOriginY == nil { scrollPullBoundaryOriginY = translation.y }
                let extraDown = max(0, translation.y - (scrollPullBoundaryOriginY ?? translation.y))
                topOver = max(topOver, extraDown * 0.45)
            } else {
                scrollPullBoundaryOriginY = nil
            }

            let nextState: ScrollChapterPullState?
            if bottomOver >= topOver, bottomOver >= ScrollBoundaryMetrics.revealThreshold {
                let target = adjacentScrollChapterInfo(forward: true)
                nextState = ScrollBoundaryMetrics.pullState(
                    overscroll: bottomOver,
                    forward: true,
                    hasTarget: target.exists,
                    targetTitle: target.title
                )
            } else if topOver >= ScrollBoundaryMetrics.revealThreshold {
                let target = adjacentScrollChapterInfo(forward: false)
                nextState = ScrollBoundaryMetrics.pullState(
                    overscroll: topOver,
                    forward: false,
                    hasTarget: target.exists,
                    targetTitle: target.title
                )
            } else {
                nextState = nil
            }

            let wasArmed = scrollChapterPull?.armed ?? false
            if scrollChapterPull != nextState {
                scrollChapterPull = nextState
            }
            if !wasArmed, nextState?.armed == true, Self.isScrollChapterHapticsEnabled {
                scrollChapterHaptic.impactOccurred(intensity: 0.7)
            }

        case .ended:
            let armedState = scrollChapterPull
            scrollChapterPull = nil
            scrollPullBoundaryOriginY = nil
            if let state = armedState, state.armed {
                scrollChapterTransitionTask?.cancel()
                scrollChapterTransitionTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.performVerticalScrollChapterTransition(forward: state.forward)
                }
            }

        case .cancelled, .failed:
            scrollChapterPull = nil
            scrollPullBoundaryOriginY = nil

        default:
            break
        }
    }

    /// 查找当前阅读顺序的下一章 / 上一章是否存在，并尽量解析章节标题供越界胶囊展示。
    public func adjacentScrollChapterInfo(forward: Bool) -> (exists: Bool, title: String?) {
        let order = publication.readingOrder
        guard !order.isEmpty else { return (false, nil) }
        let currentHref = (navigator.currentLocation ?? currentLocator).map {
            PublisherPanel.normalizedHref($0.href.string)
        }
        guard let currentHref,
              let index = order.firstIndex(where: { PublisherPanel.normalizedHref($0.url().string) == currentHref }) else {
            return (false, nil)
        }
        let targetIndex = forward ? index + 1 : index - 1
        guard order.indices.contains(targetIndex) else { return (false, nil) }
        let targetLink = order[targetIndex]
        let targetNorm = PublisherPanel.normalizedHref(targetLink.url().string)
        let tocTitle = tocEntries.first {
            PublisherPanel.normalizedHref($0.link.url().string) == targetNorm
        }?.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = targetLink.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedTitle = (tocTitle?.isEmpty == false ? tocTitle : nil)
            ?? (fallbackTitle?.isEmpty == false ? fallbackTitle : nil)
        return (true, resolvedTitle)
    }

    private func primaryVisibleWebView() -> WKWebView? {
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
        return primary
    }

    /// 取消在途的纵向滚动切章过渡：停止动画、移除遮罩并唤醒等待中的 continuation。
    /// 用于重建阅读器、退后台、新章节切换等场景，保证旧过渡的完成回调不会覆盖新状态。
    public func cancelScrollChapterTransition() {
        scrollChapterTransitionTask?.cancel()
        scrollChapterTransitionTask = nil
        scrollChapterTransitionFallbackTask?.cancel()
        scrollChapterTransitionFallbackTask = nil
        let animator = scrollChapterTransitionAnimator
        scrollChapterTransitionAnimator = nil
        animator?.stopAnimation(true)
        if pageTurnOverlay != nil {
            pageTurnOverlay?.removeFromSuperview()
            pageTurnOverlay = nil
        }
        resumeScrollChapterTransition(false)
        isScrollChapterTransitioning = false
    }

    private func resumeScrollChapterTransition(_ finished: Bool) {
        scrollChapterTransitionContinuation?.resume(returning: finished)
        scrollChapterTransitionContinuation = nil
    }

    /// 执行纵向平滑切章过渡：先截旧章画面盖住加载期，静默切章并等待新章就绪，
    /// 再将旧章向上（下一章）或向下（上一章）平滑划走露出整页新章，完美适配黑底/彩底等特殊装帧页。
    private func performVerticalScrollChapterTransition(forward: Bool) async {
        guard !isScrollChapterTransitioning,
              settingsStore.settings.scroll,
              publication.metadata.layout != .fixed else { return }
        isScrollChapterTransitioning = true
        defer {
            scrollChapterTransitionTask = nil
            isScrollChapterTransitioning = false
            syncVerticalScrollBounceIfNeeded()
        }

        hideChrome()
        let shouldAnimate = settingsStore.settings.isPageTurnAnimated && !UIAccessibility.isReduceMotionEnabled
        let options = NavigatorGoOptions(animated: false)
        let navigatorAtStart = navigator

        guard !Task.isCancelled else { return }
        guard shouldAnimate,
              let view = navigator.view,
              view.window != nil,
              view.bounds.width > 1, view.bounds.height > 1,
              let overlay = view.snapshotView(afterScreenUpdates: false) else {
            _ = forward
                ? await navigator.goForward(options: options)
                : await navigator.goBackward(options: options)
            return
        }

        pageTurnOverlay?.removeFromSuperview()
        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.isUserInteractionEnabled = false
        overlay.layer.shadowColor = UIColor.black.cgColor
        overlay.layer.shadowOpacity = 0.14
        overlay.layer.shadowRadius = 12
        overlay.layer.shadowOffset = .zero
        view.addSubview(overlay)
        pageTurnOverlay = overlay

        let moved = forward
            ? await navigator.goForward(options: options)
            : await navigator.goBackward(options: options)
        guard !Task.isCancelled, navigator === navigatorAtStart else {
            overlay.removeFromSuperview()
            if pageTurnOverlay === overlay { pageTurnOverlay = nil }
            return
        }
        guard moved else {
            overlay.removeFromSuperview()
            if pageTurnOverlay === overlay { pageTurnOverlay = nil }
            return
        }

        view.layoutIfNeeded()
        if hasLoadingVisibleWebView() {
            let deadline = ContinuousClock.now + .milliseconds(360)
            while ContinuousClock.now < deadline, !Task.isCancelled, hasLoadingVisibleWebView() {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
        try? await Task.sleep(for: .milliseconds(24))
        guard !Task.isCancelled,
              navigator === navigatorAtStart,
              pageTurnOverlay === overlay,
              overlay.superview === view else {
            overlay.removeFromSuperview()
            if pageTurnOverlay === overlay { pageTurnOverlay = nil }
            return
        }

        let shiftY = forward ? -view.bounds.height : view.bounds.height
        let timing = UICubicTimingParameters(
            controlPoint1: CGPoint(x: 0.22, y: 0.85),
            controlPoint2: CGPoint(x: 0.30, y: 1.00)
        )
        let animator = UIViewPropertyAnimator(duration: 0.32, timingParameters: timing)
        animator.addAnimations {
            overlay.transform = CGAffineTransform(translationX: 0, y: shiftY)
        }
        scrollChapterTransitionAnimator = animator
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            scrollChapterTransitionContinuation = continuation
            animator.addCompletion { [weak self, weak overlay] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.scrollChapterTransitionFallbackTask?.cancel()
                    self.scrollChapterTransitionFallbackTask = nil
                    if self.scrollChapterTransitionAnimator === animator {
                        self.scrollChapterTransitionAnimator = nil
                    }
                    overlay?.removeFromSuperview()
                    if self.pageTurnOverlay === overlay { self.pageTurnOverlay = nil }
                    self.resumeScrollChapterTransition(true)
                }
            }
            animator.startAnimation()
            scrollChapterTransitionFallbackTask = Task { @MainActor [weak self, weak animator] in
                try? await Task.sleep(for: .milliseconds(1200))
                guard !Task.isCancelled,
                      let self,
                      let animator,
                      self.scrollChapterTransitionAnimator === animator else { return }
                self.scrollChapterTransitionAnimator = nil
                self.scrollChapterTransitionFallbackTask = nil
                animator.stopAnimation(true)
                if self.pageTurnOverlay != nil {
                    self.pageTurnOverlay?.removeFromSuperview()
                    self.pageTurnOverlay = nil
                }
                self.resumeScrollChapterTransition(false)
            }
        }
    }
}
