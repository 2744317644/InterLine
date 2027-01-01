import Metal
import QuartzCore
import UIKit
import simd
import InterLineCore

/// 携带预上传 GPU 纹理的快照视图：
/// 在后台线程完成整屏合成、纯白检测与 `MTLTexture` 上传后传入 `MetalCurlPager`，
/// 避免在 120Hz 卷页动画期间于主线程阻塞 15–30ms 做 CPU 光栅化。
public final class CurlSnapshotView: UIImageView {
    public let prebuiltTexture: MTLTexture?
    public let isBlankRejected: Bool

    public init(image: UIImage?, frame: CGRect, prebuiltTexture: MTLTexture?, isBlankRejected: Bool = false) {
        self.prebuiltTexture = prebuiltTexture
        self.isBlankRejected = isBlankRejected
        // CR-327：预上传纹理已接管画面，视图内不再保留 CPU 图像副本，避免每页 CPU+GPU 双份驻留。
        super.init(image: prebuiltTexture == nil ? image : nil)
        self.frame = frame
        self.contentMode = .scaleToFill
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

/// 离主线程整屏快照合成的单项绘制描述（值类型，可安全跨并发域传递）。
public struct CurlCompositeItem: @unchecked Sendable {
    public let frame: CGRect
    public let cgImage: CGImage
    public let bgColor: SIMD4<Float>

    public init(
        frame: CGRect,
        cgImage: CGImage,
        bgColor: SIMD4<Float>
    ) {
        self.frame = frame
        self.cgImage = cgImage
        self.bgColor = bgColor
    }
}

/// 单张活动纸页的 Metal 绘制描述（用于支持单页及 Apple Books 风格多层退场叠层渲染）。
public struct CurlSheetDraw {
    public var uniforms: CurlUniforms
    public let texture: MTLTexture

    public init(
        uniforms: CurlUniforms,
        texture: MTLTexture
    ) {
        self.uniforms = uniforms
        self.texture = texture
    }
}

/// 线程安全的前后台 Metal 命令执行守卫：
/// 退后台时立即拦截新的 Render / Blit 命令提交，并排空当前在飞的 `MTLCommandBuffer`，
/// 彻底杜绝 `kIOGPUCommandBufferCallbackErrorBackgroundExecutionNotPermitted` 强杀崩溃。
public final class MetalExecutionGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var _isBackgrounded = false
    private let inFlightGroup = DispatchGroup()
    private struct PendingMipmap {
        let texture: MTLTexture
        let commandQueue: MTLCommandQueue
    }
    private var pendingMipmaps: [PendingMipmap] = []

    public var isBackgrounded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _isBackgrounded
    }

    /// 申请提交一次 GPU 命令；若已进入后台返回 `false`，调用方必须跳过本次提交。
    public func beginGPUWork() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !_isBackgrounded else { return false }
        inFlightGroup.enter()
        return true
    }

    public func endGPUWork() {
        inFlightGroup.leave()
    }

    /// 切入后台 / 锁屏时调用：阻止新命令提交并等待在飞 GPU 任务排空（带超时保护防主线程死锁）。
    public func enterBackground(drainTimeout: TimeInterval = 0.25) {
        lock.lock()
        _isBackgrounded = true
        lock.unlock()
        _ = inFlightGroup.wait(timeout: .now() + drainTimeout)
    }

    public func enterForeground() {
        lock.lock()
        _isBackgrounded = false
        lock.unlock()
    }

    /// CR-326：退后台期间创建了带完整 Mip 链的纹理却无法提交 Blit 时登记，回前台后统一补生成。
    public func enqueueMipmapGeneration(for texture: MTLTexture, commandQueue: MTLCommandQueue) {
        guard texture.mipmapLevelCount > 1 else { return }
        lock.lock()
        pendingMipmaps.append(PendingMipmap(texture: texture, commandQueue: commandQueue))
        lock.unlock()
    }

    /// 回前台后为后台降级纹理补生成 Mipmap；返回实际处理的纹理数量。
    @discardableResult
    public func generatePendingMipmaps() -> Int {
        lock.lock()
        guard !_isBackgrounded, !pendingMipmaps.isEmpty else {
            lock.unlock()
            return 0
        }
        let pending = pendingMipmaps
        pendingMipmaps.removeAll()
        lock.unlock()
        var generated = 0
        for item in pending {
            guard beginGPUWork() else { break }
            guard let buffer = item.commandQueue.makeCommandBuffer(),
                  let blit = buffer.makeBlitCommandEncoder() else {
                endGPUWork()
                continue
            }
            blit.generateMipmaps(for: item.texture)
            blit.endEncoding()
            buffer.addCompletedHandler { [weak self] _ in self?.endGPUWork() }
            buffer.commit()
            generated += 1
        }
        return generated
    }

    public var pendingMipmapCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return pendingMipmaps.count
    }
}

