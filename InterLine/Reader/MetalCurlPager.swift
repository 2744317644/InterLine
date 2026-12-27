import UIKit
import Metal
import QuartzCore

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
    @discardableResult func animateTurn(forward: Bool) -> Bool
    func reset()
}

extension CurlPaging {
    /// existential（any CurlPaging）上关联类型不可见，挂载宿主时用擦除后的控制器。
    var hostController: UIViewController { controller }
}

/// 自研 Metal 卷页渲染器：圆柱变形网格 + 正面/背面纹理 + 动态光影，
/// 手势全程跟手（页角随手指），松手按位置/速度决定甩页或弹簧回弹，
/// 程序化翻页用定时曲线动画。页面内容是阅读视图快照栅格化成的纹理。
@MainActor
final class MetalCurlPager: NSObject, CurlPaging, UIGestureRecognizerDelegate {
    let controller: UIViewController
    var onCommitTurn: ((Bool) -> Void)?
    var onTurnInterrupted: (() -> Void)?
    var onTap: ((CGPoint) -> Void)?
    var onFallbackSwipe: ((Bool) -> Void)?
    var isRTL = false
    var canvasColor: UIColor = .white {
        didSet { metalView.canvasColor = canvasColor; render() }
    }
    var needsNext: Bool { nextTexture == nil }
    var needsPrevious: Bool { previousTexture == nil }
    var needsCurrent: Bool { currentTexture == nil }

    private let metalView: CurlMetalView
    private let device: MTLDevice
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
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

    /// 0 = 平铺，1 = 完全翻过。sigma：+1 向左卷（LTR 下一页 / RTL 上一页），-1 反之。
    private var progress: Float = 0
    private var sigma: Float = 1
    private var dragDirection: Bool?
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

    private struct Uniforms {
        var viewport: SIMD2<Float>
        var progress: Float
        var sigma: Float
        var radius: Float
        var tangent: Float
        var paper: SIMD4<Float>
        var tilt: Float
    }

    private init(device: MTLDevice,
                 queue: MTLCommandQueue,
                 pipeline: MTLRenderPipelineState,
                 depthState: MTLDepthStencilState,
                 vertexBuffer: MTLBuffer,
                 indexBuffer: MTLBuffer,
                 indexCount: Int) {
        self.device = device
        self.queue = queue
        self.pipeline = pipeline
        self.depthState = depthState
        self.vertexBuffer = vertexBuffer
        self.indexBuffer = indexBuffer
        self.indexCount = indexCount
        metalView = CurlMetalView(device: device)
        controller = UIViewController()
        super.init()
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
        vertexDescriptor.attributes[1].format = .float2
        vertexDescriptor.attributes[1].offset = MemoryLayout<SIMD2<Float>>.stride
        vertexDescriptor.attributes[1].bufferIndex = 0
        vertexDescriptor.layouts[0].stride = MemoryLayout<SIMD2<Float>>.stride * 2
        descriptor.vertexDescriptor = vertexDescriptor
        guard let pipeline = try? device.makeRenderPipelineState(descriptor: descriptor) else { return nil }

        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .lessEqual
        depthDescriptor.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depthDescriptor) else { return nil }

        // 网格：48×64 单元，足够平滑呈现圆柱卷曲
        let cols = 48, rows = 64
        var vertices: [SIMD2<Float>] = []
        vertices.reserveCapacity((cols + 1) * (rows + 1) * 2)
        for j in 0...rows {
            for i in 0...cols {
                let u = Float(i) / Float(cols)
                let v = Float(j) / Float(rows)
                vertices.append(SIMD2(u, v))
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
                              vertexBuffer: vertexBuffer, indexBuffer: indexBuffer, indexCount: indices.count)
    }

    deinit {
        displayLink?.invalidate()
    }

    // MARK: - 快照纹理

    func setCurrent(view: UIView?) {
        currentView = view
        currentTexture = makeTexture(from: view)
        // 栅格化失败时露出真实阅读视图，翻页走 ViewModel 的无快照兜底，避免白屏盖住内容。
        metalView.isHidden = currentTexture == nil
        CurlLog.log("setCurrent: texture=\(currentTexture != nil) hidden=\(metalView.isHidden)")
        progress = 0
        animation = nil
        stopDisplayLink()
        render()
    }

    func setNext(_ view: UIView?) {
        nextView = view
        nextTexture = makeTexture(from: view)
        CurlLog.log("setNext: texture=\(nextTexture != nil)")
        render()
    }

