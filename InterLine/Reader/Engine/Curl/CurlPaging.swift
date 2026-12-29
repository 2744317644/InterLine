import UIKit

/// 卷页引擎抽象：系统 UIPageViewController 版（PageCurlPager）与自研 Metal 版（MetalCurlPager）
/// 共用同一接口，ReaderViewModel 的快照捕获 / 提交 / 预取机制对两者无感。
@MainActor
protocol CurlPaging: AnyObject {
    associatedtype Controller: UIViewController
    var controller: Controller { get }
    var onCommitTurn: ((Bool) -> Void)? { get set }
    var onTurnInterrupted: (() -> Void)? { get set }
    var onTap: ((CGPoint) -> Void)? { get set }
    var onFallbackSwipe: ((Bool) -> Void)? { get set }
    var isRTL: Bool { get set }
    var canvasColor: UIColor { get set }
    var needsNext: Bool { get }
    var needsPrevious: Bool { get }
    var needsCurrent: Bool { get }

    func setCurrent(view: UIView?)
    func setNext(_ view: UIView?)
    func setPrevious(_ view: UIView?)
    func clearNeighbors()
    func suspendNeighbors() -> (next: UIView?, previous: UIView?)
    func rotate(forward: Bool)
    func canAnimateTurn(forward: Bool) -> Bool
    @discardableResult func animateTurn(forward: Bool, duration: Double, originYRatio: Float?) -> Bool
    /// 连点翻页到来时按当前节奏无级压缩在飞的程序化卷页动画剩余时长，避免松手后动画拖尾。
    func accelerateActiveTurn(targetDuration: Double)
    /// 控制是否需要持续覆盖真实阅读视图（预捕获往返导航、提交落定期间为 true；静止阅读时为 false 以透传原生 WebView）。
    func setMaskingLiveView(_ masking: Bool)
    /// 将交互拖拽手势挂载到宿主容器视图上，以便卷页层在静止隐藏透传时仍能第 0 帧唤醒。
    func attachGestureHost(_ hostView: UIView?)
    func reset()
}

extension CurlPaging {
    /// existential（any CurlPaging）上关联类型不可见，挂载宿主时用擦除后的控制器。
    var hostController: UIViewController { controller }

    @discardableResult
    func animateTurn(forward: Bool, duration: Double) -> Bool {
        animateTurn(forward: forward, duration: duration, originYRatio: nil)
    }

    func accelerateActiveTurn(targetDuration: Double) {}
    func accelerateActiveTurn() { accelerateActiveTurn(targetDuration: 0.12) }
    func setMaskingLiveView(_ masking: Bool) {}
    func attachGestureHost(_ hostView: UIView?) {}
}