/// 温控、低电量与全局高刷开关自适应渲染画质档位：
/// 正常态按高刷开关提供 120Hz/60Hz + 4x MSAA + 3 层叠飞；
/// 微热/低电量降档 60Hz + 2x MSAA；过热自动降至 1x 保稳帧。
public struct CurlQualityProfile: Equatable {
    public let preferredFPS: Int
    public let sampleCount: Int
    public let maxRetiringSheets: Int

    public static var isHighRefreshEnabledInDefaults: Bool {
        if UserDefaults.standard.object(forKey: HighRefreshManager.defaultsKey) == nil {
            return true
        }
        return UserDefaults.standard.bool(forKey: HighRefreshManager.defaultsKey)
    }

    public static func resolve(
        thermalState: ProcessInfo.ThermalState,
        isLowPowerMode: Bool,
        highRefreshEnabled: Bool = isHighRefreshEnabledInDefaults,
        supportsSampleCount: (Int) -> Bool
    ) -> CurlQualityProfile {
        switch thermalState {
        case .serious, .critical:
            return CurlQualityProfile(
                preferredFPS: 60,
                sampleCount: 1,
                maxRetiringSheets: 1
            )
        case .fair:
            return CurlQualityProfile(
                preferredFPS: 60,
                sampleCount: supportsSampleCount(2) ? 2 : 1,
                maxRetiringSheets: 2
            )
        case .nominal:
            if isLowPowerMode {
                return CurlQualityProfile(
                    preferredFPS: 60,
                    sampleCount: supportsSampleCount(2) ? 2 : 1,
                    maxRetiringSheets: 2
                )
            }
            let msaa = supportsSampleCount(4) ? 4 : (supportsSampleCount(2) ? 2 : 1)
            return CurlQualityProfile(
                preferredFPS: highRefreshEnabled ? 120 : 60,
                sampleCount: msaa,
                maxRetiringSheets: MetalCurlPager.maxRetiringSheets
            )
        @unknown default:
            return CurlQualityProfile(
                preferredFPS: 60,
                sampleCount: supportsSampleCount(2) ? 2 : 1,
                maxRetiringSheets: 2
            )
        }
    }

    public init(
        preferredFPS: Int,
        sampleCount: Int,
        maxRetiringSheets: Int
    ) {
        self.preferredFPS = preferredFPS
        self.sampleCount = sampleCount
        self.maxRetiringSheets = maxRetiringSheets
    }
}

/// Metal 卷页渲染管线与纹理光栅化器（无手势状态，专责 GPU 管线、MSAA、网格、纹理上传、三缓冲与帧提交）。
@MainActor
public final class CurlMetalRenderer {
    public let device: MTLDevice
    public let queue: MTLCommandQueue
    public let executionGuard = MetalExecutionGuard()

    private let pipelinesBySampleCount: [Int: MTLRenderPipelineState]
    private let samplerState: MTLSamplerState
    private let depthState: MTLDepthStencilState
    private let flatDepthState: MTLDepthStencilState
    private let vertexBuffer: MTLBuffer
    private let indexBuffer: MTLBuffer
    private let indexCount: Int
    /// 静止底层页使用 2 三角形平面网格（4 顶点 / 6 索引），避免每帧白画上万平面三角形。
    private let flatVertexBuffer: MTLBuffer
    private let flatIndexBuffer: MTLBuffer
    /// 三缓冲信号量：限制最多 3 帧同时在飞，避免 `nextDrawable()` 抢占阻塞主线程。
    private let inFlightSemaphore = DispatchSemaphore(value: 3)
    public private(set) var skippedInFlightFrames: Int = 0

    public var qualityProfile: CurlQualityProfile

    private init(
        device: MTLDevice,
        queue: MTLCommandQueue,
        pipelinesBySampleCount: [Int: MTLRenderPipelineState],
        samplerState: MTLSamplerState,
        depthState: MTLDepthStencilState,
        flatDepthState: MTLDepthStencilState,
        vertexBuffer: MTLBuffer,
        indexBuffer: MTLBuffer,
        indexCount: Int,
        flatVertexBuffer: MTLBuffer,
        flatIndexBuffer: MTLBuffer,
        qualityProfile: CurlQualityProfile
    ) {
        self.device = device
        self.queue = queue
        self.pipelinesBySampleCount = pipelinesBySampleCount
        self.samplerState = samplerState
        self.depthState = depthState
        self.flatDepthState = flatDepthState
        self.vertexBuffer = vertexBuffer
        self.indexBuffer = indexBuffer
        self.indexCount = indexCount
        self.flatVertexBuffer = flatVertexBuffer
        self.flatIndexBuffer = flatIndexBuffer
        self.qualityProfile = qualityProfile
    }

    /// CR-419：按 MTLDevice 缓存编译好的 shader 库、管线状态与静态网格，
    /// 反复开关卷页时不再每次 `makeLibrary(source:)` 触发百毫秒级主线程编译。
    private struct SharedResources {
        let pipelinesBySampleCount: [Int: MTLRenderPipelineState]
        let samplerState: MTLSamplerState
        let depthState: MTLDepthStencilState
        let flatDepthState: MTLDepthStencilState
        let vertexBuffer: MTLBuffer
        let indexBuffer: MTLBuffer
        let indexCount: Int
        let flatVertexBuffer: MTLBuffer
        let flatIndexBuffer: MTLBuffer
    }

