import ReadiumNavigator
import SwiftUI
import UIKit
import InterLineCore
import CurlEngine
import ComicFeature

/// 承载 EPUBNavigatorViewController 的容器。
/// CJK 开关切换会重建 navigator，容器负责热替换子控制器；同时被动监听页面上的滑动翻页/滚动手势以自动收起工具栏。
final class NavigatorHostController: UIViewController, UIGestureRecognizerDelegate {
    private(set) var current: EPUBNavigatorViewController?
    var onUserDrag: (() -> Void)?
    var onUserPan: ((UIPanGestureRecognizer) -> Void)?
    var onDidAppear: (() -> Void)?

    override func viewDidLoad() {
        super.viewDidLoad()
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    func install(_ navigator: EPUBNavigatorViewController) {
        guard current !== navigator else { return }
        if let old = current {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        addChild(navigator)
        navigator.view.frame = view.bounds
        navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.backgroundColor = navigator.view.backgroundColor
        view.addSubview(navigator.view)
        navigator.didMove(toParent: self)
        current = navigator
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        onDidAppear?()
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        onUserPan?(recognizer)
        guard recognizer.state == .began || recognizer.state == .changed else { return }
        let delta = recognizer.translation(in: view)
        if hypot(delta.x, delta.y) > 10 {
            onUserDrag?()
        }
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// 把 Readium 的 EPUBNavigatorViewController 桥接进 SwiftUI。
/// Navigator 由 ReaderViewModel 持有，这里只负责挂载与替换。
struct NavigatorContainer: UIViewControllerRepresentable {
    let navigator: EPUBNavigatorViewController
    var onUserDrag: () -> Void = {}
    var onUserPan: (UIPanGestureRecognizer) -> Void = { _ in }
    var onNavigatorInstalled: () -> Void = {}
    var onNavigatorDidAppear: () -> Void = {}

    func makeUIViewController(context: Context) -> NavigatorHostController {
        let host = NavigatorHostController()
        host.onUserDrag = onUserDrag
        host.onUserPan = onUserPan
        host.onDidAppear = onNavigatorDidAppear
        host.install(navigator)
        onNavigatorInstalled()
        return host
    }

    func updateUIViewController(_ uiViewController: NavigatorHostController, context: Context) {
        uiViewController.onUserDrag = onUserDrag
        uiViewController.onUserPan = onUserPan
        uiViewController.onDidAppear = onNavigatorDidAppear
        uiViewController.install(navigator)
        onNavigatorInstalled()
    }
}