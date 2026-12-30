import UIKit
import Metal
import QuartzCore
import simd

/// 自研 Metal 交互式翻页控制器：支持两种物理渲染模式——
/// - `.curl`：实体书脊锥形卷曲（前翻从自由边掀走当前页，后翻从书脊边把上一页盖回）；
/// - `.slide`：Apple Books 书页纸叠滑动（前翻当前页在上层向左划走、底层下一页带视差与投影浮现提亮，后翻上一页从左侧拉回盖住当前页）。
/// 负责手势状态机、弹簧/定时动画与三页纹理槽位管理，底层 GPU 管线与光栅化委托给 `CurlMetalRenderer`。
@MainActor
final class MetalCurlPager: NSObject, UIGestureRecognizerDelegate {
    enum TransitionMode: Equatable {
        case curl
        case slide
    }

    let controller: UIViewController
    var hostController: UIViewController { controller }
    var transitionMode: TransitionMode = .curl {
        didSet { if transitionMode != oldValue { render() } }
    }
    /// 手势松手进入提交弹簧瞬间触发（与动画并行启动真实翻页与邻页预捕获，消除松手后盲窗）。
    var onWillCommitTurn: ((Bool) -> Void)?
    var onCommitTurn: ((Bool) -> Void)?
    var onTurnInterrupted: (() -> Void)?
    var onTap: ((CGPoint) -> Void)?
    var onFallbackSwipe: ((Bool) -> Void)?
    /// 可选拖拽前置条件（例如漫画放大态返回 false，让缩放平移优先于卷页）。
    var canBeginDrag: (() -> Bool)?
    var isRTL = false {
        didSet { if isRTL != oldValue { render() } }
    }
    var canvasColor: UIColor = .white {
        didSet {
            guard canvasColor != oldValue else { return }
            metalView.canvasColor = canvasColor
            render()
        }
    }
    var needsNext: Bool { nextTexture == nil }
    var needsPrevious: Bool { previousTexture == nil }
    var needsCurrent: Bool { currentTexture == nil }
    /// 供宿主在后台线程预上传 `MTLTexture`（避免在 120Hz 卷页动画期间阻塞主线程）。
    var metalDevice: MTLDevice { renderer.device }