    private static let sharedLock = NSLock()
    private static var sharedCache: [ObjectIdentifier: SharedResources] = [:]

    private static func makeRenderer(device: MTLDevice, queue: MTLCommandQueue, resources: SharedResources) -> CurlMetalRenderer? {
        let initialProfile = CurlQualityProfile.resolve(
            thermalState: ProcessInfo.processInfo.thermalState,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            supportsSampleCount: { resources.pipelinesBySampleCount[$0] != nil }
        )
        return CurlMetalRenderer(
            device: device,
            queue: queue,
            pipelinesBySampleCount: resources.pipelinesBySampleCount,
            samplerState: resources.samplerState,
            depthState: resources.depthState,
            flatDepthState: resources.flatDepthState,
            vertexBuffer: resources.vertexBuffer,
            indexBuffer: resources.indexBuffer,
            indexCount: resources.indexCount,
            flatVertexBuffer: resources.flatVertexBuffer,
            flatIndexBuffer: resources.flatIndexBuffer,
            qualityProfile: initialProfile
        )
    }

    public static func make() -> CurlMetalRenderer? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        let cacheKey = ObjectIdentifier(device)
        sharedLock.lock()
        let cached = sharedCache[cacheKey]
        sharedLock.unlock()
        if let cached {
            return makeRenderer(device: device, queue: queue, resources: cached)
        }

