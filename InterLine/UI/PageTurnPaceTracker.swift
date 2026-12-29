import Foundation
import QuartzCore

/// 翻页速度无级自适应跟踪器（电子书与漫画共用）：
/// 通过对连续点击间隔做指数平滑（EMA）与 smoothstep 映射，将翻页动画时长严格匹配在点击节奏以内：
/// - 正常阅读单点（间隔 ≥ 0.72s）：全时长舒展动画（卷页 0.36s / 滑动 0.30s / 淡入 0.16s）；
/// - 中速至极速连续翻页（间隔 0.72s → 0.12s）：时长无级收紧至 0.085s（淡入 0.07s），
///   且始终短于实际点击间隔，同时把在飞动画无级压缩至 0.045s–0.10s，保证「跟手不积压、最后按的一刻即最后一次翻页」。
struct PageTurnPaceTracker: Equatable, Sendable {
    struct Pace: Equatable, Sendable {
        /// 归一化节奏因子：1.0 = 慢速舒展，0.0 = 极速连点。
        let factor: Double
        let curlDuration: Double
        let slideDuration: Double
        let fastFadeDuration: Double
        /// 连点到来时，正在播放中的上一页动画被无级压缩到的剩余目标时长。
        let accelerateDuration: Double
    }

    static let slowInterval: TimeInterval = 0.72
    static let fastInterval: TimeInterval = 0.12
    private static let smoothingAlpha: Double = 0.62

    private(set) var lastTapTime: CFTimeInterval?
    private(set) var smoothedInterval: TimeInterval?

    static let relaxedPace = pace(forFactor: 1.0)

    /// 记录一次新的翻页操作并返回本次应使用的无级时长配置。
    @discardableResult
    mutating func recordTap(at now: CFTimeInterval = CACurrentMediaTime()) -> Pace {
        defer { lastTapTime = now }
        guard let previous = lastTapTime else {
            smoothedInterval = nil
            return Self.relaxedPace
        }
        let dt = now - previous
        guard dt >= 0, dt < Self.slowInterval else {
            smoothedInterval = nil
            return Self.relaxedPace
        }
        let clampedDT = max(0.05, dt)
        if let existing = smoothedInterval {
            smoothedInterval = existing * (1.0 - Self.smoothingAlpha) + clampedDT * Self.smoothingAlpha
        } else {
            smoothedInterval = clampedDT
        }
        return currentPace
    }

    /// 读取当前无级节奏（不修改状态，用于队列续播）。
    var currentPace: Pace {
        guard let interval = smoothedInterval else { return Self.relaxedPace }
        let span = max(Self.slowInterval - Self.fastInterval, 0.001)
        let u = min(max((interval - Self.fastInterval) / span, 0.0), 1.0)
        // Smoothstep 曲线：极速段与慢速段平滑过渡，无生硬拐点。
        let factor = u * u * (3.0 - 2.0 * u)
        return Self.pace(forFactor: factor)
    }

    mutating func reset() {
        lastTapTime = nil
        smoothedInterval = nil
    }

    static func pace(forFactor rawFactor: Double) -> Pace {
        let f = min(max(rawFactor, 0.0), 1.0)
        return Pace(
            factor: f,
            curlDuration: lerp(0.085, 0.36, f),
            slideDuration: lerp(0.085, 0.30, f),
            fastFadeDuration: lerp(0.07, 0.16, f),
            accelerateDuration: lerp(0.045, 0.10, f)
        )
    }

    private static func lerp(_ lo: Double, _ hi: Double, _ t: Double) -> Double {
        lo + (hi - lo) * t
    }
}