    private let renderer: CurlMetalRenderer
    private let metalView: CurlMetalView
    private let boundaryHaptic = UIImpactFeedbackGenerator(style: .soft)
    private lazy var panGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        return pan
    }()
    private weak var gestureHostView: UIView?
    /// 宿主是否要求持续覆盖真实页面（如预捕获往返导航或翻页提交落定期间）。
    private var isMaskingLiveView = false

    private var currentTexture: MTLTexture?
    private var nextTexture: MTLTexture?
    private var previousTexture: MTLTexture?
    /// 保留原始快照视图：suspendNeighbors 需要原样归还给 ViewModel 复用。
    private var currentView: UIView?
    private var nextView: UIView?
    private var previousView: UIView?
    /// suspendNeighbors 期间收起的邻居（视图 + 纹理）：归还同一批视图时直接复用纹理。
    private var stashedNext: (view: UIView?, texture: MTLTexture?)?
    private var stashedPrevious: (view: UIView?, texture: MTLTexture?)?

    /// 逻辑翻页进度：0 = 未翻，1 = 完全翻过。前翻对应 meshProgress 0→1，后翻对应 1→0。
    private var progress: Float = 0
    /// 手势锁定时记录的起手像素点、折痕纵向锚点与折痕倾角（弧度，钳制在 ±22° 内）。
    private var dragStartPoint = SIMD2<Float>(0, 0)
    private var curlAnchorY: Float = 0
    private var curlTilt: Float = 0
    private var curlForward: Bool?
    /// 渲染用的翻页方向：几何与底层页纹理共用，避免 curlForward 为空时两侧各取一个方向。
    private var renderForward = true
    /// 是否处于无邻页时的边界橡皮筋微掀态（松手走软弹簧回弹而非硬归零）。
    private var isBoundaryTug = false
    private var dragLocked = false

    private enum Animation {
        case spring(target: Float, velocity: Float, stiffness: Float, commit: Bool?)
        case timed(from: Float, to: Float, start: CFTimeInterval, duration: CFTimeInterval, peakTilt: Float, commitDirection: Bool)
    }
    private var animation: Animation?
    private var lastFrameTime: CFTimeInterval = 0
    private var displayLink: CADisplayLink?
    private var programmaticTurnID = 0
    private var activeProgrammaticID: Int?
    private var suppressCommit = false
    private var lastRenderBlock: String?
    /// 每次成功提交一帧 Metal 绘制后自增，用于避免同帧 `finishProgrammatic` + `rotate` 连续抢占两次 `nextDrawable`。
    private var renderGeneration = 0
    /// 单次卷页动画的轻量帧率遥测（仅在动画收尾时记录 1 条摘要，渲染热路径零分配）。
    private var animFrames = 0
    private var animDroppedFrames = 0
    private var animMaxFrameMs: Double = 0
    private var animStartWall: CFTimeInterval = 0
    /// 拖拽或手势回弹期间延迟应用的当前页快照，避免异步捕获把正在拖动的页面打回平铺态。
    private var pendingCurrentView: UIView?
    private var hasPendingCurrent = false

    private init(renderer: CurlMetalRenderer) {
        self.renderer = renderer
        self.metalView = CurlMetalView(device: renderer.device)
        self.controller = UIViewController()
        super.init()
        metalView.onDrawableSizeChanged = { [weak self] in self?.render() }
        metalView.isHidden = true
        metalView.isUserInteractionEnabled = false
        controller.view = metalView

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        metalView.addGestureRecognizer(tap)
        metalView.addGestureRecognizer(panGesture)
    }

    static func make() -> MetalCurlPager? {
        guard let renderer = CurlMetalRenderer.make() else { return nil }
        return MetalCurlPager(renderer: renderer)
    }

    deinit {
        displayLink?.invalidate()
    }

    func attachGestureHost(_ hostView: UIView?) {
        if let oldHost = gestureHostView, oldHost !== hostView {
            oldHost.removeGestureRecognizer(panGesture)
        }
        gestureHostView = hostView
        if let hostView {
            metalView.removeGestureRecognizer(panGesture)
            hostView.addGestureRecognizer(panGesture)
        } else if panGesture.view !== metalView {
            metalView.addGestureRecognizer(panGesture)
        }
    }

    func setMaskingLiveView(_ masking: Bool) {
        guard isMaskingLiveView != masking else { return }
        isMaskingLiveView = masking
        syncVisibility(renderIfRevealed: true)
    }

    /// 静止阅读（无拖拽、无动画、非预捕获/提交遮罩）时隐藏 Metal 层透传触摸，
    /// 保留三张 GPU 纹理温热驻留，恢复原生 WKWebView 清晰度、选字/查词与实时排版预览。
    private var shouldShowMetalView: Bool {
        guard currentTexture != nil else { return false }
        return isMaskingLiveView || dragLocked || animation != nil || progress > 0.0001
    }

    private func syncVisibility(renderIfRevealed: Bool) {
        let visible = shouldShowMetalView
        let wasHidden = metalView.isHidden
        metalView.isHidden = !visible
        metalView.isUserInteractionEnabled = visible
        if visible && (wasHidden || renderIfRevealed) {
            if wasHidden { metalView.layoutIfNeeded() }
            render()
        }
    }

    // MARK: - 快照纹理槽位

    func setCurrent(view: UIView?) {
        // 用户正在手动拖拽或手势弹簧回弹期间，暂存新快照，避免把页面强行闪回平铺态。
        if dragLocked || (animation != nil && activeProgrammaticID == nil) {
            pendingCurrentView = view
            hasPendingCurrent = true
            CurlLog.log("setCurrent: deferred during active gesture")
            return
        }
        applyCurrent(view: view)
    }

    private func applyCurrent(view: UIView?) {
        hasPendingCurrent = false
        pendingCurrentView = nil
        cancelProgrammaticTurnIfNeeded()
        currentView = view
        currentTexture = renderer.makeTexture(from: view)
        progress = 0
        curlTilt = 0
        curlForward = nil
        isBoundaryTug = false
        animation = nil
        stopDisplayLink()
        syncVisibility(renderIfRevealed: true)
        CurlLog.log("setCurrent: texture=\(currentTexture != nil) hidden=\(metalView.isHidden)")
    }

    private func applyPendingCurrentIfNeeded() {
        guard hasPendingCurrent else { return }
        let view = pendingCurrentView
        applyCurrent(view: view)
    }

    func setNext(_ view: UIView?) {
        nextView = view
        nextTexture = restoredTexture(stashedNext, for: view) ?? renderer.makeTexture(from: view)
        stashedNext = nil
        CurlLog.log("setNext: texture=\(nextTexture != nil)")
        // 平铺静止态（progress == 0）只采样 currentTexture，无需额外抢占 drawable 重绘。
        if progress > 0.0001 { render() }
    }

    func setPrevious(_ view: UIView?) {
        previousView = view
        previousTexture = restoredTexture(stashedPrevious, for: view) ?? renderer.makeTexture(from: view)
        stashedPrevious = nil
        CurlLog.log("setPrevious: texture=\(previousTexture != nil)")
        if progress > 0.0001 { render() }
    }

    func clearNeighbors() {
        nextView = nil
        previousView = nil
        nextTexture = nil
        previousTexture = nil
        stashedNext = nil
        stashedPrevious = nil
        if progress > 0.0001 { render() }
    }

    func suspendNeighbors(next: Bool = true, previous: Bool = true) -> (next: UIView?, previous: UIView?) {
        let retained = (next ? nextView : nil, previous ? previousView : nil)
        // 纹理一并收进暂存：ViewModel 之后把同一批视图还回来时直接复用，
        // 不必再走一遍整页 CPU 光栅化；未挂起的一侧保持温热可用，避免反向滑页撞空。
        if next {
            stashedNext = (view: nextView, texture: nextTexture)
            nextView = nil
            nextTexture = nil
        }
        if previous {
            stashedPrevious = (view: previousView, texture: previousTexture)
            previousView = nil
            previousTexture = nil
        }
        if (next || previous) && progress > 0.0001 { render() }
        return retained
    }

    private func restoredTexture(_ stash: (view: UIView?, texture: MTLTexture?)?, for view: UIView?) -> MTLTexture? {
        guard let stash, stash.view === view else { return nil }
        return stash.texture
    }

    /// 重同步撞上程序化翻页：丢弃这次转场并通知宿主，避免 continuation 悬挂、
    /// 之后 1.5s 内的 animateTurn 全被看门狗次号拒绝。
    private func cancelProgrammaticTurnIfNeeded() {
        guard activeProgrammaticID != nil else { return }
        activeProgrammaticID = nil
        animation = nil
        stopDisplayLink()
        suppressCommit = false
        onTurnInterrupted?()
    }

    func rotate(forward: Bool) {
        hasPendingCurrent = false
        pendingCurrentView = nil
        cancelProgrammaticTurnIfNeeded()
        stashedNext = nil
        stashedPrevious = nil
        // next / previous 始终按逻辑阅读顺序存储，isRTL 只负责物理手势与书脊方向映射。
        let sourceView = forward ? nextView : previousView
        let sourceTexture = forward ? nextTexture : previousTexture
        let oldCurrentView = currentView
        let oldCurrentTexture = currentTexture
        currentView = sourceView
        currentTexture = sourceTexture
        if forward {
            previousView = oldCurrentView
            previousTexture = oldCurrentTexture
            nextView = nil
            nextTexture = nil
        } else {
            nextView = oldCurrentView
            nextTexture = oldCurrentTexture
            previousView = nil
            previousTexture = nil
        }
        progress = 0
        curlTilt = 0
        curlForward = nil
        isBoundaryTug = false
        animation = nil
        stopDisplayLink()
        syncVisibility(renderIfRevealed: true)
    }

    // MARK: - 静态工具转发（保持测试与调用点兼容）

    static func isBlank(_ cgImage: CGImage) -> Bool {
        CurlMetalRenderer.isBlank(cgImage)
    }

    static func pixelPoint(_ point: CGPoint, bounds: CGSize, drawableSize: SIMD2<Float>) -> SIMD2<Float> {
        CurlGeometry.pixelPoint(point, bounds: bounds, drawableSize: drawableSize)
    }

    static func normalizedSwipeVelocity(
        _ velocity: CGPoint,
        normal: SIMD2<Float>,
        bounds: CGSize,
        drawableSize: SIMD2<Float>
    ) -> Float {
        CurlGeometry.normalizedSwipeVelocity(velocity, normal: normal, bounds: bounds, drawableSize: drawableSize)
    }

    static func rgbaComponents(of color: UIColor) -> SIMD4<Float> {
        CurlGeometry.rgbaComponents(of: color)
    }

    static func curlRadius(progress: Float, width: Float) -> Float {
        CurlGeometry.curlRadius(progress: progress, width: width)
    }

    static func creaseOrigin(progress: Float, rightSide: Bool, anchorY: Float, size: SIMD2<Float>, radius: Float) -> SIMD2<Float> {
        CurlGeometry.creaseOrigin(progress: progress, rightSide: rightSide, anchorY: anchorY, size: size, radius: radius)
    }

    static func dragMetrics(
        from start: SIMD2<Float>,
        to current: SIMD2<Float>,
        rightSide: Bool,
        anchorY: Float,
        size: SIMD2<Float>
    ) -> (progress: Float, tilt: Float) {
        CurlGeometry.dragMetrics(from: start, to: current, rightSide: rightSide, anchorY: anchorY, size: size)
    }

    // MARK: - 拖拽几何映射

    private var drawableSize: SIMD2<Float> {
        let size = metalView.metalLayer.drawableSize
        return SIMD2(Float(size.width), Float(size.height))
    }

    /// 拖拽方向映射到水平坐标符号：LTR 前翻向右起手左拉（true），后翻向左起手右拉（false）；RTL 相反。
    private func dragOriginatesRight(forward: Bool) -> Bool {
        forward ? !isRTL : isRTL
    }

    private func updateDragGeometry(finger: SIMD2<Float>, forward: Bool) {
        let size = drawableSize
        let dragRight = dragOriginatesRight(forward: forward)
        if transitionMode == .slide {
            // 卡片推叠模式采用 1:1 严格水平跟手映射，手指拖到哪里页面边缘就推到哪里。
            let dx = dragRight ? (dragStartPoint.x - finger.x) : (finger.x - dragStartPoint.x)
            progress = min(max(dx / max(size.x, 1), 0), 1)
            curlTilt = 0
            return
        }
        let metrics = CurlGeometry.dragMetrics(
            from: dragStartPoint,
            to: finger,
            rightSide: dragRight,
            anchorY: curlAnchorY,
            size: size
        )
        progress = metrics.progress
        curlTilt = metrics.tilt
    }

    // MARK: - 程序化卷页

    func canAnimateTurn(forward: Bool) -> Bool {
        targetTexture(forward: forward) != nil
    }

    @discardableResult
    func animateTurn(forward: Bool, duration: Double, originYRatio: Float? = nil) -> Bool {
        guard targetTexture(forward: forward) != nil,
              animation == nil, activeProgrammaticID == nil, progress < 0.001 else {
            CurlLog.log("animateTurn: refused forward=\(forward) target=\(targetTexture(forward: forward) != nil) anim=\(animation != nil) prog=\(progress)")
            return false
        }
        CurlLog.log("animateTurn: start forward=\(forward) duration=\(duration)")
        programmaticTurnID += 1
        let id = programmaticTurnID
        activeProgrammaticID = id
        suppressCommit = false
        isBoundaryTug = false
        let size = drawableSize
        let yRatio = min(max(originYRatio ?? 0.68, 0.15), 0.85)
        let peakTilt = CurlGeometry.programmaticPeakTilt(originYRatio: yRatio)
        curlAnchorY = size.y * yRatio
        curlForward = forward
        renderForward = forward
        curlTilt = 0
        progress = 0
        animation = .timed(
            from: 0,
            to: 1,
            start: CACurrentMediaTime(),
            duration: duration,
            peakTilt: peakTilt,
            commitDirection: forward
        )
        resetAnimationStats()
        syncVisibility(renderIfRevealed: true)
        startDisplayLink()
        // 看门狗：按动画时长动态放宽，避免长时长动画被 1500ms 写死超时误中断。
        let watchdogMs = Int(max(1.5, duration + 0.5) * 1000)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(watchdogMs))
            guard let self, self.activeProgrammaticID == id else { return }
            CurlLog.log("animateTurn: watchdog fired id=\(id)")
            self.finishProgrammaticTurn(finished: false, id: id)
        }
        return true
    }

    func accelerateActiveTurn(targetDuration: Double = 0.12) {
        guard case .timed(_, let to, let start, let duration, let peakTilt, let commitDirection) = animation else { return }
        let clampedTarget = min(max(targetDuration, 0.045), 0.24)
        let now = CACurrentMediaTime()
        let remaining = (start + duration) - now
        // 剩余时间已短于目标压缩时长时不再重置计时器，避免高频连点反复推迟收尾。
        guard remaining > clampedTarget + 0.01 else { return }
        animation = .timed(from: progress, to: to, start: now, duration: clampedTarget, peakTilt: peakTilt, commitDirection: commitDirection)
    }

    private func finishProgrammaticTurn(finished: Bool, id: Int) {
        guard activeProgrammaticID == id else { return }
        CurlLog.log("finishProgrammatic: finished=\(finished) suppress=\(suppressCommit)")
        // 方向取自定时动画自身：动画期间的手指事件会把 curlForward 清空，
        // 用它提交会把「向后翻」变成「向前翻」，收尾那帧也会露出错误的下层页。
        let direction: Bool
        if case .timed(_, _, _, _, _, let commitDirection) = animation {
            direction = commitDirection
        } else {
            direction = renderForward
        }
        activeProgrammaticID = nil
        animation = nil
        stopDisplayLink()
        logAnimationStats(kind: "timed")
        if suppressCommit {
            suppressCommit = false
            progress = 0
            curlForward = nil
            isBoundaryTug = false
            syncVisibility(renderIfRevealed: true)
            return
        }
        if finished {
            progress = 1
            curlForward = direction
            renderForward = direction
            let beforeGen = renderGeneration
            onCommitTurn?(direction)
            // 若宿主回调里已调用 rotate() 完成新页绘制，则跳过同帧多余的第二次 nextDrawable 抢占。
            if renderGeneration == beforeGen {
                render()
            }
        } else {
            progress = 0
            curlForward = nil
            isBoundaryTug = false
            syncVisibility(renderIfRevealed: true)
            onTurnInterrupted?()
        }
    }

    /// 新手势到来时若上一页正在飞向提交态（target=1），先立即结算并轮转到下一页，
    /// 避免被直接清零导致闪回原页且吞掉这次翻页；若在取消/边界回弹态则平滑终止并应用延迟快照。
    private func settleInFlightSpringForNewGesture() {
        guard case .spring(let target, _, _, let commit) = animation else { return }
        animation = nil
        stopDisplayLink()
        curlTilt = 0
        isBoundaryTug = false
        if target == 1, let commit {
            progress = 1
            renderForward = commit
            curlForward = nil
            hasPendingCurrent = false
            pendingCurrentView = nil
            let beforeGen = renderGeneration
            onCommitTurn?(commit)
            if renderGeneration == beforeGen {
                render()
            }
        } else {
            progress = 0
            curlForward = nil
            syncVisibility(renderIfRevealed: true)
            applyPendingCurrentIfNeeded()
        }
    }

    func reset() {
        hasPendingCurrent = false
        pendingCurrentView = nil
        suppressCommit = activeProgrammaticID != nil
        activeProgrammaticID = nil
        animation = nil
        curlForward = nil
        isBoundaryTug = false
        dragLocked = false
        progress = 0
        curlTilt = 0
        stopDisplayLink()
        syncVisibility(renderIfRevealed: true)
    }

    private static var isHapticsEnabled: Bool {
        UserDefaults.standard.object(forKey: "app.haptics") as? Bool ?? true
    }

    private func targetTexture(forward: Bool) -> MTLTexture? {
        forward ? nextTexture : previousTexture
    }

    // MARK: - 手势

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        onTap?(recognizer.location(in: metalView))
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        if drawableSize.x <= 1 {
            metalView.layoutIfNeeded()
        }
        let size = drawableSize
        guard size.x > 1 else { return }
        let location = CurlGeometry.pixelPoint(
            recognizer.location(in: metalView),
            bounds: metalView.bounds.size,
            drawableSize: size
        )
        switch recognizer.state {
        case .began:
            if case .timed = animation { return }
            settleInFlightSpringForNewGesture()
            // 方向等位移过阈值再锁定：.began 时的 velocity 常接近 0，
            // 慢拖会把「向后翻」判成「向前翻」，折痕出现在错误一侧并按错方向提交。
            curlForward = nil
            isBoundaryTug = false
            dragLocked = false
            dragStartPoint = location
            curlAnchorY = min(max(location.y, size.y * 0.15), size.y * 0.85)
            curlTilt = 0
            progress = 0
            lastFrameTime = CACurrentMediaTime()
        case .changed:
            // 程序化卷页播放期间忽略早先手势的后续事件：既不能覆盖定时动画，
            // 也不能清空 curlForward——render 靠它选下层页，清空会露出错误的一页。
            if case .timed = animation {
                dragLocked = false
                return
            }
            if !dragLocked {
                let translation = recognizer.translation(in: metalView)
                guard abs(translation.x) > 6 || abs(translation.y) > 6 else { return }
                dragLocked = true
                // 以位移方向为准；纯纵向起手时退化到速度方向。
                let velocity = recognizer.velocity(in: metalView)
                let towardLeft = abs(translation.x) >= abs(translation.y) ? translation.x < 0 : velocity.x < 0
                let forward = towardLeft ? !isRTL : isRTL
                dragStartPoint = location
                curlAnchorY = min(max(location.y, size.y * 0.15), size.y * 0.85)
                renderForward = forward
                if targetTexture(forward: forward) != nil {
                    curlForward = forward
                    isBoundaryTug = false
                } else {
                    curlForward = nil
                    // 后台提交/预捕获遮罩进行中时邻页纹理只是暂时在途，并非真正到达书首/书尾边界：
                    // 不做 6% 橡皮筋微掀，避免松手走兜底翻页前把页面从 6% 硬拉回 0 产生「被拉回一下」的卡顿感。
                    isBoundaryTug = !isMaskingLiveView
                    if isBoundaryTug && Self.isHapticsEnabled { boundaryHaptic.prepare() }
                }
                syncVisibility(renderIfRevealed: false)
            }
            if curlForward == nil {
                // 拖拽途中若目标侧纹理刚好捕获就绪，立刻无缝接管为跟手拖拽，不再等松手兜底。
                let translation = recognizer.translation(in: metalView)
                let towardLeft = translation.x < 0
                let dragForward = towardLeft ? !isRTL : isRTL
                renderForward = dragForward
                if targetTexture(forward: dragForward) != nil {
                    curlForward = dragForward
                    isBoundaryTug = false
                    dragStartPoint = location
                    curlAnchorY = min(max(location.y, size.y * 0.15), size.y * 0.85)
                }
            }
            if let forward = curlForward {
                renderForward = forward
                isBoundaryTug = false
                updateDragGeometry(finger: location, forward: forward)
                render()
            } else if !isMaskingLiveView {
                isBoundaryTug = true
                updateDragGeometry(finger: location, forward: renderForward)
                progress = min(progress, 0.06)
                render()
            } else {
                // 后台纹理在途：保持平铺静止态，避免 6% 拉扯与松手回拉。
                isBoundaryTug = false
                progress = 0
                curlTilt = 0
            }
        case .ended:
            if case .timed = animation {
                dragLocked = false
                return
            }
            let translation = recognizer.translation(in: metalView)
            let velocity = recognizer.velocity(in: metalView)
            guard let forward = curlForward else {
                dragLocked = false
                if abs(translation.x) > 36 || abs(velocity.x) > 300 {
                    progress = 0
                    curlTilt = 0
                    isBoundaryTug = false
                    stopDisplayLink()
                    syncVisibility(renderIfRevealed: true)
                    applyPendingCurrentIfNeeded()
                    let towardLeft = abs(translation.x) > 8 ? translation.x < 0 : velocity.x < 0
                    let logicalForward = isRTL ? !towardLeft : towardLeft
                    CurlLog.log("pan: fallback swipe forward=\(logicalForward)")
                    onFallbackSwipe?(logicalForward)
                } else if progress > 0.005 {
                    // 边界橡皮筋轻拉松手：软弹簧回弹 + 轻触觉反馈（遵循全局 app.haptics 开关），不再硬切归零。
                    if Self.isHapticsEnabled { boundaryHaptic.impactOccurred(intensity: 0.55) }
                    animation = .spring(target: 0, velocity: 0, stiffness: 320, commit: nil)
                    lastFrameTime = 0
                    resetAnimationStats()
                    startDisplayLink()
                } else {
                    progress = 0
                    curlTilt = 0
                    isBoundaryTug = false
                    stopDisplayLink()
                    syncVisibility(renderIfRevealed: true)
                    applyPendingCurrentIfNeeded()
                }
                return
            }
            dragLocked = false
            let dragNormal = CurlGeometry.creaseNormal(rightSide: dragOriginatesRight(forward: forward), tilt: curlTilt)
            let vx = CurlGeometry.normalizedSwipeVelocity(
                velocity,
                normal: dragNormal,
                bounds: metalView.bounds.size,
                drawableSize: size
            )
            let complete = progress > 0.35 || vx > 0.9
            // 弹簧刚度随甩手速度无级增强：轻拉舒展流畅（~300），快甩干脆利落（最高 980）。
            let adaptiveStiffness = Self.springStiffness(forVelocity: vx)
            CurlLog.log("pan: ended progress=\(progress) vx=\(vx) stiffness=\(Int(adaptiveStiffness)) complete=\(complete)")
            if complete {
                animation = .spring(target: 1, velocity: max(vx, 1.0), stiffness: adaptiveStiffness, commit: forward)
                lastFrameTime = 0
                resetAnimationStats()
                startDisplayLink()
                onWillCommitTurn?(forward)
            } else {
                animation = .spring(target: 0, velocity: vx, stiffness: adaptiveStiffness, commit: nil)
                lastFrameTime = 0
                resetAnimationStats()
                startDisplayLink()
            }
        case .cancelled, .failed:
            if case .timed = animation {
                dragLocked = false
                return
            }
            // 保留 curlForward 直到回弹动画收敛，避免回弹期间底层闪现成反方向页面。
            dragLocked = false
            animation = .spring(target: 0, velocity: 0, stiffness: 240, commit: nil)
            lastFrameTime = 0
            resetAnimationStats()
            startDisplayLink()
        default:
            break
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === panGesture, let touched = touch.view else { return true }
        // 放行原生文本选区手柄与控件，避免空闲透传下拖拽选字蓝点被卷页手势抢走。
        if touched is UIControl { return false }
        let name = String(describing: type(of: touched))
        if name.contains("Selection") || name.contains("Grabber") || name.contains("RangeView") {
            return false
        }
        return true
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        if case .timed = animation { return false }
        if let canBeginDrag, !canBeginDrag() { return false }
        let velocity = pan.velocity(in: pan.view ?? metalView)
        return abs(velocity.x) > abs(velocity.y)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard gestureRecognizer === panGesture else { return false }
        // 放行系统边缘侧滑返回手势。
        if otherGestureRecognizer is UIScreenEdgePanGestureRecognizer {
            return false
        }
        // 空闲透传态下触摸会直达子视图 WKWebView.scrollView / UICollectionView：
        // 令未放大的内部滚动视图平移手势必须等待卷页手势失败后再响应，防止横滑被 WebView 抢走变成滑动动画。
        guard let otherPan = otherGestureRecognizer as? UIPanGestureRecognizer,
              let scrollView = otherPan.view as? UIScrollView else {
            return false
        }
        // 漫画等放大状态下允许 UIScrollView 优先平移查看局部画面。
        if scrollView.zoomScale > 1.01 {
            return false
        }
        return true
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // 避免与系统边缘侧滑返回及 WKWebView 内部选字/长按手势冲突；
        // 仅允许与同一宿主容器上的 NavigatorHostController 工具栏收起手势并发。
        if otherGestureRecognizer is UIScreenEdgePanGestureRecognizer {
            return false
        }
        return otherGestureRecognizer.view === gestureRecognizer.view
    }

    // MARK: - 动画驱动

    /// CADisplayLink 会强引用 target：直接挂 self 会形成循环，deinit 永远跑不到
    /// （表现为退出卷页模式后 pager 连同三张纹理一起泄漏）。
    @MainActor
    private final class DisplayLinkProxy: NSObject {
        weak var owner: MetalCurlPager?
        init(owner: MetalCurlPager) { self.owner = owner }
        @objc func step(_ link: CADisplayLink) { owner?.stepFrame(link) }
    }

    private func resetAnimationStats() {
        animFrames = 0
        animDroppedFrames = 0
        animMaxFrameMs = 0
        animStartWall = CACurrentMediaTime()
    }

    private func logAnimationStats(kind: String) {
        guard animFrames > 0 else { return }
        let actual = max(0, CACurrentMediaTime() - animStartWall)
        CurlLog.log(
            "curlStats: kind=\(kind) frames=\(animFrames) dropped=\(animDroppedFrames) maxMs=\(Int(round(animMaxFrameMs))) dur=\(String(format: "%.3f", actual))"
        )
        animFrames = 0
        animDroppedFrames = 0
        animMaxFrameMs = 0
    }

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        lastFrameTime = 0
        let link = CADisplayLink(target: DisplayLinkProxy(owner: self), selector: #selector(DisplayLinkProxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        lastFrameTime = 0
    }

    static func springStiffness(forVelocity vx: Float) -> Float {
        min(980, max(280, 300 + max(0, abs(vx) - 0.3) * 140))
    }

    /// 弹簧阻尼系数：提交态（target=1）收紧至 1.65×√k（配合 progress<=1 钳制与 0.992 收尾，
    /// 零超调且消除高速甩页后半段 ~120ms 过度刹车拖尾）；取消回弹（target=0）维持临界阻尼 2.0×√k。
    static func springDamping(stiffness: Float, target: Float) -> Float {
        (target == 1 ? 1.65 : 2.0) * sqrt(stiffness)
    }

    private func advanceSpring(
        dt: Float,
        target: Float,
        velocity initialVelocity: Float,
        stiffness: Float,
        commit: Bool?
    ) -> Bool {
        var velocity = initialVelocity
        let damping = Self.springDamping(stiffness: stiffness, target: target)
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
        // 提交态（target == 1）：书页在 progress >= 0.992 时已完全离屏，
        // 直接干脆收尾提交；取消回弹（target == 0）保持临界阻尼平滑贴合回原页。
        let reachedTarget: Bool = (target == 1)
            ? (progress >= 0.992)
            : (abs(target - progress) < 0.004 && abs(velocity) < 0.06)
        if reachedTarget {
            progress = target
            self.animation = nil
            stopDisplayLink()
            logAnimationStats(kind: "spring")
            curlTilt = 0
            isBoundaryTug = false
            if target == 1, let commit {
                curlForward = nil
                hasPendingCurrent = false
                pendingCurrentView = nil
                let beforeGen = renderGeneration
                onCommitTurn?(commit)
                if renderGeneration == beforeGen {
                    render()
                }
            } else {
                curlForward = nil
                syncVisibility(renderIfRevealed: true)
                applyPendingCurrentIfNeeded()
            }
            return true
        }
        // 松手后保留当前折痕倾角并平滑回正，彻底消除松手第 1 帧折痕甩跳。
        curlTilt *= exp(-7.5 * dt)
        self.animation = .spring(target: target, velocity: velocity, stiffness: stiffness, commit: commit)
        return false
    }

    @objc private func stepFrame(_ link: CADisplayLink) {
        // 使用 targetTimestamp 对齐屏幕真实呈现时刻：避免第 1 帧 timestamp 早于 start 而白画重复的 progress=0。
        let presentNow = link.targetTimestamp > 0 ? link.targetTimestamp : link.timestamp
        let nominalFrame = max(1.0 / 120.0, min(link.targetTimestamp - link.timestamp, 1.0 / 60.0))
        let rawDelta: Double
        if lastFrameTime > 0 {
            rawDelta = max(0, presentNow - lastFrameTime)
            let frameMs = rawDelta * 1000.0
            if frameMs > animMaxFrameMs { animMaxFrameMs = frameMs }
            if rawDelta > max(nominalFrame * 1.85, 0.018) {
                animDroppedFrames += 1
            }
        } else {
            rawDelta = nominalFrame
        }
        animFrames += 1
        let dt = Float(min(max(rawDelta, 1.0 / 240.0), 1.0 / 30.0))
        lastFrameTime = presentNow
        guard let animation else {
            stopDisplayLink()
            return
        }
        switch animation {
        case .spring(let target, let velocity, let stiffness, let commit):
            if advanceSpring(dt: dt, target: target, velocity: velocity, stiffness: stiffness, commit: commit) {
                return
            }
        case .timed(let from, let to, let start, let duration, let peakTilt, let commitDirection):
            let t = Float(min(max((presentNow - start) / max(duration, 0.001), 0), 1))
            let eased = transitionMode == .slide
                ? CurlGeometry.slideEase(t)
                : CurlGeometry.programmaticEase(t)
            progress = from + (to - from) * eased
            // 卷页模式按点击高度建立克制自然微倾；推叠滑动模式保持纯粹水平直线推进。
            curlTilt = transitionMode == .slide ? 0 : sin(pow(progress, 0.75) * .pi) * peakTilt
            if t >= 1 {
                if let id = activeProgrammaticID {
                    finishProgrammaticTurn(finished: true, id: id)
                } else {
                    self.animation = nil
                    stopDisplayLink()
                    logAnimationStats(kind: "timed")
                    curlForward = nil
                    let beforeGen = renderGeneration
                    onCommitTurn?(commitDirection)
                    if renderGeneration == beforeGen {
                        render()
                    }
                }
                return
            }
        }
        render()
    }

    // MARK: - 渲染调度

    /// 解析当前帧的卷曲层、底层页与网格进度：
    /// - 空闲或边界轻拉：卷曲层为当前页；
    /// - 前翻：掀走当前页（meshProgress 0→1），露出底层下一页；
    /// - 后翻：从书脊边把上一页盖回当前页上（meshProgress 1→0），底层静止为当前页。
    private func resolveRenderLayers(
        size: SIMD2<Float>,
        userProgress: Float,
        forward: Bool,
        anchorY: Float,
        tilt: Float,
        boundaryTug: Bool
    ) -> (uniforms: CurlUniforms, curling: MTLTexture, underlying: MTLTexture?)? {
        guard let currentTexture else { return nil }
        let clampedProgress = min(max(userProgress, 0), 1)
        if transitionMode == .slide {
            return resolveSlideDeckLayers(
                size: size,
                clampedProgress: clampedProgress,
                forward: forward,
                boundaryTug: boundaryTug,
                currentTexture: currentTexture
            )
        }
        let curling: MTLTexture
        let underlying: MTLTexture?
        let meshProgress: Float
        let rightSide: Bool

        if clampedProgress <= 0.0001 {
            curling = currentTexture
            underlying = nil
            meshProgress = 0
            rightSide = !isRTL
        } else if boundaryTug {
            curling = currentTexture
            underlying = nil
            meshProgress = clampedProgress
            rightSide = dragOriginatesRight(forward: forward)
        } else if forward {
            curling = currentTexture
            underlying = nextTexture
            meshProgress = clampedProgress
            rightSide = !isRTL
        } else if let previousTexture {
            // 实体书脊后翻：上一页从书脊侧展开盖在当前页上
            curling = previousTexture
            underlying = currentTexture
            meshProgress = CurlGeometry.sheetProgress(userProgress: clampedProgress, forward: false, isBoundaryTug: false)
            rightSide = !isRTL
        } else {
            curling = currentTexture
            underlying = nil
            meshProgress = clampedProgress
            rightSide = dragOriginatesRight(forward: false)
        }

        let radius = CurlGeometry.curlRadius(progress: meshProgress, width: size.x)
        let origin = CurlGeometry.creaseOrigin(progress: meshProgress, rightSide: rightSide, anchorY: anchorY, size: size, radius: radius)
        let n = CurlGeometry.creaseNormal(rightSide: rightSide, tilt: tilt)
        let lift = CurlGeometry.shadowLift(meshProgress: meshProgress)
        let taper = CurlGeometry.coneTaper(anchorY: anchorY, height: size.y, rightSide: rightSide) * lift
        let uniforms = CurlUniforms(
            viewport: size,
            progress: meshProgress,
            radius: radius,
            origin: origin,
            nDir: n,
            paper: CurlGeometry.rgbaComponents(of: canvasColor),
            lift: lift,
            isUnderlying: 0,
            taper: taper,
            mode: 0
        )
        return (uniforms, curling, underlying)
    }

    /// 解析 Apple Books 书页纸叠滑动模式的顶层与底层页（页码小在上、页码大在下）：
    /// - 前翻：上层为当前页向左划走（deckProgress 0→1），底层下一页带切边投影与微视差浮现提亮；
    /// - 后翻：上层为上一页从左侧拉回盖住当前页（deckProgress 1→0），底层当前页柔和退让变暗。
    private func resolveSlideDeckLayers(
        size: SIMD2<Float>,
        clampedProgress: Float,
        forward: Bool,
        boundaryTug: Bool,
        currentTexture: MTLTexture
    ) -> (uniforms: CurlUniforms, curling: MTLTexture, underlying: MTLTexture?) {
        let paper = CurlGeometry.rgbaComponents(of: canvasColor)
        let deckSign: Float = isRTL ? -1 : 1

        if clampedProgress <= 0.0001 {
            let uniforms = CurlUniforms(
                viewport: size,
                progress: 0,
                radius: 1,
                origin: .zero,
                nDir: SIMD2(deckSign, 0),
                paper: paper,
                lift: 0,
                isUnderlying: 0,
                taper: 0,
                mode: 1
            )
            return (uniforms, currentTexture, nil)
        }

        if boundaryTug {
            let tugSign: Float = dragOriginatesRight(forward: forward) ? 1 : -1
            let uniforms = CurlUniforms(
                viewport: size,
                progress: clampedProgress,
                radius: 1,
                origin: .zero,
                nDir: SIMD2(tugSign, 0),
                paper: paper,
                lift: 0,
                isUnderlying: 0,
                taper: 1,
                mode: 1
            )
            return (uniforms, currentTexture, nil)
        }

        if forward, let nextTexture {
            let deckProgress = CurlGeometry.slideDeckProgress(userProgress: clampedProgress, forward: true, isBoundaryTug: false)
            let lift = CurlGeometry.slideShadowLift(deckProgress: deckProgress)
            let uniforms = CurlUniforms(
                viewport: size,
                progress: deckProgress,
                radius: 1,
                origin: .zero,
                nDir: SIMD2(deckSign, 0),
                paper: paper,
                lift: lift,
                isUnderlying: 0,
                taper: 0,
                mode: 1
            )
            return (uniforms, currentTexture, nextTexture)
        }

        if !forward, let previousTexture {
            let deckProgress = CurlGeometry.slideDeckProgress(userProgress: clampedProgress, forward: false, isBoundaryTug: false)
            let lift = CurlGeometry.slideShadowLift(deckProgress: deckProgress)
            let uniforms = CurlUniforms(
                viewport: size,
                progress: deckProgress,
                radius: 1,
                origin: .zero,
                nDir: SIMD2(deckSign, 0),
                paper: paper,
                lift: lift,
                isUnderlying: 0,
                taper: 0,
                mode: 1
            )
            return (uniforms, previousTexture, currentTexture)
        }

        let tugSign: Float = dragOriginatesRight(forward: forward) ? 1 : -1
        let uniforms = CurlUniforms(
            viewport: size,
            progress: clampedProgress,
            radius: 1,
            origin: .zero,
            nDir: SIMD2(tugSign, 0),
            paper: paper,
            lift: 0,
            isUnderlying: 0,
            taper: 1,
            mode: 1
        )
        return (uniforms, currentTexture, nil)
    }

    private func render() {
        var block: String?
        defer {
            if block != lastRenderBlock {
                lastRenderBlock = block
                if let block { CurlLog.log("render: blocked \(block)") }
            }
        }
        guard !metalView.isHidden else { block = "hidden"; return }
        guard currentTexture != nil else { block = "no current texture"; return }
        let size = drawableSize
        guard size.x > 1, size.y > 1 else { block = "drawable size \(size)"; return }
        let anchorY = curlAnchorY > 1 ? curlAnchorY : size.y * 0.5
        guard let layers = resolveRenderLayers(
            size: size,
            userProgress: progress,
            forward: renderForward,
            anchorY: anchorY,
            tilt: curlTilt,
            boundaryTug: isBoundaryTug
        ) else { block = "no render layers"; return }
        block = renderer.render(
            to: metalView,
            uniforms: layers.uniforms,
            curling: layers.curling,
            underlying: layers.underlying,
            clearColor: canvasColor
        )
        if block == nil {
            renderGeneration &+= 1
        }
    }

    // MARK: - 测试钩子

    #if DEBUG
    /// 离屏渲染单帧卷页画面（固定 400×800），供 CI 单测断言与截图导出。
    func debugRenderFrame(progress: Float, forward: Bool = true) -> UIImage? {
        let width = 400, height = 800
        let size = SIMD2(Float(width), Float(height))
        guard let layers = resolveRenderLayers(
            size: size,
            userProgress: progress,
            forward: forward,
            anchorY: size.y * 0.5,
            tilt: 0,
            boundaryTug: false
        ) else { return nil }
        return renderer.renderOffscreen(
            width: width,
            height: height,
            uniforms: layers.uniforms,
            curling: layers.curling,
            underlying: layers.underlying,
            clearColor: canvasColor
        )
    }

    func debugSimulateDragStart(forward: Bool) {
        dragLocked = true
        curlForward = forward
        renderForward = forward
        progress = 0.25
        syncVisibility(renderIfRevealed: false)
    }

    func debugSimulateDragCancel() {
        dragLocked = false
        animation = .spring(target: 0, velocity: 0, stiffness: 220, commit: nil)
        syncVisibility(renderIfRevealed: false)
    }

    func debugSimulateCommittingSpring(forward: Bool, progress: Float = 0.6, vx: Float = 1.2) {
        dragLocked = false
        curlForward = forward
        renderForward = forward
        self.progress = progress
        let stiffness = Self.springStiffness(forVelocity: vx)
        animation = .spring(target: 1, velocity: max(vx, 1.0), stiffness: stiffness, commit: forward)
        syncVisibility(renderIfRevealed: false)
        onWillCommitTurn?(forward)
    }

    /// 按固定步长推进当前弹簧动画，返回是否在本次步进中落定（供单测验证收敛耗时与零超调）。
    @discardableResult
    func debugStepSpring(dt: Float = 1.0 / 120.0) -> Bool {
        guard case .spring(let target, let velocity, let stiffness, let commit) = animation else { return true }
        return advanceSpring(dt: dt, target: target, velocity: velocity, stiffness: stiffness, commit: commit)
    }

    func debugInterruptSpringWithNewDrag() {
        settleInFlightSpringForNewGesture()
    }

    var debugCurlForward: Bool? { curlForward }
    var debugProgress: Float { progress }
    var debugIsBoundaryTug: Bool { isBoundaryTug }
    var debugHasPendingCurrent: Bool { hasPendingCurrent }
    var debugAnchorY: Float { curlAnchorY }
    var debugIsMetalHidden: Bool { metalView.isHidden }
    var debugPanGesture: UIPanGestureRecognizer { panGesture }
    var debugTimedRemainingDuration: Double? {
        guard case .timed(_, _, let start, let duration, _, _) = animation else { return nil }
        return max(0, (start + duration) - CACurrentMediaTime())
    }
    #endif
}