        // shader 源码内嵌、运行时编译：不依赖构建工具链的 metal 编译器，
        // 编译失败时 init 返回 nil，ViewModel 自动回退系统卷页。
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: CurlGeometry.shaderSource, options: nil)
        } catch {
            CurlLog.log("metal: shader compile FAILED: \(error)")
            return nil
        }
        CurlLog.log("metal: shader compiled")
        guard let vertexFn = library.makeFunction(name: "curlVertex"),
              let fragmentFn = library.makeFunction(name: "curlFragment") else { return nil }

        let vertexDescriptor = MTLVertexDescriptor()
        vertexDescriptor.attributes[0].format = .float2
        vertexDescriptor.attributes[0].offset = 0
        vertexDescriptor.attributes[0].bufferIndex = 0
        vertexDescriptor.layouts[0].stride = MemoryLayout<SIMD2<Float>>.stride

        var pipelines: [Int: MTLRenderPipelineState] = [:]
        let candidateSamples = [1, 2, 4].filter { $0 == 1 || device.supportsTextureSampleCount($0) }
        for sampleCount in candidateSamples {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = vertexFn
            descriptor.fragmentFunction = fragmentFn
            descriptor.vertexDescriptor = vertexDescriptor
            descriptor.rasterSampleCount = sampleCount
            if let colorAttachment = descriptor.colorAttachments[0] {
                colorAttachment.pixelFormat = .bgra8Unorm
                // 启用标准 Source-Over Alpha 混合：支持滑动卡片圆角亚像素抗锯齿透出底层页，
                // 卷页等不透明片元 alpha=1 时结果与关闭混合完全一致。
                colorAttachment.isBlendingEnabled = true
                colorAttachment.rgbBlendOperation = .add
                colorAttachment.alphaBlendOperation = .add
                colorAttachment.sourceRGBBlendFactor = .sourceAlpha
                colorAttachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
                colorAttachment.sourceAlphaBlendFactor = .one
                colorAttachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            descriptor.depthAttachmentPixelFormat = .depth32Float
            if let state = try? device.makeRenderPipelineState(descriptor: descriptor) {
                pipelines[sampleCount] = state
            }
        }
        guard pipelines[1] != nil else { return nil }

        // Mipmap 线性过滤 + 8x 各向异性过滤：消除卷曲弧面与背面透字的斜角文字闪烁/摩尔纹。
        let samplerDescriptor = MTLSamplerDescriptor()
        samplerDescriptor.minFilter = .linear
        samplerDescriptor.magFilter = .linear
        samplerDescriptor.mipFilter = .linear
        samplerDescriptor.maxAnisotropy = 8
        samplerDescriptor.sAddressMode = .clampToEdge
        samplerDescriptor.tAddressMode = .clampToEdge
        guard let samplerState = device.makeSamplerState(descriptor: samplerDescriptor) else { return nil }

        let depthDescriptor = MTLDepthStencilDescriptor()
        depthDescriptor.depthCompareFunction = .lessEqual
        depthDescriptor.isDepthWriteEnabled = true
        guard let depthState = device.makeDepthStencilState(descriptor: depthDescriptor) else { return nil }

        let flatDepthDescriptor = MTLDepthStencilDescriptor()
        flatDepthDescriptor.depthCompareFunction = .always
        flatDepthDescriptor.isDepthWriteEnabled = false
        guard let flatDepthState = device.makeDepthStencilState(descriptor: flatDepthDescriptor) else { return nil }

        // 卷曲网格：72×96 单元（13,824 三角形）。卷筒中段直径跨 ~12 格、最小端仍跨 ~6 格，
        // 斜向折痕保持平滑曲率，同时比 96×128 减少约 44% 顶点计算。
        let cols = 72, rows = 96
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
        indices.reserveCapacity(cols * rows * 6)
        for j in 0..<rows {
            for i in 0..<cols {
                let a = UInt16(j * (cols + 1) + i)
                let b = a + 1
                let c = a + UInt16(cols + 1)
                let d = c + 1
                indices.append(contentsOf: [a, c, b, b, c, d])
            }
        }
        let flatVertices: [SIMD2<Float>] = [
            SIMD2(0, 0), SIMD2(1, 0),
            SIMD2(0, 1), SIMD2(1, 1)
        ]
        let flatIndices: [UInt16] = [0, 2, 1, 1, 2, 3]
        guard let vertexBuffer = device.makeBuffer(
            bytes: vertices,
            length: vertices.count * MemoryLayout<SIMD2<Float>>.stride,
            options: .storageModeShared
        ),
        let indexBuffer = device.makeBuffer(
            bytes: indices,
            length: indices.count * MemoryLayout<UInt16>.stride,
            options: .storageModeShared
        ),
        let flatVertexBuffer = device.makeBuffer(
            bytes: flatVertices,
            length: flatVertices.count * MemoryLayout<SIMD2<Float>>.stride,
            options: .storageModeShared
        ),
        let flatIndexBuffer = device.makeBuffer(
            bytes: flatIndices,
            length: flatIndices.count * MemoryLayout<UInt16>.stride,
            options: .storageModeShared
        ) else { return nil }

        let built = SharedResources(
            pipelinesBySampleCount: pipelines,
            samplerState: samplerState,
            depthState: depthState,
            flatDepthState: flatDepthState,
            vertexBuffer: vertexBuffer,
            indexBuffer: indexBuffer,
            indexCount: indices.count,
            flatVertexBuffer: flatVertexBuffer,
            flatIndexBuffer: flatIndexBuffer
        )
        sharedLock.lock()
        let stored: SharedResources
        if let existing = sharedCache[cacheKey] {
            stored = existing
        } else {
            sharedCache[cacheKey] = built
            stored = built
        }
        sharedLock.unlock()
        return makeRenderer(device: device, queue: queue, resources: stored)
    }

    public func supportsSampleCount(_ sampleCount: Int) -> Bool {
        pipelinesBySampleCount[sampleCount] != nil
    }

    public func resolvedSampleCount(for requested: Int) -> Int {
        if pipelinesBySampleCount[requested] != nil { return requested }
        return 1
    }

    // MARK: - 纹理上传与纯白检测

    public func makeTexture(from view: UIView?) -> MTLTexture? {
        guard let view, view.bounds.width > 1, view.bounds.height > 1 else { return nil }
        if let snapshot = view as? CurlSnapshotView {
            // CR-321：纯白/极简页面是合法内容（加载中白屏已由宿主 isLoading 拦截），不再按像素拒绝。
            if let prebuilt = snapshot.prebuiltTexture {
                CurlLog.log("raster: prebuilt \(prebuilt.width)x\(prebuilt.height)")
                return prebuilt
            }
        }
        // 快照位图优先取 layer.contents；drawHierarchy 对未上窗视图可能渲染不出内容。
        var sourceImage: CGImage?
        var fromContents = false
        if let contents = view.layer.contents {
            let ref = contents as AnyObject
            if CFGetTypeID(ref) == CGImage.typeID {
                sourceImage = unsafeBitCast(ref, to: CGImage.self)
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
        if Self.isBlank(cgImage) { CurlLog.log("raster: blank image accepted (diagnostic only)") }
        guard let texture = Self.uploadTexture(
            device: device,
            cgImage: cgImage,
            commandQueue: queue,
            executionGuard: executionGuard
        ) else { return nil }
        CurlLog.log("raster: \(type(of: view)) -> \(cgImage.width)x\(cgImage.height) mips=\(texture.mipmapLevelCount)")
        return texture
    }

    /// 原子校验后台守卫并创建/上传纹理：仅在成功拿到 GPU 命令许可且创建了 CommandBuffer 时才分配 `mipmapped: true`，
    /// 若 Blit 编码器创建失败则回退单层纹理，彻底杜绝 Mip 1..N 层未初始化导致的斜角花屏。
    nonisolated private static func createAndUploadTexture(
        device: MTLDevice,
        width: Int,
        height: Int,
        commandQueue: MTLCommandQueue?,
        executionGuard: MetalExecutionGuard?,
        uploadLevel0: (MTLTexture) -> Void
    ) -> MTLTexture? {
        // CR-326：只要提供 commandQueue 就分配完整 Mip 链；退后台期间不提交 Blit，改由守卫记录、回前台补生成。
        let wantsMipmaps = commandQueue != nil && max(width, height) > 1
        var blitBuffer: MTLCommandBuffer?
        var acquiredGuard = false
        if wantsMipmaps, let commandQueue {
            if let executionGuard {
                if executionGuard.beginGPUWork() {
                    acquiredGuard = true
                    blitBuffer = commandQueue.makeCommandBuffer()
                    if blitBuffer == nil {
                        executionGuard.endGPUWork()
                        acquiredGuard = false
                    }
                }
            } else {
                blitBuffer = commandQueue.makeCommandBuffer()
            }
        }
        // 必须与 CurlMetalView 的 drawable 像素格式一致（都是非 sRGB 的 bgra8Unorm）：
        // 纹理用 _srgb 会把采样值线性化，而 drawable 不做编码，写出去就是压暗的中间调，
        // 整页颜色与真实阅读视图对不上；clearColor / paper 又是按 sRGB 原值写入的。
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: wantsMipmaps
        )
        descriptor.usage = [.shaderRead]
        guard let texture = device.makeTexture(descriptor: descriptor) else {
            if acquiredGuard { executionGuard?.endGPUWork() }
            return nil
        }
        uploadLevel0(texture)

        if let commandBuffer = blitBuffer, texture.mipmapLevelCount > 1 {
            if let blit = commandBuffer.makeBlitCommandEncoder() {
                if acquiredGuard, let executionGuard {
                    commandBuffer.addCompletedHandler { _ in
                        executionGuard.endGPUWork()
                    }
                }
                blit.generateMipmaps(for: texture)
                blit.endEncoding()
                commandBuffer.commit()
                return texture
            }
            if acquiredGuard { executionGuard?.endGPUWork() }
            let fallbackDesc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm,
                width: width,
                height: height,
                mipmapped: false
            )
            fallbackDesc.usage = [.shaderRead]
            guard let fallback = device.makeTexture(descriptor: fallbackDesc) else { return nil }
            uploadLevel0(fallback)
            return fallback
        }
        if acquiredGuard { executionGuard?.endGPUWork() }
        if wantsMipmaps, blitBuffer == nil, texture.mipmapLevelCount > 1,
           let commandQueue, let executionGuard {
            executionGuard.enqueueMipmapGeneration(for: texture, commandQueue: commandQueue)
        }
        return texture
    }

    /// 线程安全的 GPU 纹理上传：当 `CGImage` 已是 32 位 BGRA 小端格式时直接零拷贝读取像素缓冲，
    /// 省去 12MB 临时缓冲分配与全屏 CPU `CGContext.draw`；前台提供 `commandQueue` 时自动生成 Mipmap 链。
    public nonisolated static func uploadTexture(
        device: MTLDevice,
        cgImage: CGImage,
        commandQueue: MTLCommandQueue? = nil,
        executionGuard: MetalExecutionGuard? = nil
    ) -> MTLTexture? {
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        // 零拷贝快速路径：UIGraphicsImageRenderer / BGRA CGContext 产出的位图直接上送 Metal。
        let alphaInfo = cgImage.alphaInfo
        let byteOrder = cgImage.bitmapInfo.intersection(.byteOrderMask)
        let isBGRA32 = cgImage.bitsPerComponent == 8
            && cgImage.bitsPerPixel == 32
            && byteOrder == .byteOrder32Little
            && (alphaInfo == .premultipliedFirst || alphaInfo == .noneSkipFirst)
            && cgImage.colorSpace?.model == .rgb
            && cgImage.bytesPerRow >= width * 4
        if isBGRA32,
           let cfData = cgImage.dataProvider?.data,
           let ptr = CFDataGetBytePtr(cfData),
           CFDataGetLength(cfData) >= cgImage.bytesPerRow * height {
            return createAndUploadTexture(
                device: device,
                width: width,
                height: height,
                commandQueue: commandQueue,
                executionGuard: executionGuard
            ) { texture in
                texture.replace(
                    region: MTLRegionMake2D(0, 0, width, height),
                    mipmapLevel: 0,
                    withBytes: ptr,
                    bytesPerRow: cgImage.bytesPerRow
                )
            }
        }

        let bytesPerRow = width * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * height)
        guard let context = CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        return createAndUploadTexture(
            device: device,
            width: width,
            height: height,
            commandQueue: commandQueue,
            executionGuard: executionGuard
        ) { texture in
            texture.replace(
                region: MTLRegionMake2D(0, 0, width, height),
                mipmapLevel: 0,
                withBytes: data,
                bytesPerRow: bytesPerRow
            )
        }
    }

    /// 线程安全的整屏快照合成 + 纯白检测 + Metal 纹理直传（可选 GPU Blit Mipmap）：
    /// 在单次 BGRA32 `CGContext` 像素缓冲内完成整页合成，并直接将该缓冲 `texture.replace` 到 GPU，
    /// 主线程耗时从 25–40ms 降至 <0.1ms，彻底消除 120Hz 卷页动画中的主线程掉帧。
    public nonisolated static func buildCompositeSnapshot(
        device: MTLDevice?,
        bounds: CGRect,
        scale: CGFloat,
        primaryBG: SIMD4<Float>,
        items: [CurlCompositeItem],
        fillBandsForMultiple: Bool,
        commandQueue: MTLCommandQueue? = nil,
        executionGuard: MetalExecutionGuard? = nil
    ) -> (cgImage: CGImage, texture: MTLTexture?, isBlank: Bool)? {
        let safeScale = max(scale, 1)
        let pixelW = max(1, Int(round(bounds.width * safeScale)))
        let pixelH = max(1, Int(round(bounds.height * safeScale)))
        let bytesPerRow = pixelW * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * pixelH)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &data,
            width: pixelW,
            height: pixelH,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        // 未翻转的 CGContext 中 y=0 在底边、像素缓冲第 0 行在顶边，与 UIImage/MTLTexture 方向一致。
        let fullRect = CGRect(x: 0, y: 0, width: pixelW, height: pixelH)
        context.setFillColor(
            red: CGFloat(primaryBG.x),
            green: CGFloat(primaryBG.y),
            blue: CGFloat(primaryBG.z),
            alpha: 1
        )
        context.fill(fullRect)

        let boundsH = bounds.height
        for item in items {
            if fillBandsForMultiple && items.count > 1 {
                let bandX = (item.frame.minX - bounds.minX) * safeScale
                let bandW = item.frame.width * safeScale
                context.setFillColor(
                    red: CGFloat(item.bgColor.x),
                    green: CGFloat(item.bgColor.y),
                    blue: CGFloat(item.bgColor.z),
                    alpha: 1
                )
                context.fill(CGRect(x: bandX, y: 0, width: bandW, height: CGFloat(pixelH)))
            }
            let drawX = (item.frame.minX - bounds.minX) * safeScale
            let drawY = (boundsH - (item.frame.maxY - bounds.minY)) * safeScale
            let drawW = item.frame.width * safeScale
            let drawH = item.frame.height * safeScale
            context.draw(item.cgImage, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        }

        guard let cgImage = context.makeImage() else { return nil }
        let blank = isBlank(cgImage)
        var texture: MTLTexture?
        // CR-321：纯白/极简页同样是合法画面，仍照常上传纹理供卷页使用。
        if let device {
            texture = createAndUploadTexture(
                device: device,
                width: pixelW,
                height: pixelH,
                commandQueue: commandQueue,
                executionGuard: executionGuard
            ) { created in
                created.replace(
                    region: MTLRegionMake2D(0, 0, pixelW, pixelH),
                    mipmapLevel: 0,
                    withBytes: data,
                    bytesPerRow: bytesPerRow
                )
            }
        }
        return (cgImage, texture, blank)
    }

    /// 纯白/纯色图检测：截到未渲染画面时宁可隐藏 Metal 层露出真实页面，也不盖白图。
    /// 用 64×64 面积平均降采样：最近邻点采样（.none + 32×32）只取 1024 个像素点，
    /// 一整页只有一行短标题时可能全部落在留白上，把真实内容误判成空白。
    public nonisolated static func isBlank(_ cgImage: CGImage) -> Bool {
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

    // MARK: - 编码与呈现

    private func encode(
        encoder: MTLRenderCommandEncoder,
        viewportSize: SIMD2<Float>,
        underlying: CurlSheetDraw?,
        sheets: [CurlSheetDraw],
        sampleCount: Int
    ) {
        guard let activePipeline = pipelinesBySampleCount[sampleCount] ?? pipelinesBySampleCount[1] else { return }
        encoder.setRenderPipelineState(activePipeline)
        encoder.setFragmentSamplerState(samplerState, index: 0)
        // 第一层：静止底层页（仅 2 个三角形的平面四边形 + 关闭深度写入）。
        if let base = underlying {
            encoder.setDepthStencilState(flatDepthState)
            encoder.setVertexBuffer(flatVertexBuffer, offset: 0, index: 0)
            var baseUniforms = base.uniforms
            if baseUniforms.mode <= 0.5 {
                baseUniforms.progress = 0
            }
            baseUniforms.isUnderlying = 1
            encoder.setVertexBytes(&baseUniforms, length: MemoryLayout<CurlUniforms>.stride, index: 1)
            encoder.setFragmentBytes(&baseUniforms, length: MemoryLayout<CurlUniforms>.stride, index: 1)
            encoder.setFragmentTexture(base.texture, index: 0)
            encoder.drawIndexedPrimitives(
                type: .triangle,
                indexCount: 6,
                indexType: .uint16,
                indexBuffer: flatIndexBuffer,
                indexBufferOffset: 0
            )
        }

        // 第二层及多层退场叠页（最多 4 张并发：1 张活动页 + 3 张退场白纸页）：按物理从下到上顺序绘制。
        // 卷页模式在多页重叠期间用 MTLViewport 硬件深度均分 [0, 1] 区间（含 0.01 安全隔离缝），
        // 单次 TBDR RenderPass 内彻底隔离多张 3D 圆锥纸卷的深度写入，零穿模且稳 120fps。
        let multiSheet = sheets.count > 1
        let band = multiSheet ? (1.0 / Double(sheets.count)) : 1.0
        for (index, rawSheet) in sheets.enumerated() {
            var uniforms = rawSheet.uniforms
            if uniforms.mode > 0.5 {
                if underlying != nil && uniforms.progress >= 0.9999 { continue }
                encoder.setDepthStencilState(flatDepthState)
                encoder.setVertexBuffer(flatVertexBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<CurlUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CurlUniforms>.stride, index: 1)
                encoder.setFragmentTexture(rawSheet.texture, index: 0)
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: 6,
                    indexType: .uint16,
                    indexBuffer: flatIndexBuffer,
                    indexBufferOffset: 0
                )
                continue
            }
            if multiSheet {
                let slot = Double(sheets.count - 1 - index)
                let zNear = slot * band + (slot > 0 ? 0.01 : 0.0)
                let zFar = (slot + 1.0) * band - (slot < Double(sheets.count - 1) ? 0.01 : 0.0)
                encoder.setViewport(MTLViewport(
                    originX: 0,
                    originY: 0,
                    width: Double(viewportSize.x),
                    height: Double(viewportSize.y),
                    znear: zNear,
                    zfar: zFar
                ))
            }
            encoder.setDepthStencilState(depthState)
            if uniforms.progress <= 0.0001 {
                encoder.setVertexBuffer(flatVertexBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<CurlUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CurlUniforms>.stride, index: 1)
                encoder.setFragmentTexture(rawSheet.texture, index: 0)
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: 6,
                    indexType: .uint16,
                    indexBuffer: flatIndexBuffer,
                    indexBufferOffset: 0
                )
            } else {
                encoder.setVertexBuffer(vertexBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&uniforms, length: MemoryLayout<CurlUniforms>.stride, index: 1)
                encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CurlUniforms>.stride, index: 1)
                encoder.setFragmentTexture(rawSheet.texture, index: 0)
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: indexCount,
                    indexType: .uint16,
                    indexBuffer: indexBuffer,
                    indexBufferOffset: 0
                )
            }
        }
    }

    /// 呈现到宿主 MetalView；返回非空字符串表示被前置条件阻断的原因（绝不在跳过前取 drawable）。
    public func render(
        to metalView: CurlMetalView,
        viewportSize: SIMD2<Float>,
        underlying: CurlSheetDraw?,
        sheets: [CurlSheetDraw],
        clearColor: UIColor
    ) -> String? {
        guard executionGuard.beginGPUWork() else { return "backgrounded" }
        guard inFlightSemaphore.wait(timeout: .now()) == .success else {
            executionGuard.endGPUWork()
            skippedInFlightFrames += 1
            return "in-flight busy"
        }

        let targetSamples = resolvedSampleCount(for: qualityProfile.sampleCount)
        metalView.ensureAttachments(sampleCount: targetSamples)
        guard let depthTex = metalView.depthTexture else {
            inFlightSemaphore.signal()
            executionGuard.endGPUWork()
            return "no depth texture"
        }
        let useMSAA = targetSamples > 1 && metalView.msaaColorTexture != nil
        let effectiveSamples = useMSAA ? targetSamples : 1

        guard let drawable = metalView.nextDrawable() else {
            inFlightSemaphore.signal()
            executionGuard.endGPUWork()
            return "no drawable"
        }

        let pass = MTLRenderPassDescriptor()
        let c = CurlGeometry.rgbaComponents(of: clearColor)
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColor(
            red: Double(c.x),
            green: Double(c.y),
            blue: Double(c.z),
            alpha: 1
        )
        if useMSAA, let msaaTex = metalView.msaaColorTexture {
            pass.colorAttachments[0].texture = msaaTex
            pass.colorAttachments[0].resolveTexture = drawable.texture
            pass.colorAttachments[0].storeAction = .multisampleResolve
        } else {
            pass.colorAttachments[0].texture = drawable.texture
            pass.colorAttachments[0].storeAction = .store
        }
        pass.depthAttachment.texture = depthTex
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .dontCare

        guard let commandBuffer = queue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: pass) else {
            inFlightSemaphore.signal()
            executionGuard.endGPUWork()
            return "no encoder"
        }

        let semaphore = inFlightSemaphore
        let guardRef = executionGuard
        commandBuffer.addCompletedHandler { _ in
            semaphore.signal()
            guardRef.endGPUWork()
        }

        encode(
            encoder: encoder,
            viewportSize: viewportSize,
            underlying: underlying,
            sheets: sheets,
            sampleCount: effectiveSamples
        )
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
        return nil
    }

    #if DEBUG
    /// 离屏渲染单帧卷页画面（支持单页及双页退场叠层），供 CI 单测断言与截图导出。
    public func renderOffscreen(
        width: Int,
        height: Int,
        underlying: CurlSheetDraw?,
        sheets: [CurlSheetDraw],
        clearColor: UIColor
    ) -> UIImage? {
        let colorDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        colorDescriptor.usage = [.renderTarget, .shaderRead]
        colorDescriptor.storageMode = .shared
        let depthDescriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .depth32Float,
            width: width,
            height: height,
            mipmapped: false
        )
        depthDescriptor.usage = [.renderTarget]
        depthDescriptor.storageMode = .private
        guard let color = device.makeTexture(descriptor: colorDescriptor),
              let depth = device.makeTexture(descriptor: depthDescriptor),
              let commandBuffer = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        let clear = CurlGeometry.rgbaComponents(of: clearColor)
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
        let viewportSize = SIMD2<Float>(Float(width), Float(height))
        encode(encoder: encoder, viewportSize: viewportSize, underlying: underlying, sheets: sheets, sampleCount: 1)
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
}