    func setPrevious(_ view: UIView?) {
        previousView = view
        previousTexture = makeTexture(from: view)
        CurlLog.log("setPrevious: texture=\(previousTexture != nil)")
        render()
    }

    func clearNeighbors() {
        nextView = nil
        previousView = nil
        nextTexture = nil
        previousTexture = nil
        render()
    }

    func suspendNeighbors() -> (next: UIView?, previous: UIView?) {
        let retained = (nextView, previousView)
        clearNeighbors()
        return retained
    }

    func rotate(forward: Bool) {
        let sourceView = forward ? (isRTL ? previousView : nextView) : (isRTL ? nextView : previousView)
        let sourceTexture = forward ? (isRTL ? previousTexture : nextTexture) : (isRTL ? nextTexture : previousTexture)
        let oldCurrentView = currentView
        let oldCurrentTexture = currentTexture
        currentView = sourceView
        currentTexture = sourceTexture
        if forward {
            if isRTL { previousView = oldCurrentView; previousTexture = oldCurrentTexture; nextView = nil; nextTexture = nil }
            else { nextView = nil; nextTexture = nil; previousView = oldCurrentView; previousTexture = oldCurrentTexture }
        } else {
            if isRTL { nextView = oldCurrentView; nextTexture = oldCurrentTexture; previousView = nil; previousTexture = nil }
            else { previousView = nil; previousTexture = nil; nextView = oldCurrentView; nextTexture = oldCurrentTexture }
        }
        progress = 0
        animation = nil
        stopDisplayLink()
        metalView.isHidden = currentTexture == nil
        render()
    }

    private func makeTexture(from view: UIView?) -> MTLTexture? {
        guard let view, view.bounds.width > 1, view.bounds.height > 1 else { return nil }
        // snapshotView 的位图就在 layer.contents 里，直接取用最可靠；
        // drawHierarchy 对未上窗的快照视图可能渲染不出内容。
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
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm_srgb,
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
    static func isBlank(_ cgImage: CGImage) -> Bool {
        let n = 32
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
        context.interpolationQuality = .none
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

    // MARK: - 程序化卷页

    func canAnimateTurn(forward: Bool) -> Bool {
        targetTexture(forward: forward) != nil
    }

    @discardableResult
    func animateTurn(forward: Bool) -> Bool {
        guard targetTexture(forward: forward) != nil,
              animation == nil, activeProgrammaticID == nil, progress < 0.001 else {
            CurlLog.log("animateTurn: refused forward=\(forward) target=\(targetTexture(forward: forward) != nil) anim=\(animation != nil) prog=\(progress)")
            return false
        }
        CurlLog.log("animateTurn: start forward=\(forward)")
        programmaticTurnID += 1
        let id = programmaticTurnID
        activeProgrammaticID = id
        suppressCommit = false
        sigma = forward ? (isRTL ? -1 : 1) : (isRTL ? 1 : -1)
        animation = .timed(from: 0, to: 1, start: CACurrentMediaTime(), duration: 0.45, commitDirection: forward)
        startDisplayLink()
        // 看门狗：动画回调异常时超时按中断收尾，避免翻页 continuation 永久挂起。
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(1500))
            guard let self, self.activeProgrammaticID == id else { return }
            CurlLog.log("animateTurn: watchdog fired id=\(id)")
            self.finishProgrammaticTurn(finished: false, id: id)
        }
        return true
    }

    private func finishProgrammaticTurn(finished: Bool, id: Int) {
        guard activeProgrammaticID == id else { return }
        CurlLog.log("finishProgrammatic: finished=\(finished) suppress=\(suppressCommit)")
        activeProgrammaticID = nil
        animation = nil
        stopDisplayLink()
        if suppressCommit {
            suppressCommit = false
            progress = 0
            render()
            return
        }
        if finished {
            progress = 1
            render()
            onCommitTurn?(sigma > 0 ? !isRTL : isRTL)
        } else {
            progress = 0
            render()
            onTurnInterrupted?()
        }
    }

    func reset() {
        suppressCommit = activeProgrammaticID != nil
        activeProgrammaticID = nil
        animation = nil
        dragDirection = nil
        dragLocked = false
        progress = 0
        stopDisplayLink()
        render()
    }

    private func targetTexture(forward: Bool) -> MTLTexture? {
        forward ? (isRTL ? previousTexture : nextTexture) : (isRTL ? nextTexture : previousTexture)
    }

    // MARK: - 手势

