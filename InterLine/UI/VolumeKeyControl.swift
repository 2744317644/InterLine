import AVFoundation
import MediaPlayer
import SwiftUI

/// 隐藏的系统音量视图，用于捕获实体音量键并映射为上一页/下一页。
/// 按下音量减 → 下一页，音量加 → 上一页；停止后恢复进入前的系统音量。
struct VolumeKeyControl: UIViewRepresentable {
    let enabled: Bool
    let onStep: (Bool) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        host.clipsToBounds = true
        let volumeView = MPVolumeView(frame: host.bounds)
        volumeView.showsRouteButton = false
        volumeView.showsVolumeSlider = true
        volumeView.alpha = 0.01
        host.addSubview(volumeView)
        context.coordinator.host = host
        context.coordinator.volumeView = volumeView
        context.coordinator.onStep = onStep
        context.coordinator.setEnabled(enabled)
        return host
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onStep = onStep
        context.coordinator.setEnabled(enabled)
    }

    static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator {
        weak var host: UIView?
        var volumeView: MPVolumeView?
        var onStep: ((Bool) -> Void)?
        private var observation: NSKeyValueObservation?
        private var enabled = false
        private var lastVolume: Float = 0
        private var suppressUntil = Date.distantPast
        private var savedVolume: Float?
        private let session = AVAudioSession.sharedInstance()

        func setEnabled(_ value: Bool) {
            guard value != enabled else { return }
            enabled = value
            if value { start() } else { stop() }
        }

        private func start() {
            guard observation == nil else { return }
            let current = session.outputVolume
            savedVolume = current
            lastVolume = 0.5
            observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
                guard let value = change.newValue else { return }
                DispatchQueue.main.async { self?.volumeChanged(to: value) }
            }
            resetToMiddle()
        }

        func stop() {
            observation?.invalidate()
            observation = nil
            if let savedVolume {
                setSystemVolume(savedVolume)
            }
            savedVolume = nil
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
            lastVolume = 0.5
            suppressUntil = Date().addingTimeInterval(0.25)
            resetToMiddle()
            onStep?(forward)
        }

        private func resetToMiddle() {
            setSystemVolume(0.5)
        }

        private func setSystemVolume(_ value: Float) {
            guard let slider = findSlider(in: volumeView) else {
                DispatchQueue.main.async { [weak self] in
                    guard let self, let slider = self.findSlider(in: self.volumeView) else { return }
                    slider.setValue(value, animated: false)
                    slider.sendActions(for: .touchUpInside)
                }
                return
            }
            slider.setValue(value, animated: false)
            slider.sendActions(for: .touchUpInside)
        }

        private func findSlider(in view: UIView?) -> UISlider? {
            guard let view else { return nil }
            if let slider = view as? UISlider { return slider }
            for child in view.subviews {
                if let found = findSlider(in: child) { return found }
            }
            return nil
        }
    }
}
