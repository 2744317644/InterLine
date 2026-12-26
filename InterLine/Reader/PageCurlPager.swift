import UIKit

/// 交互式横向卷页引擎：用系统 UIPageViewController(.pageCurl) 渲染卷曲，
/// 页面内容是阅读视图的快照。叠在 Readium navigator 之上，手势完成后由
/// ReaderViewModel 提交真实翻页并刷新快照。
@MainActor
final class PageCurlPager: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate, UIGestureRecognizerDelegate {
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
        didSet { applyCanvasColor() }
    }

    private let currentVC = CurlPageViewController()
    /// 向左卷（UIPageViewController 的 after）：LTR 是下一页，RTL 是上一页。
    private let leftVC = CurlPageViewController()
    private let rightVC = CurlPageViewController()
    private var nextImage: UIImage?
    private var previousImage: UIImage?
    /// 邻居快照缺失时系统卷页手势拿不到目标页、会完全无响应；用一个横向拖动兜底，
    /// 慢速拖动也能触发（原 UISwipeGestureRecognizer 只认快扫，慢拖会「翻不动」）。
    private let fallbackPan = UIPanGestureRecognizer()
    private var suppressCommit = false
    private var isAnimating = false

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

    func setCurrent(image: UIImage?) {
        currentVC.image = image
        controller.setViewControllers([currentVC], direction: .forward, animated: false)
    }

    func setNeighbors(next: UIImage?, previous: UIImage?) {
        nextImage = next
        previousImage = previous
        relayoutNeighbors()
    }

    /// 提交翻页后轮转快照：目标页成为当前页，旧当前页成为反方向邻居。
    func rotate(forward: Bool) {
        let oldCurrent = currentVC.image
        let incoming = forward ? (isRTL ? rightVC.image : leftVC.image) : (isRTL ? leftVC.image : rightVC.image)
        currentVC.image = incoming
        if forward {
            if isRTL { previousImage = oldCurrent; nextImage = nil } else { nextImage = nil; previousImage = oldCurrent }
        } else {
            if isRTL { nextImage = oldCurrent; previousImage = nil } else { previousImage = nil; nextImage = oldCurrent }
        }
        controller.setViewControllers([currentVC], direction: .forward, animated: false)
        relayoutNeighbors()
    }

    func canAnimateTurn(forward: Bool) -> Bool {
        targetVC(forward: forward).image != nil
    }

    /// 程序化卷页（点击 / 音量键 / 自动翻页）。返回 false 表示没有启动动画，调用方需自行收尾。
    ///
    /// 注意：UIPageViewController 的 `didFinishAnimating` 代理只在**手势驱动**的转场后回调，
    /// 程序化 `setViewControllers(animated:)` 不会触发它，必须用 completion 提交翻页；
    /// 否则真实翻页永远不提交、翻页 continuation 永远挂起，之后所有点击翻页都排在它后面「翻不动」。
    @discardableResult
    func animateTurn(forward: Bool) -> Bool {
        let target = targetVC(forward: forward)
        guard target.image != nil, !isAnimating,
              controller.viewControllers?.first === currentVC else { return false }
        isAnimating = true
        suppressCommit = false
        controller.setViewControllers(
            [target],
            direction: target === leftVC ? .forward : .reverse,
            animated: true
        ) { [weak self] finished in
            MainActor.assumeIsolated {
                self?.finishProgrammaticTurn(to: target, finished: finished)
            }
        }
        return true
    }

    private func finishProgrammaticTurn(to target: CurlPageViewController, finished: Bool) {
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
        suppressCommit = isAnimating
        isAnimating = false
        controller.setViewControllers([currentVC], direction: .forward, animated: false)
    }

    private func targetVC(forward: Bool) -> CurlPageViewController {
        forward ? (isRTL ? rightVC : leftVC) : (isRTL ? leftVC : rightVC)
    }

    private func relayoutNeighbors() {
        leftVC.image = isRTL ? previousImage : nextImage
        rightVC.image = isRTL ? nextImage : previousImage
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
            guard leftVC.image == nil else { return }
            onFallbackSwipe?(!isRTL)
        } else {
            guard rightVC.image == nil else { return }
            onFallbackSwipe?(isRTL)
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard gestureRecognizer === fallbackPan else { return true }
        guard !isAnimating, leftVC.image == nil || rightVC.image == nil else { return false }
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
        if viewController === currentVC { return leftVC.image != nil ? leftVC : nil }
        if viewController === rightVC { return currentVC }
        return nil
    }

    func pageViewController(_ pageViewController: UIPageViewController, viewControllerBefore viewController: UIViewController) -> UIViewController? {
        if viewController === currentVC { return rightVC.image != nil ? rightVC : nil }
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
        isAnimating = false
        guard finished else { return }
        if suppressCommit {
            suppressCommit = false
            return
        }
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

/// 卷页引擎的单页容器：整页快照铺满，底色与阅读画布一致避免卷曲边缘露白。
private final class CurlPageViewController: UIViewController {
    var image: UIImage? {
        didSet { imageView.image = image }
    }
    var canvasColor: UIColor = .white {
        didSet { imageView.backgroundColor = canvasColor }
    }
    private let imageView = UIImageView()

    override func loadView() {
        imageView.contentMode = .scaleToFill
        imageView.clipsToBounds = true
        view = imageView
    }
}