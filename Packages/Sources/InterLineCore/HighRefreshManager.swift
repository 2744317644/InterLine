import Combine
import Foundation
import QuartzCore
import UIKit

/// 按需租约式 ProMotion 高刷管理器：
/// 仅在滚动、缩放、翻页过渡等活跃交互窗口内拉起 80–120Hz `CADisplayLink`（附 300ms 防抖冷却），
/// 静止阅读时把面板交还给系统 LTPO 自动降至 10Hz/24Hz 省电；低电量、退后台或机身过热（`.serious`/`.critical`）时立即熔断释放。
@MainActor
public final class HighRefreshManager: ObservableObject {
    /// 兼容既有调用点的键名别名，唯一字符串来源为 `AppConfigKeys.highRefreshLock.rawKey`。
    public nonisolated static let defaultsKey = AppConfigKeys.highRefreshLock.rawKey

    public enum Reason: String {
        case curlDrag
        case curlAnimation
        case pageTurnTransition
        case comicScroll
        case comicZoom
        case shelfScroll
    }

    /// 交互高刷租约句柄：显式 `release()` 或对象销毁（`deinit`）时自动归还，杜绝遗漏锁频。
    public final class Lease: @unchecked Sendable {
        fileprivate let id = UUID()
        private let lock = NSLock()
        private var released = false
        private weak var manager: HighRefreshManager?

        fileprivate init(manager: HighRefreshManager) {
            self.manager = manager
        }

