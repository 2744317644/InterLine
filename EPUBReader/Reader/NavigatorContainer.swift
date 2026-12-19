import ReadiumNavigator
import SwiftUI
import UIKit

/// 承载 EPUBNavigatorViewController 的容器。
/// CJK 开关切换会重建 navigator，容器负责热替换子控制器。
final class NavigatorHostController: UIViewController {
    private(set) var current: EPUBNavigatorViewController?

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
        view.addSubview(navigator.view)
        navigator.didMove(toParent: self)
        current = navigator
    }
}

/// 把 Readium 的 EPUBNavigatorViewController 桥接进 SwiftUI。
/// Navigator 由 ReaderViewModel 持有，这里只负责挂载与替换。
struct NavigatorContainer: UIViewControllerRepresentable {
    let navigator: EPUBNavigatorViewController

    func makeUIViewController(context: Context) -> NavigatorHostController {
        let host = NavigatorHostController()
        host.install(navigator)
        return host
    }

    func updateUIViewController(_ uiViewController: NavigatorHostController, context: Context) {
        uiViewController.install(navigator)
    }
}