/// CAMetalLayer 宿主视图：按需渲染（手势 / 动画驱动），支持 Apple GPU `.memoryless` 零显存 MSAA 与深度附件。
public final class CurlMetalView: UIView {
    public override class var layerClass: AnyClass { CAMetalLayer.self }
    public var metalLayer: CAMetalLayer { layer as! CAMetalLayer }
    public var depthTexture: MTLTexture?
    public var msaaColorTexture: MTLTexture?
    /// 尺寸变化后通知外部重绘：否则旋转 / 边距变化后会一直显示拉伸的旧帧。
    public var onDrawableSizeChanged: (() -> Void)?
    private var lastDrawableSize: CGSize = .zero
    private var activeSampleCount: Int = 1
    public var canvasColor: UIColor = .white {
        didSet { backgroundColor = canvasColor }
    }

    public init(device: MTLDevice) {
        super.init(frame: .zero)
        metalLayer.device = device
        metalLayer.pixelFormat = .bgra8Unorm
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        backgroundColor = .white
    }

    public required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? UIScreen.main.scale
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        let pixelW = max(1, Int(round(size.width * scale)))
        let pixelH = max(1, Int(round(size.height * scale)))
        let targetSize = CGSize(width: pixelW, height: pixelH)
        metalLayer.drawableSize = targetSize
        ensureAttachments(sampleCount: activeSampleCount)
        if targetSize != lastDrawableSize {
            lastDrawableSize = targetSize
            onDrawableSizeChanged?()
        }
    }

    public func ensureAttachments(sampleCount: Int) {
        let clampedSamples = max(1, sampleCount)
        activeSampleCount = clampedSamples
        let size = metalLayer.drawableSize
        let pixelW = Int(size.width)
        let pixelH = Int(size.height)
        guard pixelW > 0, pixelH > 0, let device = metalLayer.device else { return }
        let transientStorage: MTLStorageMode = device.supportsFamily(.apple1) ? .memoryless : .private

        let needsDepthRebuild = depthTexture == nil
            || depthTexture!.width != pixelW
            || depthTexture!.height != pixelH
            || depthTexture!.sampleCount != clampedSamples
        if needsDepthRebuild {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .depth32Float,
                width: pixelW,
                height: pixelH,
                mipmapped: false
            )
            desc.textureType = clampedSamples > 1 ? .type2DMultisample : .type2D
            desc.sampleCount = clampedSamples
            desc.usage = [.renderTarget]
            desc.storageMode = transientStorage
            if let tex = device.makeTexture(descriptor: desc) {
                depthTexture = tex
            } else if transientStorage == .memoryless {
                desc.storageMode = .private
                depthTexture = device.makeTexture(descriptor: desc)
            } else {
                depthTexture = nil
            }
        }

        if clampedSamples > 1 {
            let needsMSAARebuild = msaaColorTexture == nil
                || msaaColorTexture!.width != pixelW
                || msaaColorTexture!.height != pixelH
                || msaaColorTexture!.sampleCount != clampedSamples
            if needsMSAARebuild {
                let desc = MTLTextureDescriptor.texture2DDescriptor(
                    pixelFormat: .bgra8Unorm,
                    width: pixelW,
                    height: pixelH,
                    mipmapped: false
                )
                desc.textureType = .type2DMultisample
                desc.sampleCount = clampedSamples
                desc.usage = [.renderTarget]
                desc.storageMode = transientStorage
                if let tex = device.makeTexture(descriptor: desc) {
                    msaaColorTexture = tex
                } else if transientStorage == .memoryless {
                    desc.storageMode = .private
                    msaaColorTexture = device.makeTexture(descriptor: desc)
                } else {
                    msaaColorTexture = nil
                }
            }
        } else {
            msaaColorTexture = nil
        }
    }

    public func nextDrawable() -> CAMetalDrawable? {
        metalLayer.nextDrawable()
    }
}
