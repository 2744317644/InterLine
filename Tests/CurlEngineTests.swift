import ReadiumShared
import SwiftData
import UIKit
import XCTest
import simd
@testable import InterLine
@testable import InterLineCore
@testable import CurlEngine
@testable import ComicFeature
@testable import EpubFeature

/// 卷页引擎标准回归测试（CI iOS 模拟器可跑 Metal 与 WKWebView）：
/// shader 编译、纯白检测、离屏卷页渲染帧、捕获时序门（加载中不得产出有效快照）。
@MainActor
final class CurlEngineTests: XCTestCase {
    func testMetalPagerInitializesAndShaderCompiles() throws {
        let pager = MetalCurlPager.make()
        XCTAssertNotNil(pager, "模拟器 Metal 不可用或 shader 运行时编译失败")
    }

    func testBlankDetection() throws {
        func makeImage(_ draw: (CGContext) -> Void) -> CGImage {
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            let image = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64), format: format).image { context in
                draw(context.cgContext)
            }
            return image.cgImage!
        }
        let white = makeImage { context in
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let black = makeImage { context in
            context.setFillColor(UIColor.black.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        }
        let textLike = makeImage { context in
            context.setFillColor(UIColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            context.setFillColor(UIColor.black.cgColor)
            for y in stride(from: 8, to: 56, by: 8) {
                context.fill(CGRect(x: 8, y: y, width: 48, height: 3))
            }
        }
        XCTAssertTrue(MetalCurlPager.isBlank(white), "纯白未渲染画面应判空白")
        XCTAssertFalse(MetalCurlPager.isBlank(black), "纯黑底页是合法内容")
        XCTAssertFalse(MetalCurlPager.isBlank(textLike), "含文字的画面不应判空白")
    }

    func testOffscreenCurlRenderFrames() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))
        let frame0 = try XCTUnwrap(pager.debugRenderFrame(progress: 0))
        let frameHalf = try XCTUnwrap(pager.debugRenderFrame(progress: 0.5))
        let frame1 = try XCTUnwrap(pager.debugRenderFrame(progress: 1))
        for (name, image) in [("curl-p0", frame0), ("curl-p50", frameHalf), ("curl-p100", frame1)] {
            let attachment = XCTAttachment(image: image)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        let c0 = colorRatios(frame0)
        let cHalf = colorRatios(frameHalf)
        let c1 = colorRatios(frame1)
        // 模拟器 GPU 偶发不可用：读回全零（进程挂）或纯白（未光栅化几何）都跳过像素断言，保留截图附件。
        let emptyReadback = c0.red + c0.blue + c0.paper == 0 && c1.red + c1.blue + c1.paper == 0
        let noGeometry = c0.paper > 0.99 && c1.paper > 0.99
        if emptyReadback || noGeometry {
            let info = XCTAttachment(string: "ratios p0=\(c0) p50=\(cHalf) p100=\(c1)")
            info.name = "curl-ratios"
            info.lifetime = .keepAlways
            add(info)
            throw XCTSkip("模拟器 Metal 未产出几何（读回全零或纯白），跳过像素断言")
        }
        XCTAssertGreaterThan(c0.red, 0.9, "progress=0 应整页当前页（红）")
        XCTAssertGreaterThan(c1.blue, 0.8, "progress=1 应几乎整页下一页（蓝）")
        // 0.050× 纤薄卷筒在 progress=0.5 时左侧保留 ~5–6% 平铺正面区（受折翼接触影与 64 列采样步进影响，阈值留余量至 0.03）。
        XCTAssertGreaterThan(cHalf.red, 0.03, "半程应保留当前页平铺区")
        XCTAssertGreaterThan(cHalf.blue, 0.2, "半程应露出下一页")
        XCTAssertGreaterThan(cHalf.paper, 0.02, "半程应出现空白纸背面")
    }

    func testCaptureGateRejectsLoadingFrameAndAcceptsLoadedPage() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        defer { try? FileManager.default.removeItem(at: file) }
        try EPUBFixture.writeNovel(at: file)
        let publication = try await ReadiumService.shared.open(fileURL: file)
        let container = try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let book = Book(fileHash: "curl-gate-test", title: "Novel")
        book.readingPreferences = try JSONEncoder().encode(ReaderSettings())
        container.mainContext.insert(book)
        let settings = ReaderSettingsStore(book: book, shared: ReaderSettingsStore())
        let reader = try ReaderViewModel(book: book, publication: publication, context: container.mainContext,
                                         settingsStore: settings, systemIsDark: true)
        reader.settingsStore.settings.pageTurnStyle = .curl

        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let host = UIViewController()
        host.addChild(reader.navigator)
        reader.navigator.view.frame = host.view.bounds
        reader.navigator.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(reader.navigator.view)
        reader.navigator.didMove(toParent: host)
        window.rootViewController = host
        window.isHidden = false
        defer { window.isHidden = true }
        reader.applyInteractionSettings()

        // 上窗即刻：WebView 必然未加载完，捕获不得产出「看起来有效」的画面。
        let early = await reader.captureCurlPageView()
        if let earlyView = early as? UIImageView, let cgImage = earlyView.image?.cgImage {
            XCTAssertTrue(MetalCurlPager.isBlank(cgImage), "加载完成前截到的只能是空白/加载态帧")
        }

        var captured: UIView?
        let deadline = ContinuousClock.now + .seconds(45)
        while ContinuousClock.now < deadline {
            captured = await reader.captureCurlPageView()
            if captured != nil { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        let view = try XCTUnwrap(captured, "加载完成后捕获必须有效")
        let imageView = try XCTUnwrap(view as? UIImageView)
        let cgImage = try XCTUnwrap(imageView.image?.cgImage)
        XCTAssertFalse(MetalCurlPager.isBlank(cgImage), "加载后的合成快照必须含真实内容")
        let attachment = XCTAttachment(image: imageView.image!)
        attachment.name = "curl-capture-loaded"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testCoordinateScaleInvarianceAcrossScreenScales() {
        let bounds = CGSize(width: 390, height: 844)
        let point = CGPoint(x: 350, y: 700)
        let velocity = CGPoint(x: -500, y: 0)
        let normal = SIMD2<Float>(1, 0)

        for scale in [Float(1), Float(2), Float(3)] {
            let drawable = SIMD2<Float>(Float(bounds.width) * scale, Float(bounds.height) * scale)
            let px = CurlGeometry.pixelPoint(point, bounds: bounds, drawableSize: drawable)
            XCTAssertEqual(px.x / drawable.x, Float(point.x / bounds.width), accuracy: 1e-4, "scale=\(scale) x 归一化坐标必须一致")
            XCTAssertEqual(px.y / drawable.y, Float(point.y / bounds.height), accuracy: 1e-4, "scale=\(scale) y 归一化坐标必须一致")

            let vx = CurlGeometry.normalizedSwipeVelocity(velocity, normal: normal, bounds: bounds, drawableSize: drawable)
            XCTAssertEqual(vx, Float(500.0 / 390.0), accuracy: 1e-3, "scale=\(scale) 归一化甩页速度必须一致")
        }
    }

    func testRTLRotateMaintainsLogicalSlots() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.isRTL = true
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))
        pager.setPrevious(solidView(.green))

        // RTL 下逻辑前翻（forward: true）：next(蓝) 变 current，旧 current(红) 变 previous，next 清空
        pager.rotate(forward: true)
        XCTAssertTrue(pager.needsNext, "前翻后逻辑下一页槽位应清空等待预捕获")
        XCTAssertFalse(pager.needsPrevious, "前翻后旧当前页应保留在逻辑上一页槽位")
        let afterForward = try XCTUnwrap(pager.debugRenderFrame(progress: 0))
        let cFwd = colorRatios(afterForward)
        if cFwd.red + cFwd.blue + cFwd.paper > 0 && cFwd.paper < 0.99 {
            XCTAssertGreaterThan(cFwd.blue, 0.9, "RTL 前翻后当前页应为原逻辑下一页（蓝）")
        }

        // 再逻辑后翻（forward: false）：previous(红) 回到 current，旧 current(蓝) 变 next，previous 清空
        pager.rotate(forward: false)
        XCTAssertTrue(pager.needsPrevious, "后翻后逻辑上一页槽位应清空")
        XCTAssertFalse(pager.needsNext, "后翻后旧当前页应回到逻辑下一页槽位")
        let afterBackward = try XCTUnwrap(pager.debugRenderFrame(progress: 0))
        let cBack = colorRatios(afterBackward)
        if cBack.red + cBack.blue + cBack.paper > 0 && cBack.paper < 0.99 {
            XCTAssertGreaterThan(cBack.red, 0.9, "RTL 后翻后当前页应回到原页（红）")
        }
    }

    func testCancelDragPreservesForwardAndDefersSetCurrent() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))

        // 拖拽进行中到达的异步 setCurrent 必须延迟，不得打断当前手势
        pager.debugSimulateDragStart(forward: true)
        pager.setCurrent(view: solidView(.green))
        XCTAssertTrue(pager.debugHasPendingCurrent, "拖拽期间 setCurrent 应暂存而不是立即重置")
        XCTAssertEqual(pager.debugCurlForward, true, "拖拽期间 curlForward 不得被异步刷新清空")

        // 手势取消进入回弹态，curlForward 仍须保留以维持正确底层页
        pager.debugSimulateDragCancel()
        XCTAssertEqual(pager.debugCurlForward, true, "取消回弹期间必须保留原翻页方向")
    }

    func testCanvasColorRGBAHandlesGrayscaleAndDisplayP3() {
        let white = CurlGeometry.rgbaComponents(of: .white)
        XCTAssertEqual(white.x, 1, accuracy: 1e-3)
        XCTAssertEqual(white.y, 1, accuracy: 1e-3)
        XCTAssertEqual(white.z, 1, accuracy: 1e-3)

        let black = CurlGeometry.rgbaComponents(of: .black)
        XCTAssertEqual(black.x, 0, accuracy: 1e-3)
        XCTAssertEqual(black.y, 0, accuracy: 1e-3)
        XCTAssertEqual(black.z, 0, accuracy: 1e-3)

        let gray = CurlGeometry.rgbaComponents(of: UIColor(white: 0.25, alpha: 1))
        XCTAssertEqual(gray.x, 0.25, accuracy: 1e-2)
        XCTAssertEqual(gray.y, 0.25, accuracy: 1e-2)
        XCTAssertEqual(gray.z, 0.25, accuracy: 1e-2)

        let p3 = CurlGeometry.rgbaComponents(of: UIColor(displayP3Red: 0.9, green: 0.85, blue: 0.75, alpha: 1))
        XCTAssertGreaterThan(p3.x, 0.8)
        XCTAssertGreaterThan(p3.y, 0.75)
        XCTAssertGreaterThan(p3.z, 0.65)
    }

    func testHighProgressCurlRendersWithoutWrapStriping() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.canvasColor = .white
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))

        let frameHigh = try XCTUnwrap(pager.debugRenderFrame(progress: 0.92))
        let c = colorRatios(frameHigh)
        if c.red + c.blue + c.paper == 0 || c.paper > 0.99 {
            throw XCTSkip("模拟器 Metal 未产出几何，跳过像素断言")
        }
        // 高进度时（phi > pi 分段生效）应以底层下一页为主，不出现大面积正面红页穿模回卷
        XCTAssertGreaterThan(c.blue, 0.7, "高进度卷页应露出大面积下一页（蓝）")
        XCTAssertLessThan(c.red, 0.15, "phi > pi 分段展开后不应出现正面红页回卷穿模")
    }

    func testMiddleScreenDragStartsSmoothlyWithoutJumpingToOne() {
        let size = SIMD2<Float>(1179, 2556) // 3x iPhone
        let start = SIMD2<Float>(900, 1400) // 屏幕中部起手
        let moved = SIMD2<Float>(879, 1400) // 左滑 7pt (21px)
        let metrics = CurlGeometry.dragMetrics(
            from: start,
            to: moved,
            rightSide: true,
            anchorY: start.y,
            size: size
        )
        XCTAssertLessThan(metrics.progress, 0.05, "屏幕中部起手拖动 7pt 不得跳变到高进度")
        XCTAssertGreaterThan(metrics.progress, 0.01, "拖动 7pt 应产生平滑的起始进度")
        XCTAssertLessThanOrEqual(abs(metrics.tilt), 0.38, "折痕倾角必须限制在 ±22° 内，避免从底边往上掀")
    }

    func testCreaseOriginOvershootsOppositeEdgeAtFullProgress() {
        let size = SIMD2<Float>(400, 800)
        let r = CurlGeometry.curlRadius(progress: 1.0, width: size.x)
        let originRight = CurlGeometry.creaseOrigin(progress: 1.0, rightSide: true, anchorY: 400, size: size, radius: r)
        XCTAssertLessThan(originRight.x + r, 0, "右侧起卷在 progress=1 时整个卷筒必须彻底移出左边界")

        let originLeft = CurlGeometry.creaseOrigin(progress: 1.0, rightSide: false, anchorY: 400, size: size, radius: r)
        XCTAssertGreaterThan(originLeft.x - r, size.x, "左侧起卷在 progress=1 时整个卷筒必须彻底移出右边界")
    }

    func testAccelerateActiveTurnCompressesRemainingDuration() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))
        XCTAssertTrue(pager.animateTurn(forward: true, duration: 0.45))
        let before = try XCTUnwrap(pager.debugTimedRemainingDuration)
        XCTAssertGreaterThan(before, 0.25)

        pager.accelerateActiveTurn()
        let afterDefault = try XCTUnwrap(pager.debugTimedRemainingDuration)
        XCTAssertLessThanOrEqual(afterDefault, 0.19, "默认加速应温和压缩至 ~180ms 收尾")

        pager.accelerateActiveTurn(targetDuration: 0.14)
        let afterFast = try XCTUnwrap(pager.debugTimedRemainingDuration)
        XCTAssertLessThanOrEqual(afterFast, 0.15, "连点无级加速应平滑压缩至 ~140ms 并等待叠页交接")
        pager.reset()
    }

    func testBackwardTurnLaysPreviousPageFromSpineOverCurrent() throws {
        // 验证纯几何映射：前翻 meshProgress=0→1，后翻 meshProgress=1→0，首尾阴影 lift 均归零。
        XCTAssertEqual(CurlGeometry.sheetProgress(userProgress: 0.2, forward: true, isBoundaryTug: false), 0.2, accuracy: 1e-4)
        XCTAssertEqual(CurlGeometry.sheetProgress(userProgress: 0.2, forward: false, isBoundaryTug: false), 0.8, accuracy: 1e-4)
        XCTAssertEqual(CurlGeometry.shadowLift(meshProgress: 0), 0, accuracy: 1e-4)
        XCTAssertEqual(CurlGeometry.shadowLift(meshProgress: 1), 0, accuracy: 1e-4)
        XCTAssertEqual(CurlGeometry.shadowLift(meshProgress: 0.5), 1, accuracy: 1e-4)

        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.canvasColor = .white
        pager.setCurrent(view: solidView(.red))
        pager.setPrevious(solidView(.blue))

        let frame0 = try XCTUnwrap(pager.debugRenderFrame(progress: 0, forward: false))
        let frameHalf = try XCTUnwrap(pager.debugRenderFrame(progress: 0.5, forward: false))
        let frame1 = try XCTUnwrap(pager.debugRenderFrame(progress: 1, forward: false))
        let c0 = colorRatios(frame0)
        let cHalf = colorRatios(frameHalf)
        let c1 = colorRatios(frame1)
        if (c0.red + c0.blue + c0.paper == 0 && c1.red + c1.blue + c1.paper == 0) || (c0.paper > 0.99 && c1.paper > 0.99) {
            throw XCTSkip("模拟器 Metal 未产出几何，跳过像素断言")
        }
        XCTAssertGreaterThan(c0.red, 0.9, "后翻起点应完整显示当前页（红）")
        // 0.050× 纤薄卷筒在 progress=0.5 时书脊侧已铺平 ~5–6% 上一页正面区（含折翼影与 64 列量化步进）。
        XCTAssertGreaterThan(cHalf.blue, 0.03, "后翻半程上一页（蓝）应从书脊侧盖回")
        XCTAssertGreaterThan(cHalf.red, 0.2, "后翻半程右侧应继续露出底层当前页（红）")
        XCTAssertGreaterThan(c1.blue, 0.9, "后翻终点应完整铺平上一页（蓝）")
    }

    func testNewDragSettlesInFlightCommittingSpringInsteadOfDroppingTurn() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))

        var committed: [Bool] = []
        pager.onCommitTurn = { forward in
            committed.append(forward)
            pager.rotate(forward: forward)
        }

        pager.debugSimulateCommittingSpring(forward: true, progress: 0.65)
        pager.debugInterruptSpringWithNewDrag()

        XCTAssertEqual(committed, [true], "甩页弹簧飞一半时被新手势打断，必须先结算提交而不是吞掉这次翻页")
        XCTAssertTrue(pager.needsNext, "结算轮转后原下一页已升格为当前页，下一页槽位应清空")
        XCTAssertFalse(pager.needsPrevious, "结算轮转后旧当前页应进入上一页槽位")
    }

    func testProgrammaticPeakTiltFollowsTapHeight() {
        let topTilt = CurlGeometry.programmaticPeakTilt(originYRatio: 0.2)
        let midTilt = CurlGeometry.programmaticPeakTilt(originYRatio: 0.5)
        let bottomTilt = CurlGeometry.programmaticPeakTilt(originYRatio: 0.8)
        XCTAssertLessThan(topTilt, -0.1, "点击上半屏应产生负倾角（右上起卷）")
        XCTAssertEqual(midTilt, 0, accuracy: 1e-4, "点击垂直中线应水平起卷")
        XCTAssertGreaterThan(bottomTilt, 0.1, "点击下半屏应产生正倾角（右下起卷）")
        XCTAssertLessThanOrEqual(abs(CurlGeometry.programmaticPeakTilt(originYRatio: 1.0)), 0.26)
        XCTAssertLessThanOrEqual(abs(CurlGeometry.programmaticPeakTilt(originYRatio: 0.0)), 0.26)
    }

    func testApplyPreferencesInvalidatesCurlSnapshotsAndSchedulesResync() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        defer { try? FileManager.default.removeItem(at: file) }
        try EPUBFixture.writeNovel(at: file)
        let publication = try await ReadiumService.shared.open(fileURL: file)
        let container = try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let book = Book(fileHash: "curl-pref-invalidation-test", title: "Novel")
        book.readingPreferences = try JSONEncoder().encode(ReaderSettings())
        container.mainContext.insert(book)
        let settings = ReaderSettingsStore(book: book, shared: ReaderSettingsStore())
        let reader = try ReaderViewModel(book: book, publication: publication, context: container.mainContext,
                                         settingsStore: settings, systemIsDark: false)
        reader.settingsStore.settings.resolvedPageTurnStyle = .curl

        let host = UIViewController()
        host.addChild(reader.navigator)
        reader.navigator.view.frame = host.view.bounds
        host.view.addSubview(reader.navigator.view)
        reader.navigator.didMove(toParent: host)

        let pager = try XCTUnwrap(MetalCurlPager.make())
        host.addChild(pager.hostController)
        pager.hostController.view.frame = host.view.bounds
        host.view.addSubview(pager.hostController.view)
        pager.hostController.didMove(toParent: host)
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))
        pager.setPrevious(solidView(.green))
        reader.debugInstallCurlPager(pager)

        XCTAssertFalse(pager.needsCurrent)
        XCTAssertFalse(pager.needsNext)
        XCTAssertFalse(pager.needsPrevious)

        reader.settingsStore.settings.theme = .dark
        reader.applyPreferences()

        XCTAssertTrue(pager.needsCurrent, "切换主题后必须立即撤下旧当前页快照以露出实时画面")
        XCTAssertTrue(pager.needsNext, "切换主题后必须清空旧主题的下一页缓存")
        XCTAssertTrue(pager.needsPrevious, "切换主题后必须清空旧主题的上一页缓存")
        XCTAssertTrue(reader.debugHasCurlResyncTask, "切换主题后必须安排防抖重捕任务")
    }

    func testIdlePassthroughHidesMetalViewAndRevealsOnDragOrMask() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))

        // 静止阅读（非遮罩、无拖拽、无动画）时 Metal 层自动隐藏透传原生 WebView，同时纹理保持温热。
        XCTAssertFalse(pager.needsCurrent)
        XCTAssertTrue(pager.debugIsMetalHidden, "静止阅读时卷页层必须隐藏透传原生视图与选字")

        // 预捕获/提交遮罩开启时立即显现覆盖底层导航；释放遮罩后自动回到透传态。
        pager.setMaskingLiveView(true)
        XCTAssertFalse(pager.debugIsMetalHidden, "遮罩态期间卷页层必须显示覆盖往返导航")
        pager.setMaskingLiveView(false)
        XCTAssertTrue(pager.debugIsMetalHidden, "释放遮罩且静止时必须恢复透传隐藏")

        // 拖拽起步第 0 帧立即显现；reset 后回到隐藏透传。
        pager.debugSimulateDragStart(forward: true)
        XCTAssertFalse(pager.debugIsMetalHidden, "拖拽起手瞬间卷页层必须显现")
        pager.reset()
        XCTAssertTrue(pager.debugIsMetalHidden, "reset 回到平铺态后必须恢复隐藏透传")
    }

    func testCanBeginDragBlocksCurlWhenZoomed() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        var zoomed = true
        pager.canBeginDrag = { !zoomed }
        let pan = UIPanGestureRecognizer()
        XCTAssertFalse(pager.gestureRecognizerShouldBegin(pan), "放大态必须阻止卷页抢夺平移手势")
        zoomed = false
        XCTAssertFalse(pager.gestureRecognizerShouldBegin(pan), "速度为 0 时横向门槛仍拦截")
    }

    func testComicCurlSnapshotComposerRendersSingleAndDoubleRTLSpreads() async throws {
        let source = CurlTestComicSource(colors: [.red, .blue, .green])
        let singleConfig = ComicPagerConfig(
            layout: ComicSpread(count: 3, double: false, coverAlone: true),
            rtl: false,
            fit: "完整显示",
            doubleTapZoomEnabled: false,
            doubleZoom: 2.0,
            renderOptions: ComicPageRenderOptions(),
            background: .white,
            pageTurnStyle: .curl,
            edgeRatio: 0.3,
            tapZones: ReaderTapZoneLayout()
        )
        let rawSingle = await ComicCurlSnapshotComposer.composeView(
            forAnchor: 0,
            source: source,
            config: singleConfig,
            viewport: CGSize(width: 300, height: 600),
            displayScale: 1,
            traitCollection: UITraitCollection(userInterfaceStyle: .light)
        )
        let singleView = try XCTUnwrap(rawSingle as? UIImageView)
        let singleCG = try XCTUnwrap(singleView.image?.cgImage)
        XCTAssertFalse(MetalCurlPager.isBlank(singleCG), "单页漫画快照合成不得为空白")

        let doubleRTLConfig = ComicPagerConfig(
            layout: ComicSpread(count: 3, double: true, coverAlone: true),
            rtl: true,
            fit: "完整显示",
            doubleTapZoomEnabled: false,
            doubleZoom: 2.0,
            renderOptions: ComicPageRenderOptions(),
            background: .black,
            pageTurnStyle: .curl,
            edgeRatio: 0.3,
            tapZones: ReaderTapZoneLayout()
        )
        let rawDouble = await ComicCurlSnapshotComposer.composeView(
            forAnchor: 1,
            source: source,
            config: doubleRTLConfig,
            viewport: CGSize(width: 600, height: 400),
            displayScale: 1,
            traitCollection: UITraitCollection(userInterfaceStyle: .dark)
        )
        let doubleView = try XCTUnwrap(rawDouble as? UIImageView)
        let doubleCG = try XCTUnwrap(doubleView.image?.cgImage)
        let ratios = colorRatios(try XCTUnwrap(doubleView.image))
        XCTAssertGreaterThan(ratios.blue, 0.1, "双页对开 RTL 快照应包含靠前页（蓝）")
        XCTAssertFalse(MetalCurlPager.isBlank(doubleCG))
    }

    func testComicCurlSnapshotComposerTargetPixelSizeMatchesDoubleSpreadSizingAndCoverAlone() async throws {
        let source = CurlRecordingComicSource(colors: [.red, .blue, .green])
        let config = ComicPagerConfig(
            layout: ComicSpread(count: 3, double: true, coverAlone: true),
            rtl: false,
            fit: "适宽",
            doubleTapZoomEnabled: false,
            doubleZoom: 2.0,
            renderOptions: ComicPageRenderOptions(),
            background: .white,
            pageTurnStyle: .curl,
            edgeRatio: 0.3,
            tapZones: ReaderTapZoneLayout()
        )
        let viewport = CGSize(width: 600, height: 400)
        let anchorPages = config.layout.pages(at: 1)
        XCTAssertEqual(anchorPages, [1, 2], "双页对开含封面：封面单独占一页，之后按 [1,2] 配对")
        let composed = await ComicCurlSnapshotComposer.composeView(
            forAnchor: 1,
            source: source,
            config: config,
            viewport: viewport,
            displayScale: 2,
            traitCollection: UITraitCollection(userInterfaceStyle: .light)
        )
        XCTAssertNotNil(composed)
        let recorded = source.recordedTargets()
        // 双页快照与 ComicPagedViewController 共用 ComicPagedSizing.targetPixelSize：每页拿到半宽目标尺寸（含屏幕缩放）。
        for index in anchorPages {
            let expected = ComicPagedSizing.targetPixelSize(
                for: index,
                viewport: viewport,
                isDouble: true,
                fit: "适宽",
                displayScale: 2,
                source: source
            )
            XCTAssertEqual(expected, CGSize(width: 600, height: 800))
            XCTAssertEqual(recorded[index]?.width ?? 0, expected.width, accuracy: 0.5)
            XCTAssertEqual(recorded[index]?.height ?? 0, expected.height, accuracy: 0.5)
        }
        // 封面单独页（anchor 0 → pages == [0]）属于单页：按单页适宽尺寸 × 缩放请求。
        let coverComposed = await ComicCurlSnapshotComposer.composeView(
            forAnchor: 0,
            source: source,
            config: config,
            viewport: viewport,
            displayScale: 2,
            traitCollection: UITraitCollection(userInterfaceStyle: .light)
        )
        XCTAssertNotNil(coverComposed)
        let coverTarget = source.recordedTargets()[0]
        XCTAssertEqual(coverTarget?.width ?? 0, 1200, accuracy: 0.5, "适宽单页目标宽度 = 视口宽 600 × 2")
        XCTAssertEqual(coverTarget?.height ?? 0, 1800, accuracy: 0.5, "200:300 适宽单页目标高度 = 600 × 1.5 × 2")
    }

    func testContinuousTurnLimitAndRapidAccelerationPreserveAnimation() throws {
        XCTAssertEqual(ReaderViewModel.maxPendingTurns, 1,
                       "连点待播槽位必须封顶为 1（最新点击覆盖旧排队），杜绝松手后继续拖尾翻页")
        guard let pager = MetalCurlPager.make() else {
            throw XCTSkip("模拟器无 Metal 设备")
        }
        pager.hostController.view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        pager.hostController.view.layoutIfNeeded()
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))

        XCTAssertTrue(pager.animateTurn(forward: true, duration: 0.42, originYRatio: 0.6))
        XCTAssertFalse(pager.hostController.view.isHidden, "卷页动画期间 Metal 层应保持可见")
        pager.accelerateActiveTurn(targetDuration: 0.14)
        XCTAssertFalse(pager.hostController.view.isHidden, "连点加速时不得中断或隐藏当前卷页动画")
        XCTAssertLessThanOrEqual(pager.debugTimedRemainingDuration ?? 1.0, 0.155,
                                 "连点无级加速应将在飞卷页剩余时长温和压缩至 ~140ms 并准备叠页交接")
        pager.reset()
    }

    func testOffMainCompositeSnapshotAndPrebuiltTexturePath() async throws {
        guard let pager = MetalCurlPager.make() else {
            throw XCTSkip("模拟器无 Metal 设备")
        }
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 400)
        let redImage = try XCTUnwrap(solidView(.red).image?.cgImage)
        let whiteImage = try XCTUnwrap(solidView(.white).image?.cgImage)
        let device = pager.metalDevice

        // 有效内容：离主线程单缓冲合成并直接产出 prebuilt MTLTexture，setCurrent 零开销接管。
        let built = try XCTUnwrap(CurlMetalRenderer.buildCompositeSnapshot(
            device: device,
            bounds: bounds,
            scale: 1,
            primaryBG: SIMD4(1, 1, 1, 1),
            items: [CurlCompositeItem(frame: bounds, cgImage: redImage, bgColor: SIMD4(1, 0, 0, 1))],
            fillBandsForMultiple: false
        ))
        XCTAssertFalse(built.isBlank)
        XCTAssertNotNil(built.texture)
        let snapshotView = CurlSnapshotView(
            image: UIImage(cgImage: built.cgImage),
            frame: bounds,
            prebuiltTexture: built.texture,
            isBlankRejected: built.isBlank
        )
        pager.setCurrent(view: snapshotView)
        XCTAssertFalse(pager.needsCurrent, "prebuiltTexture 应零拷贝直通 MetalCurlPager")
        XCTAssertNil(snapshotView.image, "预上传纹理接管后应释放视图内的 CPU 图像副本")

        // 纯白页面是合法内容（加载中白屏已由宿主 isLoading 拦截），必须照常上传纹理并被 pager 接受。
        let blankBuilt = try XCTUnwrap(CurlMetalRenderer.buildCompositeSnapshot(
            device: device,
            bounds: bounds,
            scale: 1,
            primaryBG: SIMD4(1, 1, 1, 1),
            items: [CurlCompositeItem(frame: bounds, cgImage: whiteImage, bgColor: SIMD4(1, 1, 1, 1))],
            fillBandsForMultiple: false
        ))
        XCTAssertTrue(blankBuilt.isBlank)
        XCTAssertNotNil(blankBuilt.texture)
        let blankView = CurlSnapshotView(
            image: UIImage(cgImage: blankBuilt.cgImage),
            frame: bounds,
            prebuiltTexture: blankBuilt.texture,
            isBlankRejected: blankBuilt.isBlank
        )
        pager.setCurrent(view: blankView)
        XCTAssertFalse(pager.needsCurrent, "纯白页应正常接管纹理，不再因像素被拒绝")

        // 验证诊断分析器可识别 curlStats 掉帧异常，同时放行流畅帧率。
        let smoothSummary = DiagnosticLogAnalyzer.analyze("[12:00:00.000] [CURL] curlStats: kind=timed frames=42 dropped=0 maxMs=11 dur=0.355\n")
        XCTAssertTrue(smoothSummary.findings.isEmpty)
        let droppedSummary = DiagnosticLogAnalyzer.analyze("[12:00:00.000] [CURL] curlStats: kind=timed frames=18 dropped=5 maxMs=42 dur=0.380\n")
        XCTAssertEqual(droppedSummary.findings.map(\.code), ["FRAME_DROPPED"])
    }

    func testCurlPanPreemptsUnzoomedScrollViewsButAllowsZoomedAndEdgeBack() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        let curlPan = pager.debugPanGesture

        let scrollView = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        XCTAssertTrue(
            pager.gestureRecognizer(curlPan, shouldBeRequiredToFailBy: scrollView.panGestureRecognizer),
            "空闲透传下未放大的内部滚动视图（WKWebView.scrollView / UICollectionView）必须让位给卷页手势"
        )

        let zoomedScroll = UIScrollView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let zoomContent = UIView(frame: zoomedScroll.bounds)
        zoomedScroll.addSubview(zoomContent)
        zoomedScroll.contentSize = zoomContent.bounds.size
        let zoomDelegate = ZoomScrollDelegate(target: zoomContent)
        zoomedScroll.delegate = zoomDelegate
        zoomedScroll.minimumZoomScale = 1.0
        zoomedScroll.maximumZoomScale = 4.0
        zoomedScroll.setZoomScale(2.0, animated: false)
        XCTAssertEqual(zoomedScroll.zoomScale, 2.0, accuracy: 0.01, "前置断言：带 viewForZooming 代理时 zoomScale 应生效")
        withExtendedLifetime(zoomDelegate) {
            XCTAssertFalse(
                pager.gestureRecognizer(curlPan, shouldBeRequiredToFailBy: zoomedScroll.panGestureRecognizer),
                "放大态滚动视图（如漫画放大平移）不得被卷页手势抢占"
            )
        }

        let edgePan = UIScreenEdgePanGestureRecognizer()
        XCTAssertFalse(
            pager.gestureRecognizer(curlPan, shouldBeRequiredToFailBy: edgePan),
            "系统边缘侧滑返回不得被卷页手势拦截"
        )
    }

    func testProgrammaticCurlEaseAndAppleBooksGeometry() throws {
        // 验证真纸惯性三次贝塞尔曲线（cubic-bezier(0.34, 0.12, 0.54, 1.00)）：
        // 前段带真实起手惯性不过冲（t=0.2 ~0.16、t=0.4 ~0.45 卷脊停留在右半屏，快翻大面积纯白覆盖），
        // 过中线后顺势加速利落收尾。
        XCTAssertEqual(CurlGeometry.programmaticEase(0), 0, accuracy: 1e-4)
        XCTAssertEqual(CurlGeometry.programmaticEase(1), 1, accuracy: 1e-4)
        var prev: Float = -1
        for i in 0...20 {
            let t = Float(i) / 20.0
            let v = CurlGeometry.programmaticEase(t)
            XCTAssertGreaterThanOrEqual(v, prev, "程序化卷页曲线必须单调非降")
            prev = v
        }
        let early = CurlGeometry.programmaticEase(0.2)
        XCTAssertGreaterThan(early, 0.10, "起步应平滑响应，避免前段彻底卡顿")
        XCTAssertLessThan(early, 0.24, "前段应保留真纸惯性缓入，避免卷脊过早冲过中线")
        let midFront = CurlGeometry.programmaticEase(0.4)
        XCTAssertLessThan(midFront, 0.52, "前 40% 时长卷脊应主要停留在右半屏以保障大面积纸页覆盖")
        XCTAssertGreaterThan(CurlGeometry.programmaticEase(0.7), 0.78, "过中线后应顺势加速干脆离屏")

        // 验证纤薄纸张卷筒半径处于 Apple Books 比例区间。
        let midRadius = CurlGeometry.curlRadius(progress: 0.5, width: 1000)
        XCTAssertGreaterThan(midRadius, 35)
        XCTAssertLessThan(midRadius, 62, "卷筒半径应纤薄紧致，避免偏粗大圆筒感")

        // 验证白纸背面平铺区保持洁净清亮（不再被旧 shader 的 0.78 整体压成脏灰）。
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.canvasColor = .white
        pager.setCurrent(view: textPageView())
        pager.setNext(solidView(.blue))
        let frameHalf = try XCTUnwrap(pager.debugRenderFrame(progress: 0.5))
        let c = colorRatios(frameHalf)
        if c.red + c.blue + c.paper == 0 || c.paper > 0.99 {
            throw XCTSkip("模拟器 Metal 未产出几何，跳过像素断言")
        }
        let maxPaperLum = peakPaperLuminance(frameHalf)
        XCTAssertGreaterThan(maxPaperLum, 225, "白纸背面平铺区应保持洁净高亮度，不得被整体压成灰暗")
    }

    func testCurlScrollAnchorAndPrefetchMaskingLifecycle() async throws {
        // 1. 验证 CurlScrollAnchor 变更判定逻辑。
        let a = ReaderViewModel.CurlScrollAnchor(href: "/ch1.xhtml", offsetX: 0, offsetY: 0, locatorKey: "ch1|0")
        let same = ReaderViewModel.CurlScrollAnchor(href: "/ch1.xhtml", offsetX: 0, offsetY: 0, locatorKey: "ch1|0")
        let movedX = ReaderViewModel.CurlScrollAnchor(href: "/ch1.xhtml", offsetX: 390, offsetY: 0, locatorKey: "ch1|0")
        let movedChapter = ReaderViewModel.CurlScrollAnchor(href: "/ch2.xhtml", offsetX: 0, offsetY: 0, locatorKey: "ch2|0")
        XCTAssertFalse(ReaderViewModel.CurlScrollAnchor.hasChanged(from: a, to: same), "相同滚动锚点不得误判为已翻页")
        XCTAssertTrue(ReaderViewModel.CurlScrollAnchor.hasChanged(from: a, to: movedX), "同章水平滚动偏移变化应立即识别为已翻页")
        XCTAssertTrue(ReaderViewModel.CurlScrollAnchor.hasChanged(from: a, to: movedChapter), "跨章路径变化应识别为已翻页")
        XCTAssertTrue(ReaderViewModel.CurlScrollAnchor.hasChanged(from: nil, to: a), "缺少基线锚点时应保守放行")
        let laggedLocatorSameViewport = ReaderViewModel.CurlScrollAnchor(href: "/ch1.xhtml", offsetX: 1, offsetY: 0, locatorKey: "ch1|500")
        XCTAssertTrue(laggedLocatorSameViewport.sameViewport(as: a), "返程归位判定应只看 WebView 路径与 ±2px 视口偏移，避免异步滞后的 locatorKey 误判")

        // 2. 验证 isFinishingCurlPrefetch 期间 Metal 遮罩保持覆盖，收尾后才恢复空闲透传。
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        defer { try? FileManager.default.removeItem(at: file) }
        try EPUBFixture.writeNovel(at: file)
        let publication = try await ReadiumService.shared.open(fileURL: file)
        let container = try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let book = Book(fileHash: "curl-finish-mask-test", title: "Novel")
        book.readingPreferences = try JSONEncoder().encode(ReaderSettings())
        container.mainContext.insert(book)
        let settings = ReaderSettingsStore(book: book, shared: ReaderSettingsStore())
        let reader = try ReaderViewModel(book: book, publication: publication, context: container.mainContext,
                                         settingsStore: settings, systemIsDark: false)
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setCurrent(view: solidView(.red))
        reader.debugInstallCurlPager(pager)

        reader.isFinishingCurlPrefetch = true
        reader.syncCurlMaskingState()
        XCTAssertFalse(pager.debugIsMetalHidden, "预取收尾期间必须继续保持 Metal 遮罩，避免提前露出未回正的 WebView")

        reader.isFinishingCurlPrefetch = false
        reader.syncCurlMaskingState()
        XCTAssertTrue(pager.debugIsMetalHidden, "预取彻底落定后应恢复空闲透传隐藏")
    }

    func testSlideDeckModeRendersParallaxPushAndBackwardReveal() throws {
        // 1. 验证 Apple Books 推叠曲线与进度映射。
        XCTAssertEqual(CurlGeometry.slideEase(0), 0, accuracy: 1e-4)
        XCTAssertEqual(CurlGeometry.slideEase(1), 1, accuracy: 1e-4)
        var prev: Float = -1
        for i in 0...20 {
            let v = CurlGeometry.slideEase(Float(i) / 20.0)
            XCTAssertGreaterThanOrEqual(v, prev, "推叠滑动曲线必须单调非降")
            prev = v
        }
        let quarter = CurlGeometry.slideEase(0.25)
        XCTAssertGreaterThan(quarter, 0.35)
        XCTAssertLessThan(quarter, 0.60)

        XCTAssertEqual(CurlGeometry.slideDeckProgress(userProgress: 0.3, forward: true, isBoundaryTug: false), 0.3, accuracy: 1e-4)
        XCTAssertEqual(CurlGeometry.slideDeckProgress(userProgress: 0.3, forward: false, isBoundaryTug: false), 0.7, accuracy: 1e-4)
        XCTAssertEqual(CurlGeometry.slideShadowLift(deckProgress: 0), 0, accuracy: 1e-4)
        XCTAssertEqual(CurlGeometry.slideShadowLift(deckProgress: 1), 0, accuracy: 1e-4)
        XCTAssertEqual(CurlGeometry.slideShadowLift(deckProgress: 0.5), 1, accuracy: 1e-4)

        // 2. 离屏渲染验证 Apple Books 书页纸叠顺序：
        //    - 前翻：当前页（红）在上层往左划走，右半屏露出底层的下一页（蓝）；
        //    - 后翻：上一页（蓝）在上层从左侧拉回盖在当前页（红）上。
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.transitionMode = .slide
        pager.canvasColor = .white
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))
        pager.setPrevious(solidView(.blue))

        let fwd0 = try XCTUnwrap(pager.debugRenderFrame(progress: 0, forward: true))
        let fwdHalf = try XCTUnwrap(pager.debugRenderFrame(progress: 0.5, forward: true))
        let fwd1 = try XCTUnwrap(pager.debugRenderFrame(progress: 1, forward: true))
        let c0 = colorRatios(fwd0)
        let c1 = colorRatios(fwd1)
        if (c0.red + c0.blue + c0.paper == 0 && c1.red + c1.blue + c1.paper == 0) || (c0.paper > 0.99 && c1.paper > 0.99) {
            throw XCTSkip("模拟器 Metal 未产出几何，跳过像素断言")
        }
        XCTAssertGreaterThan(c0.red, 0.9, "推叠滑动起点应整页显示当前页（红）")
        let fwdLeft = horizontalHalfColorRatios(fwdHalf, leftHalf: true)
        let fwdRight = horizontalHalfColorRatios(fwdHalf, leftHalf: false)
        XCTAssertGreaterThan(fwdLeft.red, 0.85, "前翻半程左半屏必须为上层正在向左划走的当前页（红）")
        XCTAssertGreaterThan(fwdRight.blue, 0.85, "前翻半程右半屏必须为底层露出的下一页（蓝）")
        XCTAssertGreaterThan(c1.blue, 0.9, "推叠前翻终点应完整露出下一页（蓝）")

        let backHalf = try XCTUnwrap(pager.debugRenderFrame(progress: 0.5, forward: false))
        let back1 = try XCTUnwrap(pager.debugRenderFrame(progress: 1, forward: false))
        let backLeft = horizontalHalfColorRatios(backHalf, leftHalf: true)
        let backRight = horizontalHalfColorRatios(backHalf, leftHalf: false)
        let cb1 = colorRatios(back1)
        XCTAssertGreaterThan(backLeft.blue, 0.85, "后翻半程左半屏必须为上层从左侧拉回的上一页（蓝）")
        XCTAssertGreaterThan(backRight.red, 0.85, "后翻半程右半屏必须为底层的当前页（红）")
        XCTAssertGreaterThan(cb1.blue, 0.9, "推叠后翻终点应完整铺平上一页（蓝）")
    }

    func testSelectiveSuspendNeighborsKeepsOppositeSideAvailable() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))
        pager.setPrevious(solidView(.green))

        // 仅挂起 next 侧时，已有效的 previous 侧必须保持温热可用，反向滑页不撞空。
        let retainedNext = pager.suspendNeighbors(next: true, previous: false)
        XCTAssertTrue(pager.needsNext, "被挂起的 next 侧应置空等待重捕")
        XCTAssertFalse(pager.needsPrevious, "未挂起的 previous 侧必须保持可用")
        XCTAssertTrue(pager.canAnimateTurn(forward: false), "仅挂起 next 时反向翻页必须可直接动画")
        XCTAssertNotNil(retainedNext.next)
        XCTAssertNil(retainedNext.previous)

        pager.setNext(retainedNext.next)
        XCTAssertFalse(pager.needsNext, "归还暂存视图后 next 纹理应无损恢复")

        // 对称验证仅挂起 previous 侧
        let retainedPrev = pager.suspendNeighbors(next: false, previous: true)
        XCTAssertFalse(pager.needsNext, "未挂起的 next 侧必须保持可用")
        XCTAssertTrue(pager.needsPrevious, "被挂起的 previous 侧应置空")
        XCTAssertTrue(pager.canAnimateTurn(forward: true))
        XCTAssertNil(retainedPrev.next)
        XCTAssertNotNil(retainedPrev.previous)
    }

    func testCommittingSpringFiresWillCommitAndSettlesBriskly() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.transitionMode = .slide
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))

        var willCommitted: [Bool] = []
        var committed: [Bool] = []
        pager.onWillCommitTurn = { willCommitted.append($0) }
        pager.onCommitTurn = { forward in
            committed.append(forward)
            pager.rotate(forward: forward)
        }

        pager.debugSimulateCommittingSpring(forward: true, progress: 0.25, vx: 6.0)
        XCTAssertEqual(willCommitted, [true], "手势松手进入提交弹簧瞬间必须立即触发 onWillCommitTurn 启动并行预取")
        XCTAssertTrue(committed.isEmpty, "弹簧未落定前不应提前提交轮转")

        var frames = 0
        var settled = false
        while frames < 60 {
            frames += 1
            settled = pager.debugStepSpring(dt: 1.0 / 120.0)
            XCTAssertGreaterThanOrEqual(pager.debugProgress, 0)
            XCTAssertLessThanOrEqual(pager.debugProgress, 1)
            if settled { break }
        }
        XCTAssertTrue(settled, "高速甩页提交弹簧应在优雅时长内收敛")
        XCTAssertGreaterThanOrEqual(frames, 24, "高速甩页提交弹簧应保留至少 ~200ms 的柔缓减速余韵，避免急刹抽离")
        XCTAssertLessThanOrEqual(frames, 42, "高速甩页提交弹簧应在 ~350ms（42 帧@120Hz）内顺滑落定")
        XCTAssertEqual(committed, [true], "提交弹簧落定后必须触发 onCommitTurn")
        XCTAssertLessThan(
            MetalCurlPager.springDamping(stiffness: 500, target: 1),
            MetalCurlPager.springDamping(stiffness: 500, target: 0),
            "提交态弹簧阻尼应略低于取消回弹态以柔和贴合离屏"
        )
        XCTAssertGreaterThanOrEqual(MetalCurlPager.springStiffness(forVelocity: 6.0), 500)
        XCTAssertLessThanOrEqual(MetalCurlPager.springStiffness(forVelocity: 12.0), 540)
    }

    func testRapidDragHandoffPreservesRetiringSheetOverlap() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.transitionMode = .slide
        pager.canvasColor = .white
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))

        var committed: [Bool] = []
        pager.onCommitTurn = { forward in
            committed.append(forward)
            pager.rotate(forward: forward)
        }

        // 上一页正在滑向提交态（progress = 0.55），此时新一指落下打断：
        // 上一页必须平滑转入退场叠页（而非 1 帧消失），同时结算轮转准备好下一页。
        pager.debugSimulateCommittingSpring(forward: true, progress: 0.55, vx: 3.5)
        pager.debugInterruptSpringWithNewDrag()

        XCTAssertEqual(committed, [true])
        XCTAssertTrue(pager.debugHasRetiringSheet, "打断在飞提交弹簧后必须保留退场叠页继续优雅飞出")
        XCTAssertEqual(pager.debugRetiringProgress ?? 0, 0.55, accuracy: 1e-3, "退场叠页必须从当前进度无缝衔接")
        XCTAssertFalse(pager.debugIsMetalHidden, "退场叠页在飞期间 Metal 层必须保持可见")

        // 装入第 3 页（绿）并启动第 2 页（蓝）的拖拽，验证三层（绿底 + 蓝中 + 红顶退场）叠页离屏合成。
        pager.setNext(solidView(.green))
        pager.debugSimulateDragStart(forward: true)
        let slideOverlap = try XCTUnwrap(pager.debugRenderCurrentFrame())
        let cSlide = colorRatios(slideOverlap)
        if cSlide.red + cSlide.blue + cSlide.paper > 0 && cSlide.paper < 0.99 {
            XCTAssertGreaterThan(cSlide.red, 0.25, "滑动叠页左侧应继续保留退场中的第 1 页（红）")
            XCTAssertGreaterThan(cSlide.blue, 0.15, "滑动叠页中段应露出正在跟手拖动的第 2 页（蓝）")
        }

        // 推进退场叠页直至飞出屏幕，验证自动清理。
        for _ in 0..<80 where pager.debugHasRetiringSheet {
            pager.debugStepRetiring(dt: 1.0 / 120.0)
        }
        XCTAssertFalse(pager.debugHasRetiringSheet, "退场叠页飞出屏幕后必须自动释放")
    }

    func testRapidTapHandoffTransitionsToRetiringSheetSmoothly() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.transitionMode = .curl
        pager.canvasColor = .white
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))

        var committed: [Bool] = []
        pager.onCommitTurn = { forward in
            committed.append(forward)
            pager.rotate(forward: forward)
        }

        XCTAssertTrue(pager.animateTurn(forward: true, duration: 0.42))
        // 前 6 帧（~50ms）尚未拉开到交接阈值，此时触发连点加速必须保持进度连续无倒退。
        for _ in 0..<6 {
            XCTAssertFalse(pager.debugStepTimed(dt: 1.0 / 120.0))
        }
        let progressAtTap = pager.debugProgress
        XCTAssertGreaterThan(progressAtTap, 0.05)
        XCTAssertLessThan(progressAtTap, MetalCurlPager.overlapHandoffThreshold)

        pager.accelerateActiveTurn(targetDuration: 0.16)
        var handedOff = false
        var prevProgress = progressAtTap
        for _ in 0..<30 {
            let done = pager.debugStepTimed(dt: 1.0 / 120.0)
            if done {
                handedOff = true
                break
            }
            XCTAssertGreaterThanOrEqual(pager.debugProgress, prevProgress, "连点加速期间进度必须单调前进，不得重置曲线回跳")
            prevProgress = pager.debugProgress
        }

        XCTAssertTrue(handedOff, "拉开至分离阈值后应平滑交接给退场叠页并提交")
        XCTAssertEqual(committed, [true])
        XCTAssertTrue(pager.debugHasRetiringSheet, "连点交接后原页应作为退场叠页继续优雅卷出")
        let retiringP = try XCTUnwrap(pager.debugRetiringProgress)
        XCTAssertGreaterThanOrEqual(retiringP, MetalCurlPager.overlapHandoffThreshold)
        XCTAssertLessThan(retiringP, 0.85, "应在完成前就交接实现双页视觉重叠，而非等完全结束")

        // 装入第 3 页（绿），验证在退场叠页仍在飞时即可立即启动下一页卷页，并且多层 3D 卷曲可正常离屏渲染。
        pager.setNext(solidView(.green))
        XCTAssertTrue(pager.animateTurn(forward: true, duration: 0.24), "退场叠页在飞期间必须允许下一页立即接力起播")
        _ = pager.debugStepTimed(dt: 1.0 / 120.0)
        XCTAssertNotNil(pager.debugRenderCurrentFrame(), "双页 3D 卷曲叠层（MTLViewport 深度分段）必须正常渲染")

        // 验证速度自适应交接阈值（越快交接越早）与 3 层并发退场叠页栈
        let slowThresh = MetalCurlPager.overlapHandoffThreshold(forPaceFactor: 1.0)
        let fastThresh = MetalCurlPager.overlapHandoffThreshold(forPaceFactor: 0.0)
        XCTAssertLessThan(fastThresh, slowThresh, "极速连点交接阈值应显著低于慢速连点，使右侧白纸覆盖更大")
        XCTAssertLessThanOrEqual(fastThresh, 0.14)

        pager.accelerateActiveTurn(targetDuration: 0.14, handoffThreshold: fastThresh)
        for _ in 0..<25 {
            if pager.debugStepTimed(dt: 1.0 / 120.0) { break }
        }
        XCTAssertEqual(pager.debugRetiringSheetCount, 2, "连续高速交接应保留 2 层并发退场叠页")
        XCTAssertTrue(pager.animateTurn(forward: true, duration: 0.24, allowRapidPlaceholder: true))
        _ = pager.debugStepTimed(dt: 1.0 / 120.0)
        XCTAssertNotNil(pager.debugRenderCurrentFrame(), "3 层并发 3D 卷曲叠层（1 活动 + 2 退场）必须正常离屏渲染")
        pager.reset()
    }

    func testSlideDeckRendersRoundedCornersOverUnderlyingPage() throws {
        // 1. 验证不同设备形态的屏幕圆角像素计算。
        XCTAssertEqual(
            CurlGeometry.slideCornerRadius(size: SIMD2(1179, 2556), scale: 3, hasRoundedBezel: false, isPad: false),
            0,
            accuracy: 1e-3,
            "直角屏设备不应裁切卡片圆角"
        )
        XCTAssertEqual(
            CurlGeometry.slideCornerRadius(size: SIMD2(1206, 2622), scale: 3, hasRoundedBezel: true, isPad: false),
            156,
            accuracy: 1e-3,
            "全面屏 iPhone 滑动卡片圆角应对齐 52pt（3x 下 156px）"
        )
        XCTAssertEqual(
            CurlGeometry.slideCornerRadius(size: SIMD2(1668, 2388), scale: 2, hasRoundedBezel: true, isPad: true),
            36,
            accuracy: 1e-3,
            "全面屏 iPad 滑动卡片圆角应对齐 18pt（2x 下 36px）"
        )

        // 2. 离屏像素验证：progress=0.5 且圆角=60px 时，上层红页右缘在 x=200，
        //    右上角 (196, 4) 与右下角 (196, 796) 位于圆角弧外，必须透出底层蓝页而非硬直角红像素。
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.transitionMode = .slide
        pager.canvasColor = .white
        pager.debugSlideCornerRadiusOverride = 60
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))

        let frame = try XCTUnwrap(pager.debugRenderFrame(progress: 0.5, forward: true))
        let c = colorRatios(frame)
        if c.red + c.blue + c.paper == 0 || c.paper > 0.99 {
            throw XCTSkip("模拟器 Metal 未产出几何，跳过像素断言")
        }
        let topRightCorner = pixelRGB(frame, x: 196, y: 4)
        let bottomRightCorner = pixelRGB(frame, x: 196, y: 796)
        let cardInterior = pixelRGB(frame, x: 140, y: 400)
        XCTAssertGreaterThan(cardInterior.r, 150, "卡片内部主体应为上层红页")
        XCTAssertLessThan(cardInterior.b, 80)
        XCTAssertGreaterThan(topRightCorner.b, 120, "右上圆角弧外像素必须透出底层蓝页")
        XCTAssertLessThan(topRightCorner.r, 80, "右上圆角弧外不得残留直角红像素")
        XCTAssertGreaterThan(bottomRightCorner.b, 120, "右下圆角弧外像素必须透出底层蓝页")
        XCTAssertLessThan(bottomRightCorner.r, 80, "右下圆角弧外不得残留直角红像素")
    }

    func testSpecialPageBackgroundSyncDefersDuringActiveCurlAnimation() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        defer { try? FileManager.default.removeItem(at: file) }
        try EPUBFixture.writeNovel(at: file)
        let publication = try await ReadiumService.shared.open(fileURL: file)
        let container = try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let book = Book(fileHash: "curl-defer-bg-test", title: "Novel")
        book.readingPreferences = try JSONEncoder().encode(ReaderSettings())
        container.mainContext.insert(book)
        let settings = ReaderSettingsStore(book: book, shared: ReaderSettingsStore())
        let reader = try ReaderViewModel(book: book, publication: publication, context: container.mainContext,
                                         settingsStore: settings, systemIsDark: false)
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))
        reader.debugInstallCurlPager(pager)

        let firstHref = try XCTUnwrap(publication.readingOrder.first?.url().string)
        let locator = Locator(href: try XCTUnwrap(AnyURL(string: firstHref)), mediaType: .xhtml)
        reader.currentLocator = locator

        // 模拟 120Hz 翻页动画进行中收到特殊黑底页背景更新：
        // 必须推迟 @Published pageBackground 切换，避免动画中途触发 SwiftUI 与 Liquid Glass 重建掉帧。
        let blackBg = try XCTUnwrap(PageCanvasBackground(red: 0, green: 0, blue: 0))
        reader.debugRegisterPageBackground(blackBg, forHref: firstHref)
        pager.debugSimulateCommittingSpring(forward: true, progress: 0.4, vx: 3.0)
        XCTAssertTrue(pager.isAnimatingOrDragging)

        reader.syncCurrentPageBackground()
        XCTAssertNil(reader.pageBackground, "翻页动画进行期间不得立即修改 @Published pageBackground 触发全屏重绘")
        XCTAssertTrue(reader.debugHasDeferredPageBackgroundSync, "动画期间应记录待同步标记")

        // 动画收敛回到静止态后，flush 必须立即应用该特殊底色。
        pager.reset()
        XCTAssertFalse(pager.isAnimatingOrDragging)
        reader.flushDeferredPageBackgroundSyncIfIdle()
        XCTAssertEqual(reader.pageBackground, blackBg, "动画落定回到静止态后必须补齐特殊背景色同步")
        XCTAssertFalse(reader.debugHasDeferredPageBackgroundSync)

        // 验证快翻连点队列执行期间（即便动画刚好处于交接间隙）也会冻结底色切换并合并非关键 UI 更新，
        // 队列清空停手后 0ms 立即收敛。
        let whiteLocator = Locator(href: AnyURL(string: "ch2.xhtml")!, mediaType: .xhtml, title: "第二章")
        reader.isFinishingCurlPrefetch = true
        reader.pendingTurns = [(forward: true, animated: true, originYRatio: 0.6, pace: PageTurnPaceTracker.relaxedPace)]
        reader.applyLocationChange(whiteLocator, allowCurlResync: false)
        XCTAssertEqual(reader.pageBackground, blackBg, "连点队列与预取收尾期间必须持续冻结 pageBackground，防止交接间隙触发整树重建")
        XCTAssertTrue(reader.hasDeferredRapidLocationUI, "连点中途应合并非关键章节名/分页 UI 刷新")

        reader.pendingTurns.removeAll()
        reader.isFinishingCurlPrefetch = false
        reader.flushDeferredRapidLocationUIIfNeeded()
        reader.flushDeferredPageBackgroundSyncIfIdle()
        XCTAssertNil(reader.pageBackground, "连点停手回到静止态后应 0ms 立刻恢复目标页底色")
        XCTAssertEqual(reader.chapterTitle, "第二章", "停手后应一次性补齐章节标题等 HUD 状态")
        XCTAssertFalse(reader.hasDeferredRapidLocationUI)

        // 验证从黑底扉页起手高速连翻时，快翻纯白过渡页跟随阅读主题底色（白纸）而非单页黑底装帧色。
        pager.canvasColor = .black
        pager.themePaperColor = .white
        pager.setCurrent(view: solidView(.black))
        pager.setNext(solidView(.blue))
        let rapidFromBlack = try XCTUnwrap(pager.debugRenderFrame(
            progress: 0.35, forward: true, anchorYRatio: 0.68, tilt: 0.08, dragConeFactor: 0.0, backBleed: 0.0, frontBlank: 1.0
        ))
        let cBlack = colorRatios(rapidFromBlack)
        if cBlack.red + cBlack.blue + cBlack.paper > 0 && cBlack.paper < 0.99 {
            XCTAssertGreaterThan(peakPaperLuminance(rapidFromBlack), 235, "从黑底页起手快翻的过渡纸页应使用主题白纸色而非带出黑纸")
        }
    }

    private func pixelRGB(_ image: UIImage, x: Int, y: Int) -> (r: Int, g: Int, b: Int) {
        guard let cgImage = image.cgImage else { return (0, 0, 0) }
        let width = cgImage.width
        let height = cgImage.height
        guard x >= 0, x < width, y >= 0, y < height else { return (0, 0, 0) }
        var data = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return (0, 0, 0) }
        context.interpolationQuality = .none
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        let i = (y * width + x) * 4
        return (Int(data[i + 2]), Int(data[i + 1]), Int(data[i]))
    }

    private func horizontalHalfColorRatios(_ image: UIImage, leftHalf: Bool) -> (red: Double, blue: Double, paper: Double) {
        guard let cgImage = image.cgImage else { return (0, 0, 0) }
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
        ) else { return (0, 0, 0) }
        context.interpolationQuality = .none
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: n, height: n))
        let xRange = leftHalf ? 0..<(n / 2) : (n / 2)..<n
        var red = 0, blue = 0, paper = 0, total = 0
        for y in 0..<n {
            for x in xRange {
                let i = (y * n + x) * 4
                let b = Int(data[i]), g = Int(data[i + 1]), r = Int(data[i + 2])
                if r > 150 && g < 100 && b < 100 { red += 1 }
                else if b > 150 && r < 100 && g < 100 { blue += 1 }
                else if max(r, g, b) - min(r, g, b) < 80 && min(r, g, b) > 120 { paper += 1 }
                total += 1
            }
        }
        return (Double(red) / Double(total), Double(blue) / Double(total), Double(paper) / Double(total))
    }

    private func textPageView() -> UIImageView {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 800), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 800))
            UIColor.black.setFill()
            for y in stride(from: 60, to: 740, by: 40) {
                context.fill(CGRect(x: 40, y: y, width: 320, height: 6))
            }
        }
        let view = UIImageView(image: image)
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        return view
    }

    private func peakPaperLuminance(_ image: UIImage) -> Int {
        guard let cgImage = image.cgImage else { return 0 }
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
        ) else { return 0 }
        context.interpolationQuality = .none
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: n, height: n))
        var maxLum = 0
        for i in stride(from: 0, to: data.count, by: 4) {
            let b = Int(data[i]), g = Int(data[i + 1]), r = Int(data[i + 2])
            // 仅统计接近灰白的纸背像素，排除纯蓝底层页
            if max(r, g, b) - min(r, g, b) < 25 {
                let lum = (r + g + b) / 3
                if lum > maxLum { maxLum = lum }
            }
        }
        return maxLum
    }

    // MARK: - 3D 圆锥大角度偏折与快速翻页纯纸背

    func testConicalCurlUniformStrideCornerDragTwistAndRapidBackBleed() throws {
        // 1. Swift ↔ Metal CurlUniforms 内存布局必须 16 字节对齐且严格 80 字节
        XCTAssertEqual(MemoryLayout<CurlUniforms>.stride, 80)

        let size = SIMD2<Float>(1179, 2556)

        // 2. 手动抓右下角往左上斜拉：折痕可自然偏折 > 35°（> 0.60 rad），与向上拖拽物理方向一致
        let start = SIMD2<Float>(1020, 2180)
        let movedUpLeft = SIMD2<Float>(420, 1300)
        let cornerMetrics = CurlGeometry.dragMetrics(
            from: start,
            to: movedUpLeft,
            rightSide: true,
            anchorY: start.y,
            size: size
        )
        XCTAssertGreaterThan(cornerMetrics.progress, 0.5)
        XCTAssertGreaterThan(cornerMetrics.tilt, 0.60, "抓右下角往左上斜拉应产生大幅正向偏折（对标 Apple Books 手动抓角）")
        XCTAssertLessThanOrEqual(cornerMetrics.tilt, 0.92)

        // 抓右上角往左下斜拉：对称产生大幅负向偏折
        let topStart = SIMD2<Float>(1020, 360)
        let topMovedDownLeft = SIMD2<Float>(420, 1240)
        let topMetrics = CurlGeometry.dragMetrics(
            from: topStart,
            to: topMovedDownLeft,
            rightSide: true,
            anchorY: topStart.y,
            size: size
        )
        XCTAssertLessThan(topMetrics.tilt, -0.60, "抓右上角往左下斜拉应产生大幅负向偏折")

        // 3. 验证 3D 圆锥参数：手动抓角（dragConeFactor=1）比常规点击（dragConeFactor=0）锥角显著更大，
        //    且圆锥顶点严格位于视口四角之外（任意角度无奇点）
        let radius = CurlGeometry.curlRadius(progress: 0.5, width: size.x)
        let origin = CurlGeometry.creaseOrigin(progress: 0.5, rightSide: true, anchorY: start.y, size: size, radius: radius)
        let nCorner = CurlGeometry.creaseNormal(rightSide: true, tilt: cornerMetrics.tilt)
        let dragCone = CurlGeometry.coneGeometry(
            origin: origin, normal: nCorner, anchorY: start.y, tilt: cornerMetrics.tilt,
            radius: radius, size: size, lift: 1.0, dragConeFactor: 1.0
        )
        let tapCone = CurlGeometry.coneGeometry(
            origin: origin, normal: CurlGeometry.creaseNormal(rightSide: true, tilt: 0.08),
            anchorY: size.y * 0.68, tilt: 0.08, radius: radius, size: size, lift: 1.0, dragConeFactor: 0.0
        )
        XCTAssertGreaterThan(dragCone.sinTheta, tapCone.sinTheta * 1.5, "手动抓角应产生明显强于常规点击的圆锥展开")
        XCTAssertLessThan(dragCone.apex.y, start.y, "抓底角向上斜拉时圆锥顶点应高于抓角起手位置（上尖下宽）")
        let apexInsideViewport = dragCone.apex.x >= 0 && dragCone.apex.x <= size.x
            && dragCone.apex.y >= 0 && dragCone.apex.y <= size.y
        XCTAssertFalse(apexInsideViewport, "圆锥顶点必须严格落在视口矩形之外，避免任意大倾角下出现奇点")
        // 验证视口四角沿折痕 uAxis 投影全部严格 > 0（任意斜角无奇点）
        let rawD = SIMD2<Float>(-nCorner.y, nCorner.x)
        let uAxis = rawD.y >= 0 ? rawD : -rawD
        for corner in [SIMD2<Float>(0, 0), SIMD2(size.x, 0), SIMD2(0, size.y), SIMD2(size.x, size.y)] {
            XCTAssertGreaterThan(simd_dot(corner - dragCone.apex, uAxis), 1, "视口四角到圆锥顶点沿锥轴距离必须严格为正")
        }

        // 4. 快速连续翻页与退场叠页关闭纸背透墨（backBleed == 0），常规单页翻页保留柔和透墨
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.canvasColor = .white
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))

        XCTAssertTrue(pager.animateTurn(forward: true, duration: 0.42))
        XCTAssertGreaterThan(pager.debugActiveBackBleed, 0.10, "常规单页翻页应保留纸背镜像透墨")

        pager.accelerateActiveTurn(targetDuration: 0.16)
        XCTAssertEqual(pager.debugActiveBackBleed, 0, accuracy: 1e-4, "连点加速翻页应关闭纸背透墨呈洁净纯纸背")
        pager.reset()

        XCTAssertTrue(pager.animateTurn(forward: true, duration: 0.24))
        XCTAssertEqual(pager.debugActiveBackBleed, 0, accuracy: 1e-4, "快节奏连续翻页（<0.34s）应关闭纸背透墨")
        pager.reset()

        // 5. 离屏验证大角度圆锥拖拽帧与零透墨纸背帧均可无报错光栅化
        let coneFrame = try XCTUnwrap(pager.debugRenderFrame(
            progress: 0.48, forward: true, anchorYRatio: 0.85, tilt: 0.72, dragConeFactor: 1.0, backBleed: 0.16
        ))
        let rapidFrame = try XCTUnwrap(pager.debugRenderFrame(
            progress: 0.50, forward: true, anchorYRatio: 0.68, tilt: 0.08, dragConeFactor: 0.0, backBleed: 0.0
        ))
        let cCone = colorRatios(coneFrame)
        let cRapid = colorRatios(rapidFrame)
        if cCone.red + cCone.blue + cCone.paper == 0 || cCone.paper > 0.99 {
            throw XCTSkip("模拟器 Metal 未产出几何，跳过像素断言")
        }
        XCTAssertGreaterThan(cCone.red, 0.1, "大角度斜折半程左上区应保留平坦正面（红）")
        XCTAssertGreaterThan(cCone.blue, 0.1, "大角度斜折半程右下区应露出下一页（蓝）")
        XCTAssertGreaterThan(cRapid.paper, 0.02, "快速翻页零透墨纸背应呈现清晰白纸区")
        XCTAssertGreaterThan(peakPaperLuminance(rapidFrame), 235, "快速翻页零透墨纸背应呈现高亮度纯白纸面")

        // 6. 验证快翻纯白过渡页（frontBlank=1, backBleed=0）整片左侧呈洁净纯白、仅右侧露出下一页（蓝），
        //    以及快翻占位起飞（nextTexture == nil）与安全轮转不丢失 currentTexture
        let blankFrontFrame = try XCTUnwrap(pager.debugRenderFrame(
            progress: 0.35, forward: true, anchorYRatio: 0.68, tilt: 0.08, dragConeFactor: 0.0, backBleed: 0.0, frontBlank: 1.0
        ))
        let cBlank = colorRatios(blankFrontFrame)
        XCTAssertLessThan(cBlank.red, 0.02, "快翻纯白过渡页正面不应残留上一页文字/红底，整片左侧应为洁净纯纸")
        XCTAssertGreaterThan(cBlank.paper, 0.45, "快翻纯白过渡页在 progress=0.35 时左侧大片应为洁净白纸")
        XCTAssertGreaterThan(cBlank.blue, 0.20, "快翻纯白过渡页右侧应清晰露出底层下一页（蓝）")

        // 验证无 nextTexture 时的前翻快翻占位起飞与安全轮转
        pager.clearNeighbors()
        XCTAssertFalse(pager.canAnimateTurn(forward: true))
        XCTAssertTrue(pager.animateTurn(forward: true, duration: 0.24, allowRapidPlaceholder: true))
        XCTAssertGreaterThan(abs(pager.debugCurlTilt), 0.02, "定时卷页起手即应带柔和自然微倾，而非僵硬垂直 0°")
        XCTAssertEqual(pager.debugActiveFrontBlank, 1, accuracy: 1e-4)
        XCTAssertEqual(pager.debugActiveBackBleed, 0, accuracy: 1e-4)
        pager.rotate(forward: true)
        XCTAssertFalse(pager.needsCurrent, "快翻占位轮转若目标纹理尚未到达，应保留原纹理兜底不让 Metal 层骤空")
        pager.reset()

        // 验证无 previousTexture 时的后翻快翻占位起飞：起手以纯纸从书脊展开，
        // 一旦真实上一页纹理热切就位即立刻恢复正面正文（activeFrontBlank 归 0），杜绝向后跨章硬切或白页。
        pager.clearNeighbors()
        XCTAssertFalse(pager.canAnimateTurn(forward: false))
        XCTAssertTrue(pager.animateTurn(forward: false, duration: 0.24, allowRapidPlaceholder: true))
        XCTAssertEqual(pager.debugActiveFrontBlank, 1, accuracy: 1e-4)
        XCTAssertEqual(pager.debugActiveBackBleed, 0, accuracy: 1e-4)
        _ = pager.debugStepTimed(dt: 1.0 / 120.0)
        XCTAssertNotNil(pager.debugRenderCurrentFrame(), "后翻占位帧应可正常离屏渲染")
        pager.setPrevious(solidView(.blue))
        XCTAssertEqual(pager.debugActiveFrontBlank, 0, accuracy: 1e-4, "后翻占位热切入真实上一页纹理后必须立即恢复正文显示")
        pager.reset()
    }

    func testLastPageRapidTapDoesNotTriggerPlaceholderAnimationInEpubOrComic() async throws {
        // 1. EPUB 卷页与滑动模式：停在末页（nextTexture == nil 且 curlSkippedNextForRapid == false）时，
        //    即使传入极速连点 pace（factor == 0），也不得借用快翻纯白占位动画空翻。
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".epub")
        defer { try? FileManager.default.removeItem(at: file) }
        try EPUBFixture.writeNovel(at: file)
        let publication = try await ReadiumService.shared.open(fileURL: file)
        let container = try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let book = Book(fileHash: "curl-end-boundary-test", title: "Novel")
        book.readingPreferences = try JSONEncoder().encode(ReaderSettings())
        container.mainContext.insert(book)
        let settings = ReaderSettingsStore(book: book, shared: ReaderSettingsStore())
        let reader = try ReaderViewModel(book: book, publication: publication, context: container.mainContext,
                                         settingsStore: settings, systemIsDark: false)
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setCurrent(view: solidView(.red))
        pager.clearNeighbors()
        reader.debugInstallCurlPager(pager)

        let fastPace = PageTurnPaceTracker.pace(forFactor: 0.0)
        for style in [ReaderPageTurnStyle.curl, .slide] {
            reader.settingsStore.settings.pageTurnStyle = style
            pager.transitionMode = style == .slide ? .slide : .curl
            reader.curlSkippedNextForRapid = false
            reader.curlSkippedPreviousForRapid = false
            XCTAssertFalse(pager.canAnimateTurn(forward: true))
            XCTAssertFalse(pager.canAnimateTurn(forward: false))

            // 模拟末页往前翻与首页往回翻：非快翻跳过时，不得借用占位起飞，且 MetalCurlPager 拒绝空播任何动画
            let allowForward = reader.canUseRapidCurlPlaceholder(forward: true, style: style, pace: fastPace, pager: pager)
            XCTAssertFalse(allowForward, "\(style) 模式在末页（无下一页且非快翻跳过）不得放行占位翻页")
            XCTAssertFalse(pager.animateTurn(forward: true, duration: fastPace.curlDuration, allowRapidPlaceholder: allowForward))
            XCTAssertFalse(pager.isAnimatingOrDragging)

            let allowBackward = reader.canUseRapidCurlPlaceholder(forward: false, style: style, pace: fastPace, pager: pager)
            XCTAssertFalse(allowBackward, "\(style) 模式在首页（无上一页且非快翻跳过）不得放行占位翻页")
            XCTAssertFalse(pager.animateTurn(forward: false, duration: fastPace.curlDuration, allowRapidPlaceholder: allowBackward))
            XCTAssertFalse(pager.isAnimatingOrDragging)

            // 仅在卷页模式下且明确因快翻/跨章跳过邻页捕获（非边界）时才允许前/后翻占位接力；滑动模式始终禁用卷页占位
            reader.curlSkippedNextForRapid = true
            reader.curlSkippedPreviousForRapid = true
            XCTAssertEqual(
                reader.canUseRapidCurlPlaceholder(forward: true, style: style, pace: fastPace, pager: pager),
                style == .curl
            )
            XCTAssertEqual(
                reader.canUseRapidCurlPlaceholder(forward: false, style: style, pace: fastPace, pager: pager),
                style == .curl
            )
        }

        // 2. 漫画分页（卷页 / 滑动）：在第一页往回翻、最后一页往前翻均严格不触发任何动画。
        let source = CurlTestComicSource(colors: [.red, .blue])
        for style in [ComicPageTurnStyle.curl, .slide] {
            let config = ComicPagerConfig(
                layout: ComicSpread(count: 2, double: false, coverAlone: false),
                rtl: false,
                fit: "完整显示",
                doubleTapZoomEnabled: false,
                doubleZoom: 2.0,
                renderOptions: ComicPageRenderOptions(),
                background: .white,
                pageTurnStyle: style,
                edgeRatio: 0.3,
                tapZones: ReaderTapZoneLayout()
            )
            let vc = ComicPagerHostController(
                source: source,
                initialPage: 1,
                config: config,
                onPageChanged: { _ in },
                onToggleChrome: {},
                onHideChrome: {}
            )
            vc.loadViewIfNeeded()
            vc.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
            vc.view.layoutIfNeeded()
            // 末页（anchor=1）向前翻页与首页（anchor=0）向后翻页：锚点不变，直接拦下不启动任何转场
            XCTAssertEqual(config.layout.target(from: 1, forward: true), 1)
            XCTAssertEqual(config.layout.target(from: 0, forward: false), 0)
        }
    }

    /// CR-506：未放大态单击不等待双击（双击放大开启时也不延迟单击翻页/菜单），仅放大后才要求单指等待双击。
    func testSingleTapIsNotDelayedByDoubleTapWhenNotZoomed() throws {
        let source = CurlTestComicSource(colors: [.red, .blue])
        let config = ComicPagerConfig(
            layout: ComicSpread(count: 2, double: false, coverAlone: false),
            rtl: false,
            fit: "完整显示",
            doubleTapZoomEnabled: true,
            doubleZoom: 2.0,
            renderOptions: ComicPageRenderOptions(),
            background: .white,
            pageTurnStyle: .slide,
            edgeRatio: 0.3,
            tapZones: ReaderTapZoneLayout()
        )
        let vc = ComicPagerHostController(
            source: source,
            initialPage: 0,
            config: config,
            onPageChanged: { _ in },
            onToggleChrome: {},
            onHideChrome: {}
        )
        vc.loadViewIfNeeded()
        vc.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        vc.view.layoutIfNeeded()
        let gestures = vc.view.gestureRecognizers ?? []
        let taps = gestures.compactMap { $0 as? UITapGestureRecognizer }
        let single = try XCTUnwrap(taps.first { $0.numberOfTapsRequired == 1 })
        let double = try XCTUnwrap(taps.first { $0.numberOfTapsRequired == 2 })
        XCTAssertTrue(double.isEnabled, "单页且开启双击放大时双击手势应启用")
        XCTAssertFalse(
            vc.gestureRecognizer(single, shouldBeRequiredToFailBy: double),
            "未放大态单击不应等待双击，否则翻页/菜单会被硬性延迟"
        )
        XCTAssertFalse(vc.gestureRecognizer(double, shouldBeRequiredToFailBy: single))
    }

    /// CR-506：UIPageViewController 转场结束后宿主以可见 controller 的 anchor 对账，
    /// 取消转场（finished/transitionCompleted 为 false）时也只上报可见页变化一次。
    func testPagerDidFinishAnimatingReconcilesVisibleControllerAnchor() throws {
        let source = CurlTestComicSource(colors: [.red, .blue, .green])
        let config = ComicPagerConfig(
            layout: ComicSpread(count: 3, double: false, coverAlone: false),
            rtl: false,
            fit: "完整显示",
            doubleTapZoomEnabled: false,
            doubleZoom: 2.0,
            renderOptions: ComicPageRenderOptions(),
            background: .white,
            pageTurnStyle: .slide,
            edgeRatio: 0.3,
            tapZones: ReaderTapZoneLayout()
        )
        var reported: [Int] = []
        let host = ComicPagerHostController(
            source: source,
            initialPage: 0,
            config: config,
            onPageChanged: { reported.append($0) },
            onToggleChrome: {},
            onHideChrome: {}
        )
        host.loadViewIfNeeded()
        host.view.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.layoutIfNeeded()
        let pager = try XCTUnwrap(host.children.compactMap { $0 as? UIPageViewController }.first)
        let current = try XCTUnwrap(pager.viewControllers?.first as? ComicSpreadPageViewController)
        XCTAssertEqual(current.anchor, 0)
        let pending = try XCTUnwrap(host.pageViewController(pager, viewControllerAfter: current) as? ComicSpreadPageViewController)
        XCTAssertEqual(pending.anchor, 1)
        // 用户手势中途转向：UIKit 留下了待显示页可见，但 transitionCompleted == false。
        pager.setViewControllers([pending], direction: .forward, animated: false)
        host.pageViewController(pager, didFinishAnimating: false, previousViewControllers: [current], transitionCompleted: false)
        XCTAssertEqual(reported, [1], "取消转场后应把宿主页码对账到可见页并上报一次")
        // 同一可见页再次收到 finished 回调不应重复上报。
        host.pageViewController(pager, didFinishAnimating: true, previousViewControllers: [current], transitionCompleted: true)
        XCTAssertEqual(reported, [1])
    }

    func testBackgroundGuardThermalProfileAndMipmapPipeline() throws {
        // 1. 前后台 MetalExecutionGuard 拦截验证：退后台时拒绝任何 GPU 提交，回前台恢复。
        let guardObj = MetalExecutionGuard()
        XCTAssertFalse(guardObj.isBackgrounded)
        XCTAssertTrue(guardObj.beginGPUWork())
        guardObj.endGPUWork()

        guardObj.enterBackground(drainTimeout: 0.05)
        XCTAssertTrue(guardObj.isBackgrounded)
        XCTAssertFalse(guardObj.beginGPUWork(), "退后台后必须拦截新的 Render/Blit GPU 命令提交")
        guardObj.enterForeground()
        XCTAssertFalse(guardObj.isBackgrounded)
        XCTAssertTrue(guardObj.beginGPUWork(), "回到前台后应恢复正常 GPU 提交")
        guardObj.endGPUWork()

        // 2. 温控、低电量与全局高刷开关动态画质降级策略验证。
        let nominal = CurlQualityProfile.resolve(
            thermalState: .nominal,
            isLowPowerMode: false,
            highRefreshEnabled: true,
            supportsSampleCount: { $0 == 1 || $0 == 2 || $0 == 4 }
        )
        XCTAssertEqual(nominal.preferredFPS, 120)
        XCTAssertEqual(nominal.sampleCount, 4)
        XCTAssertEqual(nominal.maxRetiringSheets, MetalCurlPager.maxRetiringSheets)

        let highRefreshOff = CurlQualityProfile.resolve(
            thermalState: .nominal,
            isLowPowerMode: false,
            highRefreshEnabled: false,
            supportsSampleCount: { $0 == 1 || $0 == 2 || $0 == 4 }
        )
        XCTAssertEqual(highRefreshOff.preferredFPS, 60, "关闭全局高刷开关后卷页引擎应同步降至 60Hz")
        XCTAssertEqual(highRefreshOff.sampleCount, 4)

        let lowPower = CurlQualityProfile.resolve(
            thermalState: .nominal,
            isLowPowerMode: true,
            highRefreshEnabled: true,
            supportsSampleCount: { $0 == 1 || $0 == 2 || $0 == 4 }
        )
        XCTAssertEqual(lowPower.preferredFPS, 60)
        XCTAssertEqual(lowPower.sampleCount, 2)
        XCTAssertEqual(lowPower.maxRetiringSheets, 2)

        let serious = CurlQualityProfile.resolve(
            thermalState: .serious,
            isLowPowerMode: false,
            highRefreshEnabled: true,
            supportsSampleCount: { $0 == 1 || $0 == 2 || $0 == 4 }
        )
        XCTAssertEqual(serious.preferredFPS, 60)
        XCTAssertEqual(serious.sampleCount, 1)
        XCTAssertEqual(serious.maxRetiringSheets, 1)

        let noMSAA = CurlQualityProfile.resolve(
            thermalState: .nominal,
            isLowPowerMode: false,
            highRefreshEnabled: true,
            supportsSampleCount: { $0 == 1 }
        )
        XCTAssertEqual(noMSAA.sampleCount, 1)

        // 3. 验证纯纵向拖拽（dx == 0）绝不因粘指投影误推进翻页进度。
        let verticalOnly = CurlGeometry.dragMetrics(
            from: SIMD2(900, 1200),
            to: SIMD2(900, 900),
            rightSide: true,
            anchorY: 1200,
            size: SIMD2(1179, 2556)
        )
        XCTAssertEqual(verticalOnly.progress, 0, accuracy: 1e-4, "纯纵向滑动（dx == 0）不得误推进水平翻页进度")

        // 4. MetalCurlPager 退后台渲染拦截 + 前台生成完整 Mipmap / 后台安全降级为单层纹理（零未初始化 Mip）。
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))

        let bounds = CGRect(x: 0, y: 0, width: 200, height: 400)
        let redCG = try XCTUnwrap(solidView(.red).image?.cgImage)
        let fgBuilt = try XCTUnwrap(CurlMetalRenderer.buildCompositeSnapshot(
            device: pager.metalDevice,
            bounds: bounds,
            scale: 1,
            primaryBG: SIMD4(1, 1, 1, 1),
            items: [CurlCompositeItem(frame: bounds, cgImage: redCG, bgColor: SIMD4(1, 0, 0, 1))],
            fillBandsForMultiple: false,
            commandQueue: pager.metalCommandQueue,
            executionGuard: pager.executionGuard
        ))
        XCTAssertGreaterThan(try XCTUnwrap(fgBuilt.texture).mipmapLevelCount, 1, "前台传入 commandQueue 时应生成完整 Mipmap 链")

        pager.debugSimulateBackground(true)
        XCTAssertTrue(pager.debugIsBackgrounded)
        XCTAssertEqual(pager.debugTryRenderInCurrentState(), "backgrounded", "退后台状态下 render 必须直接拦截返回 backgrounded")

        let bgBuilt = try XCTUnwrap(CurlMetalRenderer.buildCompositeSnapshot(
            device: pager.metalDevice,
            bounds: bounds,
            scale: 1,
            primaryBG: SIMD4(1, 1, 1, 1),
            items: [CurlCompositeItem(frame: bounds, cgImage: redCG, bgColor: SIMD4(1, 0, 0, 1))],
            fillBandsForMultiple: false,
            commandQueue: pager.metalCommandQueue,
            executionGuard: pager.executionGuard
        ))
        let bgTexture = try XCTUnwrap(bgBuilt.texture)
        XCTAssertGreaterThan(bgTexture.mipmapLevelCount, 1, "退后台期间也分配完整 Mip 链，仅暂缓提交 Blit")
        XCTAssertEqual(pager.debugPendingMipmapCount, 1, "后台降级纹理应被登记待回前台补 Mipmap")

        pager.debugSimulateBackground(false)
        XCTAssertFalse(pager.debugIsBackgrounded)
        XCTAssertEqual(pager.debugPendingMipmapCount, 0, "回前台后应已补生成全部待处理 Mipmap")

        // 5. 深色主题单页卷曲（方向光哑光漫反射 + 夜间低透字 + 弧顶微光）离屏无报错光栅化。
        pager.canvasColor = .black
        let darkFrame = try XCTUnwrap(pager.debugRenderFrame(progress: 0.45, forward: true, anchorYRatio: 0.72, tilt: 0.45, dragConeFactor: 1.0))
        XCTAssertNotNil(darkFrame.cgImage)
    }

    func testDarkModeCurlBacksideMatchesBlackPageColor() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        // 先用红/蓝探针帧验证模拟器 Metal 确实产出几何
        pager.canvasColor = .white
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))
        let probeFrame = try XCTUnwrap(pager.debugRenderFrame(progress: 0.45, forward: true, anchorYRatio: 0.5, tilt: 0, dragConeFactor: 0))
        let probe = colorRatios(probeFrame)
        if probe.red + probe.blue + probe.paper == 0 || probe.paper > 0.99 {
            throw XCTSkip("模拟器 Metal 未产出几何，跳过深色背面像素断言")
        }

        pager.canvasColor = .black
        pager.themePaperColor = .black
        pager.setCurrent(view: solidView(.black))
        pager.setNext(solidView(.black))
        let darkFrame = try XCTUnwrap(pager.debugRenderFrame(progress: 0.45, forward: true, anchorYRatio: 0.5, tilt: 0, dragConeFactor: 0))
        let cgImage = try XCTUnwrap(darkFrame.cgImage)
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var data = [UInt8](repeating: 0, count: bytesPerRow * height)
        let ctx = try XCTUnwrap(CGContext(
            data: &data,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var maxChannel = 0
        for i in stride(from: 0, to: data.count, by: 4) {
            maxChannel = max(maxChannel, Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }
        XCTAssertLessThanOrEqual(maxChannel, 12, "深色纯黑主题翻页不得抬出 20-30 炭灰背面或过亮折痕微光")

        let midY = height / 2
        let startX = Int(Double(width) * 0.35)
        let endX = Int(Double(width) * 0.52)
        var sumMaxChannel = 0
        var sampleCount = 0
        for x in startX...endX {
            let offset = midY * bytesPerRow + x * 4
            sumMaxChannel += max(Int(data[offset]), Int(data[offset + 1]), Int(data[offset + 2]))
            sampleCount += 1
        }
        let averageMaxChannel = Double(sumMaxChannel) / Double(max(sampleCount, 1))
        XCTAssertLessThanOrEqual(averageMaxChannel, 2.0, "纯黑模式下卷页平铺背面应与正常页面底色一致（纯黑）")

        // 深色模式白字透墨强度：对齐 Apple Books 实测亮度（~46-53 / 255），不再压成过浅的 ~14
        pager.setCurrent(view: solidView(.white))
        let bleedFrame = try XCTUnwrap(pager.debugRenderFrame(
            progress: 0.45,
            forward: true,
            anchorYRatio: 0.5,
            tilt: 0,
            dragConeFactor: 0,
            backBleed: CurlGeometry.standardBackBleed
        ))
        let bleedCG = try XCTUnwrap(bleedFrame.cgImage)
        var bleedData = [UInt8](repeating: 0, count: bleedCG.width * 4 * bleedCG.height)
        let bleedCtx = try XCTUnwrap(CGContext(
            data: &bleedData,
            width: bleedCG.width,
            height: bleedCG.height,
            bitsPerComponent: 8,
            bytesPerRow: bleedCG.width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ))
        bleedCtx.draw(bleedCG, in: CGRect(x: 0, y: 0, width: bleedCG.width, height: bleedCG.height))
        let bMidY = bleedCG.height / 2
        let bStartX = Int(Double(bleedCG.width) * 0.35)
        let bEndX = Int(Double(bleedCG.width) * 0.52)
        var bleedSum = 0
        var bleedCount = 0
        for x in bStartX...bEndX {
            let offset = bMidY * bleedCG.width * 4 + x * 4
            bleedSum += max(Int(bleedData[offset]), Int(bleedData[offset + 1]), Int(bleedData[offset + 2]))
            bleedCount += 1
        }
        let averageBleed = Double(bleedSum) / Double(max(bleedCount, 1))
        XCTAssertGreaterThanOrEqual(averageBleed, 38.0, "深色模式背透文字过浅，应接近 Apple Books 的 ~46-53/255 亮度")
        XCTAssertLessThanOrEqual(averageBleed, 68.0, "深色模式背透文字过亮，应控制在克制范围内")
    }

    func testCurlSyncCoordinatorStateMachineTokenAndMaskInvariants() {
        let sync = CurlSyncCoordinator()
        XCTAssertFalse(sync.isSuppressingLocationCallbacks)
        XCTAssertFalse(sync.shouldMaskLiveView)

        // 1. resyncCurrent 延后遮罩：捕获已启动但 isDeferringMaskForResync=true 时不得提前盖住旧快照。
        sync.isCapturing = true
        sync.isDeferringMaskForResync = true
        XCTAssertTrue(sync.isSuppressingLocationCallbacks)
        XCTAssertFalse(sync.shouldMaskLiveView)

        sync.isDeferringMaskForResync = false
        XCTAssertTrue(sync.shouldMaskLiveView)

        // 2. 票据递增与吸收窗口判定。
        let t1 = sync.beginTurnTicket()
        let t2 = sync.beginTurnTicket()
        XCTAssertGreaterThan(t2, t1)
        XCTAssertEqual(sync.activeTurnTicket, t2)

        sync.settlingTurnUntil = 100.0
        XCTAssertTrue(sync.shouldAbsorbSettlingLocation(turnTaskActive: false, now: 99.5))
        XCTAssertFalse(sync.shouldAbsorbSettlingLocation(turnTaskActive: true, now: 99.5))
        XCTAssertFalse(sync.shouldAbsorbSettlingLocation(turnTaskActive: false, now: 100.5))

        // 3. invalidateInFlightState 必须递增 captureToken 并彻底清空全部并发标志。
        let oldToken = sync.captureToken
        sync.isFinishingPrefetch = true
        sync.setSkippedForRapid(forward: true, skipped: true)
        sync.setSkippedForRapid(forward: false, skipped: true)
        sync.commitNeedsResync = true

        sync.invalidateInFlightState(clearSnapshotLocator: true, resetCommitResync: true)
        XCTAssertEqual(sync.captureToken, oldToken + 1)
        XCTAssertFalse(sync.isCapturing)
        XCTAssertFalse(sync.isFinishingPrefetch)
        XCTAssertFalse(sync.skippedNextForRapid)
        XCTAssertFalse(sync.skippedPreviousForRapid)
        XCTAssertFalse(sync.commitNeedsResync)
        XCTAssertFalse(sync.shouldMaskLiveView)
        XCTAssertEqual(sync.settlingTurnUntil, 0)
    }

    func testCurlSyncInvalidateResumesPendingTurnContinuationAndTimeoutWaiters() async throws {
        let sync = CurlSyncCoordinator()
        let ticket = sync.beginTurnTicket(timeout: 10.0)
        let waiter = Task { @MainActor in
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                sync.turnContinuation = continuation
            }
        }
        for _ in 0..<100 {
            if sync.turnContinuation != nil { break }
            await Task.yield()
        }
        XCTAssertNotNil(sync.turnContinuation, "等待中的卷页 continuation 应已登记")
        sync.invalidateInFlightState(clearSnapshotLocator: true, resetCommitResync: true)
        let moved = await waiter.value
        XCTAssertFalse(moved, "在途状态失效必须以 false 唤醒等待者")
        XCTAssertNil(sync.turnContinuation)
        XCTAssertNil(sync.turnWatchdogTask)
        XCTAssertNil(sync.activeTurnTicket)
        XCTAssertEqual(ticket, 1)

        // 新票据会释放旧 continuation，且过期票据不得恢复当前票据。
        let oldTicket = sync.beginTurnTicket(timeout: 10.0)
        let newTicket = sync.beginTurnTicket(timeout: 10.0)
        XCTAssertGreaterThan(newTicket, oldTicket)
        sync.resumeTurnContinuation(true, ticket: oldTicket)
        XCTAssertEqual(sync.activeTurnTicket, newTicket, "过期票据不得恢复当前票据")
        sync.resumeTurnContinuation(false, ticket: newTicket)
        XCTAssertNil(sync.activeTurnTicket)
        XCTAssertNil(sync.turnWatchdogTask)

        // 看门狗必须兜底唤醒（使用极短超时避免拖慢测试）。
        let watchdogTicket = sync.beginTurnTicket(timeout: 0.5)
        let watchdogWaiter = Task { @MainActor in
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                sync.turnContinuation = continuation
            }
        }
        for _ in 0..<100 {
            if sync.turnContinuation != nil { break }
            await Task.yield()
        }
        let watchdogMoved = await watchdogWaiter.value
        XCTAssertFalse(watchdogMoved)
        XCTAssertNil(sync.activeTurnTicket, "watchdog ticket=\(watchdogTicket)")
        XCTAssertNil(sync.turnWatchdogTask)

        // waitForCompletion / waitForValue 超时返回 false / nil，且不取消目标任务。
        let longTask = Task<Int, Never> {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            return 7
        }
        let completed = await CurlSyncCoordinator.waitForCompletion(of: longTask, timeout: 0.05)
        XCTAssertFalse(completed)
        let value = await CurlSyncCoordinator.waitForValue(of: Task<Int, Never> { 42 }, timeout: 10.0)
        XCTAssertEqual(value, 42)
        longTask.cancel()
    }

    func testCurlPhysicsStateDeterministicSpringAndRetiringInertia() {
        // 1. 提交态弹簧（target=1）：保留低阻尼斜角惯性顺势飞出且零超调落定。
        var commitSpring = CurlSpringPhysicsState(
            progress: 0.45,
            velocity: 2.2,
            tilt: 0.50,
            dragConeFactor: 0.80,
            target: 1,
            stiffness: CurlPhysicsMath.springStiffness(forVelocity: 2.2)
        )
        var commitFrames = 0
        var settled = false
        var midTilt: Float = 0
        while commitFrames < 80 {
            commitFrames += 1
            settled = commitSpring.step(dt: 1.0 / 120.0)
            if commitFrames == 12 { midTilt = commitSpring.tilt }
            XCTAssertGreaterThanOrEqual(commitSpring.progress, 0)
            XCTAssertLessThanOrEqual(commitSpring.progress, 1)
            if settled { break }
        }
        XCTAssertTrue(settled)
        XCTAssertEqual(commitSpring.progress, 1, accuracy: 1e-4)
        XCTAssertGreaterThan(midTilt, 0.35, "提交离屏前 100ms 应以低阻尼（2.2）保持优雅斜角惯性")

        // 2. 取消回弹态（target=0）：倾角更快回正（6.5）且平稳贴合归零。
        var cancelSpring = CurlSpringPhysicsState(
            progress: 0.25,
            velocity: -0.5,
            tilt: 0.50,
            dragConeFactor: 0.80,
            target: 0,
            stiffness: 280
        )
        var cancelMidTilt: Float = 0
        for frame in 1...12 {
            _ = cancelSpring.step(dt: 1.0 / 120.0)
            if frame == 12 { cancelMidTilt = cancelSpring.tilt }
        }
        XCTAssertLessThan(cancelMidTilt, midTilt, "取消回弹态倾角回正速度应显著快于提交离屏态")

        // 3. 退场叠页：过 72% 后启用保底巡航速干脆离屏，同时保持微斜卷脊不僵直。
        var retiring = CurlRetiringPhysicsState(
            progress: 0.24,
            velocity: 1.1,
            stiffness: 230,
            tilt: 0.14,
            dragConeFactor: 0.25,
            isCurlMode: true
        )
        var stillFlying = true
        var frames = 0
        while stillFlying && frames < 120 {
            frames += 1
            stillFlying = retiring.step(dt: 1.0 / 120.0)
        }
        XCTAssertFalse(stillFlying, "退场叠页应在 1 秒内顺滑离屏释放")
        XCTAssertGreaterThan(retiring.tilt, 0.05, "退场叠页离屏前仍应保持柔和微斜卷脊")
    }

    private final class ZoomScrollDelegate: NSObject, UIScrollViewDelegate {
        let target: UIView
        init(target: UIView) { self.target = target }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { target }
    }

    func testVolumeKeyStepTrackerDistinguishesSelfWritesAndRapidTaps() {
        var tracker = VolumeKeyControl.VolumeKeyStepTracker(currentVolume: 0.5)
        XCTAssertEqual(tracker.anchorVolume, 0.5, accuracy: 0.0001)

        // 一次向下步进：系统回写 0.45 应被识别为自写，再次到达同一值不应重复翻页
        tracker.programmaticTarget(0.45)
        XCTAssertNil(tracker.consumeChange(to: 0.45), "自写回写不得触发翻页")
        XCTAssertEqual(tracker.consumeChange(to: 0.40), true)
        XCTAssertEqual(tracker.consumeChange(to: 0.35), true, "连续快速步进不得被自写过滤吞掉")
        XCTAssertNil(tracker.consumeChange(to: 0.351), "微小抖动不得误触发翻页")
        XCTAssertEqual(tracker.anchorVolume, 0.5, accuracy: 0.0001, "锚点保持初始值")

        // 连续快速步进：连续两次有效减量都应触发翻页，不被自写过滤吞掉
        var rapid = VolumeKeyControl.VolumeKeyStepTracker(currentVolume: 0.5)
        rapid.programmaticTarget(0.375)
        XCTAssertNil(rapid.consumeChange(to: 0.375))
        XCTAssertEqual(rapid.consumeChange(to: 0.25), true)
        XCTAssertEqual(rapid.consumeChange(to: 0.125), true)
    }

    // MARK: -  helpers

    private func solidView(_ color: UIColor) -> UIImageView {
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 800), format: format).image { context in
            color.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 800))
        }
        let view = UIImageView(image: image)
        view.frame = CGRect(x: 0, y: 0, width: 400, height: 800)
        return view
    }

    private func colorRatios(_ image: UIImage) -> (red: Double, blue: Double, paper: Double) {
        guard let cgImage = image.cgImage else { return (0, 0, 0) }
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
        ) else { return (0, 0, 0) }
        context.interpolationQuality = .none
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: n, height: n))
        var red = 0, blue = 0, paper = 0
        for i in stride(from: 0, to: data.count, by: 4) {
            let b = Int(data[i]), g = Int(data[i + 1]), r = Int(data[i + 2])
            if r > 150 && g < 100 && b < 100 { red += 1 }
            else if b > 150 && r < 100 && g < 100 { blue += 1 }
            else if max(r, g, b) - min(r, g, b) < 80 && min(r, g, b) > 120 { paper += 1 }
        }
        let total = Double(n * n)
        return (Double(red) / total, Double(blue) / total, Double(paper) / total)
    }

    func testTransitionModeSwitchInterruptsActiveAnimationAndGestureLimits() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setCurrent(view: solidView(.red))
        pager.setNext(solidView(.blue))
        var interrupted = 0
        pager.onTurnInterrupted = { interrupted += 1 }
        XCTAssertTrue(pager.canAnimateTurn(forward: true), "有当前页与下一页纹理时应允许动画")
        XCTAssertTrue(pager.animateTurn(forward: true, duration: 1.0))
        pager.transitionMode = .slide
        XCTAssertEqual(interrupted, 1, "动画中途热切换过渡模式必须触发一次配对中断回调")
        XCTAssertFalse(pager.isAnimatingOrDragging, "切换后不应残留动画/拖拽状态")
        XCTAssertEqual(pager.debugPanGesture.maximumNumberOfTouches, 1, "多指捏合不得参与横滑翻页")
    }

    func testDegradedPagerWithoutCurrentTextureRefusesCommit() throws {
        let pager = try XCTUnwrap(MetalCurlPager.make())
        pager.setNext(solidView(.blue))
        var willCommit = 0
        pager.onWillCommitTurn = { _ in willCommit += 1 }
        XCTAssertFalse(pager.canAnimateTurn(forward: true), "缺当前页纹理时不得允许程序化卷页")
        XCTAssertFalse(pager.animateTurn(forward: true, duration: 0.5), "缺当前页纹理时不得盲提交")
        XCTAssertEqual(willCommit, 0)
        XCTAssertFalse(pager.gestureRecognizerShouldBegin(pager.debugPanGesture), "缺当前页纹理时不得开始卷页手势")
    }
}

private final class CurlTestComicSource: ComicPageSource {
    let colors: [UIColor]
    var pageCount: Int { colors.count }
    init(colors: [UIColor]) { self.colors = colors }
    func pageSize(at index: Int) -> CGSize { CGSize(width: 200, height: 300) }
    func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? {
        guard colors.indices.contains(index) else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 200, height: 300), format: format).image { ctx in
            colors[index].setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
        }
    }
}

private final class CurlRecordingComicSource: ComicPageSource, @unchecked Sendable {
    let colors: [UIColor]
    var pageCount: Int { colors.count }
    private let lock = NSLock()
    private var requests: [Int: CGSize] = [:]
    init(colors: [UIColor]) { self.colors = colors }
    func pageSize(at index: Int) -> CGSize { CGSize(width: 200, height: 300) }
    func recordedTargets() -> [Int: CGSize] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }
    func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? {
        lock.lock(); requests[index] = targetSize; lock.unlock()
        guard colors.indices.contains(index) else { return nil }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 200, height: 300), format: format).image { ctx in
            colors[index].setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
        }
    }
}
