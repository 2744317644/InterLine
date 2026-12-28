import UIKit
import Metal
import QuartzCore
import simd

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
    @discardableResult func animateTurn(forward: Bool, duration: Double) -> Bool
    /// 连点翻页到来时压缩当前在飞的程序化卷页动画剩余时长，避免松手后动画拖尾。
    func accelerateActiveTurn()
    func reset()
}

extension CurlPaging {
    /// existential（any CurlPaging）上关联类型不可见，挂载宿主时用擦除后的控制器。
    var hostController: UIViewController { controller }
    func accelerateActiveTurn() {}
}

/// 自研 Metal 卷页渲染器：页角锥形卷曲——折痕过手指且垂直于拖拽方向，
/// 被捏起的页角精确跟随手指；卷起部分背面为空白纸 + 动态光影与折痕软阴影。
/// 松手按位置/速度决定甩页或弹簧回弹；程序化翻页沿弧线轨迹播放定时动画。
@MainActor
final class MetalCurlPager: NSObject, CurlPaging, UIGestureRecognizerDelegate {
    let controller: UIViewController
    var onCommitTurn: ((Bool) -> Void)?
    var onTurnInterrupted: (() -> Void)?
    var onTap: ((CGPoint) -> Void)?
    var onFallbackSwipe: ((Bool) -> Void)?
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

    private let metalView: CurlMetalView
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let flatDepthState: MTLDepthStencilState
    private let vertexBuffer: MTLBuffer
    private let indexBuffer: MTLBuffer
    private let indexCount: Int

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

    /// 0 = 平铺，1 = 完全翻过（卷筒彻底移出对侧边缘）。
    private var progress: Float = 0
    /// 手势锁定时记录的起手像素点、折痕纵向锚点与折痕倾角（弧度，钳制在 ±22° 内）。
    private var dragStartPoint = SIMD2<Float>(0, 0)
    private var curlAnchorY: Float = 0
    private var curlTilt: Float = 0
    private var curlForward: Bool?
    /// 渲染用的翻页方向：几何与下层页纹理共用，避免 curlForward 为空时两侧各取一个方向。
    private var renderForward = true
    private var dragLocked = false

    private enum Animation {
        case spring(target: Float, velocity: Float, commit: Bool?)
        case timed(from: Float, to: Float, start: CFTimeInterval, duration: CFTimeInterval, commitDirection: Bool)
    }
    private var animation: Animation?
    private var lastFrameTime: CFTimeInterval = 0
    private var displayLink: CADisplayLink?
    private var programmaticTurnID = 0
    private var activeProgrammaticID: Int?
    private var suppressCommit = false
    private var lastRenderBlock: String?
    /// 拖拽或手势回弹期间延迟应用的当前页快照，避免异步捕获把正在拖动的页面打回平铺态。
    private var pendingCurrentView: UIView?
    private var hasPendingCurrent = false

    private struct Uniforms {
        var viewport: SIMD2<Float>
        var progress: Float
        var radius: Float
        var origin: SIMD2<Float>
        var nDir: SIMD2<Float>
        var paper: SIMD4<Float>
    }

    private init(device: MTLDevice,
                 queue: MTLCommandQueue,
                 pipeline: MTLRenderPipelineState,
                 depthState: MTLDepthStencilState,
                 flatDepthState: MTLDepthStencilState,
                 vertexBuffer: MTLBuffer,
                 indexBuffer: MTLBuffer,
                 indexCount: Int) {
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.depthState = depthState
        self.flatDepthState = flatDepthState
        self.vertexBuffer = vertexBuffer
        self.indexBuffer = indexBuffer
        self.indexCount = indexCount
        metalView = CurlMetalView(device: device)
        controller = UIViewController()
        super.init()
        metalView.owner = self
        controller.view = metalView

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        metalView.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        metalView.addGestureRecognizer(pan)
    }

