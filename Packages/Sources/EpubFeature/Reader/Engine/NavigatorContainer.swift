import ReadiumNavigator
import SwiftUI
import UIKit
import InterLineCore
import CurlEngine

/// 承载 EPUBNavigatorViewController 的容器。
/// CJK 开关切换会重建 navigator，容器负责热替换子控制器；同时被动监听页面上的滑动翻页/滚动手势以自动收起工具栏。
public final class NavigatorHostController: UIViewController, UIGestureRecognizerDelegate {
    public private(set) var current: EPUBNavigatorViewController?
    public var onUserDrag: (() -> Void)?
    public var onUserPan: ((UIPanGestureRecognizer) -> Void)?
    public var onDidAppear: (() -> Void)?

    public override func viewDidLoad() {
        super.viewDidLoad()
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.cancelsTouchesInView = false
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        pan.delegate = self
        view.addGestureRecognizer(pan)
    }

    public func install(_ navigator: EPUBNavigatorViewController) {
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

    public override func viewDidAppear(_ animated: Bool) {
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

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// 把 Readium 的 EPUBNavigatorViewController 桥接进 SwiftUI。
/// Navigator 由 ReaderViewModel 持有，这里只负责挂载与替换。
public struct NavigatorContainer: UIViewControllerRepresentable {
    public let navigator: EPUBNavigatorViewController
    public var onUserDrag: () -> Void = {}
    public var onUserPan: (UIPanGestureRecognizer) -> Void = { _ in }
    public var onNavigatorInstalled: () -> Void = {}
    public var onNavigatorDidAppear: () -> Void = {}

    public func makeUIViewController(context: Context) -> NavigatorHostController {
        let host = NavigatorHostController()
        host.onUserDrag = onUserDrag
        host.onUserPan = onUserPan
        host.onDidAppear = onNavigatorDidAppear
        host.install(navigator)
        onNavigatorInstalled()
        return host
    }

    public func updateUIViewController(_ uiViewController: NavigatorHostController, context: Context) {
        uiViewController.onUserDrag = onUserDrag
        uiViewController.onUserPan = onUserPan
        uiViewController.onDidAppear = onNavigatorDidAppear
        uiViewController.install(navigator)
        onNavigatorInstalled()
    }
}