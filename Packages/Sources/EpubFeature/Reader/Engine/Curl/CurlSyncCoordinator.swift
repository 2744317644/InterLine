import Foundation
import QuartzCore
import ReadiumShared
import UIKit
import CurlEngine

/// 卷页引擎同步与预捕获状态机（从 `ReaderViewModel` 抽离）：
/// 独占管理 20+ 个卷页并发字段（取消令牌 `captureToken`、翻页代次 `turnGeneration`、
/// 程序化翻页票据 `turnTicket`、预取任务、遮罩守卫与退避自愈计数），消除 `ReaderViewModel` 超级对象内的隐式竞态状态。
@MainActor
public final class CurlSyncCoordinator {
    public final class Prefetch {
        public let forward: Bool
        public let token: Int
        /// 对应的程序化翻页次号：过期预取收尾时不得误恢复下一轮的 continuation。
        public let ticket: Int
        /// 是否由快翻纯白占位模式发起（单向捕获目标页并热切底层页，跳过 200ms 邻页往返）。
        public let rapidPlaceholder: Bool
        public var result = PrefetchResult()
        public var task: Task<Void, Never>?

        public init(forward: Bool, token: Int, ticket: Int, rapidPlaceholder: Bool = false) {
            self.forward = forward
            self.token = token
            self.ticket = ticket
            self.rapidPlaceholder = rapidPlaceholder
        }
    }

    public struct PrefetchResult {
        public var moved = false
        public var neighborView: UIView?
        public var displaced = false
        /// 真实翻页落定后的位置（在邻页往返之前采集，避免返程延迟回报时误用邻章位置导致底色闪烁）。
        public var committedLocator: Locator?
        /// 快翻占位模式下单向捕获的新当前页快照。
        public var rapidCurrentView: UIView?
        /// 快翻连点时跳过邻页往返预捕获的标记（停手后由后台补齐）。
        public var skippedNeighborForRapid = false

    public init(
        moved: Bool = false,
        neighborView: UIView? = nil,
        displaced: Bool = false,
        committedLocator: Locator? = nil,
        rapidCurrentView: UIView? = nil,
        skippedNeighborForRapid: Bool = false
    ) {
        self.moved = moved
        self.neighborView = neighborView
        self.displaced = displaced
        self.committedLocator = committedLocator
        self.rapidCurrentView = rapidCurrentView
        self.skippedNeighborForRapid = skippedNeighborForRapid
    }
    }

    /// 交互式横向 Metal 卷页引擎（卷页/滑动模式且动画开启时挂载）。
    public var pager: MetalCurlPager?
    public var captureTask: Task<Void, Never>?
    public var isCapturing = false
    /// resyncCurrent 重捕当前页期间暂不亮起旧快照遮罩，待新当前页纹理就位后再遮罩邻页往返，避免闪出旧页文字。
    public var isDeferringMaskForResync = false
    /// 动画已结束轮转但程序化预取仍在落地收尾中：保持 Metal 遮罩覆盖，避免提前露出尚未返程落稳的底层 WebView。
    public var isFinishingPrefetch = false
    /// 跳转 / 重建 / 视觉变更会递增它：被这类取消打断的预捕获不再抢回导航。
    public var captureToken = 0
    public var turnContinuation: CheckedContinuation<Bool, Never>?
    /// 卷页提交后真实翻页（navigator.goForward/Backward）的进行中任务；后续翻页需等它落定。
    public var commitTask: Task<Void, Never>?
    public var commitID = 0
    /// 连续手势提交队列中只要有任意一笔未移动，就在队尾汇总后重同步当前页快照。
    public var commitNeedsResync = false
    /// 最近一次预捕获任务（取消后也保留），新一轮预捕获先等它退出，避免两轮往返导航交错。
    public var lastCaptureTask: Task<Void, Never>?
    /// 当前快照对应的阅读位置；位置在卷页引擎之外变化（跳转 / 重排）时据此重新同步快照。
    public var snapshotLocator: Locator?
    /// 卷页提交后短窗口内吸收 Readium 异步回报的新位置，避免误判为外部跳转并触发 500ms 三页全量重捕。
    public var settlingTurnUntil: CFTimeInterval = 0
    public var resyncTask: Task<Void, Never>?
    /// 降级自愈重捕计数：成功截到当前页或用户翻页 / 回前台时清零。
    public var healAttempts = 0
    /// 程序化卷页（点击 / 音量键 / 自动）动画期间并行执行的提交预取。
    public var prefetch: Prefetch?
    /// 预取或连点跳过邻页往返捕获导致 next/previous 纹理暂缺（而非到达书首/书尾）：
    /// 仅在对应方向标记为 true 且尚未到达全书首末页时才允许快翻占位起飞，彻底杜绝首末页空播翻页动画。
    public var skippedNextForRapid = false
    public var skippedPreviousForRapid = false
    /// 每次卷页提交递增：预取结果落地前若已有新的交互式卷页接管，丢弃过期结果。
    public var turnGeneration = 0
    /// 程序化卷页 continuation 的归属次号：迟到的预取收尾只能恢复自己那一轮。
    public var turnTicket = 0
    public var activeTurnTicket: Int?
    /// 程序化翻页 continuation 的兜底看门狗：即使 pager 回调与超时全部失效，也保证等待者一定被唤醒。
    public var turnWatchdogTask: Task<Void, Never>?

