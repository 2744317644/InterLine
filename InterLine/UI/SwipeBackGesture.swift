import SwiftUI
import UIKit

/// 为自定义导航栏页面添加左边缘右滑返回手势。
struct EdgeSwipeBack: UIViewControllerRepresentable {
    var enabled = true
    let action: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(action: action, enabled: enabled)
    }

    func makeUIViewController(context: Context) -> EdgeSwipeHostController {
        let controller = EdgeSwipeHostController()
        controller.onWindowChange = { [weak coordinator = context.coordinator] window in
            coordinator?.attach(to: window)
        }
        return controller
    }

    func updateUIViewController(_ controller: EdgeSwipeHostController, context: Context) {
        context.coordinator.action = action
        context.coordinator.enabled = enabled
        context.coordinator.attach(to: controller.view.window)
    }

    static func dismantleUIViewController(_ controller: EdgeSwipeHostController, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var action: () -> Void
        var enabled: Bool
        private weak var attachedWindow: UIWindow?
        private var recognizer: UIScreenEdgePanGestureRecognizer?

        init(action: @escaping () -> Void, enabled: Bool) {
            self.action = action
            self.enabled = enabled
        }

        func attach(to window: UIWindow?) {
            guard let window else { return }
            attachedWindow = window
            if let recognizer {
                recognizer.isEnabled = enabled
                if recognizer.view !== window {
                    recognizer.view?.removeGestureRecognizer(recognizer)
                    window.addGestureRecognizer(recognizer)
                }
                return
            }
            let gesture = UIScreenEdgePanGestureRecognizer(target: self, action: #selector(handle(_:)))
            gesture.edges = .left
            gesture.cancelsTouchesInView = false
            gesture.delegate = self
            gesture.isEnabled = enabled
            window.addGestureRecognizer(gesture)
            recognizer = gesture
        }

        func detach() {
            if let recognizer {
                recognizer.view?.removeGestureRecognizer(recognizer)
            }
            recognizer = nil
            attachedWindow = nil
        }

        @objc private func handle(_ gesture: UIScreenEdgePanGestureRecognizer) {
            guard enabled else { return }
            switch gesture.state {
            case .ended:
                let translation = gesture.translation(in: gesture.view)
                let velocity = gesture.velocity(in: gesture.view)
                if translation.x > 70 || velocity.x > 500 {
                    action()
                }
            case .cancelled, .failed:
                break
            default:
                break
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            true
        }
    }
}

final class EdgeSwipeHostController: UIViewController {
    var onWindowChange: ((UIWindow?) -> Void)?

    override func loadView() {
        let view = WindowObservingView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.onWindowChange = { [weak self] window in
            self?.onWindowChange?(window)
        }
        self.view = view
    }
}

private final class WindowObservingView: UIView {
    var onWindowChange: ((UIWindow?) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        onWindowChange?(window)
    }
}
