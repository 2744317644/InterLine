import UIKit
import Metal
import QuartzCore
import simd
import Combine
import InterLineCore

/// 自研 Metal 交互式翻页控制器：支持两种物理渲染模式——
/// - `.curl`：实体书脊锥形卷曲（前翻从自由边掀走当前页，后翻从书脊边把上一页盖回）；
/// - `.slide`：Apple Books 书页纸叠滑动（前翻当前页在上层向左划走、底层下一页带视差与投影浮现提亮，后翻上一页从左侧拉回盖住当前页）。
/// 负责手势状态机、弹簧/定时动画与三页纹理槽位管理，底层 GPU 管线与光栅化委托给 `CurlMetalRenderer`。
@MainActor
public final class MetalCurlPager: NSObject, UIGestureRecognizerDelegate {
    public enum TransitionMode: Equatable {
        case curl
        case slide
    }

    public let controller: UIViewController
    public var hostController: UIViewController { controller }
    public var transitionMode: TransitionMode = .curl {
        didSet {
            guard transitionMode != oldValue else { return }
            retireForModeTransition()
        }
    }
    /// 手势松手进入提交弹簧瞬间触发（与动画并行启动真实翻页与邻页预捕获，消除松手后盲窗）。
    public var onWillCommitTurn: ((Bool) -> Void)?
    public var onCommitTurn: ((Bool) -> Void)?
    public var onTurnInterrupted: (() -> Void)?
    public var onTap: ((CGPoint) -> Void)?
    public var onFallbackSwipe: ((Bool) -> Void)?
    /// 可选拖拽前置条件（例如漫画放大态返回 false，让缩放平移优先于卷页）。
    public var canBeginDrag: (() -> Bool)?
    public var isRTL = false {
        didSet { if isRTL != oldValue { render() } }
    }
    public var canvasColor: UIColor = .white {
        didSet {
            guard canvasColor != oldValue else { return }
            metalView.canvasColor = canvasColor
            // CADisplayLink 运行期间不额外同步 render()，避免同帧二次抢占 nextDrawable() 导致主线程掉帧；
            // 下一帧 stepFrame（≤8ms）会自动使用最新 canvasColor。
            if displayLink == nil && !metalView.isHidden {
                render()
            }
        }
    }
    /// 阅读主题纸张底色（不含单页黑底/彩底装帧覆写）：
    /// 快翻纯白过渡页（frontBlank > 0）优先使用它，避免从黑底扉页起手连翻时带出一串黑纸。
    public var themePaperColor: UIColor?
    /// 当前是否正处于 120Hz 交互拖拽、翻页动画或退场叠页飞行期间（用于推迟宿主非关键 UI 重建，防止掉帧）。
    public var isAnimatingOrDragging: Bool {
        dragLocked || animation != nil || !retiringSheets.isEmpty
    }
    /// 宿主判断「翻页忙」用：除拖拽/回弹/退场叠页外，还包含编程卷页在飞与尚未归零的进度。
    public var isTurnBusy: Bool {
        isAnimatingOrDragging || activeProgrammaticID != nil || progress > 0.001
    }
    /// 动画与退场叠页全部收敛回到静止态时回调（宿主可趁空闲帧安全同步页底色与 HUD 明暗）。
    public var onAnimationSettled: (() -> Void)?
    public var needsNext: Bool { nextTexture == nil }
    public var needsPrevious: Bool { previousTexture == nil }
    public var needsCurrent: Bool { currentTexture == nil }
    /// 供宿主在后台线程预上传 `MTLTexture` 与生成 Mipmap（避免在 120Hz 卷页动画期间阻塞主线程）。
    public var metalDevice: MTLDevice { renderer.device }
    public var metalCommandQueue: MTLCommandQueue { renderer.queue }
    public var executionGuard: MetalExecutionGuard { renderer.executionGuard }

    private let renderer: CurlMetalRenderer
    private let metalView: CurlMetalView
    private let boundaryHaptic = UIImpactFeedbackGenerator(style: .soft)
    private lazy var panGesture: UIPanGestureRecognizer = {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        // CR-325：多指捏合不得参与横滑翻页。
        pan.maximumNumberOfTouches = 1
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
    /// 手势锁定时记录的起手像素点、折痕纵向锚点、折痕倾角（手动拖拽支持 ±53°）与圆锥/透墨动态状态。
    private var dragStartPoint = SIMD2<Float>(0, 0)
    private var curlAnchorY: Float = 0
    private var curlTilt: Float = 0
    /// 手动拖拽圆锥舒展权重（拖拽中为 1.0，松手弹簧平滑衰减，常规点击翻页为 0.0）。
    private var dragConeFactor: Float = 0
    /// 当前活动页纸背镜像透墨强度（常规单页/手拖 0.16，快速甩页/连点加速 0.0 呈纯纸背）。
    private var activeBackBleed: Float = CurlGeometry.standardBackBleed
    /// 当前活动页正面纯白纸化权重（0 = 正常正文，1 = 快翻洁净纯纸页，仅前翻快翻启用以对齐 Apple Books）。
    private var activeFrontBlank: Float = 0
    private var targetFrontBlank: Float = 0
    /// 当前程序化卷页是否处于快翻纯白占位模式（nextTexture 尚未捕完时先行起飞，待单向快照就绪后热切底层页）。
    private var isRapidPlaceholderTurn = false
    private var curlForward: Bool?
    /// CR-323：边界橡皮筋期间锁定的初始方向，越界拉扯位移变号不再改写折痕朝向/进度符号。
    private var tugForward: Bool?
    /// 渲染用的翻页方向：几何与底层页纹理共用，避免 curlForward 为空时两侧各取一个方向。
    private var renderForward = true
    /// 是否处于无邻页时的边界橡皮筋微掀态（松手走软弹簧回弹而非硬归零）。
    private var isBoundaryTug = false
    private var dragLocked = false
    /// 拖拽期间新触控点已到达的脏标记：起拖首帧同步渲染避免闪旧帧，后续高频触控合批至 CADisplayLink VSync 提交。
    private var needsDragRender = false

    /// 连续翻页时的退场叠页（Apple Books 风格）：
    /// 连滑或连点启动下一页时，上一页不再被 1 帧抹掉或猛抽，而是携带原速度继续优雅滑/卷出屏幕，
    /// 前翻退场页正背面均呈洁净纯纸面，消除多页高速叠字杂乱感。
    private struct RetiringSheet {
        let texture: MTLTexture
        /// 后翻退场时需要保留被盖住的底层旧页纹理（rotate 后原 current 已移到 next）。
        let baseTexture: MTLTexture?
        let mode: TransitionMode
        let forward: Bool
        var progress: Float
        var velocity: Float
        let stiffness: Float
        let anchorY: Float
        var tilt: Float
        var dragConeFactor: Float
        let backBleed: Float
        let frontBlank: Float
    }
    /// 按生成时间排序的多层退场叠页（最多 3 层并发飞行，配合单 Pass 深度分段稳 120fps，
    /// 翻页速度越快、叠在右半屏的洁白纸页越密集，自然还原 Apple Books 快翻大面积留白感）。
    private var retiringSheets: [RetiringSheet] = []
    public nonisolated static let maxRetiringSheets = 3
    /// 默认连点叠页交接视觉分离进度（24%）。
    public nonisolated static let overlapHandoffThreshold: Float = 0.24

    /// 速度自适应交接阈值：连点越快（paceFactor → 0）交接越早（最低 11%），
    /// 新白纸页更早叠加在右侧，视觉上白色覆盖面积随翻页速度自然扩大（对齐 Apple Books）。
    public static func overlapHandoffThreshold(forPaceFactor factor: Double) -> Float {
        let f = min(max(factor, 0), 1)
        return Float(0.11 + 0.13 * f)
    }

    private enum Animation {
        case spring(target: Float, velocity: Float, stiffness: Float, commit: Bool?)
        case timed(elapsed: Double, duration: Double, peakTilt: Float, commitDirection: Bool, handoffThreshold: Float?)
    }
    private var animation: Animation?
    private var lastFrameTime: CFTimeInterval = 0
    private var displayLink: CADisplayLink?
    private var highRefreshEnabledProvider: (() -> Bool)?
    private var highRefreshCancellable: AnyCancellable?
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
        registerLifecycleAndThermalObservers()
    }

