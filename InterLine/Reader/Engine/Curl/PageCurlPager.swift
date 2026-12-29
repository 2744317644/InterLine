import UIKit

/// 交互式横向卷页引擎：用系统 UIPageViewController(.pageCurl) 渲染卷曲，
/// 页面内容是阅读视图的 GPU 快照视图（snapshotView，不做 CPU 重绘）。
/// 叠在 Readium navigator 之上，手势完成后由 ReaderViewModel 提交真实翻页并刷新快照。
@MainActor
final class PageCurlPager: NSObject, CurlPaging, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
    let controller: UIPageViewController
    /// 手势卷页完成后的真实翻页提交（logical forward，已换算 RTL）。
    var onCommitTurn: ((Bool) -> Void)?
    /// 程序化卷页被中断（罕见），用于释放翻页串行化 continuation。
    var onTurnInterrupted: (() -> Void)?
    var onTap: ((CGPoint) -> Void)?
    /// 邻居快照缺失（预捕获中 / 边界）时的横向拖动兜底（快扫与慢拖都算）。
    var onFallbackSwipe: ((Bool) -> Void)?
    var isRTL = false {
        didSet { relayoutNeighbors() }
    }
    var canvasColor: UIColor = .white {
        didSet { if canvasColor != oldValue { applyCanvasColor() } }
    }
    var needsNext: Bool { nextView == nil }
    var needsPrevious: Bool { previousView == nil }
    var needsCurrent: Bool { currentVC.pageView == nil }

    private let currentVC = CurlPageViewController()
    /// 向左卷（UIPageViewController 的 after）：LTR 是下一页，RTL 是上一页。
    private let leftVC = CurlPageViewController()
    private let rightVC = CurlPageViewController()
    private var nextView: UIView?
    private var previousView: UIView?
    /// 邻居快照缺失时系统卷页手势拿不到目标页、会完全无响应；用一个横向拖动兜底，
    /// 慢速拖动也能触发（UISwipeGestureRecognizer 只认快扫，慢拖会「翻不动」）。
    private let fallbackPan = UIPanGestureRecognizer()
    private var suppressCommit = false
    private var isAnimating = false
    /// 程序化卷页的次号：reset / 新转场接管后，迟到的旧 completion 因次号不匹配被忽略。
    private var programmaticTurnID = 0
    private var activeProgrammaticID: Int?

    override init() {
        controller = UIPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: .horizontal,
            options: [.spineLocation: UIPageViewController.SpineLocation.min.rawValue]
        )
        super.init()
        controller.dataSource = self
        controller.delegate = self
        controller.isDoubleSided = false
        controller.setViewControllers([currentVC], direction: .forward, animated: false)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        controller.view.addGestureRecognizer(tap)

        fallbackPan.addTarget(self, action: #selector(handleFallbackPan(_:)))
        fallbackPan.delegate = self
        fallbackPan.cancelsTouchesInView = false
        controller.view.addGestureRecognizer(fallbackPan)
        relayoutNeighbors()
    }

    func setCurrent(view: UIView?) {
        currentVC.pageView = view
        controller.setViewControllers([currentVC], direction: .forward, animated: false)
    }

    func clearNeighbors() {
        nextView = nil
        previousView = nil
        relayoutNeighbors()
    }

    /// 预捕获期间暂时收起邻居（避免手势提交与往返导航并发），返回仍有效的快照供结束后恢复。
    func suspendNeighbors() -> (next: UIView?, previous: UIView?) {
        let retained = (nextView, previousView)
        clearNeighbors()
        return retained
    }

    func setNext(_ view: UIView?) {
        nextView = view
        relayoutNeighbors()
    }

    func setPrevious(_ view: UIView?) {
        previousView = view
        relayoutNeighbors()
    }

    /// 提交翻页后轮转快照：目标页成为当前页，旧当前页成为反方向邻居。
    func rotate(forward: Bool) {
        let oldCurrent = currentVC.pageView
        let sourceVC = forward ? (isRTL ? rightVC : leftVC) : (isRTL ? leftVC : rightVC)
        let incoming = sourceVC.pageView
        // 先从来源 VC 摘掉引用，避免共享快照视图挂到当前页后又被来源 VC 的清理误移除（白屏）。
        sourceVC.pageView = nil
        currentVC.pageView = incoming
        if forward {
            if isRTL { previousView = oldCurrent; nextView = nil } else { nextView = nil; previousView = oldCurrent }
        } else {
            if isRTL { nextView = oldCurrent; previousView = nil } else { previousView = nil; nextView = oldCurrent }
        }
        controller.setViewControllers([currentVC], direction: .forward, animated: false)
        relayoutNeighbors()
    }

    func canAnimateTurn(forward: Bool) -> Bool {
        targetVC(forward: forward).pageView != nil
    }

    /// 程序化卷页（点击 / 音量键 / 自动翻页）。返回 false 表示没有启动动画，调用方需自行收尾。
    ///
    /// 注意：UIPageViewController 的 `didFinishAnimating` 代理只在**手势驱动**的转场后回调，
    /// 程序化 `setViewControllers(animated:)` 不会触发它，必须用 completion 提交翻页；
    /// 否则真实翻页永远不提交、翻页 continuation 永远挂起，之后所有翻页（点击 / 音量键）都排在它后面「翻不动」。
    @discardableResult
    func animateTurn(forward: Bool, duration: Double, originYRatio: Float?) -> Bool {
        let target = targetVC(forward: forward)
        guard target.pageView != nil, !isAnimating, activeProgrammaticID == nil,
              controller.viewControllers?.first === currentVC else { return false }
        isAnimating = true
        suppressCommit = false
        programmaticTurnID += 1
        let id = programmaticTurnID
        activeProgrammaticID = id
        controller.setViewControllers(
            [target],
            direction: target === leftVC ? .forward : .reverse,
            animated: true
        ) { [weak self] finished in
            MainActor.assumeIsolated {
                self?.finishProgrammaticTurn(to: target, finished: finished, id: id)
            }
        }
        // 看门狗：若系统吞掉了这次转场、completion 永不回调，超时按中断收尾，避免翻页状态永久卡死。
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, self.activeProgrammaticID == id else { return }
            self.finishProgrammaticTurn(to: target, finished: false, id: id)
        }
        return true
    }

    private func finishProgrammaticTurn(to target: CurlPageViewController, finished: Bool, id: Int) {
        guard activeProgrammaticID == id else { return }
        activeProgrammaticID = nil
        isAnimating = false
        if suppressCommit {
            suppressCommit = false
            return
        }
        guard finished, controller.viewControllers?.first === target else {
            controller.setViewControllers([currentVC], direction: .forward, animated: false)
            onTurnInterrupted?()
            return
        }
        onCommitTurn?(target === leftVC ? !isRTL : isRTL)
    }

    /// 取消进行中的卷页动画并抑制其完成回调（跳转 / 退出模式时用）。
    func reset() {
        // 程序化转场由次号失效忽略迟到 completion，不需要 suppressCommit 兜底；
        // 若误置 true 会把下一次程序化翻页的 completion 误吞。
        suppressCommit = isAnimating && activeProgrammaticID == nil
        activeProgrammaticID = nil
        isAnimating = false
        controller.setViewControllers([currentVC], direction: .forward, animated: false)
    }

    private func targetVC(forward: Bool) -> CurlPageViewController {
        forward ? (isRTL ? rightVC : leftVC) : (isRTL ? leftVC : rightVC)
    }

    private func relayoutNeighbors() {
        leftVC.pageView = isRTL ? previousView : nextView
        rightVC.pageView = isRTL ? nextView : previousView
        applyCanvasColor()
    }

    private func applyCanvasColor() {
        controller.view.backgroundColor = canvasColor
        for vc in [currentVC, leftVC, rightVC] { vc.canvasColor = canvasColor }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        onTap?(recognizer.location(in: controller.view))
    }

    @objc private func handleFallbackPan(_ recognizer: UIPanGestureRecognizer) {
        guard recognizer.state == .ended else { return }
        let translation = recognizer.translation(in: controller.view).x
        let velocity = recognizer.velocity(in: controller.view).x
        guard abs(translation) > 36 || abs(velocity) > 300 else { return }
        // 以位移方向为准，位移太小时看速度方向。
        let towardLeft = abs(translation) > 8 ? translation < 0 : velocity < 0
        // 只在对应方向的邻居快照缺失时兜底；有快照时交给系统卷页手势，避免一次拖动翻两页。
        if towardLeft {
            guard leftVC.pageView == nil else { return }
            onFallbackSwipe?(!isRTL)
        } else {
            guard rightVC.pageView == nil else { return }
            onFallbackSwipe?(isRTL)
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === fallbackPan else { return true }
        guard !isAnimating, leftVC.pageView == nil || rightVC.pageView == nil else { return false }
        let velocity = fallbackPan.velocity(in: controller.view)
        return abs(velocity.x) > abs(velocity.y)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        gestureRecognizer === fallbackPan
    }

    // MARK: - UIPageViewControllerDataSource

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerAfter viewController: UIViewController) -> UIViewController? {
        if viewController === currentVC { return leftVC.pageView != nil ? leftVC : nil }
        if viewController === rightVC { return currentVC }
        return nil
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        if viewController === currentVC { return rightVC.pageView != nil ? rightVC : nil }
        if viewController === leftVC { return currentVC }
        return nil
    }

    // MARK: - UIPageViewControllerDelegate

    func pageViewController(_ pageViewController: UIPageViewController, willTransitionTo pendingViewControllers: [UIViewController]) {
        isAnimating = true
    }

    func pageViewController(
        _ pageViewController: UIPageViewController,
        didFinishAnimating finished: Bool,
        previousViewControllers: [UIViewController],
        transitionCompleted completed: Bool
    ) {
        // 程序化转场只由 completion 提交；个别系统版本 didFinishAnimating 也会回调，这里避免重复提交。
        if activeProgrammaticID != nil { return }
        if suppressCommit {
            suppressCommit = false
            isAnimating = false
            return
        }
        isAnimating = false
        guard finished else { return }
        guard completed, previousViewControllers.first === currentVC,
              let shown = pageViewController.viewControllers?.first else {
            if !completed { onTurnInterrupted?() }
            return
        }
        if shown === leftVC {
            onCommitTurn?(!isRTL)
        } else if shown === rightVC {
            onCommitTurn?(isRTL)
        }
    }
}

/// 卷页引擎的单页容器：承载整页快照视图，底色与阅读画布一致避免卷曲边缘露白。
private final class CurlPageViewController: UIViewController {
    var pageView: UIView? {
        didSet {
            // 只移除仍挂在本容器上的旧视图：rotate 会复用同一快照视图，
            // 此时旧值可能已被挪到别的容器，不能误删（否则当前页被清空白屏）。
            if oldValue?.superview === view { oldValue?.removeFromSuperview() }
            if let pageView {
                pageView.frame = view.bounds
                pageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                view.addSubview(pageView)
            }
        }
    }
    var canvasColor: UIColor = .white {
        didSet { view.backgroundColor = canvasColor }
    }

    override func loadView() {
        view = UIView()
    }
}
