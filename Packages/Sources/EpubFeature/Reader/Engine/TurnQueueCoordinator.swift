import Foundation
import InterLineCore

/// 连续点击翻页队列与节奏调度协调器（从 `ReaderViewModel` 抽离）：
/// 管理单槽覆盖待播队列、`PageTurnPaceTracker` 无级节奏跟踪、在途 `turnTask`
/// 以及连点期间被合并的非关键 UI 状态刷新标记，确保「最后按下的那一刻就是最后一次翻页」。
@MainActor
public final class TurnQueueCoordinator {
    /// 连续点击翻页保留的最大待执行槽位数（单槽最新覆盖，杜绝停手拖尾积压）。
    public static let maxPendingTurns = 1

    public struct Request {
        public let forward: Bool
        public let animated: Bool?
        public let originYRatio: Float?
        public let pace: PageTurnPaceTracker.Pace

    public init(
        forward: Bool,
        animated: Bool? = nil,
        originYRatio: Float? = nil,
        pace: PageTurnPaceTracker.Pace
    ) {
        self.forward = forward
        self.animated = animated
        self.originYRatio = originYRatio
        self.pace = pace
    }
    }

    public var activeTask: Task<Bool, Never>?
    /// 运行代次：每次开始新一轮翻页都会递增；旧任务离场时只能清理属于自己的状态。
    public var nextRunID = 0
    public var activeRunID: Int?
    public var pending: [Request] = []
    public var paceTracker = PageTurnPaceTracker()
    /// 高频连点翻页期间推迟的非关键 UI 刷新（章节名 / 分页查询 / 剩余页数 / 进度防抖落盘）标记。
    public var hasDeferredRapidLocationUI = false

    public init() {}

    deinit {
        activeTask?.cancel()
    }

    public var isActive: Bool {
        activeTask != nil
    }

    public var hasPendingTurns: Bool {
        !pending.isEmpty
    }

    public func recordTap() -> PageTurnPaceTracker.Pace {
        paceTracker.recordTap()
    }

    /// 已有翻页任务在途时，用最新点击单槽覆盖待播队列并返回是否替换了旧待播项。
    @discardableResult
    public func replacePending(_ request: Request) -> Bool {
        let replaced = !pending.isEmpty
        pending = [request]
        return replaced
    }

    public func popNextPending() -> Request? {
        guard !pending.isEmpty else { return nil }
        return pending.removeFirst()
    }

    public func clearPending() {
        pending.removeAll()
    }

    /// 开始新一轮翻页运行，返回本次运行代次。
    public func beginRun() -> Int {
        nextRunID += 1
        activeRunID = nextRunID
        return nextRunID
    }

    public func isCurrentRun(_ runID: Int) -> Bool {
        activeRunID == runID
    }

    /// 仅当该代次仍是当前运行代次时清理 `activeTask`，并返回是否由自己完成了清理。
    @discardableResult
    public func finishRun(_ runID: Int) -> Bool {
        guard activeRunID == runID else { return false }
        activeRunID = nil
        activeTask = nil
        return true
    }

    /// 取消在途翻页任务、清空待播槽位并复位连点节奏。
    public func cancelAll() {
        pending.removeAll()
        paceTracker.reset()
        activeRunID = nil
        activeTask?.cancel()
        activeTask = nil
    }
}
