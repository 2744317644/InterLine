import AVFoundation
import Foundation
import MediaPlayer
import SwiftUI

/// 音量键翻页桥（CR-221）：把系统音量键的增减转换为翻页回调，同时把系统音量回写回锚点。
/// 通过 `VolumeKeyStepTracker` 区分用户按键与程序化回写，并支持连续快速按键。
public struct VolumeKeyControl: UIViewRepresentable {
    public let enabled: Bool
    public let onStep: (Bool) -> Void

    public init(enabled: Bool, onStep: @escaping (Bool) -> Void) {
        self.enabled = enabled
        self.onStep = onStep
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    public func makeUIView(context: Context) -> UIView {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        host.backgroundColor = .clear
        host.isUserInteractionEnabled = false
        let volumeView = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        volumeView.alpha = 0.01
        volumeView.showsRouteButton = false
        volumeView.showsVolumeSlider = true
        host.addSubview(volumeView)
        context.coordinator.host = host
        context.coordinator.volumeView = volumeView
        return host
    }

    public func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onStep = onStep
        context.coordinator.setEnabled(enabled)
    }

    public static func dismantleUIView(_ uiView: UIView, coordinator: Coordinator) {
        coordinator.stop()
    }

    /// 纯逻辑的音量键步进判定：区分用户按键与程序化回写、支持连续快速按键。
    /// 返回 `true` 表示向前（音量减 / 下一页），`false` 表示向后（音量加 / 上一页），`nil` 表示忽略。
    public struct VolumeKeyStepTracker: Equatable {
        /// 每次翻页后系统音量被回写的目标值（保留在可调区间内，避免顶到 0/1 后 KVO 不再触发）。
        public let anchorVolume: Float
        public private(set) var lastVolume: Float
        private var pendingSelfWrites: [Float] = []

        public init(currentVolume: Float) {
            let clamped = min(max(currentVolume, 0.125), 0.875)
            anchorVolume = clamped
            lastVolume = currentVolume
        }

        /// 记录一次即将到来的程序化音量写入。
        public mutating func programmaticTarget(_ target: Float) {
            pendingSelfWrites.append(target)
            if pendingSelfWrites.count > 8 {
                pendingSelfWrites.removeFirst(pendingSelfWrites.count - 8)
            }
        }

        public mutating func clearPendingSelfWrites() {
            pendingSelfWrites.removeAll()
        }

        public mutating func consumeChange(to value: Float) -> Bool? {
            // 自写回写：只忽略与队首目标匹配的 KVO 变化，连续快速按键不会被整段时间窗口吞掉。
            if let first = pendingSelfWrites.first, abs(value - first) <= 0.02 {
                pendingSelfWrites.removeFirst()
                lastVolume = value
                return nil
            }
            if !pendingSelfWrites.isEmpty {
                pendingSelfWrites.removeAll()
            }
            let delta = value - lastVolume
            lastVolume = value
            guard abs(delta) > 0.01 else { return nil }
            return delta < 0
        }
    }

    public final class Coordinator {
        public weak var host: UIView?
        public var volumeView: MPVolumeView?
        public var onStep: ((Bool) -> Void)?

        private var observation: NSKeyValueObservation?
        private var enabled = false
        private var tracker = VolumeKeyStepTracker(currentVolume: 0.5)
        private var savedVolume: Float?
        private var audioSessionActivated = false
        private var generation = 0
        private var lifecycleObservers: [NSObjectProtocol] = []
        private let session = AVAudioSession.sharedInstance()

        public init() {
            let center = NotificationCenter.default
            let willResign = center.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.handleWillResignActive()
            }
            let didBecome = center.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.handleDidBecomeActive()
            }
            lifecycleObservers = [willResign, didBecome]
        }

        deinit {
            lifecycleObservers.forEach { NotificationCenter.default.removeObserver($0) }
            observation?.invalidate()
            observation = nil
            if audioSessionActivated {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
            }
        }

        private func handleWillResignActive() {
            guard enabled, observation != nil else { return }
            // 失活与 stop() 走同一拆除顺序：先停观察并丢弃队列回调，再恢复用户原音量。
            teardown()
        }

        private func handleDidBecomeActive() {
            guard enabled, observation == nil else { return }
            start()
        }

        public func setEnabled(_ value: Bool) {
            guard value != enabled else { return }
            enabled = value
            if value {
                start()
            } else {
                teardown()
            }
        }

        private func teardown() {
            generation &+= 1
            observation?.invalidate()
            observation = nil
            tracker.clearPendingSelfWrites()
            restoreSavedVolume()
            if audioSessionActivated {
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                audioSessionActivated = false
            }
        }

        private func start() {
            guard observation == nil else { return }
            // 不改全局 Category，仅在没有其它音频占用时激活会话以稳定 KVO 回调。
            if !session.isOtherAudioPlaying {
                do {
                    try session.setActive(true)
                    audioSessionActivated = true
                } catch {
                    audioSessionActivated = false
                }
            }
            let current = session.outputVolume
            savedVolume = current
            tracker = VolumeKeyStepTracker(currentVolume: current)
            let anchor = tracker.anchorVolume
            let gen = generation

            observation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
                guard let value = change.newValue else { return }
                DispatchQueue.main.async { self?.volumeChanged(to: value, generation: gen) }
            }

            if abs(current - anchor) > 0.01 {
                setSystemVolume(anchor, generation: gen)
            }
        }

        public func stop() {
            enabled = false
            teardown()
        }

        private func restoreSavedVolume() {
            guard let savedVolume else { return }
            self.savedVolume = nil
            guard abs(session.outputVolume - savedVolume) > 0.01 else { return }
            setSystemVolume(savedVolume, generation: nil)
            DispatchQueue.main.async { [weak self] in
                guard let self, let window = Self.keyWindow() else { return }
                let temporary = MPVolumeView(frame: CGRect(x: -1000, y: -1000, width: 1, height: 1))
                temporary.alpha = 0.01
                window.addSubview(temporary)
                self.setSystemVolume(savedVolume, generation: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    temporary.removeFromSuperview()
                }
            }
        }

        private func volumeChanged(to value: Float, generation observedGeneration: Int) {
            guard enabled, observedGeneration == generation else { return }
            guard let forward = tracker.consumeChange(to: value) else { return }
            setSystemVolume(tracker.anchorVolume, generation: generation)
            onStep?(forward)
        }

        private func setSystemVolume(_ value: Float, generation observedGeneration: Int?) {
            tracker.programmaticTarget(value)
            if let slider = Self.findSlider(in: volumeView) {
                slider.setValue(value, animated: false)
                slider.sendActions(for: .touchUpInside)
                return
            }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                if let observedGeneration, observedGeneration != self.generation { return }
                guard let slider = Self.findSlider(in: self.volumeView) else { return }
                slider.setValue(value, animated: false)
                slider.sendActions(for: .touchUpInside)
            }
        }

        private static func keyWindow() -> UIWindow? {
            if Thread.isMainThread {
                return MainActor.assumeIsolated {
                    UIApplication.shared.connectedScenes
                        .compactMap { $0 as? UIWindowScene }
                        .flatMap(\.windows)
                        .first { $0.isKeyWindow }
                }
            }
            return nil
        }

        private static func findSlider(in view: UIView?) -> UISlider? {
            guard let view else { return nil }
            if let slider = view as? UISlider { return slider }
            for subview in view.subviews {
                if let slider = findSlider(in: subview) { return slider }
            }
            return nil
        }
    }
}
