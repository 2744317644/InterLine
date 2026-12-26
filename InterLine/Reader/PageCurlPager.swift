import UIKit

/// 交互式横向卷页引擎：用系统 UIPageViewController(.pageCurl) 渲染卷曲，
/// 页面内容是阅读视图的快照。叠在 Readium navigator 之上，手势完成后由
/// ReaderViewModel 提交真实翻页并刷新快照。
@MainActor
final class PageCurlPager: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
    let controller: UIPageViewController
    /// 手势卷页完成后的真实翻页提交（logical forward，已换算 RTL）。
    var onCommitTurn: ((Bool) -> Void)?
    /// 程序化卷页被中断（罕见），用于释放翻页串行化 continuation。
    var onTurnInterrupted: (() -> Void)?
    var onTap: ((CGPoint) -> Void)?
    /// 邻居快照缺失（预捕获中 / 边界）时的快速轻扫兜底。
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
    private let leftSwipe = UISwipeGestureRecognizer()
    private let rightSwipe = UISwipeGestureRecognizer()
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

        leftSwipe.direction = .left
        leftSwipe.addTarget(self, action: #selector(handleLeftSwipe))
        rightSwipe.direction = .right
        rightSwipe.addTarget(self, action: #selector(handleRightSwipe))
        controller.view.addGestureRecognizer(leftSwipe)
        controller.view.addGestureRecognizer(rightSwipe)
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

    func animateTurn(forward: Bool) {
        let target = targetVC(forward: forward)
        guard target.image != nil else { return }
        isAnimating = true
        controller.setViewControllers([target], direction: target === leftVC ? .forward : .reverse, animated: true)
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
        leftSwipe.isEnabled = leftVC.image == nil
        rightSwipe.isEnabled = rightVC.image == nil
        applyCanvasColor()
    }

    private func applyCanvasColor() {
        controller.view.backgroundColor = canvasColor
        for vc in [currentVC, leftVC, rightVC] { vc.canvasColor = canvasColor }
    }

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        onTap?(recognizer.location(in: controller.view))
    }

    @objc private func handleLeftSwipe() {
        onFallbackSwipe?(!isRTL)
    }

    @objc private func handleRightSwipe() {
        onFallbackSwipe?(isRTL)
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
        guard finished else { return }
        isAnimating = false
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