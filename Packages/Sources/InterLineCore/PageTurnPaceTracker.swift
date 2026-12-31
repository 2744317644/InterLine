import Foundation
import QuartzCore

/// 翻页速度无级自适应跟踪器（电子书与漫画共用）：
/// 通过对连续翻页间隔做指数平滑（EMA）与 smoothstep 映射，在优雅从容与连翻跟手之间取得平衡：
/// - 正常阅读单点（间隔 ≥ 0.85s）：Apple Books 风格舒展满时长（卷页 0.42s / 滑动 0.36s / 淡入 0.18s）；
/// - 中速至极速连续翻页（间隔 0.85s → 0.14s）：时长克制收紧至 0.24s（卷页）/ 0.22s（滑动）/ 0.10s（淡入），
///   配合引擎退场叠页（RetiringSheet）实现双页时间重叠，既跟手不积压，又绝不把每页压成 80ms 闪切。
public struct PageTurnPaceTracker: Equatable, Sendable {
    public struct Pace: Equatable, Sendable {
        /// 归一化节奏因子：1.0 = 慢速舒展，0.0 = 极速连点。
        public let factor: Double
        public let curlDuration: Double
        public let slideDuration: Double
        public let fastFadeDuration: Double
        /// 连点到来时，在飞上一页进入退场叠页交接前的温和加速目标时长。
        public let accelerateDuration: Double

    public init(
        factor: Double,
        curlDuration: Double,
        slideDuration: Double,
        fastFadeDuration: Double,
        accelerateDuration: Double
    ) {
        self.factor = factor
        self.curlDuration = curlDuration
        self.slideDuration = slideDuration
        self.fastFadeDuration = fastFadeDuration
        self.accelerateDuration = accelerateDuration
    }
    }

    public static let slowInterval: TimeInterval = 0.85
    public static let fastInterval: TimeInterval = 0.14
    private static let smoothingAlpha: Double = 0.62

    public private(set) var lastTapTime: CFTimeInterval?
    public private(set) var smoothedInterval: TimeInterval?

    public static let relaxedPace = pace(forFactor: 1.0)

    /// 记录一次新的翻页操作并返回本次应使用的无级时长配置。
    @discardableResult
    public mutating func recordTap(at now: CFTimeInterval = CACurrentMediaTime()) -> Pace {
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
    public var currentPace: Pace {
        guard let interval = smoothedInterval else { return Self.relaxedPace }
        let span = max(Self.slowInterval - Self.fastInterval, 0.001)
        let u = min(max((interval - Self.fastInterval) / span, 0.0), 1.0)
        // Smoothstep 曲线：极速段与慢速段平滑过渡，无生硬拐点。
        let factor = u * u * (3.0 - 2.0 * u)
        return Self.pace(forFactor: factor)
    }

    public mutating func reset() {
        lastTapTime = nil
        smoothedInterval = nil
    }

    public static func pace(forFactor rawFactor: Double) -> Pace {
        let f = min(max(rawFactor, 0.0), 1.0)
        return Pace(
            factor: f,
            curlDuration: lerp(0.24, 0.42, f),
            slideDuration: lerp(0.22, 0.36, f),
            fastFadeDuration: lerp(0.10, 0.18, f),
            accelerateDuration: lerp(0.14, 0.22, f)
        )
    }

    private static func lerp(_ lo: Double, _ hi: Double, _ t: Double) -> Double {
        lo + (hi - lo) * t
    }

    public init(
        lastTapTime: CFTimeInterval? = nil,
        smoothedInterval: TimeInterval? = nil
    ) {
        self.lastTapTime = lastTapTime
        self.smoothedInterval = smoothedInterval
    }
}