    @objc private func handleTap(_ recognizer: UITapGestureRecognizer) {
        onTap?(recognizer.location(in: metalView))
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
        let location = recognizer.location(in: metalView)
        let width = Float(metalView.bounds.width)
        guard width > 1 else { return }
        switch recognizer.state {
        case .began:
            animation = nil
            let velocity = recognizer.velocity(in: metalView)
            let towardLeft = velocity.x < 0
            let forward = towardLeft ? !isRTL : isRTL
            sigma = forward ? (isRTL ? -1 : 1) : (isRTL ? 1 : -1)
            dragDirection = targetTexture(forward: forward) != nil ? forward : nil
            dragLocked = false
            lastFrameTime = CACurrentMediaTime()
            startDisplayLink()
        case .changed:
            // 程序化卷页播放期间忽略早先手势的后续事件，避免弹簧覆盖定时动画、
            // 丢失 completion 后被看门狗误判中断。
            if case .timed = animation {
                dragDirection = nil
                dragLocked = false
                return
            }
            guard let forward = dragDirection else {
                // 目标侧快照缺失：轻微橡皮筋提示，松手走兜底翻页
                let x = Float(location.x)
                let p = sigma > 0 ? (width - x) / width : x / width
                progress = min(max(p, 0), 0.06)
                render()
                return
            }
            if !dragLocked {
                let translation = recognizer.translation(in: metalView)
                guard abs(translation.x) > 6 else { return }
                dragLocked = true
            }
            let x = Float(location.x)
            let p = sigma > 0 ? (width - x) / width : x / width
            progress = min(max(p, 0), 1)
            render()
        case .ended:
            if case .timed = animation {
                dragDirection = nil
                dragLocked = false
                return
            }
            let translation = recognizer.translation(in: metalView)
            let velocity = recognizer.velocity(in: metalView)
            guard let forward = dragDirection else {
                progress = 0
                render()
                stopDisplayLink()
                guard abs(translation.x) > 36 || abs(velocity.x) > 300 else { return }
                let towardLeft = abs(translation.x) > 8 ? translation.x < 0 : velocity.x < 0
                CurlLog.log("pan: fallback swipe forward=\(!isRTL ? towardLeft : !towardLeft)")
                onFallbackSwipe?(!isRTL ? towardLeft : !towardLeft)
                return
            }
            dragDirection = nil
            dragLocked = false
            let towardLeft = sigma > 0
            let vx = Float(velocity.x) / width * (towardLeft ? -1 : 1)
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
                dragDirection = nil
                dragLocked = false
                return
            }
            dragDirection = nil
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
        true
    }

    // MARK: - 动画驱动