        public func release() {
            lock.lock()
            guard !released else {
                lock.unlock()
                return
            }
            released = true
            let id = self.id
            let manager = self.manager
            lock.unlock()
            guard let manager else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    manager.releaseLease(id: id)
                }
            } else {
                Task { @MainActor in
                    manager.releaseLease(id: id)
                }
            }
        }

        deinit {
            release()
        }

        /// 续期当前租约（长时滚动/拖拽/缩放期间定期调用，避免被 TTL 误回收）。
        public func renew() {
            lock.lock()
            let released = self.released
            let id = self.id
            let manager = self.manager
            lock.unlock()
            guard !released, let manager else { return }
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    manager.renewLease(id: id)
                }
            } else {
                Task { @MainActor in
                    manager.renewLease(id: id)
                }
            }
        }
    }

    @Published public var isEnabled: Bool {
        didSet {
            guard isEnabled != oldValue else { return }
            defaults.set(isEnabled, forKey: Self.defaultsKey)
            reconcileDisplayLink()
        }
    }

    /// 最后一个租约释放后的防抖冷却时长（秒），防止连续翻页/滚动期间频繁启停 CADisplayLink。
    public var cooldownDuration: TimeInterval = 0.30
    /// 租约默认 TTL（秒）：宿主漏调 `release()` 时兜底回收，避免高刷常驻耗电。
    public var leaseTTL: TimeInterval = 5.0

    private let defaults: UserDefaults
    private var isForeground: Bool
    private var isLowPowerMode: Bool
    private var thermalState: ProcessInfo.ThermalState
    private var activeLeases: [UUID: Reason] = [:]
    private var pulseDeadline: CFTimeInterval = 0
    private var cooldownTask: Task<Void, Never>?
    private var displayLink: CADisplayLink?
    private var cancellables: Set<AnyCancellable> = []
    private var leaseExpiryTasks: [UUID: Task<Void, Never>] = [:]

    /// 当前是否存在活跃高刷需求（持有未释放租约，或处于脉冲/释放冷却窗口内）。
    public var hasActiveDemand: Bool {
        !activeLeases.isEmpty || CACurrentMediaTime() < pulseDeadline
    }

    /// 当前在满足开关、前台、电量、温控及活跃交互需求条件下是否应运行高刷 `CADisplayLink`。
    public var shouldRunDisplayLink: Bool {
        isEnabled
            && isForeground
            && !isLowPowerMode
            && thermalState != .serious
            && thermalState != .critical
            && hasActiveDemand
    }

    public var activeLeaseCount: Int {
        activeLeases.count
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if defaults.object(forKey: Self.defaultsKey) == nil {
            isEnabled = true
        } else {
            isEnabled = defaults.bool(forKey: Self.defaultsKey)
        }
        isForeground = UIApplication.shared.applicationState == .active
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        thermalState = ProcessInfo.processInfo.thermalState

        let center = NotificationCenter.default
        center.publisher(for: UIApplication.didBecomeActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.isForeground = true
                self?.reconcileDisplayLink()
            }
            .store(in: &cancellables)
        center.publisher(for: UIApplication.willResignActiveNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.isForeground = false
                self?.releaseAllLeases()
            }
            .store(in: &cancellables)
        center.publisher(for: .NSProcessInfoPowerStateDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
                self?.reconcileDisplayLink()
            }
            .store(in: &cancellables)
        center.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.thermalState = ProcessInfo.processInfo.thermalState
                self?.reconcileDisplayLink()
            }
            .store(in: &cancellables)
    }

    deinit {
        cooldownTask?.cancel()
        leaseExpiryTasks.values.forEach { $0.cancel() }
        displayLink?.invalidate()
    }

    public func reloadFromDefaults() {
        if defaults.object(forKey: Self.defaultsKey) == nil {
            isEnabled = true
        } else {
            isEnabled = defaults.bool(forKey: Self.defaultsKey)
        }
    }

    /// 申请一段交互高刷租约；调用方必须在交互结束时 `release()` 或释放句柄。
    @discardableResult
    public func acquire(reason: Reason, ttl: TimeInterval? = nil) -> Lease {
        let lease = Lease(manager: self)
        activeLeases[lease.id] = reason
        cooldownTask?.cancel()
        cooldownTask = nil
        reconcileDisplayLink()
        scheduleLeaseExpiry(for: lease.id, after: ttl ?? leaseTTL)
        return lease
    }

    /// 立即释放所有租约（进入后台/非活跃、视图消失等场景的兜底熔断）。
    public func releaseAllLeases() {
        leaseExpiryTasks.values.forEach { $0.cancel() }
        leaseExpiryTasks.removeAll()
        cooldownTask?.cancel()
        cooldownTask = nil
        activeLeases.removeAll()
        pulseDeadline = 0
        reconcileDisplayLink()
    }

    /// 为短时过渡动画（如单次滑动/淡入翻页）续期一段高刷窗口，到期后自动释放回 LTPO 低刷。
    public func pulse(reason: Reason, duration: TimeInterval = 0.45) {
        let safeDuration = max(0.05, duration)
        let now = CACurrentMediaTime()
        let nextDeadline = now + safeDuration
        if nextDeadline > pulseDeadline {
            pulseDeadline = nextDeadline
        }
        reconcileDisplayLink()
        scheduleCooldownCheck(after: max(0.01, pulseDeadline - now) + 0.02)
    }

    fileprivate func releaseLease(id: UUID) {
        leaseExpiryTasks[id]?.cancel()
        leaseExpiryTasks[id] = nil
        guard activeLeases.removeValue(forKey: id) != nil else { return }
        if activeLeases.isEmpty {
            if cooldownDuration > 0 {
                let now = CACurrentMediaTime()
                let nextDeadline = now + cooldownDuration
                if nextDeadline > pulseDeadline {
                    pulseDeadline = nextDeadline
                }
                scheduleCooldownCheck(after: max(0.01, pulseDeadline - now) + 0.02)
            } else {
                reconcileDisplayLink()
            }
        }
    }

    fileprivate func renewLease(id: UUID) {
        guard activeLeases[id] != nil else { return }
        scheduleLeaseExpiry(for: id, after: leaseTTL)
    }

    private func scheduleLeaseExpiry(for id: UUID, after delay: TimeInterval) {
        leaseExpiryTasks[id]?.cancel()
        let safeDelay = max(0.05, delay)
        leaseExpiryTasks[id] = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(safeDelay * 1_000_000_000))
            guard !Task.isCancelled, let self, self.activeLeases[id] != nil else { return }
            self.leaseExpiryTasks[id] = nil
            self.releaseLease(id: id)
        }
    }

    /// 测试入口：手动触发 TTL 线程池等待（实际回收仍受 Task 时钟控制）。
    func forceExpireLeaseForTesting(id: UUID) {
        guard activeLeases[id] != nil else { return }
        leaseExpiryTasks[id]?.cancel()
        leaseExpiryTasks[id] = nil
        releaseLease(id: id)
    }

    func setForegroundForTesting(_ active: Bool) {
        isForeground = active
        reconcileDisplayLink()
    }

    func setLowPowerModeForTesting(_ lowPower: Bool) {
        isLowPowerMode = lowPower
        reconcileDisplayLink()
    }

    func setThermalStateForTesting(_ state: ProcessInfo.ThermalState) {
        thermalState = state
        reconcileDisplayLink()
    }

    func expirePulseForTesting() {
        cooldownTask?.cancel()
        cooldownTask = nil
        pulseDeadline = 0
        reconcileDisplayLink()
    }

    private func scheduleCooldownCheck(after delay: TimeInterval) {
        cooldownTask?.cancel()
        cooldownTask = Task { @MainActor [weak self] in
            let ns = UInt64(max(0.005, delay) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            guard !Task.isCancelled, let self else { return }
            self.reconcileDisplayLink()
        }
    }

    private func reconcileDisplayLink() {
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

@MainActor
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
