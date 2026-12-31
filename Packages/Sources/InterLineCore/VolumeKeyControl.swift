import AVFoundation
import MediaPlayer
import SwiftUI

/// 隐藏的系统音量视图，用于捕获实体音量键并映射为上一页/下一页。
/// 按下音量减 → 下一页，音量加 → 上一页；停止或退到后台前恢复进入前的系统音量。
public struct VolumeKeyControl: UIViewRepresentable {
    public let enabled: Bool
    public let onStep: (Bool) -> Void

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIView(context: Context) -> UIView {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        host.clipsToBounds = true
        let volumeView = MPVolumeView(frame: host.bounds)
        volumeView.showsVolumeSlider = true
        volumeView.alpha = 0.01
        host.addSubview(volumeView)
        context.coordinator.host = host
        context.coordinator.volumeView = volumeView
        context.coordinator.onStep = onStep
        context.coordinator.setEnabled(enabled)
        return host
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onStep = onStep
        context.coordinator.setEnabled(enabled)
    }

    public static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.stop()
    }

    public final class Coordinator {
        public weak var host: UIView?
        public var volumeView: MPVolumeView?
        public var onStep: ((Bool) -> Void)?
        private var observation: NSKeyValueObservation?
        private var enabled = false
        private var anchorVolume: Float = 0.5
        private var lastVolume: Float = 0.5
        private var suppressUntil = Date.distantPast
        private var savedVolume: Float?
        private var audioSessionActivated = false
        private var lifecycleObservers: [NSObjectProtocol] = []
        private let session = AVAudioSession.sharedInstance()

        public init() {
            let center = NotificationCenter.default
            lifecycleObservers.append(center.addObserver(
                forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.handleWillResignActive()
            })
            lifecycleObservers.append(center.addObserver(
                forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
            ) { [weak self] _ in
                self?.handleDidBecomeActive()
            })
        }

        deinit {
            lifecycleObservers.forEach(NotificationCenter.default.removeObserver)
            observation?.invalidate()
            observation = nil
            if audioSessionActivated {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
            }
        }

        // 退后台前趁 MPVolumeView 仍在屏幕上先静默恢复音量；
        // 若等 SwiftUI 把 scenePhase 传进来再恢复，应用已离屏，系统会弹出音量胶囊。
        private func handleWillResignActive() {
            guard enabled, observation != nil else { return }
            restoreSavedVolume()
            observation?.invalidate()
            observation = nil
            if audioSessionActivated {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                audioSessionActivated = false
            }
        }

        private func handleDidBecomeActive() {
            guard enabled, observation == nil else { return }
            start()
        }

        public func setEnabled(_ value: Bool) {
            guard value != enabled else { return }
            enabled = value
            if value { start() } else { stop() }
        }

        private func start() {
            guard observation == nil else { return }
            // 激活混音音频会话，保证无媒体播放时 outputVolume KVO 在真机稳定回调。
            do {
                try session.setCategory(.ambient, options: .mixWithOthers)
                try session.setActive(true)
                audioSessionActivated = true
            } catch {
                audioSessionActivated = false
            }

            let current = session.outputVolume
            savedVolume = current
            // 保留用户当前音量附近作为锚点（夹在 0.125...0.875 确保上下键均可步进），避免强制拉到 50% 爆音。
            let anchor = min(max(current, 0.125), 0.875)
            anchorVolume = anchor
            lastVolume = current

            observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
                guard let value = change.newValue else { return }
                DispatchQueue.main.async { self?.volumeChanged(to: value) }
            }

            if abs(current - anchor) > 0.01 {
                suppressUntil = Date().addingTimeInterval(0.35)
                setSystemVolume(anchor) { [weak self] applied in
                    if applied { self?.lastVolume = anchor }
                }
            }
        }

        public func stop() {
            observation?.invalidate()
            observation = nil
            restoreSavedVolume()
            if audioSessionActivated {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                audioSessionActivated = false
            }
        }

        private func restoreSavedVolume() {
            guard let savedVolume else { return }
            self.savedVolume = nil
            guard abs(session.outputVolume - savedVolume) > 0.01 else { return }
            if volumeView?.window != nil {
                setSystemVolume(savedVolume, completion: nil)
                return
            }
            // 视图已离窗（阅读器 dismantled）时，临时挂一个 MPVolumeView 到关键窗口压住系统音量胶囊。
            guard UIApplication.shared.applicationState == .active,
                  let window = UIApplication.shared.connectedScenes
                      .compactMap({ ($0 as? UIWindowScene)?.keyWindow }).first else { return }
            let temp = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
            temp.alpha = 0.01
            temp.isUserInteractionEnabled = false
            window.addSubview(temp)
            DispatchQueue.main.async {
                if let slider = Self.findSlider(in: temp) {
                    slider.setValue(savedVolume, animated: false)
                    slider.sendActions(for: .touchUpInside)
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    temp.removeFromSuperview()
                }
            }
        }

        private func volumeChanged(to value: Float) {
            guard enabled else { return }
            guard Date() >= suppressUntil else {
                lastVolume = value
                return
            }
            let delta = value - lastVolume
            guard abs(delta) > 0.01 else {
                lastVolume = value
                return
            }
            let forward = delta < 0
            let target = anchorVolume
            suppressUntil = Date().addingTimeInterval(0.25)
            setSystemVolume(target) { [weak self] applied in
                self?.lastVolume = applied ? target : value
            }
            onStep?(forward)
        }

        private func setSystemVolume(_ value: Float, completion: ((Bool) -> Void)?) {
            if let slider = Self.findSlider(in: volumeView) {
                slider.setValue(value, animated: false)
                slider.sendActions(for: .touchUpInside)
                completion?(true)
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, let slider = Self.findSlider(in: self.volumeView) else {
                    completion?(false)
                    return
                }
                slider.setValue(value, animated: false)
                slider.sendActions(for: .touchUpInside)
                completion?(true)
            }
        }

        private static func findSlider(in view: UIView?) -> UISlider? {
            guard let view else { return nil }
            if let slider = view as? UISlider { return slider }
            for child in view.subviews {
                if let found = findSlider(in: child) { return found }
            }
            return nil
        }
    }

    public init(
        enabled: Bool,
        onStep: @escaping (Bool) -> Void
    ) {
        self.enabled = enabled
        self.onStep = onStep
    }
}
