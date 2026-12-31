import Foundation
import InterLineCore

/// 脱离 UIKit 与 Metal 的纯卷页物理数值核心（可直接在毫秒级纯 Swift 单元测试中确定性验证）。
public enum CurlPhysicsMath {
    /// 优雅从容的手势提交弹簧刚度：配合退场叠页无需强行急刹，
    /// 轻拉 ~355ms 柔缓飘落，快甩 ~275ms 顺滑收尾；中途再滑即刻零等待接管下一页。
    public static func springStiffness(forVelocity vx: Float) -> Float {
        min(540, max(220, 240 + max(0, abs(vx) - 0.3) * 58))
    }

    /// 弹簧阻尼系数：提交态（target=1）采用接近临界阻尼的 1.90×√k（保留细腻舒缓的减速尾巴、零超调），
    /// 取消回弹（target=0）维持临界阻尼 2.0×√k。
    public static func springDamping(stiffness: Float, target: Float) -> Float {
        (target == 1 ? 1.90 : 2.0) * sqrt(stiffness)
    }
}

/// 单页手势松手弹簧的纯值类型物理状态机（零 UIKit / Metal 依赖）。
public struct CurlSpringPhysicsState: Equatable, Sendable {
    public var progress: Float
    public var velocity: Float
    public var tilt: Float
    public var dragConeFactor: Float
    public let target: Float
    public let stiffness: Float

    /// 推进单步弹簧积分；返回 `true` 表示已落定到达目标态（提交离屏或回弹归零）。
    @discardableResult
    public mutating func step(dt: Float) -> Bool {
        let damping = CurlPhysicsMath.springDamping(stiffness: stiffness, target: target)
        let acceleration = stiffness * (target - progress) - damping * velocity
        velocity += acceleration * dt
        progress += velocity * dt
        // 防止较大初速度超调出 [0, 1]，把虚拟手指推出屏幕边界引发异常卷角。
        if progress < 0 {
            progress = 0
            if velocity < 0 { velocity = 0 }
        } else if progress > 1 {
            progress = 1
            if velocity > 0 { velocity = 0 }
        }
        let reachedTarget: Bool = (target == 1)
            ? (progress >= 0.992)
            : (abs(target - progress) < 0.004 && abs(velocity) < 0.06)
        if reachedTarget {
            progress = target
            tilt = 0
            dragConeFactor = 0
            return true
        }
        // 松手后按目标态区分惯性衰减：提交离屏（target=1）保留优雅斜角惯性顺势飞出；取消回弹（target=0）干脆归正。
        let tiltDecay: Float = (target == 1) ? 2.2 : 6.5
        let coneDecay: Float = (target == 1) ? 2.6 : 4.5
        tilt *= exp(-tiltDecay * dt)
        dragConeFactor *= exp(-coneDecay * dt)
        return false
    }

    public init(
        progress: Float,
        velocity: Float,
        tilt: Float,
        dragConeFactor: Float,
        target: Float,
        stiffness: Float
    ) {
        self.progress = progress
        self.velocity = velocity
        self.tilt = tilt
        self.dragConeFactor = dragConeFactor
        self.target = target
        self.stiffness = stiffness
    }
}

/// 退场叠页（RetiringSheet）的纯值类型物理状态机（零 UIKit / Metal 依赖）。
public struct CurlRetiringPhysicsState: Equatable, Sendable {
    public var progress: Float
    public var velocity: Float
    public let stiffness: Float
    public var tilt: Float
    public var dragConeFactor: Float
    public let isCurlMode: Bool

    /// 推进单步退场积分；返回 `true` 表示仍在屏内飞行，`false` 表示已完全离屏可释放。
    @discardableResult
    public mutating func step(dt: Float) -> Bool {
        let damping = CurlPhysicsMath.springDamping(stiffness: stiffness, target: 1)
        let acceleration = stiffness * (1 - progress) - damping * velocity
        velocity += acceleration * dt
        // 右半屏与中段（0...0.72）保持从容自然滑行，使多层白纸在屏幕大面积优雅叠飞；
        // 越过 72% 进入最左四分之一后启用保底离屏巡航速，干脆飞出左边缘不拖尾。
        let minExitSpeed: Float = isCurlMode ? 1.25 : 1.15
        if progress > 0.72, velocity < minExitSpeed {
            velocity = minExitSpeed
        }
        progress += velocity * dt
        if progress > 1 {
            progress = 1
            if velocity > 0 { velocity = 0 }
        }
        // 保持优雅微斜的卷脊姿态贯通全屏，不再在 150ms 内迅速僵直成纯竖条。
        tilt *= exp(-1.2 * dt)
        dragConeFactor *= exp(-4.0 * dt)
        let finishThreshold: Float = isCurlMode ? 0.985 : 0.992
        return progress < finishThreshold
    }

    public init(
        progress: Float,
        velocity: Float,
        stiffness: Float,
        tilt: Float,
        dragConeFactor: Float,
        isCurlMode: Bool
    ) {
        self.progress = progress
        self.velocity = velocity
        self.stiffness = stiffness
        self.tilt = tilt
        self.dragConeFactor = dragConeFactor
        self.isCurlMode = isCurlMode
    }
}
