import Combine
import QuartzCore
import SwiftUI
import UIKit

/// 非阅读界面按需锁定 ProMotion 最高刷新率；进入阅读界面时自动暂停。
final class HighRefreshManager: NSObject, ObservableObject {
    private static let defaultsKey = "display.highRefreshLock"

    @Published var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            UserDefaults.standard.set(isEnabled, forKey: Self.defaultsKey)
            updateDisplayLink()
        }
    }

    private var readerDepth = 0
    private var isForeground = true
    private var displayLink: CADisplayLink?
    private var cancellables: Set<AnyCancellable> = []

    override init() {
        if UserDefaults.standard.object(forKey: Self.defaultsKey) == nil {
            isEnabled = true
        } else {
            isEnabled = UserDefaults.standard.bool(forKey: Self.defaultsKey)
        }
        super.init()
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
        isForeground = UIApplication.shared.applicationState == .active
        updateDisplayLink()
    }

    deinit {
        displayLink?.invalidate()
    }

    func beginReading() {
        readerDepth += 1
        updateDisplayLink()
    }

    func endReading() {
        readerDepth = max(0, readerDepth - 1)
        updateDisplayLink()
    }

    func reloadFromDefaults() {
        if UserDefaults.standard.object(forKey: Self.defaultsKey) == nil {
            isEnabled = true
        } else {
            isEnabled = UserDefaults.standard.bool(forKey: Self.defaultsKey)
        }
    }

    private func updateDisplayLink() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.updateDisplayLink() }
            return
        }
        if isEnabled && readerDepth == 0 && isForeground {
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

private struct HighRefreshSuppression: ViewModifier {
    @EnvironmentObject private var manager: HighRefreshManager
    @State private var active = false

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard !active else { return }
                active = true
                manager.beginReading()
            }
            .onDisappear {
                guard active else { return }
                active = false
                manager.endReading()
            }
    }
}

extension View {
    /// 阅读界面期间暂停高刷锁定。
    func suppressHighRefreshLock() -> some View {
        modifier(HighRefreshSuppression())
    }
}