    private func startDisplayLink() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(stepFrame(_:)))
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
            if abs(target - progress) < 0.002 && abs(velocity) < 0.02 {
                progress = target
                self.animation = nil
                stopDisplayLink()
                render()
                if target == 1, let commit {
                    onCommitTurn?(commit)
                }
                return
            }
            self.animation = .spring(target: target, velocity: velocity, commit: commit)
        case .timed(let from, let to, let start, let duration, let commitDirection):
            let t = Float(min(max((now - start) / duration, 0), 1))
            let eased = t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
            progress = from + (to - from) * eased
            if t >= 1 {
                if let id = activeProgrammaticID {
                    finishProgrammaticTurn(finished: true, id: id)
                } else {
                    self.animation = nil
                    stopDisplayLink()
                    render()
                    onCommitTurn?(commitDirection)
                }
                return
            }
        }
        render()
    }

    // MARK: - 渲染

    private func render() {
        var block: String?
        defer {
            if block != lastRenderBlock {
                lastRenderBlock = block
                if let block { CurlLog.log("render: blocked \(block)") }
            }
        }
        guard let drawable = metalView.nextDrawable() else { block = "no drawable"; return }
        guard let currentTexture else { block = "no current texture"; return }
        guard metalView.depthTexture != nil else { block = "no depth texture"; return }
        let size = metalView.metalLayer.drawableSize
        guard size.width > 1, size.height > 1 else { block = "drawable size \(size)"; return }

        var uniforms = Uniforms(
            viewport: SIMD2(Float(size.width), Float(size.height)),
            progress: progress,
            sigma: sigma,
            radius: 0,
            tangent: 0,
            paper: SIMD4(1, 1, 1, 1),
            tilt: 0.04 * sigma
        )
        let comps = canvasColor.cgColor.components ?? [1, 1, 1, 1]
        if comps.count >= 4 {
            uniforms.paper = SIMD4(Float(comps[0]), Float(comps[1]), Float(comps[2]), Float(comps[3]))
        } else if comps.count >= 2 {
            uniforms.paper = SIMD4(Float(comps[0]), Float(comps[0]), Float(comps[0]), Float(comps[1]))
        }
        // 折痕从右缘移向书脊；圆柱半径随进度收紧（起始宽卷、收尾紧致），
        // 卷起部分的投影轮廓大致跟随手指位置。
        let width = Float(size.width)
        let r = width * (0.5 * pow(1 - progress, 1.5) + 0.015)
        uniforms.radius = r
        uniforms.tangent = width * (1 - progress)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = drawable.texture
        pass.colorAttachments[0].loadAction = .clear
        let c = canvasColor.cgColor.components ?? [1, 1, 1, 1]
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(c.count > 0 ? c[0] : 1),
            green: Double(c.count > 1 ? c[1] : 1),
            blue: Double(c.count > 2 ? c[2] : 1),
            alpha: 1
        )
        pass.depthAttachment.texture = metalView.depthTexture
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)

        // 先画底层页（平铺），再画卷曲的当前页；深度缓冲处理卷起部分的遮挡
        let underlying = sigma > 0
            ? (isRTL ? previousTexture : nextTexture)
            : (isRTL ? nextTexture : previousTexture)
        if let underlying, progress > 0.0001 {
            var flat = uniforms
            flat.progress = 0
            encoder.setVertexBytes(&flat, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&flat, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentTexture(underlying, index: 0)
            encoder.setFragmentTexture(underlying, index: 1)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: indexBuffer, indexBufferOffset: 0)
        }
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentTexture(currentTexture, index: 0)
        encoder.setFragmentTexture(currentTexture, index: 1)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: indexBuffer, indexBufferOffset: 0)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    // MARK: - 测试钩子

    #if DEBUG
    /// 离屏渲染单帧卷页画面（固定 400×800），供 CI 单测断言与截图导出。
    func debugRenderFrame(progress: Float, sigma: Float = 1) -> UIImage? {
        guard let currentTexture else { return nil }
        let width = 400, height = 800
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
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 1, green: 1, blue: 1, alpha: 1)
        pass.depthAttachment.texture = depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare
        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(pipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)

        var uniforms = Uniforms(
            viewport: SIMD2(Float(width), Float(height)),
            progress: progress,
            sigma: sigma,
            radius: Float(width) * (0.5 * pow(1 - progress, 1.5) + 0.015),
            tangent: Float(width) * (1 - progress),
            paper: SIMD4(1, 1, 1, 1),
            tilt: 0.04 * sigma
        )
        let underlying = sigma > 0
            ? (isRTL ? previousTexture : nextTexture)
            : (isRTL ? nextTexture : previousTexture)
        if let underlying, progress > 0.0001 {
            var flat = uniforms
            flat.progress = 0
            encoder.setVertexBytes(&flat, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&flat, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentTexture(underlying, index: 0)
            encoder.setFragmentTexture(underlying, index: 1)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: indexBuffer, indexBufferOffset: 0)
        }
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
        encoder.setFragmentTexture(currentTexture, index: 0)
        encoder.setFragmentTexture(currentTexture, index: 1)
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: indexCount, indexType: .uint16, indexBuffer: indexBuffer, indexBufferOffset: 0)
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
    #endif

    // MARK: - Shader 源码

    private static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    // 圆柱卷页模型：折痕线右侧的纸张绕竖直圆柱卷起，整体带几度自然倾斜。
    // progress 0 = 平铺，1 = 完全翻过；sigma = +1 向左卷（下一页），-1 向右卷（上一页）。
    // 卷起部分的背面是空白纸（对齐系统图书 App），不是镜像文字。

    struct CurlUniforms {
        float2 viewport;
        float progress;
        float sigma;
        float radius;
        float tangent;
        float4 paper;
        float tilt;
    };

    struct VertexIn {
        float2 position [[attribute(0)]];
        float2 uv [[attribute(1)]];
    };

    struct VertexOut {
        float4 position [[position]];
        float2 uv;
        float3 normal;
        float shade;
    };

    static float2 rot2(float2 p, float a) {
        float c = cos(a), s = sin(a);
        return float2(c * p.x - s * p.y, s * p.x + c * p.y);
    }

    static float2 curlPoint(float2 p, constant CurlUniforms &u, thread float3 &normal, thread float &shade, thread float &z) {
        float x = u.sigma > 0.0 ? p.x : u.viewport.x - p.x;
        float d = x - u.tangent;
        normal = float3(0.0, 0.0, 1.0);
        shade = 1.0;
        z = 0.0;
        if (d <= 0.0 || u.progress <= 0.0001) {
            return p;
        }
        float r = max(u.radius, 1.0);
        float theta = d / r;
        float cx = u.tangent + r * sin(theta);
        z = r * (1.0 - cos(theta));
        normal = float3(u.sigma * sin(theta), 0.0, cos(theta));
        // 卷曲表面光照：掠射角压暗 + 圆柱顶部高光带
        float grazing = 1.0 - abs(normal.z);
        shade = 1.0 - 0.30 * grazing;
        shade += 0.10 * exp(-pow((theta - 1.5707963) / 0.55, 2.0));
        float2 q = float2(cx, p.y);
        return u.sigma > 0.0 ? q : float2(u.viewport.x - q.x, q.y);
    }

    vertex VertexOut curlVertex(VertexIn in [[stage_in]],
                                constant CurlUniforms &u [[buffer(1)]]) {
        VertexOut out;
        // 网格顶点存的是归一化坐标，卷曲模型在像素空间计算。
        float2 pixel = in.position * u.viewport;
        float2 center = u.viewport * 0.5;
        float2 lp = rot2(pixel - center, -u.tilt) + center;
        float3 normal;
        float shade;
        float z;
        float2 cp = curlPoint(lp, u, normal, shade, z);
        float2 wp = rot2(cp - center, u.tilt) + center;
        // Metal NDC z：0 近 1 远；卷起（z 越大）越靠近观察者
        float zNdc = 1.0 - clamp(z / (u.viewport.x * 0.5), 0.0, 0.999);
        out.position = float4(wp.x / u.viewport.x * 2.0 - 1.0,
                              1.0 - wp.y / u.viewport.y * 2.0,
                              zNdc, 1.0);
        out.uv = in.uv;
        out.normal = float3(rot2(normal.xy, u.tilt), normal.z);
        out.shade = shade;
        return out;
    }

    fragment float4 curlFragment(VertexOut in [[stage_in]],
                                 texture2d<float> frontTex [[texture(0)]],
                                 texture2d<float> backTex [[texture(1)]],
                                 constant CurlUniforms &u [[buffer(1)]]) {
        constexpr sampler s(filter::linear, address::clamp_to_edge);
        float2 center = u.viewport * 0.5;
        float2 lp = rot2(in.uv * u.viewport - center, -u.tilt) + center;
        float x = u.sigma > 0.0 ? lp.x : u.viewport.x - lp.x;
        float d = x - u.tangent;
        float r = max(u.radius, 1.0);
        bool isBack = in.normal.z < 0.0;

        if (isBack) {
            // 空白纸背面：随卷曲角度的明暗渐变 + 掠射光照
            float theta = max(d, 0.0) / r;
            float grad = 0.86 + 0.12 * cos(min(theta, 3.14159265));
            return float4(u.paper.rgb * grad * in.shade, 1.0);
        }

        float4 color = frontTex.sample(s, in.uv);
        if (d <= 0.0) {
            // 平铺区：折痕附近的宽软阴影 + 接触暗部，随卷曲进度增强
            float lift = smoothstep(0.0, 0.25, u.progress);
            float shadow = exp(-max(-d, 0.0) / (r * 1.6)) * 0.30 * lift;
            float contact = exp(-max(-d, 0.0) / 8.0) * 0.14 * lift;
            color.rgb *= 1.0 - shadow - contact;
        } else {
            color.rgb *= in.shade;
            // 卷起部分在折痕处的自阴影
            color.rgb *= 1.0 - 0.22 * exp(-d / (r * 0.45));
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
        metalLayer.drawableSize = CGSize(width: size.width * scale, height: size.height * scale)
        if depthTexture == nil
            || depthTexture!.width != Int(metalLayer.drawableSize.width)
            || depthTexture!.height != Int(metalLayer.drawableSize.height) {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .depth32Float,
                width: Int(metalLayer.drawableSize.width),
                height: Int(metalLayer.drawableSize.height),
                mipmapped: false
            )
            descriptor.usage = [.renderTarget]
            descriptor.storageMode = .private
            depthTexture = metalLayer.device?.makeTexture(descriptor: descriptor)
        }
    }

    func nextDrawable() -> CAMetalDrawable? {
        metalLayer.nextDrawable()
    }
}