    deinit {
        captureTask?.cancel()
        commitTask?.cancel()
        resyncTask?.cancel()
        turnWatchdogTask?.cancel()
        turnContinuation?.resume(returning: false)
    }

    /// 预捕获往返、程序化预取在飞或收尾落定期间屏蔽 Readium 异步位置回调。
    public var isSuppressingLocationCallbacks: Bool {
        isCapturing || prefetch != nil || isFinishingPrefetch
    }

    /// 是否需要锁定 Metal 遮罩覆盖实时 WebView。
    public var shouldMaskLiveView: Bool {
        (isCapturing && !isDeferringMaskForResync)
            || commitTask != nil
            || prefetch != nil
            || isFinishingPrefetch
    }

    /// 判断刚刚到达的异步位置回调是否属于刚提交翻页的吸收窗口内（无需触发三页重捕）。
    public func shouldAbsorbSettlingLocation(
        turnTaskActive: Bool,
        now: CFTimeInterval = CACurrentMediaTime()
    ) -> Bool {
        now < settlingTurnUntil && !turnTaskActive && commitTask == nil
    }

    public func skippedForRapid(forward: Bool) -> Bool {
        forward ? skippedNextForRapid : skippedPreviousForRapid
    }

    public func setSkippedForRapid(forward: Bool, skipped: Bool) {
        if forward {
            skippedNextForRapid = skipped
        } else {
            skippedPreviousForRapid = skipped
        }
    }

    public func beginTurnTicket(timeout: TimeInterval = 4.0) -> Int {
        resumeTurnContinuation(false)
        turnTicket += 1
        activeTurnTicket = turnTicket
        let ticket = turnTicket
        turnWatchdogTask?.cancel()
        turnWatchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeout))
            guard !Task.isCancelled, let self else { return }
            CurlLog.log("turn: watchdog released continuation ticket=\(ticket) timeout=\(timeout)")
            self.resumeTurnContinuation(false, ticket: ticket)
        }
        return ticket
    }

    public func resumeTurnContinuation(_ moved: Bool, ticket: Int? = nil) {
        if let ticket, ticket != activeTurnTicket { return }
        turnWatchdogTask?.cancel()
        turnWatchdogTask = nil
        activeTurnTicket = nil
        turnContinuation?.resume(returning: moved)
        turnContinuation = nil
    }

    /// 统一作废在途捕获/重捕/预取状态（用于跳转打断、视觉变更失效或摘除卷页引擎）。
    public func invalidateInFlightState(clearSnapshotLocator: Bool, resetCommitResync: Bool) {
        captureToken += 1
        captureTask?.cancel()
        captureTask = nil
        resyncTask?.cancel()
        resyncTask = nil
        isCapturing = false
        isDeferringMaskForResync = false
        isFinishingPrefetch = false
        skippedNextForRapid = false
        skippedPreviousForRapid = false
        prefetch = nil
        settlingTurnUntil = 0
        if clearSnapshotLocator {
            snapshotLocator = nil
        }
        if resetCommitResync {
            commitNeedsResync = false
        }
        // 任何在途状态被作废都意味着等待翻页结果的 continuation 不会再有回调，必须立即唤醒，
        // 否则 turnTask 永久挂起，后续点击只会排队等待同一个永不返回的任务。
        resumeTurnContinuation(false)
    }

    public init() {
    }

    /// 等待一个任务完成，最多等待 `timeout` 秒；超时返回 false，且不会取消目标任务。
    @MainActor
    public static func waitForCompletion<T>(of task: Task<T, Never>?, timeout: Double) async -> Bool {
        guard let task else { return true }
        let gate = CurlWaitGate<Bool>()
        Task { @MainActor in
            _ = await task.value
            gate.resolve(true)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(timeout * 1000)))
            gate.resolve(false)
        }
        return await gate.wait() ?? false
    }

    /// 等待一个带返回值的任务，最多等待 `timeout` 秒；超时返回 nil（任务本身不被取消）。
    @MainActor
    public static func waitForValue<T>(of task: Task<T, Never>?, timeout: Double) async -> T? {
        guard let task else { return nil }
        let gate = CurlWaitGate<T>()
        Task { @MainActor in
            let value = await task.value
            gate.resolve(value)
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(Int(timeout * 1000)))
            gate.resolve(nil)
        }
        return await gate.wait()
    }
}

/// 单次恢复的等待闸门：保证 continuation 在「任务完成」与「超时」两条路径竞争时只恢复一次。
@MainActor
public final class CurlWaitGate<T: Sendable> {
    private var continuation: CheckedContinuation<T?, Never>?
    private var resolved = false
    private var value: T?

    public init() {}

    public func resolve(_ value: T?) {
        guard !resolved else { return }
        resolved = true
        self.value = value
        let pending = continuation
        continuation = nil
        pending?.resume(returning: value)
    }

    public func wait() async -> T? {
        if resolved { return value }
        return await withCheckedContinuation { (continuation: CheckedContinuation<T?, Never>) in
            self.continuation = continuation
        }
    }
}
