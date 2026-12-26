import Combine
import QuartzCore
import UIKit

/// 全局按需锁定 ProMotion 最高刷新率（覆盖书架、设置及电子书/漫画阅读界面）；
/// 低电量模式、退至后台或系统「限制帧速率」开启时自动交还系统。
final class HighRefreshManager: ObservableObject {
    static let defaultsKey = "display.highRefreshLock"

    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.defaultsKey)
            updateDisplayLink()
        }
    }

    private let defaults: UserDefaults
    private var isForeground: Bool
    private var isLowPowerMode: Bool
    private var displayLink: CADisplayLink?
    private var cancellables: Set<AnyCancellable> = []

    var shouldRunDisplayLink: Bool {
        isEnabled && isForeground && !isLowPowerMode
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.defaultsKey) == nil {
            isEnabled = true
        } else {
            isEnabled = defaults.bool(forKey: Self.defaultsKey)
        }
        isForeground = UIApplication.shared.applicationState == .active
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.isForeground = true
                self?.updateDisplayLink()
            }
            .store(in: &cancellables)
        center.publisher(for: UIApplication.willResignActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.isForeground = false
                self?.updateDisplayLink()
            }
            .store(in: &cancellables)
        center.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
                self?.updateDisplayLink()
            }
            .store(in: &cancellables)

        updateDisplayLink()
    }

    deinit {
        displayLink?.invalidate()
    }

    func reloadFromDefaults() {
        if defaults.object(forKey: Self.defaultsKey) == nil {
            isEnabled = true
        } else {
            isEnabled = defaults.bool(forKey: Self.defaultsKey)
        }
    }

    func setForegroundForTesting(_ active: Bool) {
        isForeground = active
        updateDisplayLink()
    }

    func setLowPowerModeForTesting(_ lowPower: Bool) {
        isLowPowerMode = lowPower
        updateDisplayLink()
    }

    private func updateDisplayLink() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.updateDisplayLink() }
            return
        }
        if shouldRunDisplayLink {
            startDisplayLink()
        } else {
            stopDisplayLink()
        }
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let maxFPS = UIScreen.main.maximumFramesPerSecond
        guard maxFPS > 60 else { return }
        let proxy = DisplayLinkProxy(target: self)
        let link = CADisplayLink(target: proxy, selector: #selector(DisplayLinkProxy.frameTick(_:)))
        let fps = Float(maxFPS)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(80, fps), maximum: fps, preferred: fps)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }
}

private final class DisplayLinkProxy: NSObject {
    weak var target: HighRefreshManager?

    init(target: HighRefreshManager) {
        self.target = target
    }

    @objc func frameTick(_ link: CADisplayLink) {
        if target == nil {
            link.invalidate()
        }
    }
}

