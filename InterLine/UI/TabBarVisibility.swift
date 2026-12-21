import SwiftUI
import UIKit

/// 手动驱动根 TabView 底栏显隐，避免 iOS 18+ 上系统隐藏方式在返回时让底栏突兀弹出。
enum TabBarVisibility {
    private static weak var controller: UITabBarController?

    static func register(_ controller: UITabBarController?) {
        guard let controller else { return }
        self.controller = controller
    }

    static func setHidden(_ hidden: Bool, animated: Bool) {
        guard let controller = resolve() else { return }
        if #available(iOS 18.0, *) {
            controller.setTabBarHidden(hidden, animated: animated)
        } else {
            controller.tabBar.isHidden = hidden
        }
        if hidden { controller.tabBar.transform = .identity }
    }

    /// 返回书架时让底栏在转场尾段自底部升回：布局先由系统让出，底栏延后滑入，
    /// 避免它和正在滑出的系列页同时出现。
    static func reveal(after delay: TimeInterval = 0.22) {
        guard let controller = resolve() else { return }
        setHidden(false, animated: true)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        let bar = controller.tabBar
        bar.transform = CGAffineTransform(translationX: 0, y: max(bar.bounds.height, 60) + 20)
        UIView.animate(withDuration: 0.32, delay: delay, options: [.curveEaseOut, .allowUserInteraction]) {
            bar.transform = .identity
        }
    }

    private static func resolve() -> UITabBarController? {
        if let controller, controller.view.window != nil { return controller }
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        let root = windows.first { $0.isKeyWindow }?.rootViewController ?? windows.first?.rootViewController
        guard let root else { return nil }
        let found = findTabBarController(in: root)
        controller = found
        return found
    }

    private static func findTabBarController(in controller: UIViewController?) -> UITabBarController? {
        guard let controller else { return nil }
        if let tab = controller as? UITabBarController { return tab }
        if let tab = controller.tabBarController { return tab }
        for child in controller.children {
            if let found = findTabBarController(in: child) { return found }
        }
        return nil
    }
}

struct TabBarControllerAccessor: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> AccessorController {
        AccessorController()
    }

    func updateUIViewController(_ controller: AccessorController, context: Context) {}

    final class AccessorController: UIViewController {
        override func loadView() {
            let view = UIView()
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
            self.view = view
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            resolve()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            resolve()
        }

        private func resolve() {
            var current: UIViewController? = self
            while let controller = current {
                if let tab = controller as? UITabBarController {
                    TabBarVisibility.register(tab)
                    return
                }
                if let tab = controller.tabBarController {
                    TabBarVisibility.register(tab)
                    return
                }
                current = controller.parent
            }
        }
    }
}

/// iOS 18 以下继续沿用系统底栏隐藏方式。
struct LegacyTabBarHiddenModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content
        } else {
            content.toolbar(.hidden, for: .tabBar)
        }
    }
}