    public static func make() -> MetalCurlPager? {
        guard let renderer = CurlMetalRenderer.make() else { return nil }
        return MetalCurlPager(renderer: renderer)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        displayLink?.invalidate()
    }

    private func registerLifecycleAndThermalObservers() {
        let nc = NotificationCenter.default
        // CR-326：只在真正进入后台时停帧并排空 GPU，不再因通知中心/控制中心下拉（willResignActive）阻塞主线程。
        nc.addObserver(
            self,
            selector: #selector(handleWillResignActive),
            name: UIApplication.didEnterBackgroundNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleThermalOrPowerChange),
            name: ProcessInfo.thermalStateDidChangeNotification,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleThermalOrPowerChange),
            name: .NSProcessInfoPowerStateDidChange,
            object: nil
        )
        nc.addObserver(
            self,
            selector: #selector(handleThermalOrPowerChange),
            name: UserDefaults.didChangeNotification,
            object: nil
        )
    }

    @objc private func handleWillResignActive() {
        stopDisplayLink()
        renderer.executionGuard.enterBackground()
    }

    @objc private func handleDidBecomeActive() {
        renderer.executionGuard.enterForeground()
        // CR-326：为退后台期间创建的降级纹理补生成 Mipmap，再恢复渲染。
        _ = renderer.executionGuard.generatePendingMipmaps()
        updateQualityProfile()
        if dragLocked || animation != nil || !retiringSheets.isEmpty {
            startDisplayLink()
        } else if !metalView.isHidden {
            render()
        }
    }

    @objc private func handleThermalOrPowerChange() {
        if Thread.isMainThread {
            updateQualityProfile()
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.updateQualityProfile()
            }
        }
    }

    /// 订阅全局高刷开关状态（CR-223）：开关切换时立即重算画质档位并与 CADisplayLink 帧率同步。
    public func bindHighRefresh(_ manager: HighRefreshManager?) {
        highRefreshCancellable = nil
        guard let manager else {
            highRefreshEnabledProvider = nil
            updateQualityProfile()
            return
        }
        highRefreshEnabledProvider = { [weak manager] in
            manager?.isEnabled ?? CurlQualityProfile.isHighRefreshEnabledInDefaults
        }
        highRefreshCancellable = manager.$isEnabled
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateQualityProfile()
            }
        updateQualityProfile()
    }

    private func updateQualityProfile() {
        let profile = CurlQualityProfile.resolve(
            thermalState: ProcessInfo.processInfo.thermalState,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            highRefreshEnabled: highRefreshEnabledProvider?() ?? CurlQualityProfile.isHighRefreshEnabledInDefaults,
            supportsSampleCount: { [weak self] in self?.renderer.supportsSampleCount($0) ?? ($0 == 1) }
        )
        guard renderer.qualityProfile != profile else { return }
        renderer.qualityProfile = profile
        if let link = displayLink {
            let maxFPS = Float(profile.preferredFPS)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maxFPS), maximum: maxFPS, preferred: maxFPS)
        }
        let maxRetiring = max(1, profile.maxRetiringSheets)
        if retiringSheets.count > maxRetiring {
            retiringSheets.removeFirst(retiringSheets.count - maxRetiring)
        }
    }

    public func attachGestureHost(_ hostView: UIView?) {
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

    public func setMaskingLiveView(_ masking: Bool) {
        guard isMaskingLiveView != masking else { return }
        isMaskingLiveView = masking
        syncVisibility(renderIfRevealed: true)
    }

    /// 静止阅读（无拖拽、无动画、无退场叠页、非预捕获/提交遮罩）时隐藏 Metal 层透传触摸，
    /// 保留三张 GPU 纹理温热驻留，恢复原生 WKWebView 清晰度、选字/查词与实时排版预览。
    private var shouldShowMetalView: Bool {
        guard currentTexture != nil else { return false }
        return isMaskingLiveView || dragLocked || animation != nil || !retiringSheets.isEmpty || progress > 0.0001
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

    public func setCurrent(view: UIView?) {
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
        if view == nil {
            retiringSheets.removeAll()
        }
        currentView = view
        currentTexture = renderer.makeTexture(from: view)
        progress = 0
        curlTilt = 0
        dragConeFactor = 0
        activeBackBleed = CurlGeometry.standardBackBleed
        activeFrontBlank = 0
        targetFrontBlank = 0
        isRapidPlaceholderTurn = false
        curlForward = nil
        isBoundaryTug = false
        animation = nil
        stopDisplayLinkIfIdle()
        syncVisibility(renderIfRevealed: true)
        CurlLog.log("setCurrent: texture=\(currentTexture != nil) hidden=\(metalView.isHidden)")
    }

    private func applyPendingCurrentIfNeeded() {
        guard hasPendingCurrent else { return }
        let view = pendingCurrentView
        applyCurrent(view: view)
    }

    public func setNext(_ view: UIView?) {
        nextView = view
        nextTexture = restoredTexture(stashedNext, for: view) ?? renderer.makeTexture(from: view)
        stashedNext = nil
        CurlLog.log("setNext: texture=\(nextTexture != nil)")
        // 平铺静止态（progress == 0）只采样 currentTexture，displayLink 运行中下一帧（≤8ms）自动采样新纹理，
        // 避免同帧额外抢占 nextDrawable() 造成 120Hz 掉帧。
        if progress > 0.0001 && displayLink == nil { render() }
    }

    public func setPrevious(_ view: UIView?) {
        previousView = view
        previousTexture = restoredTexture(stashedPrevious, for: view) ?? renderer.makeTexture(from: view)
        stashedPrevious = nil
        CurlLog.log("setPrevious: texture=\(previousTexture != nil)")
        // 后翻占位期间一旦真实上一页纹理热切就位，立刻恢复正面正文展示，落定绝不白页。
        if previousTexture != nil && isRapidPlaceholderTurn && !renderForward {
            activeFrontBlank = 0
            targetFrontBlank = 0
        }
        if progress > 0.0001 && displayLink == nil { render() }
    }

    public func clearNeighbors() {
        nextView = nil
        previousView = nil
        nextTexture = nil
        previousTexture = nil
        stashedNext = nil
        stashedPrevious = nil
        if progress > 0.0001 { render() }
    }

    public func suspendNeighbors(next: Bool = true, previous: Bool = true) -> (next: UIView?, previous: UIView?) {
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
        stopDisplayLinkIfIdle()
        suppressCommit = false
        onTurnInterrupted?()
    }

    public func rotate(forward: Bool) {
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
        // 快翻占位模式下若新目标页纹理尚未热切就位，保留原 currentTexture 兜底，避免 Metal 层骤然变空闪烁。
        if let sourceTexture {
            currentView = sourceView
            currentTexture = sourceTexture
        } else {
            currentView = oldCurrentView
            currentTexture = oldCurrentTexture
        }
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
        dragConeFactor = 0
        activeBackBleed = CurlGeometry.standardBackBleed
        activeFrontBlank = 0
        targetFrontBlank = 0
        isRapidPlaceholderTurn = false
        curlForward = nil
        isBoundaryTug = false
        animation = nil
        stopDisplayLinkIfIdle()
        syncVisibility(renderIfRevealed: true)
    }

    /// 仅当快翻单向捕获产出的目标页快照尚未成为当前页时补写 currentTexture（不打断已启动的下一轮动画）。
    public func applyRapidCurrentIfNeeded(_ view: UIView?) {
        guard let view, currentView !== view else { return }
        if dragLocked || animation != nil {
            pendingCurrentView = view
            hasPendingCurrent = true
            return
        }
        currentView = view
        if let tex = renderer.makeTexture(from: view) {
            currentTexture = tex
            syncVisibility(renderIfRevealed: true)
        }
    }

    // MARK: - 静态工具转发（保持测试与调用点兼容）

    public static func isBlank(_ cgImage: CGImage) -> Bool {
        CurlMetalRenderer.isBlank(cgImage)
    }

    public static func pixelPoint(_ point: CGPoint, bounds: CGSize, drawableSize: SIMD2<Float>) -> SIMD2<Float> {
        CurlGeometry.pixelPoint(point, bounds: bounds, drawableSize: drawableSize)
    }

    public static func normalizedSwipeVelocity(
        _ velocity: CGPoint,
        normal: SIMD2<Float>,
        bounds: CGSize,
        drawableSize: SIMD2<Float>
    ) -> Float {
        CurlGeometry.normalizedSwipeVelocity(velocity, normal: normal, bounds: bounds, drawableSize: drawableSize)
    }

    public static func rgbaComponents(of color: UIColor) -> SIMD4<Float> {
        CurlGeometry.rgbaComponents(of: color)
    }

    public static func curlRadius(progress: Float, width: Float) -> Float {
        CurlGeometry.curlRadius(progress: progress, width: width)
    }

    public static func creaseOrigin(progress: Float, rightSide: Bool, anchorY: Float, size: SIMD2<Float>, radius: Float) -> SIMD2<Float> {
        CurlGeometry.creaseOrigin(progress: progress, rightSide: rightSide, anchorY: anchorY, size: size, radius: radius)
    }

    public static func dragMetrics(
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

    public func canAnimateTurn(forward: Bool) -> Bool {
        currentTexture != nil && targetTexture(forward: forward) != nil
    }

    @discardableResult
    public func animateTurn(
        forward: Bool,
        duration: Double,
        originYRatio: Float? = nil,
        allowRapidPlaceholder: Bool = false
    ) -> Bool {
        // CR-322：没有当前页纹理时绝不盲提交，避免露出空白/错误页。
        guard currentTexture != nil else {
            CurlLog.log("animateTurn: refused without current texture")
            return false
        }
        let canPlaceholder = allowRapidPlaceholder && transitionMode == .curl
        let hasTarget = targetTexture(forward: forward) != nil
        guard (hasTarget || canPlaceholder),
              animation == nil, activeProgrammaticID == nil, progress < 0.001 else {
            CurlLog.log("animateTurn: refused forward=\(forward) target=\(hasTarget) placeholder=\(canPlaceholder) anim=\(animation != nil) prog=\(progress)")
            return false
        }
        if let first = retiringSheets.first, first.forward != forward || first.mode != transitionMode {
            retiringSheets.removeAll()
        }
        let usingPlaceholder = !hasTarget && canPlaceholder
        CurlLog.log("animateTurn: start forward=\(forward) duration=\(duration) rapidPlaceholder=\(usingPlaceholder)")
        programmaticTurnID += 1
        let id = programmaticTurnID
        activeProgrammaticID = id
        suppressCommit = false
        isBoundaryTug = false
        isRapidPlaceholderTurn = usingPlaceholder
        let size = drawableSize
        let yRatio = min(max(originYRatio ?? 0.68, 0.15), 0.85)
        let peakTilt = CurlGeometry.programmaticPeakTilt(originYRatio: yRatio)
        curlAnchorY = size.y * yRatio
        curlForward = forward
        renderForward = forward
        // 起手即带克制自然微倾（避免从死板垂直 0° 起步），并赋予柔和底角微锥展开，与 Apple Books 点击掀角韵律对齐。
        curlTilt = transitionMode == .slide ? 0 : peakTilt * 0.55
        dragConeFactor = transitionMode == .slide ? 0 : 0.25
        // 快速连续点击（节奏加速至 < 0.34s、已有退场叠页在飞或进入快翻纯白占位）关闭纸背透字；
        // 前翻快翻时过渡页正面同步切为洁净纯纸面（仅底层露出目标页正文），对齐 Apple Books 连翻效果；
        // 后翻占位在上一页纹理尚未热切进来前短暂以纯纸面展开，一旦热切完成立刻还原真实正文。
        let isRapidTurn = usingPlaceholder || duration < 0.34 || !retiringSheets.isEmpty
        activeBackBleed = isRapidTurn ? 0 : CurlGeometry.standardBackBleed
        let blankFront: Float = (isRapidTurn && transitionMode == .curl && (forward || usingPlaceholder)) ? 1 : 0
        activeFrontBlank = blankFront
        targetFrontBlank = blankFront
        progress = 0
        animation = .timed(
            elapsed: 0,
            duration: duration,
            peakTilt: peakTilt,
            commitDirection: forward,
            handoffThreshold: nil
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

    public func accelerateActiveTurn(
        targetDuration: Double = 0.18,
        handoffThreshold: Float = MetalCurlPager.overlapHandoffThreshold
    ) {
        guard case .timed(let elapsed, let duration, let peakTilt, let commitDirection, let existingThreshold) = animation else { return }
        let clampedTarget = min(max(targetDuration, 0.12), 0.28)
        let remaining = max(0, duration - elapsed)
        let newDuration: Double
        let newElapsed: Double
        if remaining > clampedTarget + 0.01 {
            // 保持当前归一化进度 t = elapsed / duration 完全不变，只温和缩短剩余时间，
            // 彻底消除重置 t=0 导致的曲线速度突跳与「猛抽」感。
            let t = min(max(elapsed / max(duration, 0.001), 0), 0.99)
            let scale = clampedTarget / max(remaining, 0.001)
            newDuration = max(duration * scale, clampedTarget)
            newElapsed = t * newDuration
        } else {
            newDuration = duration
            newElapsed = elapsed
        }
        // 标记速度自适应交接阈值：连点越快阈值越低，尽快将本页优雅移交至退场叠页队列并在右侧叠上新白纸。
        activeBackBleed = 0
        if commitDirection && transitionMode == .curl {
            targetFrontBlank = 1
        }
        let clampedThreshold = min(max(handoffThreshold, 0.08), 0.45)
        let effectiveThreshold = existingThreshold.map { min($0, clampedThreshold) } ?? clampedThreshold
        animation = .timed(
            elapsed: newElapsed,
            duration: newDuration,
            peakTilt: peakTilt,
            commitDirection: commitDirection,
            handoffThreshold: effectiveThreshold
        )
    }

    private func spawnRetiringSheet(progress: Float, velocity: Float, stiffness: Float, forward: Bool) {
        guard progress > 0.005, progress < 0.992 else { return }
        let texture: MTLTexture?
        let baseTexture: MTLTexture?
        if forward {
            texture = currentTexture
            baseTexture = nil
        } else {
            texture = previousTexture ?? (isRapidPlaceholderTurn ? currentTexture : nil)
            baseTexture = currentTexture
        }
        guard let texture else { return }
        if let first = retiringSheets.first, first.forward != forward || first.mode != transitionMode {
            retiringSheets.removeAll()
        }
        // 卷页退场保持自然从容惯性（不强行猛踹过中线），让 2–3 张纯白纸页在右半屏至中段自然叠飞；
        // 仅在越过 72% 后启用保底巡航速干脆离屏。
        let resolvedVelocity: Float = transitionMode == .curl ? min(max(velocity, 0.90), 1.70) : max(velocity, 1.35)
        let resolvedStiffness: Float = transitionMode == .curl ? min(max(stiffness, 215), 260) : max(stiffness, 360)
        retiringSheets.append(RetiringSheet(
            texture: texture,
            baseTexture: baseTexture,
            mode: transitionMode,
            forward: forward,
            progress: progress,
            velocity: resolvedVelocity,
            stiffness: resolvedStiffness,
            anchorY: curlAnchorY,
            tilt: curlTilt,
            dragConeFactor: dragConeFactor,
            backBleed: 0,
            frontBlank: (transitionMode == .curl && (forward || activeFrontBlank > 0.5)) ? 1 : 0
        ))
        let retiringLimit = min(Self.maxRetiringSheets, max(1, renderer.qualityProfile.maxRetiringSheets))
        if retiringSheets.count > retiringLimit {
            retiringSheets.removeFirst(retiringSheets.count - retiringLimit)
        }
    }

    private func finishProgrammaticTurn(finished: Bool, id: Int, preserveRetiring: Bool = false) {
        guard activeProgrammaticID == id else { return }
        CurlLog.log("finishProgrammatic: finished=\(finished) suppress=\(suppressCommit) overlap=\(preserveRetiring)")
        // 方向取自定时动画自身：动画期间的手指事件会把 curlForward 清空，
        // 用它提交会把「向后翻」变成「向前翻」，收尾那帧也会露出错误的下层页。
        let direction: Bool
        if case .timed(_, _, _, let commitDirection, _) = animation {
            direction = commitDirection
        } else {
            direction = renderForward
        }
        activeProgrammaticID = nil
        animation = nil
        if !preserveRetiring {
            stopDisplayLinkIfIdle(notify: false)
        }
        logAnimationStats(kind: "timed")
        if suppressCommit {
            suppressCommit = false
            retiringSheets.removeAll()
            progress = 0
            curlForward = nil
            isBoundaryTug = false
            stopDisplayLinkIfIdle(notify: false)
            syncVisibility(renderIfRevealed: true)
            notifySettledIfIdle()
            return
        }
        if finished {
            progress = preserveRetiring ? 0 : 1
            curlForward = direction
            renderForward = direction
            let beforeGen = renderGeneration
            onCommitTurn?(direction)
            if !retiringSheets.isEmpty {
                startDisplayLink()
            } else {
                stopDisplayLinkIfIdle(notify: false)
            }
            // 若宿主回调里已调用 rotate() 完成新页绘制，则跳过同帧多余的第二次 nextDrawable 抢占。
            if renderGeneration == beforeGen {
                render()
            }
        } else {
            retiringSheets.removeAll()
            progress = 0
            curlForward = nil
            isBoundaryTug = false
            stopDisplayLinkIfIdle(notify: false)
            syncVisibility(renderIfRevealed: true)
            onTurnInterrupted?()
        }
        // CR-419：等提交、轮转（render）与打断回调全部完成后再通知宿主「已静止」。
        notifySettledIfIdle()
    }

    /// 新手势到来时若上一页正在飞向提交态（target=1），将上一页转入退场叠页继续优雅飞出，
    /// 再立即结算并轮转到下一页，既不闪回/丢页也不再 1 帧瞬移消失；
    /// 若在取消/边界回弹态则平滑终止并应用延迟快照。
    private func settleInFlightSpringForNewGesture() {
        guard case .spring(let target, let velocity, let stiffness, let commit) = animation else { return }
        animation = nil
        if target == 1, let commit {
            spawnRetiringSheet(progress: progress, velocity: velocity, stiffness: stiffness, forward: commit)
            curlTilt = 0
            isBoundaryTug = false
            progress = 0
            renderForward = commit
            curlForward = nil
            hasPendingCurrent = false
            pendingCurrentView = nil
            let beforeGen = renderGeneration
            onCommitTurn?(commit)
            if !retiringSheets.isEmpty {
                startDisplayLink()
            } else {
                stopDisplayLinkIfIdle(notify: false)
            }
            if renderGeneration == beforeGen {
                render()
            }
        } else {
            stopDisplayLinkIfIdle(notify: false)
            curlTilt = 0
            isBoundaryTug = false
            progress = 0
            curlForward = nil
            syncVisibility(renderIfRevealed: true)
            applyPendingCurrentIfNeeded()
        }
        notifySettledIfIdle()
    }

    public func reset() {
        let hadActiveProgrammaticTurn = activeProgrammaticID != nil
        hasPendingCurrent = false
        pendingCurrentView = nil
        retiringSheets.removeAll()
        suppressCommit = activeProgrammaticID != nil
        activeProgrammaticID = nil
        animation = nil
        curlForward = nil
        isBoundaryTug = false
        tugForward = nil
        dragLocked = false
        needsDragRender = false
        progress = 0
        curlTilt = 0
        dragConeFactor = 0
        activeBackBleed = CurlGeometry.standardBackBleed
        activeFrontBlank = 0
        targetFrontBlank = 0
        isRapidPlaceholderTurn = false
        stopDisplayLink()
        syncVisibility(renderIfRevealed: true)
        // reset 会直接清掉在飞程序化翻页的 activeProgrammaticID 与 animation；
        // 若此时不回调 onTurnInterrupted，等待翻页结果的 continuation 将永远不会恢复。
        if hadActiveProgrammaticTurn {
            onTurnInterrupted?()
        }
    }

    /// CR-324：动画或拖拽进行中热切换过渡模式时，先走配对的中断回调并复位，再切换渲染，
    /// 避免旧进度曲线/槽位残留导致画面跳变或 continuation 悬挂。
    private func retireForModeTransition() {
        if let id = activeProgrammaticID {
            finishProgrammaticTurn(finished: false, id: id)
        } else if animation != nil || dragLocked || isBoundaryTug {
            animation = nil
            dragLocked = false
            isBoundaryTug = false
            tugForward = nil
            curlForward = nil
            progress = 0
            curlTilt = 0
            dragConeFactor = 0
            activeFrontBlank = 0
            targetFrontBlank = 0
            isRapidPlaceholderTurn = false
            pendingCurrentView = nil
            hasPendingCurrent = false
            stopDisplayLinkIfIdle()
            syncVisibility(renderIfRevealed: true)
            onTurnInterrupted?()
        }
        retiringSheets.removeAll()
        stopDisplayLinkIfIdle()
        render()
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
            // CR-322：当前页纹理缺失时不做盲拖拽/盲提交。
            guard currentTexture != nil else {
                curlForward = nil
                isBoundaryTug = false
                tugForward = nil
                dragLocked = false
                progress = 0
                curlTilt = 0
                return
            }
            settleInFlightSpringForNewGesture()
            // 方向等位移过阈值再锁定：.began 时的 velocity 常接近 0，
            // 慢拖会把「向后翻」判成「向前翻」，折痕出现在错误一侧并按错方向提交。
            curlForward = nil
            isBoundaryTug = false
            tugForward = nil
            dragLocked = false
            dragStartPoint = location
            curlAnchorY = min(max(location.y, size.y * 0.10), size.y * 0.90)
            curlTilt = 0
            dragConeFactor = 1
            activeBackBleed = !retiringSheets.isEmpty ? 0 : CurlGeometry.standardBackBleed
            activeFrontBlank = 0
            targetFrontBlank = 0
            isRapidPlaceholderTurn = false
            progress = 0
            lastFrameTime = CACurrentMediaTime()
        case .changed:
            // 程序化卷页播放期间忽略早先手势的后续事件：既不能覆盖定时动画，
            // 也不能清空 curlForward——render 靠它选下层页，清空会露出错误的一页。
            if case .timed = animation {
                dragLocked = false
                return
            }
            guard currentTexture != nil else {
                curlForward = nil
                isBoundaryTug = false
                tugForward = nil
                dragLocked = false
                progress = 0
                curlTilt = 0
                stopDisplayLinkIfIdle()
                syncVisibility(renderIfRevealed: true)
                return
            }
            let wasMetalHidden = metalView.isHidden
            if !dragLocked {
                let translation = recognizer.translation(in: metalView)
                guard abs(translation.x) > 6 || abs(translation.y) > 6 else { return }
                dragLocked = true
                // 以位移方向为准；纯纵向起手时退化到速度方向。
                let velocity = recognizer.velocity(in: metalView)
                let towardLeft = abs(translation.x) >= abs(translation.y) ? translation.x < 0 : velocity.x < 0
                let forward = towardLeft ? !isRTL : isRTL
                dragStartPoint = location
                curlAnchorY = min(max(location.y, size.y * 0.10), size.y * 0.90)
                renderForward = forward
                if targetTexture(forward: forward) != nil {
                    curlForward = forward
                    isBoundaryTug = false
                    tugForward = nil
                    if let first = retiringSheets.first, first.forward != forward {
                        retiringSheets.removeAll()
                    }
                } else {
                    curlForward = nil
                    // 后台提交/预捕获遮罩进行中时邻页纹理只是暂时在途，并非真正到达书首/书尾边界：
                    // 不做 6% 橡皮筋微掀，避免松手走兜底翻页前把页面从 6% 硬拉回 0 产生「被拉回一下」的卡顿感。
                    isBoundaryTug = !isMaskingLiveView
                    tugForward = forward
                    if isBoundaryTug && Self.isHapticsEnabled { boundaryHaptic.prepare() }
                }
                syncVisibility(renderIfRevealed: false)
            }
            if curlForward == nil {
                // 拖拽途中若目标侧纹理刚好捕获就绪，立刻无缝接管为跟手拖拽，不再等松手兜底。
                let translation = recognizer.translation(in: metalView)
                let towardLeft = translation.x < 0
                let dragForward = towardLeft ? !isRTL : isRTL
                if targetTexture(forward: dragForward) != nil {
                    curlForward = dragForward
                    isBoundaryTug = false
                    tugForward = nil
                    renderForward = dragForward
                    if let first = retiringSheets.first, first.forward != dragForward {
                        retiringSheets.removeAll()
                    }
                    dragStartPoint = location
                    curlAnchorY = min(max(location.y, size.y * 0.10), size.y * 0.90)
                } else if let locked = tugForward {
                    // CR-323：边界橡皮筋期间锁定初始方向，越界拉扯位移变号不再反复改写折痕朝向。
                    renderForward = locked
                }
            }
            if let forward = curlForward {
                renderForward = forward
                isBoundaryTug = false
                // 折痕锚点平滑跟随指尖纵向位置（带边界钳位），使斜向抓角时纸角严丝合缝粘指。
                let clampedY = min(max(location.y, size.y * 0.10), size.y * 0.90)
                curlAnchorY += (clampedY - curlAnchorY) * 0.35
                updateDragGeometry(finger: location, forward: forward)
                // 起拖首次掀开 Metal 层时立即同步画第 0 帧，杜绝等待下一 VSync 期间闪出上一页残留画面；
                // 后续 240Hz 高频触摸事件统一合批至 CADisplayLink VSync 提交，避免同帧重复抢占 Drawable。
                if wasMetalHidden || displayLink == nil {
                    needsDragRender = false
                    render()
                    startDisplayLink()
                } else {
                    needsDragRender = true
                }
            } else if !isMaskingLiveView {
                isBoundaryTug = true
                updateDragGeometry(finger: location, forward: renderForward)
                progress = min(progress, 0.06)
                if wasMetalHidden || displayLink == nil {
                    needsDragRender = false
                    render()
                    startDisplayLink()
                } else {
                    needsDragRender = true
                }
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
            // CR-322：无当前页纹理时不触发任何提交/兜底翻页回调。
            guard currentTexture != nil else {
                dragLocked = false
                curlForward = nil
                isBoundaryTug = false
                tugForward = nil
                progress = 0
                curlTilt = 0
                stopDisplayLinkIfIdle()
                syncVisibility(renderIfRevealed: true)
                applyPendingCurrentIfNeeded()
                if !isAnimatingOrDragging { onAnimationSettled?() }
                return
            }
            tugForward = nil
            let translation = recognizer.translation(in: metalView)
            let velocity = recognizer.velocity(in: metalView)
            guard let forward = curlForward else {
                dragLocked = false
                if abs(translation.x) > 36 || abs(velocity.x) > 300 {
                    progress = 0
                    curlTilt = 0
                    isBoundaryTug = false
                    stopDisplayLinkIfIdle()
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
                    stopDisplayLinkIfIdle()
                    syncVisibility(renderIfRevealed: true)
                    applyPendingCurrentIfNeeded()
                    if !isAnimatingOrDragging {
                        onAnimationSettled?()
                    }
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
            // 弹簧刚度随甩手速度无级增强：轻拉舒展流畅（~300），快甩干脆利落（最高 540）。
            let adaptiveStiffness = Self.springStiffness(forVelocity: vx)
            // 快速甩页（高速 flick）或连续翻页期间关闭纸背透字，慢拖单页保留细腻透墨。
            if complete && (abs(vx) > 1.8 || !retiringSheets.isEmpty) {
                activeBackBleed = 0
            }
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

    public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === panGesture, let touched = touch.view else { return true }
        // 放行原生文本选区手柄与控件，避免空闲透传下拖拽选字蓝点被卷页手势抢走。
        if touched is UIControl { return false }
        let name = String(describing: type(of: touched))
        if name.contains("Selection") || name.contains("Grabber") || name.contains("RangeView") {
            return false
        }
        return true
    }

    public func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        if case .timed = animation { return false }
        guard currentTexture != nil else { return false }
        if let canBeginDrag, !canBeginDrag() { return false }
        // CR-325：放大态让位给内部滚动视图/漫画缩放平移。
        if let host = pan.view, Self.containsZoomedScrollView(host) { return false }
        let velocity = pan.velocity(in: pan.view ?? metalView)
        return abs(velocity.x) > abs(velocity.y)
    }

    private static func containsZoomedScrollView(_ view: UIView) -> Bool {
        if let scroll = view as? UIScrollView, scroll.zoomScale > 1.01 { return true }
        return view.subviews.contains { containsZoomedScrollView($0) }
    }

    public func gestureRecognizer(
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

    public func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // 避免与系统边缘侧滑返回及 WKWebView 内部选字/长按手势冲突；
        // 仅允许与同一宿主容器上的 NavigatorHostController 工具栏收起手势并发。
        if otherGestureRecognizer is UIScreenEdgePanGestureRecognizer {
            return false
        }
        if otherGestureRecognizer is UIPinchGestureRecognizer {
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
        guard displayLink == nil, !renderer.executionGuard.isBackgrounded else { return }
        lastFrameTime = 0
        let link = CADisplayLink(target: DisplayLinkProxy(owner: self), selector: #selector(DisplayLinkProxy.step(_:)))
        let maxFPS = Float(renderer.qualityProfile.preferredFPS)
        link.preferredFrameRateRange = CAFrameRateRange(minimum: min(60, maxFPS), maximum: maxFPS, preferred: maxFPS)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        lastFrameTime = 0
        needsDragRender = false
    }

    private func stopDisplayLinkIfIdle(notify: Bool = true) {
        guard animation == nil, retiringSheets.isEmpty, !dragLocked else { return }
        let wasRunning = displayLink != nil
        stopDisplayLink()
        if wasRunning && notify {
            onAnimationSettled?()
        }
    }

    /// CR-419：仅在动画、提交渲染与退场叠页都结束后发出一次静止回调。
    private func notifySettledIfIdle() {
        guard animation == nil, retiringSheets.isEmpty, !dragLocked, displayLink == nil else { return }
        onAnimationSettled?()
    }

    /// 优雅从容的手势提交弹簧刚度（委托至纯值类型 `CurlPhysicsMath`）。
    public static func springStiffness(forVelocity vx: Float) -> Float {
        CurlPhysicsMath.springStiffness(forVelocity: vx)
    }

    /// 弹簧阻尼系数（委托至纯值类型 `CurlPhysicsMath`）。
    public static func springDamping(stiffness: Float, target: Float) -> Float {
        CurlPhysicsMath.springDamping(stiffness: stiffness, target: target)
    }

    private func timedCurve(_ t: Float) -> Float {
        transitionMode == .slide ? CurlGeometry.slideEase(t) : CurlGeometry.programmaticEase(t)
    }

    private func timedVelocity(at t: Float, duration: Double) -> Float {
        let eps: Float = 0.01
        let lo = max(t - eps, 0)
        let hi = min(t + eps, 1)
        let span = max(hi - lo, 0.001)
        let dp = (timedCurve(hi) - timedCurve(lo)) / span
        return dp / Float(max(duration, 0.05))
    }

    private func advanceRetiringSheets(dt: Float) {
        guard !retiringSheets.isEmpty else { return }
        var remaining: [RetiringSheet] = []
        remaining.reserveCapacity(retiringSheets.count)
        for var sheet in retiringSheets {
            var physics = CurlRetiringPhysicsState(
                progress: sheet.progress,
                velocity: sheet.velocity,
                stiffness: sheet.stiffness,
                tilt: sheet.tilt,
                dragConeFactor: sheet.dragConeFactor,
                isCurlMode: sheet.mode == .curl
            )
            let stillInFlight = physics.step(dt: dt)
            sheet.progress = physics.progress
            sheet.velocity = physics.velocity
            sheet.tilt = physics.tilt
            sheet.dragConeFactor = physics.dragConeFactor
            if stillInFlight {
                remaining.append(sheet)
            }
        }
        retiringSheets = remaining
    }

    private func advanceSpring(
        dt: Float,
        target: Float,
        velocity initialVelocity: Float,
        stiffness: Float,
        commit: Bool?
    ) -> Bool {
        var physics = CurlSpringPhysicsState(
            progress: progress,
            velocity: initialVelocity,
            tilt: curlTilt,
            dragConeFactor: dragConeFactor,
            target: target,
            stiffness: stiffness
        )
        let reachedTarget = physics.step(dt: dt)
        progress = physics.progress
        curlTilt = physics.tilt
        dragConeFactor = physics.dragConeFactor
        if reachedTarget {
            self.animation = nil
            stopDisplayLinkIfIdle(notify: false)
            logAnimationStats(kind: "spring")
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
            notifySettledIfIdle()
            return true
        }
        self.animation = .spring(target: target, velocity: physics.velocity, stiffness: stiffness, commit: commit)
        return false
    }

    private func advanceTimed(
        dt: Float,
        elapsed previousElapsed: Double,
        duration: Double,
        peakTilt: Float,
        commitDirection: Bool,
        handoffThreshold: Float?
    ) -> Bool {
        let elapsed = previousElapsed + Double(dt)
        let t = Float(min(max(elapsed / max(duration, 0.001), 0), 1))
        progress = timedCurve(t)
        // 连点中途切入快翻纯白过渡页时 80ms 平滑淡白，零突兀跳变。
        if activeFrontBlank < targetFrontBlank {
            activeFrontBlank = min(targetFrontBlank, activeFrontBlank + dt * 12.5)
        }
        // 卷页模式全程保持柔和自然的微斜纸脊（不再从 0° 起步又迅速归 0° 变硬直竖条）；推叠滑动保持纯水平。
        curlTilt = transitionMode == .slide ? 0 : (0.55 + 0.45 * sin(progress * .pi)) * peakTilt

        // 速度自适应叠页交接：一旦当前页拉开至 handoffThreshold（中速 24% → 极速 11%），
        // 平滑移交至退场叠页队列从容飞出，立即释放下一张白纸在右侧叠加起飞。
        if let threshold = handoffThreshold, progress >= threshold, t < 0.96, let id = activeProgrammaticID {
            let velocity = timedVelocity(at: t, duration: duration)
            spawnRetiringSheet(
                progress: progress,
                velocity: velocity,
                stiffness: 280,
                forward: commitDirection
            )
            finishProgrammaticTurn(finished: true, id: id, preserveRetiring: true)
            return true
        }

        if t >= 1 {
            if let id = activeProgrammaticID {
                finishProgrammaticTurn(finished: true, id: id)
            } else {
                self.animation = nil
                stopDisplayLinkIfIdle(notify: false)
                logAnimationStats(kind: "timed")
                curlForward = nil
                let beforeGen = renderGeneration
                onCommitTurn?(commitDirection)
                if renderGeneration == beforeGen {
                    render()
                }
            }
            notifySettledIfIdle()
            return true
        }

        self.animation = .timed(
            elapsed: elapsed,
            duration: duration,
            peakTilt: peakTilt,
            commitDirection: commitDirection,
            handoffThreshold: handoffThreshold
        )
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

        if !retiringSheets.isEmpty {
            advanceRetiringSheets(dt: dt)
        }
        if let animation {
            switch animation {
            case .spring(let target, let velocity, let stiffness, let commit):
                if advanceSpring(dt: dt, target: target, velocity: velocity, stiffness: stiffness, commit: commit) {
                    return
                }
            case .timed(let elapsed, let duration, let peakTilt, let commitDirection, let handoffThreshold):
                if advanceTimed(
                    dt: dt,
                    elapsed: elapsed,
                    duration: duration,
                    peakTilt: peakTilt,
                    commitDirection: commitDirection,
                    handoffThreshold: handoffThreshold
                ) {
                    return
                }
            }
        } else if dragLocked {
            // 拖拽期按 VSync 合批提交：仅当有新触摸位移或仍有退场叠页在飞时才提交一帧，彻底杜绝触控抢占 Drawable。
            guard needsDragRender || !retiringSheets.isEmpty else { return }
            needsDragRender = false
            render()
            return
        } else if retiringSheets.isEmpty {
            stopDisplayLinkIfIdle()
            syncVisibility(renderIfRevealed: true)
            return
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
            underlying = nextTexture ?? (isRapidPlaceholderTurn ? currentTexture : nil)
            meshProgress = clampedProgress
            rightSide = !isRTL
        } else if let previousTexture {
            // 实体书脊后翻：上一页从书脊侧展开盖在当前页上
            curling = previousTexture
            underlying = currentTexture
            meshProgress = CurlGeometry.sheetProgress(userProgress: clampedProgress, forward: false, isBoundaryTug: false)
            rightSide = !isRTL
        } else if isRapidPlaceholderTurn {
            // 快速连续后翻跨章且上一页纹理在途：先以洁净纯纸从书脊展开，单向快照就位即热切为真实上一页正文。
            curling = currentTexture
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
        let frontBlank: Float = !boundaryTug ? activeFrontBlank : 0
        let cone = CurlGeometry.coneGeometry(
            origin: origin,
            normal: n,
            anchorY: anchorY,
            tilt: tilt,
            radius: radius,
            size: size,
            lift: lift,
            dragConeFactor: boundaryTug ? 0 : dragConeFactor
        )
        let paperColor = frontBlank > 0.001 ? (themePaperColor ?? canvasColor) : canvasColor
        let uniforms = CurlUniforms(
            viewport: size,
            progress: meshProgress,
            radius: radius,
            origin: origin,
            nDir: n,
            paper: CurlGeometry.rgbaComponents(of: paperColor),
            lift: lift,
            isUnderlying: 0,
            taper: frontBlank,
            mode: 0,
            apex: cone.apex,
            sinTheta: cone.sinTheta,
            backBleed: activeBackBleed
        )
        return (uniforms, curling, underlying)
    }

    private func resolvedSlideCornerRadius(for size: SIMD2<Float>) -> Float {
        #if DEBUG
        if let override = debugSlideCornerRadiusOverride {
            return override
        }
        #endif
        let window = metalView.window ?? gestureHostView?.window
        let insets = window?.safeAreaInsets ?? .zero
        let hasRoundedBezel = max(insets.bottom, max(insets.left, insets.right)) > 0
        let scale = Float(window?.screen.scale ?? UIScreen.main.scale)
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        return CurlGeometry.slideCornerRadius(
            size: size,
            scale: scale,
            hasRoundedBezel: hasRoundedBezel,
            isPad: isPad
        )
    }

    /// 解析 Apple Books 书页纸叠滑动模式的顶层与底层页（页码小在上、页码大在下）：
    /// - 前翻：上层为当前页带屏幕圆角向左划走（deckProgress 0→1），底层下一页带环绕圆角投影与微视差浮现提亮；
    /// - 后翻：上层为上一页带屏幕圆角从左侧拉回盖住当前页（deckProgress 1→0），底层当前页柔和退让变暗。
    private func resolveSlideDeckLayers(
        size: SIMD2<Float>,
        clampedProgress: Float,
        forward: Bool,
        boundaryTug: Bool,
        currentTexture: MTLTexture
    ) -> (uniforms: CurlUniforms, curling: MTLTexture, underlying: MTLTexture?) {
        let paper = CurlGeometry.rgbaComponents(of: canvasColor)
        let deckSign: Float = isRTL ? -1 : 1
        let cornerR = resolvedSlideCornerRadius(for: size)

        if clampedProgress <= 0.0001 {
            let uniforms = CurlUniforms(
                viewport: size,
                progress: 0,
                radius: 0,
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
                radius: 0,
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
                radius: cornerR,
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
                radius: cornerR,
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
            radius: 0,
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

    private func makeRetiringUniforms(size: SIMD2<Float>, sheet: RetiringSheet) -> CurlUniforms {
        let clamped = min(max(sheet.progress, 0), 1)
        let paper = CurlGeometry.rgbaComponents(of: canvasColor)
        if sheet.mode == .slide {
            let deckSign: Float = isRTL ? -1 : 1
            let deckProgress = CurlGeometry.slideDeckProgress(userProgress: clamped, forward: sheet.forward, isBoundaryTug: false)
            let lift = CurlGeometry.slideShadowLift(deckProgress: deckProgress)
            let cornerR = resolvedSlideCornerRadius(for: size)
            return CurlUniforms(
                viewport: size,
                progress: deckProgress,
                radius: cornerR,
                origin: .zero,
                nDir: SIMD2(deckSign, 0),
                paper: paper,
                lift: lift,
                isUnderlying: 0,
                taper: 0,
                mode: 1
            )
        }
        let meshProgress = CurlGeometry.sheetProgress(userProgress: clamped, forward: sheet.forward, isBoundaryTug: false)
        let rightSide = !isRTL
        let anchorY = sheet.anchorY > 1 ? sheet.anchorY : size.y * 0.5
        let radius = CurlGeometry.curlRadius(progress: meshProgress, width: size.x)
        let origin = CurlGeometry.creaseOrigin(progress: meshProgress, rightSide: rightSide, anchorY: anchorY, size: size, radius: radius)
        let n = CurlGeometry.creaseNormal(rightSide: rightSide, tilt: sheet.tilt)
        let lift = CurlGeometry.shadowLift(meshProgress: meshProgress)
        let cone = CurlGeometry.coneGeometry(
            origin: origin,
            normal: n,
            anchorY: anchorY,
            tilt: sheet.tilt,
            radius: radius,
            size: size,
            lift: lift,
            dragConeFactor: sheet.dragConeFactor
        )
        let retiringPaper = sheet.frontBlank > 0.001 ? CurlGeometry.rgbaComponents(of: themePaperColor ?? canvasColor) : paper
        return CurlUniforms(
            viewport: size,
            progress: meshProgress,
            radius: radius,
            origin: origin,
            nDir: n,
            paper: retiringPaper,
            lift: lift,
            isUnderlying: 0,
            taper: sheet.frontBlank,
            mode: 0,
            apex: cone.apex,
            sinTheta: cone.sinTheta,
            backBleed: sheet.backBleed
        )
    }

    private func resolveFrameDraws(size: SIMD2<Float>) -> (underlying: CurlSheetDraw?, sheets: [CurlSheetDraw])? {
        guard let currentTexture else { return nil }
        let anchorY = curlAnchorY > 1 ? curlAnchorY : size.y * 0.5
        let activeProgress = min(max(progress, 0), 1)

        // 情况 1：仅有多层退场叠页在飞，当前新页尚未开始移动（连滑起手瞬间或连点等待邻页就绪）
        if !retiringSheets.isEmpty, activeProgress <= 0.0001 {
            let first = retiringSheets[0]
            let draws = retiringSheets.map { sheet in
                CurlSheetDraw(uniforms: makeRetiringUniforms(size: size, sheet: sheet), texture: sheet.texture)
            }
            if first.forward {
                // 前翻：底层为最新当前页，上面按从下到上（最新退场页 → 最老退场页）叠加
                let baseUniforms = draws.last!.uniforms
                return (
                    underlying: CurlSheetDraw(uniforms: baseUniforms, texture: currentTexture),
                    sheets: Array(draws.reversed())
                )
            } else {
                let baseTex = first.baseTexture ?? currentTexture
                return (
                    underlying: CurlSheetDraw(uniforms: draws[0].uniforms, texture: baseTex),
                    sheets: draws
                )
            }
        }

        guard let active = resolveRenderLayers(
            size: size,
            userProgress: activeProgress,
            forward: renderForward,
            anchorY: anchorY,
            tilt: curlTilt,
            boundaryTug: isBoundaryTug
        ) else { return nil }

        let activeUnderlying: CurlSheetDraw? = active.underlying.map {
            CurlSheetDraw(uniforms: active.uniforms, texture: $0)
        }
        let activeSheet = CurlSheetDraw(uniforms: active.uniforms, texture: active.curling)

        // 情况 2：同方向多层叠页并发运动（Apple Books 风格多白纸叠飞，最多 3 层退场 + 1 层活动）
        if let first = retiringSheets.first,
           !isBoundaryTug,
           first.forward == renderForward,
           first.mode == transitionMode,
           activeProgress > 0.0001 {
            let retiringDraws = retiringSheets.map { sheet in
                CurlSheetDraw(uniforms: makeRetiringUniforms(size: size, sheet: sheet), texture: sheet.texture)
            }
            if first.forward {
                // 前翻叠页（从下到上）：底层目标页 → 活动页 → 最新退场页 → … → 最老退场页（最顶层）
                return (underlying: activeUnderlying, sheets: [activeSheet] + retiringDraws.reversed())
            } else {
                // 后翻叠页（从下到上）：底层旧页 → 最老退场页 → … → 最新退场页 → 活动拉回页（最顶层）
                let baseTex = first.baseTexture ?? active.underlying
                let baseDraw = baseTex.map { CurlSheetDraw(uniforms: retiringDraws[0].uniforms, texture: $0) }
                return (underlying: baseDraw, sheets: retiringDraws + [activeSheet])
            }
        }

        // 情况 3：常规单页渲染
        return (underlying: activeUnderlying, sheets: [activeSheet])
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
        guard let draws = resolveFrameDraws(size: size) else { block = "no render layers"; return }
        block = renderer.render(
            to: metalView,
            viewportSize: size,
            underlying: draws.underlying,
            sheets: draws.sheets,
            clearColor: canvasColor
        )
        if block == nil {
            renderGeneration &+= 1
        }
    }

    // MARK: - 测试钩子

    #if DEBUG
    public var debugSlideCornerRadiusOverride: Float?
    /// 离屏渲染单帧卷页画面（固定 400×800），供 CI 单测断言与截图导出。
    public func debugRenderFrame(
        progress: Float,
        forward: Bool = true,
        anchorYRatio: Float = 0.5,
        tilt: Float = 0,
        dragConeFactor: Float = 0,
        backBleed: Float = CurlGeometry.standardBackBleed,
        frontBlank: Float = 0
    ) -> UIImage? {
        let width = 400, height = 800
        let size = SIMD2(Float(width), Float(height))
        let prevCone = self.dragConeFactor
        let prevBleed = self.activeBackBleed
        let prevFrontBlank = self.activeFrontBlank
        self.dragConeFactor = dragConeFactor
        self.activeBackBleed = backBleed
        self.activeFrontBlank = frontBlank
        defer {
            self.dragConeFactor = prevCone
            self.activeBackBleed = prevBleed
            self.activeFrontBlank = prevFrontBlank
        }
        guard let layers = resolveRenderLayers(
            size: size,
            userProgress: progress,
            forward: forward,
            anchorY: size.y * anchorYRatio,
            tilt: tilt,
            boundaryTug: false
        ) else { return nil }
        let underlying = layers.underlying.map { CurlSheetDraw(uniforms: layers.uniforms, texture: $0) }
        let sheet = CurlSheetDraw(uniforms: layers.uniforms, texture: layers.curling)
        return renderer.renderOffscreen(
            width: width,
            height: height,
            underlying: underlying,
            sheets: [sheet],
            clearColor: canvasColor
        )
    }

    /// 离屏渲染当前实时状态（包含双页退场叠层），用于 CI 单测验证叠页合成。
    public func debugRenderCurrentFrame() -> UIImage? {
        let width = 400, height = 800
        let size = SIMD2(Float(width), Float(height))
        guard let draws = resolveFrameDraws(size: size) else { return nil }
        return renderer.renderOffscreen(
            width: width,
            height: height,
            underlying: draws.underlying,
            sheets: draws.sheets,
            clearColor: canvasColor
        )
    }

    public func debugSimulateDragStart(forward: Bool) {
        dragLocked = true
        curlForward = forward
        renderForward = forward
        progress = 0.25
        syncVisibility(renderIfRevealed: false)
    }

    public func debugSimulateDragCancel() {
        dragLocked = false
        animation = .spring(target: 0, velocity: 0, stiffness: 220, commit: nil)
        syncVisibility(renderIfRevealed: false)
    }

    public func debugSimulateCommittingSpring(forward: Bool, progress: Float = 0.6, vx: Float = 1.2) {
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
    public func debugStepSpring(dt: Float = 1.0 / 120.0) -> Bool {
        if !retiringSheets.isEmpty {
            advanceRetiringSheets(dt: dt)
        }
        guard case .spring(let target, let velocity, let stiffness, let commit) = animation else { return true }
        return advanceSpring(dt: dt, target: target, velocity: velocity, stiffness: stiffness, commit: commit)
    }

    /// 按固定步长推进当前定时翻页动画，返回是否在本次步进中交接或落定。
    @discardableResult
    public func debugStepTimed(dt: Float = 1.0 / 120.0) -> Bool {
        if !retiringSheets.isEmpty {
            advanceRetiringSheets(dt: dt)
        }
        guard case .timed(let elapsed, let duration, let peakTilt, let commitDirection, let handoffThreshold) = animation else {
            return true
        }
        return advanceTimed(
            dt: dt,
            elapsed: elapsed,
            duration: duration,
            peakTilt: peakTilt,
            commitDirection: commitDirection,
            handoffThreshold: handoffThreshold
        )
    }

    public func debugStepRetiring(dt: Float = 1.0 / 120.0) {
        advanceRetiringSheets(dt: dt)
        if animation == nil && retiringSheets.isEmpty {
            stopDisplayLinkIfIdle()
            syncVisibility(renderIfRevealed: true)
        }
    }

    public func debugInterruptSpringWithNewDrag() {
        settleInFlightSpringForNewGesture()
    }

    public var debugCurlForward: Bool? { curlForward }
    public var debugProgress: Float { progress }
    public var debugCurlTilt: Float { curlTilt }
    public var debugIsBoundaryTug: Bool { isBoundaryTug }
    public var debugHasRetiringSheet: Bool { !retiringSheets.isEmpty }
    public var debugRetiringSheetCount: Int { retiringSheets.count }
    public var debugRetiringProgress: Float? { retiringSheets.last?.progress }
    public var debugRetiringTilt: Float? { retiringSheets.last?.tilt }
    public var debugActiveBackBleed: Float { activeBackBleed }
    public var debugActiveFrontBlank: Float { activeFrontBlank }
    public var debugTargetFrontBlank: Float { targetFrontBlank }
    public var debugRetiringBackBleed: Float? { retiringSheets.last?.backBleed }
    public var debugRetiringFrontBlank: Float? { retiringSheets.last?.frontBlank }
    public var debugHasPendingCurrent: Bool { hasPendingCurrent }
    public var debugAnchorY: Float { curlAnchorY }
    public var debugIsMetalHidden: Bool { metalView.isHidden }
    public var debugPanGesture: UIPanGestureRecognizer { panGesture }
    public var debugTimedRemainingDuration: Double? {
        guard case .timed(let elapsed, let duration, _, _, _) = animation else { return nil }
        return max(0, duration - elapsed)
    }
    public var debugQualityProfile: CurlQualityProfile { renderer.qualityProfile }
    public var debugIsBackgrounded: Bool { renderer.executionGuard.isBackgrounded }
    public var debugPendingMipmapCount: Int { renderer.executionGuard.pendingMipmapCount }
    public func debugSimulateBackground(_ backgrounded: Bool) {
        if backgrounded {
            handleWillResignActive()
        } else {
            handleDidBecomeActive()
        }
    }
    public func debugTryRenderInCurrentState() -> String? {
        guard let draws = resolveFrameDraws(size: SIMD2(400, 800)) else { return "no render layers" }
        return renderer.render(
            to: metalView,
            viewportSize: SIMD2(400, 800),
            underlying: draws.underlying,
            sheets: draws.sheets,
            clearColor: canvasColor
        )
    }
    #endif
}