    static func make() -> MetalCurlPager? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }

        // shader 源码内嵌、运行时编译：不依赖构建工具链的 metal 编译器，
        // 编译失败时 init 返回 nil，ViewModel 自动回退系统卷页。
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: Self.shaderSource, options: nil)
        } catch {
            CurlLog.log("metal: shader compile FAILED: \(error)")
            return nil
        }
        CurlLog.log("metal: shader compiled")
        guard let vertexFn = library.makeFunction(name: "curlVertex"),
              let fragmentFn = library.makeFunction(name: "curlFragment") else { return nil }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFn
        descriptor.fragmentFunction = fragmentFn
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        descriptor.depthAttachmentPixelFormat = .depth32Float
        let vertexDescriptor = MTLVertexDescriptor()
        vertexDescriptor.attributes[0].format = .float2
        vertexDescriptor.attributes[0].offset = 0
        vertexDescriptor.attributes[0].bufferIndex = 0
        vertexDescriptor.layouts[0].stride = MemoryLayout<SIMD2<Float>>.stride
        descriptor.vertexDescriptor = vertexDescriptor
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }

        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .lessEqual
        depthDescriptor.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depthDescriptor) else { return nil }

        let flatDepthDescriptor = MTLDepthStencilDescriptor()
        flatDepthDescriptor.depthCompareFunction = .always
        flatDepthDescriptor.isDepthWriteEnabled = false
        guard let flatDepthState = device.makeDepthStencilState(descriptor: flatDepthDescriptor) else { return nil }

        // 网格：96×128 单元。卷筒半径下限是页宽的 5%，直径约跨 10 格，
        // 斜向折痕的轮廓才不会呈现多边形折线（48×64 时直径只跨 2 格）。
        let cols = 96, rows = 128
        var vertices: [SIMD2<Float>] = []
        vertices.reserveCapacity((cols + 1) * (rows + 1))
        for j in 0...rows {
            for i in 0...cols {
                let u = Float(i) / Float(cols)
                let v = Float(j) / Float(rows)
                vertices.append(SIMD2(u, v))
            }
        }
        var indices: [UInt16] = []
        for j in 0..<rows {
            for i in 0..<cols {
                let a = UInt16(j * (cols + 1) + i)
                let b = a + 1
                let c = a + UInt16(cols + 1)
                let d = c + 1
                indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }
        guard let vertexBuffer = device.makeBuffer(bytes: vertices, length: vertices.count * MemoryLayout<SIMD2<Float>>.stride, options: .storageModeShared),
              let indexBuffer = device.makeBuffer(bytes: indices, length: indices.count * MemoryLayout<UInt16>.stride, options: .storageModeShared) else { return nil }

        return MetalCurlPager(device: device, queue: queue, pipeline: pipeline, depthState: depthState,
                              flatDepthState: flatDepthState, vertexBuffer: vertexBuffer,
                              indexBuffer: indexBuffer, indexCount: indices.count)
    }

    deinit {
        displayLink?.invalidate()
    }

    // MARK: - 快照纹理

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
        currentTexture = makeTexture(from: view)
        // 栅格化失败时露出真实阅读视图，翻页走 ViewModel 的无快照兜底，避免白屏盖住内容。
        metalView.isHidden = currentTexture == nil
        CurlLog.log("setCurrent: texture=\(currentTexture != nil) hidden=\(metalView.isHidden)")
        progress = 0
        curlTilt = 0
        curlForward = nil
        animation = nil
        stopDisplayLink()
        render()
    }

    private func applyPendingCurrentIfNeeded() {
        guard hasPendingCurrent else { return }
        let view = pendingCurrentView
        applyCurrent(view: view)
    }

    func setNext(_ view: UIView?) {
        nextView = view
        nextTexture = restoredTexture(stashedNext, for: view) ?? makeTexture(from: view)
        stashedNext = nil
        CurlLog.log("setNext: texture=\(nextTexture != nil)")
        render()
    }

    func setPrevious(_ view: UIView?) {
        previousView = view
        previousTexture = restoredTexture(stashedPrevious, for: view) ?? makeTexture(from: view)
        stashedPrevious = nil
        CurlLog.log("setPrevious: texture=\(previousTexture != nil)")
        render()
    }

    func clearNeighbors() {
        nextView = nil
        previousView = nil
        nextTexture = nil
        previousTexture = nil
        stashedNext = nil
        stashedPrevious = nil
        render()
    }

    func suspendNeighbors() -> (next: UIView?, previous: UIView?) {
        let retained = (nextView, previousView)
        // 纹理一并收进暂存：ViewModel 之后把同一批视图还回来时直接复用，
        // 不必再走一遍整页 CPU 光栅化。
        stashedNext = (view: nextView, texture: nextTexture)
        stashedPrevious = (view: previousView, texture: previousTexture)
        nextView = nil
        previousView = nil
        nextTexture = nil
        previousTexture = nil
        render()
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
        // next / previous 始终按逻辑阅读顺序存储，isRTL 只负责物理手势与页角方向映射。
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
        animation = nil
        stopDisplayLink()
        metalView.isHidden = currentTexture == nil
        render()
    }

    private func makeTexture(from view: UIView?) -> MTLTexture? {
        guard let view, view.bounds.width > 1, view.bounds.height > 1 else { return nil }
        // 快照位图优先取 layer.contents；drawHierarchy 对未上窗视图可能渲染不出内容。
        var sourceImage: CGImage?
        var fromContents = false
        if let contents = view.layer.contents {
            let ref = contents as! CFTypeRef
            if CFGetTypeID(ref) == CGImage.typeID {
                sourceImage = ref as! CGImage
                fromContents = true
            }
        }
        if sourceImage == nil {
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = view.window?.screen.scale ?? UIScreen.main.scale
            let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
                view.drawHierarchy(in: view.bounds, afterScreenUpdates: false)
            }
            sourceImage = image.cgImage
        }
        guard let cgImage = sourceImage else {
            CurlLog.log("raster: \(type(of: view)) no cgImage")
            return nil
        }
        CurlLog.log("raster: source=\(fromContents ? "contents" : "draw") \(cgImage.width)x\(cgImage.height)")
        if Self.isBlank(cgImage) {
            CurlLog.log("raster: blank image rejected")
            return nil
        }
        // 必须与 CurlMetalView 的 drawable 像素格式一致（都是非 sRGB 的 bgra8Unorm）：
        // 纹理用 _srgb 会把采样值线性化，而 drawable 不做编码，写出去就是压暗的中间调，
        // 整页颜色与真实阅读视图对不上；clearColor / paper 又是按 sRGB 原值写入的。
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: cgImage.width,
            height: cgImage.height,
            mipmapped: false
        )
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        let bytesPerRow = cgImage.width * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * cgImage.height)
        guard let context = CGContext(
            data: &data,
            width: cgImage.width,
            height: cgImage.height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
        texture.replace(
            region: MTLRegionMake2D(0, 0, cgImage.width, cgImage.height),
            mipmapLevel: 0,
            withBytes: data,
            bytesPerRow: bytesPerRow
        )
        CurlLog.log("raster: \(type(of: view)) -> \(cgImage.width)x\(cgImage.height)")
        return texture
    }

    /// 纯白/纯色图检测：截到未渲染画面时宁可隐藏 Metal 层露出真实页面，也不盖白图。
    /// 用 64×64 面积平均降采样：最近邻点采样（.none + 32×32）只取 1024 个像素点，
    /// 一整页只有一行短标题时可能全部落在留白上，把真实内容误判成空白。
    static func isBlank(_ cgImage: CGImage) -> Bool {
        let n = 64
        var data = [UInt8](repeating: 0, count: n * n * 4)
        guard let context = CGContext(
            data: &data,
            width: n,
            height: n,
            bitsPerComponent: 8,
            bytesPerRow: n * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return false }
        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: n, height: n))
        var minL = 255
        var maxL = 0
        for i in stride(from: 0, to: data.count, by: 4) {
            let l = (Int(data[i]) + Int(data[i + 1]) + Int(data[i + 2])) / 3
            minL = min(minL, l)
            maxL = max(maxL, l)
        }
        // 只拒「均匀且近白」的未渲染画面；纯黑底页是合法内容，不算空白。
        return maxL - minL < 3 && minL > 200
    }

    /// 将 MetalView 逻辑点坐标（pt）换算为 Drawable 物理像素坐标（px）。
    static func pixelPoint(_ point: CGPoint, bounds: CGSize, drawableSize: SIMD2<Float>) -> SIMD2<Float> {
        let scaleX = bounds.width > 0 ? drawableSize.x / Float(bounds.width) : 1
        let scaleY = bounds.height > 0 ? drawableSize.y / Float(bounds.height) : 1
        return SIMD2(Float(point.x) * scaleX, Float(point.y) * scaleY)
    }

    /// 计算沿卷曲法向的归一化甩页速度（屏宽/秒），在 1x/2x/3x 屏下保持一致。
    static func normalizedSwipeVelocity(
        _ velocity: CGPoint,
        normal: SIMD2<Float>,
        bounds: CGSize,
        drawableSize: SIMD2<Float>
    ) -> Float {
        guard drawableSize.x > 1 else { return 0 }
        let scaleX = bounds.width > 0 ? drawableSize.x / Float(bounds.width) : 1
        let scaleY = bounds.height > 0 ? drawableSize.y / Float(bounds.height) : 1
        let vxPx = Float(velocity.x) * scaleX
        let vyPx = Float(velocity.y) * scaleY
        return -(vxPx * normal.x + vyPx * normal.y) / drawableSize.x
    }

    /// 统一提取 sRGB RGBA，兼容灰度色（UIColor.white/black）与 Display P3。
    static func rgbaComponents(of color: UIColor) -> SIMD4<Float> {
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return SIMD4(Float(r), Float(g), Float(b), Float(a))
        }
        var white: CGFloat = 1
        if color.getWhite(&white, alpha: &a) {
            let w = Float(white)
            return SIMD4(w, w, w, Float(a))
        }
        return SIMD4(1, 1, 1, 1)
    }

    // MARK: - 卷曲几何

    private var drawableSize: SIMD2<Float> {
        let size = metalView.metalLayer.drawableSize
        return SIMD2(Float(size.width), Float(size.height))
    }

    /// 当前翻页方向是否从屏幕右侧起卷（LTR 前翻 / RTL 后翻）。
    private func peelsFromRight(forward: Bool) -> Bool {
        forward ? !isRTL : isRTL
    }

    /// 平滑纸张卷筒半径：起手与收尾略微收紧，中段保持稳定自然曲率，避免忽大忽小。
    static func curlRadius(progress: Float, width: Float) -> Float {
        let p = min(max(progress, 0), 1)
        let base = max(width * 0.085, 1)
        return base * (0.45 + 0.55 * sin(p * .pi * 0.85))
    }

    /// 根据翻页侧与折痕倾角计算指向卷起侧的单位法向（倾角限制在 ±22°，杜绝从底边往上掀）。
    static func creaseNormal(rightSide: Bool, tilt: Float) -> SIMD2<Float> {
        let clamped = min(max(tilt, -0.38), 0.38)
        return rightSide
            ? SIMD2(cos(clamped), sin(clamped))
            : SIMD2(-cos(clamped), sin(clamped))
    }

    /// 计算折痕基准点：progress=0 紧贴起手边，progress=1 超程移出对侧边缘 1.15r，消除切页残留卷边。
    static func creaseOrigin(progress: Float, rightSide: Bool, anchorY: Float, size: SIMD2<Float>, radius: Float) -> SIMD2<Float> {
        let p = min(max(progress, 0), 1)
        let overshoot = radius * 1.15
        let startX: Float = rightSide ? size.x : 0
        let endX: Float = rightSide ? -overshoot : (size.x + overshoot)
        let x = startX + (endX - startX) * p
        return SIMD2(x, anchorY)
    }

    /// 按水平有效位移与微倾角更新拖拽几何：无论从屏幕上/中/下部起手，progress 均从 0 平滑线性增长。
    static func dragMetrics(
        from start: SIMD2<Float>,
        to current: SIMD2<Float>,
        rightSide: Bool,
        anchorY: Float,
        size: SIMD2<Float>
    ) -> (progress: Float, tilt: Float) {
        let dx = rightSide ? (start.x - current.x) : (current.x - start.x)
        let progress = min(max(dx / max(size.x * 0.85, 1), 0), 1)
        let posBias = (anchorY / max(size.y, 1) - 0.5) * 0.32
        let dyBias = ((current.y - start.y) / max(size.y, 1)) * 0.55
        let tilt = min(max(posBias + dyBias, -0.38), 0.38)
        return (progress, tilt)
    }

    private func updateDragGeometry(finger: SIMD2<Float>, forward: Bool) {
        let size = drawableSize
        let rightSide = peelsFromRight(forward: forward)
        let metrics = Self.dragMetrics(
            from: dragStartPoint,
            to: finger,
            rightSide: rightSide,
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
    func animateTurn(forward: Bool, duration: Double) -> Bool {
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
        let size = drawableSize
        curlAnchorY = size.y * 0.72
        curlForward = forward
        renderForward = forward
        curlTilt = 0
        progress = 0
        animation = .timed(from: 0, to: 1, start: CACurrentMediaTime(), duration: duration, commitDirection: forward)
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

    func accelerateActiveTurn() {
        guard case .timed(_, let to, let start, let duration, let commitDirection) = animation else { return }
        let now = CACurrentMediaTime()
        // 剩余时间已不足 70ms 时不再重置计时器，避免高频连点反复推迟收尾。
        guard (start + duration) - now > 0.07 else { return }
        animation = .timed(from: progress, to: to, start: now, duration: 0.06, commitDirection: commitDirection)
    }

    private func finishProgrammaticTurn(finished: Bool, id: Int) {
        guard activeProgrammaticID == id else { return }
        CurlLog.log("finishProgrammatic: finished=\(finished) suppress=\(suppressCommit)")
        // 方向取自定时动画自身：动画期间的手指事件会把 curlForward 清空，
        // 用它提交会把「向后翻」变成「向前翻」，收尾那帧也会露出错误的下层页。
        let direction: Bool
        if case .timed(_, _, _, _, let commitDirection) = animation {
            direction = commitDirection
        } else {
            direction = renderForward
        }
        activeProgrammaticID = nil
        animation = nil
        stopDisplayLink()
        if suppressCommit {
            suppressCommit = false
            progress = 0
            curlForward = nil
            render()
            return
        }
        if finished {
            progress = 1
            curlForward = direction
            render()
            onCommitTurn?(direction)
        } else {
            progress = 0
            curlForward = nil
            render()
            onTurnInterrupted?()
        }
    }

    func reset() {
        hasPendingCurrent = false
        pendingCurrentView = nil
        suppressCommit = activeProgrammaticID != nil
        activeProgrammaticID = nil
        animation = nil
        curlForward = nil
        dragLocked = false
        progress = 0
        curlTilt = 0
        stopDisplayLink()
        render()
    }

    private func targetTexture(forward: Bool) -> MTLTexture? {
        forward ? nextTexture : previousTexture
    }

    // MARK: - 手势

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        onTap?(recognizer.location(in: metalView))
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        let size = drawableSize
        guard size.x > 1 else { return }
        let location = Self.pixelPoint(
            recognizer.location(in: metalView),
            bounds: metalView.bounds.size,
            drawableSize: size
        )
        switch recognizer.state {
        case .began:
            if case .timed = animation { return }
            animation = nil
            stopDisplayLink()
            // 方向等位移过阈值再锁定：.began 时的 velocity 常接近 0，
            // 慢拖会把「向后翻」判成「向前翻」，折痕出现在错误一侧并按错方向提交。
            curlForward = nil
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
                curlForward = targetTexture(forward: forward) != nil ? forward : nil
            }
            if let forward = curlForward {
                renderForward = forward
                updateDragGeometry(finger: location, forward: forward)
            } else {
                let translation = recognizer.translation(in: metalView)
                let towardLeft = translation.x < 0
                let fallbackForward = towardLeft ? !isRTL : isRTL
                renderForward = fallbackForward
                updateDragGeometry(finger: location, forward: fallbackForward)
                progress = min(progress, 0.06)
            }
            render()
        case .ended:
            if case .timed = animation {
                dragLocked = false
                return
            }
            let translation = recognizer.translation(in: metalView)
            let velocity = recognizer.velocity(in: metalView)
            guard let forward = curlForward else {
                dragLocked = false
                progress = 0
                curlTilt = 0
                render()
                stopDisplayLink()
                applyPendingCurrentIfNeeded()
                guard abs(translation.x) > 36 || abs(velocity.x) > 300 else { return }
                let towardLeft = abs(translation.x) > 8 ? translation.x < 0 : velocity.x < 0
                let logicalForward = isRTL ? !towardLeft : towardLeft
                CurlLog.log("pan: fallback swipe forward=\(logicalForward)")
                onFallbackSwipe?(logicalForward)
                return
            }
            dragLocked = false
            let n = Self.creaseNormal(rightSide: peelsFromRight(forward: forward), tilt: curlTilt)
            let vx = Self.normalizedSwipeVelocity(
                velocity,
                normal: n,
                bounds: metalView.bounds.size,
                drawableSize: size
            )
            let complete = progress > 0.35 || vx > 0.9
            CurlLog.log("pan: ended progress=\(progress) vx=\(vx) complete=\(complete)")
            if complete {
                animation = .spring(target: 1, velocity: max(vx, 0.5), commit: forward)
            } else {
                animation = .spring(target: 0, velocity: vx, commit: nil)
            }
            lastFrameTime = CACurrentMediaTime()
            startDisplayLink()
        case .cancelled, .failed:
            if case .timed = animation {
                dragLocked = false
                return
            }
            // 保留 curlForward 直到回弹动画收敛，避免回弹期间底层闪现成反方向页面。
            dragLocked = false
            animation = .spring(target: 0, velocity: 0, commit: nil)
            lastFrameTime = CACurrentMediaTime()
            startDisplayLink()
        default:
            break
        }
    }

    // MARK: - UIGestureRecognizerDelegate

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return true }
        if case .timed = animation { return false }
        let velocity = pan.velocity(in: metalView)
        return abs(velocity.x) > abs(velocity.y)
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        // 避免与系统边缘侧滑返回冲突；保留与 NavigatorHostController 收起工具栏 pan 的并发。
        if otherGestureRecognizer is UIScreenEdgePanGestureRecognizer {
            return false
        }
        return true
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

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: DisplayLinkProxy(owner: self), selector: #selector(DisplayLinkProxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    private func stopDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func stepFrame(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt = Float(min(max(now - lastFrameTime, 0), 1.0 / 30.0))
        lastFrameTime = now
        guard let animation else {
            stopDisplayLink()
            return
        }
        switch animation {
        case .spring(let target, var velocity, let commit):
            // 临界阻尼弹簧：跟手甩页后自然收尾
            let stiffness: Float = 220
            let damping: Float = 2 * sqrt(stiffness)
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
            if abs(target - progress) < 0.002 && abs(velocity) < 0.02 {
                progress = target
                self.animation = nil
                stopDisplayLink()
                curlTilt = 0
                if target == 1, let commit {
                    render()
                    curlForward = nil
                    hasPendingCurrent = false
                    pendingCurrentView = nil
                    onCommitTurn?(commit)
                } else {
                    curlForward = nil
                    render()
                    applyPendingCurrentIfNeeded()
                }
                return
            }
            // 松手后保留当前折痕倾角并平滑回正，彻底消除松手第 1 帧折痕甩跳。
            curlTilt *= exp(-6.0 * dt)
            self.animation = .spring(target: target, velocity: velocity, commit: commit)
        case .timed(let from, let to, let start, let duration, let commitDirection):
            let t = Float(min(max((now - start) / max(duration, 0.001), 0), 1))
            let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            progress = from + (to - from) * eased
            // 程序化翻页中段带约 14° 自然斜角，起止归零平滑贴边。
            curlTilt = sin(progress * .pi) * 0.24
            if t >= 1 {
                if let id = activeProgrammaticID {
                    finishProgrammaticTurn(finished: true, id: id)
                } else {
                    self.animation = nil
                    stopDisplayLink()
                    render()
                    curlForward = nil
                    onCommitTurn?(commitDirection)
                }
                return
            }
        }
        render()
    }

    // MARK: - 渲染

    private func makeUniforms(size: SIMD2<Float>, progress: Float, forward: Bool, anchorY: Float, tilt: Float) -> Uniforms {
        let rightSide = peelsFromRight(forward: forward)
        let radius = Self.curlRadius(progress: progress, width: size.x)
        let origin = Self.creaseOrigin(progress: progress, rightSide: rightSide, anchorY: anchorY, size: size, radius: radius)
        let n = Self.creaseNormal(rightSide: rightSide, tilt: tilt)
        return Uniforms(
            viewport: size,
            progress: progress,
            radius: radius,
            origin: origin,
            nDir: n,
            paper: Self.rgbaComponents(of: canvasColor)
        )
    }

    private func encode(encoder: MTLRenderCommandEncoder, uniforms: Uniforms, underlying: MTLTexture?) {
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        var uniforms = uniforms
        // 先画底层页（关闭深度写入，避免与当前页平铺区在 zNdc=1.0 发生 Z-Fighting）
        if let underlying, uniforms.progress > 0.0001 {
            encoder.setDepthStencilState(flatDepthState)
            var flat = uniforms
            flat.progress = 0
            encoder.setVertexBytes(&flat, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&flat, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentTexture(underlying, index: 0)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: indexBuffer, indexBufferOffset: 0)
        }
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentTexture(currentTexture, index: 0)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: indexBuffer, indexBufferOffset: 0)
    }

    fileprivate func render() {
        var block: String?
        defer {
            if block != lastRenderBlock {
                lastRenderBlock = block
                if let block { CurlLog.log("render: blocked \(block)") }
            }
        }
        // 所有前置校验必须排在 nextDrawable 之前：取到 drawable 却不 present 会白白占用
        // CAMetalLayer 的 drawable 池，累积几次后 nextDrawable 开始阻塞甚至返回 nil。
        guard !metalView.isHidden else { block = "hidden"; return }
        guard let currentTexture else { block = "no current texture"; return }
        guard metalView.depthTexture != nil else { block = "no depth texture"; return }
        let size = drawableSize
        guard size.x > 1, size.y > 1 else { block = "drawable size \(size)"; return }
        guard let drawable = metalView.nextDrawable() else { block = "no drawable"; return }

        let forward = renderForward
        let anchorY = curlAnchorY > 1 ? curlAnchorY : size.y * 0.5
        let uniforms = makeUniforms(size: size, progress: progress, forward: forward, anchorY: anchorY, tilt: curlTilt)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        let c = Self.rgbaComponents(of: canvasColor)
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(c.x),
            green: Double(c.y),
            blue: Double(c.z),
            alpha: 1
        )
        pass.depthAttachment.texture = metalView.depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let underlying = targetTexture(forward: forward)
        encode(encoder: encoder, uniforms: uniforms, underlying: underlying)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - 测试钩子

    #if DEBUG
    /// 离屏渲染单帧卷页画面（固定 400×800），供 CI 单测断言与截图导出。
    func debugRenderFrame(progress: Float, forward: Bool = true) -> UIImage? {
        guard let currentTexture else { return nil }
        let width = 400, height = 800
        let size = SIMD2(Float(width), Float(height))
        let colorDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        colorDescriptor.usage = [.renderTarget, .shaderRead]
        colorDescriptor.storageMode = .shared
        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: width, height: height, mipmapped: false)
        depthDescriptor.usage = [.renderTarget]
        depthDescriptor.storageMode = .private
        guard let color = device.makeTexture(descriptor: colorDescriptor),
              let depth = device.makeTexture(descriptor: depthDescriptor),
              let commandBuffer = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        let clear = Self.rgbaComponents(of: canvasColor)
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(clear.x),
            green: Double(clear.y),
            blue: Double(clear.z),
            alpha: 1
        )
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        let uniforms = makeUniforms(size: size, progress: progress, forward: forward, anchorY: size.y * 0.5, tilt: 0)
        let underlying = targetTexture(forward: forward)
        encode(encoder: encoder, uniforms: uniforms, underlying: underlying)
        encoder.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        color.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let context = CGContext(
            data: &bytes,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ), let cgImage = context.makeImage() else { return nil }
        return UIImage(cgImage: cgImage)
    }

    func debugSimulateDragStart(forward: Bool) {
        dragLocked = true
        curlForward = forward
        progress = 0.25
    }

    func debugSimulateDragCancel() {
        dragLocked = false
        animation = .spring(target: 0, velocity: 0, commit: nil)
    }

    var debugCurlForward: Bool? { curlForward }
    var debugHasPendingCurrent: Bool { hasPendingCurrent }
    var debugTimedRemainingDuration: Double? {
        guard case .timed(_, _, let start, let duration, _) = animation else { return nil }
        return max(0, (start + duration) - CACurrentMediaTime())
    }
    #endif

    // MARK: - Shader 源码

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    // 页角锥形卷曲：折痕过 origin（手指）且垂直于 nDir（指向被捏页角）。
    // 0 <= phi <= pi 段绕半径 radius 的圆柱卷起；phi > pi 段沿圆柱顶部切线平铺为背面。
    // 背面以纸色为底叠加沿折痕对称反射的淡镜像透字。

    struct CurlUniforms {
        float2 viewport;
        float progress;
        float radius;
        float2 origin;
        float2 nDir;
        float4 paper;
    };

    struct VertexIn {
        float2 position [[attribute(0)]];
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
        float3 normal;
        float shade;
    };

    static float2 curlPoint(float2 p, constant CurlUniforms &u, thread float3 &normal, thread float &shade, thread float &z) {
        float2 dDir = float2(-u.nDir.y, u.nDir.x);
        float2 rel = p - u.origin;
        float b = dot(rel, u.nDir);
        float a = dot(rel, dDir);
        normal = float3(0.0, 0.0, 1.0);
        shade = 1.0;
        z = 0.0;
        if (b <= 0.0 || u.progress <= 0.0001) {
            return p;
        }
        float r = max(u.radius, 1.0);
        float phi = b / r;
        if (phi <= 3.14159265) {
            z = r * (1.0 - cos(phi));
            normal = float3(u.nDir * sin(phi), cos(phi));
            // 卷曲表面光照：掠射角压暗 + 圆柱顶部高光带
            float grazing = 1.0 - abs(normal.z);
            shade = 1.0 - 0.30 * grazing;
            shade += 0.10 * exp(-pow((phi - 1.5707963) / 0.55, 2.0));
            return u.origin + dDir * a + u.nDir * (r * sin(phi));
        } else {
            // 超过半圆后沿圆柱顶部切线平铺展开，保持 C1 连续并杜绝多圈自穿模与法向翻转
            float extra = b - 3.14159265 * r;
            z = 2.0 * r;
            normal = float3(0.0, 0.0, -1.0);
            shade = 1.0;
            return u.origin + dDir * a - u.nDir * extra;
        }
    }

    vertex VertexOut curlVertex(VertexIn in [[stage_in]],
                                constant CurlUniforms &u [[buffer(1)]]) {
        VertexOut out;
        // 网格顶点存的是归一化坐标，卷曲模型在像素空间计算。
        float2 pixel = in.position * u.viewport;
        float3 normal;
        float shade;
        float z;
        float2 wp = curlPoint(pixel, u, normal, shade, z);
        // Metal NDC z：0 近 1 远；卷起（z 越大）越靠近观察者
        float zNdc = 1.0 - clamp(z / (u.viewport.x * 0.5), 0.0, 0.999);
        out.position = float4(wp.x / u.viewport.x * 2.0 - 1.0,
                              1.0 - wp.y / u.viewport.y * 2.0,
                              zNdc, 1.0);
        out.uv = in.position;
        out.normal = normal;
        out.shade = shade;
        return out;
    }

    fragment float4 curlFragment(VertexOut in [[stage_in]],
                                 texture2d<float> frontTex [[texture(0)]],
                                 constant CurlUniforms &u [[buffer(1)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 pixel = in.uv * u.viewport;
        float2 rel = pixel - u.origin;
        float b = dot(rel, u.nDir);
        float r = max(u.radius, 1.0);
        bool isBack = in.normal.z < 0.0;

        if (isBack) {
            // 空白纸背面 + 淡镜像透字（纸张透墨感，旧系统引擎的背面透字观感）：
            // 随卷曲角度的明暗渐变 + 掠射光照
            float phi = max(b, 0.0) / r;
            float grad = 0.86 + 0.12 * cos(min(phi, 3.14159265));
            // 顶点着色器已将背面网格沿折痕空间翻折，直接采样 in.uv 即为物理精确的纸背镜像透字，
            // 不随折痕滑动漂移，也不会越出纹理边界。
            float3 through = frontTex.sample(s, in.uv).rgb;
            float3 paper = u.paper.rgb;
            return float4(mix(paper, through, 0.22) * grad * in.shade, 1.0);
        }

        float4 color = frontTex.sample(s, in.uv);
        if (b <= 0.0) {
            // 平铺区：折痕附近的宽软阴影 + 接触暗部，随卷曲进度增强
            float lift = smoothstep(0.0, 0.25, u.progress);
            float shadow = exp(b / (r * 1.6)) * 0.30 * lift;
            float contact = exp(b / 8.0) * 0.14 * lift;
            color.rgb *= 1.0 - shadow - contact;
        } else {
            color.rgb *= in.shade;
            // 卷起部分在折痕处的自阴影
            color.rgb *= 1.0 - 0.22 * exp(-b / (r * 0.45));
        }
        return color;
    }
    """
}

/// CAMetalLayer 宿主视图：按需渲染（手势 / 动画驱动），无常驻渲染循环。
private final class CurlMetalView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    var depthTexture: MTLTexture?
    /// 尺寸变化后由 pager 重绘：否则旋转 / 边距变化后会一直显示拉伸的旧帧。
    weak var owner: MetalCurlPager?
    private var lastDrawableSize: CGSize = .zero
    var canvasColor: UIColor = .white {
        didSet { backgroundColor = canvasColor }
    }

    init(device: MTLDevice) {
        super.init(frame: .zero)
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        backgroundColor = .white
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? UIScreen.main.scale
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        let pixelW = max(1, Int(round(size.width * scale)))
        let pixelH = max(1, Int(round(size.height * scale)))
        let targetSize = CGSize(width: pixelW, height: pixelH)
        metalLayer.drawableSize = targetSize
        if depthTexture == nil || depthTexture!.width != pixelW || depthTexture!.height != pixelH {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .depth32Float,
                width: pixelW,
                height: pixelH,
                mipmapped: false
            )
            descriptor.usage = [.renderTarget]
            descriptor.storageMode = .private
            depthTexture = metalLayer.device?.makeTexture(descriptor: descriptor)
        }
        if targetSize != lastDrawableSize {
            lastDrawableSize = targetSize
            owner?.render()
        }
    }

    func nextDrawable() -> CAMetalDrawable? {
        metalLayer.nextDrawable()
    }
}