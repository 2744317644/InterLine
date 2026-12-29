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
    /// 连点翻页到来时压缩当前在飞的程序化卷页动画剩余时长，避免松手后动画拖尾。
    func accelerateActiveTurn()
    func reset()
}

extension CurlPaging {
    /// existential（any CurlPaging）上关联类型不可见，挂载宿主时用擦除后的控制器。
    var hostController: UIViewController { controller }

    @discardableResult
    func animateTurn(forward: Bool, duration: Double) -> Bool {
        animateTurn(forward: forward, duration: duration, originYRatio: nil)
    }

    func accelerateActiveTurn() {}
}
