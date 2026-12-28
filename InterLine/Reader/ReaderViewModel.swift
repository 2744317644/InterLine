import Foundation
import ReadiumNavigator
import ReadiumShared
import SwiftData
import UIKit
import WebKit

struct TOCEntry: Identifiable {
    let id = UUID()
    let title: String
    let link: Link
    let depth: Int
}

struct Footnote: Identifiable {
    let id = UUID()
    let link: Link
    /// 注释正文 HTML（Readium 从 EPUB 中提取的 aside/section 内容）。
    let html: String
    /// 触发脚注的引用元素 HTML。
    let referrer: String?
}

/// 横向分页时用实际可见宽度核对页数。中间滚动帧、未完成的重排不显示页码。
struct ChapterPagination: Equatable {
    let page: Int
    let count: Int

    init?(width: Double, content: Double, offset: Double) {
        guard width.isFinite, content.isFinite, offset.isFinite,
              width > 0, content >= width, content / width < 1_000_000 else { return nil }
        let pages = (content / width).rounded()
        let index = (abs(offset) / width).rounded()
        guard index < pages, abs(pages * width - content) <= 2,
              abs(index * width - abs(offset)) <= 2 else { return nil }
        page = Int(index) + 1
        count = Int(pages)
    }

    func progression(for number: Int) -> Double {
        (Double(number - 1) + 0.01) / Double(count)
    }
}

@MainActor
final class ReaderViewModel: ObservableObject {
    let book: Book
    let publication: Publication
    /// CJK 注入开关切换时会重建 navigator（保留阅读位置），因此是可变的。
    @Published private(set) var navigator: EPUBNavigatorViewController

    @Published var currentLocator: Locator?
    @Published var totalProgression: Double
    @Published var chapterTitle: String?
    @Published var isChromeVisible = true
    @Published var footnote: Footnote?
    @Published private(set) var positionCount = 0
    /// 各章节起点在全书的进度（0...1），供进度条在拖动时绘制刻度。
    @Published private(set) var chapterStarts: [Double] = []
    @Published private(set) var chapterRemainingPages = 0
    @Published private(set) var pagination: ChapterPagination?
    /// 当前页面若声明了整页底色（如简介红底、扉页黑底），用于让 HUD 与工具栏自适应明暗对比度。
    @Published private(set) var pageBackground: PageCanvasBackground?
    private var pageBackgrounds: [String: PageCanvasBackground] = [:]
    private var paginationTask: Task<Void, Never>?
    private var paginationHref: String?
    private var advancing = false
    /// 卷页 / 快速淡入淡出翻页时盖在阅读视图上的旧页快照，用于在翻页完成后做真实过渡。
    private weak var pageTurnOverlay: UIView?
    /// 交互式横向卷页引擎（卷页模式且动画开启时挂载）。
    private var curlPager: (any CurlPaging)?
    private var curlCaptureTask: Task<Void, Never>?
    private var isCurlCapturing = false
    /// 跳转 / 重建会递增它：被这类取消打断的预捕获不再抢回导航。
    private var curlCaptureToken = 0
    private var curlTurnContinuation: CheckedContinuation<Bool, Never>?
    /// 卷页提交后真实翻页（navigator.goForward/Backward）的进行中任务；后续翻页需等它落定。
    private var curlCommitTask: Task<Void, Never>?
    private var curlCommitID = 0
    /// 最近一次预捕获任务（取消后也保留），新一轮预捕获先等它退出，避免两轮往返导航交错。
    private var lastCurlCaptureTask: Task<Void, Never>?
    /// 当前快照对应的阅读位置；位置在卷页引擎之外变化（跳转 / 重排）时据此重新同步快照。
    private var curlSnapshotLocator: Locator?
    private var curlResyncTask: Task<Void, Never>?
    /// 降级自愈重捕计数：成功截到当前页或用户翻页 / 回前台时清零。
    private var curlHealAttempts = 0
    /// 程序化卷页（点击 / 音量键 / 自动）动画期间并行执行的提交预取；
    /// 动画结束后由 onCommitTurn 应用，把真实翻页与下一侧捕获藏进动画时长。
    private var curlPrefetch: CurlPrefetch?
    private final class CurlPrefetch {
        let forward: Bool
        let token: Int
        /// 对应的程序化翻页次号：过期预取收尾时不得误恢复下一轮的 continuation。
        let ticket: Int
        var result = CurlPrefetchResult()
        var task: Task<Void, Never>?
        init(forward: Bool, token: Int, ticket: Int) {
            self.forward = forward
            self.token = token
            self.ticket = ticket
        }
    }
    private struct CurlPrefetchResult {
        var moved = false
        var neighborView: UIView?
        var displaced = false
    }
    /// 每次卷页提交递增：预取结果落地前若已有新的交互式卷页接管，丢弃过期结果。
    private var curlTurnGeneration = 0
    /// 程序化卷页 continuation 的归属次号：迟到的预取收尾只能恢复自己那一轮。
    private var curlTurnTicket = 0
    private var activeCurlTurnTicket: Int?
    /// 当前进行中的翻页任务与连点队列（每次点击都计数；排队中的后续点击按「连点快翻」瞬时执行，跳转时整体清空取消）。
    private var turnTask: Task<Bool, Never>?
    private var pendingTurns: [(forward: Bool, animated: Bool?, rapid: Bool)] = []
    /// 大幅跳转后短暂提供的「返回原位置」目标。
    @Published private(set) var jumpBackLocator: Locator?
    private var jumpBackTask: Task<Void, Never>?
    private var publicationPositions: [Locator] = []
    /// 目录缓存，供拖动预览按位置匹配章节名。
    private var tocEntries: [TOCEntry] = []
    /// 目录条目按起始进度排序的索引：拖动预览用它定位「所在章节」，任何位置都能给出章节名。
    private var chapterIndex: [(title: String, start: Double)] = []
    @Published private(set) var bookmarks: [Locator] = []
    @Published var bookmarkError: String?
    private var canSaveBookmarks = true

    private let context: ModelContext
    let settingsStore: ReaderSettingsStore
    private let interaction: ReaderInteractionStore
    private lazy var navigationAdapter = DirectionalNavigationAdapter(
        pointerPolicy: .init(minimumHorizontalEdgeSize: 0, horizontalEdgeThresholdPercent: UserDefaults.standard.object(forKey: "reading.edge") as? Double ?? 0.3),
        animatedTransition: true,
        onNavigation: { [weak self] in
            self?.hideChrome()
        }
    )
    private var saveTask: Task<Void, Never>?
    private var tapToken: InputObservableToken?
    private var systemIsDark: Bool
    private var lastAppliedSystemIsDark: Bool
    private var isSceneActive = true

    private let session = ReadingSession()
    private var backgroundWindowSize: CGSize?
    private var pendingAppearanceUpdate = false
    private var navigationTask: Task<Void, Never>?
    /// 连续滚动模式下自动翻页 / 音量键发起的 `go(to:)`：同样要被后续导航取消。
    private var scrollNavigationTask: Task<Bool, Never>?
    private var isLandscape = false
    private var lastAutoNight = false
    @Published var saveFailed = false

    /// 进度持久化防抖间隔。
    private let saveDebounce: Duration = .milliseconds(800)

    init(
        book: Book,
        publication: Publication,
        context: ModelContext,
        settingsStore: ReaderSettingsStore,
        systemIsDark: Bool,
        interaction: ReaderInteractionStore = ReaderInteractionStore()
    ) throws {
        self.book = book
        self.publication = publication
        self.context = context
        self.settingsStore = settingsStore
        self.systemIsDark = systemIsDark
        self.lastAppliedSystemIsDark = systemIsDark
        self.interaction = interaction
        currentLocator = book.locator
        totalProgression = book.totalProgression
        chapterTitle = book.locator?.title

        navigator = try EPUBNavigatorViewController(
            publication: publication,
            initialLocation: book.locator,
            config: .init(preferences: settingsStore.preferences(for: publication, systemIsDark: systemIsDark),
                          fontFamilyDeclarations: settingsStore.settings.fontDeclarations)
        )
        bind(navigator)
        syncContentInsets()
        syncCanvasBackgroundColor()
        navigationAdapter.animatedTransition = settingsStore.settings.isPageTurnAnimated
        lastAutoNight = settingsStore.settings.isNight(at: .now)
        if let data = book.bookmarkData {
            do {
                let records = try JSONDecoder().decode([Data].self, from: data)
                let saved: [Locator] = try records.compactMap { try Locator(jsonData: $0) }
                bookmarks = saved
                canSaveBookmarks = saved.count == records.count
                if !canSaveBookmarks { bookmarkError = "部分书签无法读取，已暂停写入以保护原有书签。" }
            } catch {
                canSaveBookmarks = false
                bookmarkError = "无法读取这本书的书签。"
            }
        }

        session.resume()
        persist()
    }

    deinit {
        saveTask?.cancel()
        paginationTask?.cancel()
        navigationTask?.cancel()
        scrollNavigationTask?.cancel()
        turnTask?.cancel()
        jumpBackTask?.cancel()
        curlCaptureTask?.cancel()
        curlCommitTask?.cancel()
        curlResyncTask?.cancel()
        curlTurnContinuation?.resume(returning: false)
    }

    /// 挂 delegate、翻页适配器与自定义点击手势。
    private func bind(_ navigator: EPUBNavigatorViewController) {
        navigator.delegate = self
        applyInteractionSettings()
        // 边缘点击 / 键盘方向键翻页，优先于自定义 tap 处理。
        navigationAdapter.bind(to: navigator)
        tapToken = navigator.addObserver(.tap { [weak self, weak navigator] event in
            guard let self, let navigator, self.navigator === navigator else { return false }
            return await self.handleTap(at: event.location, in: navigator.view.bounds)
        })
    }

    func applyInteractionSettings() {
        let zones = interaction.layout
        let style = settingsStore.settings.resolvedPageTurnStyle
        let usesCustomTransition = style == .curl || style == .fastFade || style == .slide
        navigationAdapter.pointerPolicy.edges = (zones.preset == .custom || settingsStore.settings.scroll || usesCustomTransition)
            ? [] : .horizontal
        navigationAdapter.pointerPolicy.horizontalEdgeThresholdPercent = UserDefaults.standard.object(forKey: "reading.edge") as? Double ?? 0.3
        let curlActive = style == .curl
            && !settingsStore.settings.scroll
            && settingsStore.settings.isPageTurnAnimated
            && !UIAccessibility.isReduceMotionEnabled
        updateCurlPager(active: curlActive)
        // 卷页激活时每次都重放一遍禁用：Readium 重建内部 UICollectionView 后，
        // 只在安装时遍历一次是不够的，重新可滚会与卷页 pan 同时生效。
        if curlActive { setInternalPagingScrollEnabled(false) }
    }

    // MARK: - 交互式横向卷页

    private func updateCurlPager(active: Bool) {
        if !active {
            guard curlPager != nil else { return }
            curlCaptureToken += 1
            curlCaptureTask?.cancel()
            curlCaptureTask = nil
            curlResyncTask?.cancel()
            curlResyncTask = nil
            isCurlCapturing = false
            curlPrefetch = nil
            resumeCurlTurnContinuation(false)
            removeCurlPager()
            setInternalPagingScrollEnabled(true)
            return
        }
        if let pager = curlPager {
            pager.canvasColor = effectiveCanvasUIColor
            if navigator.parent != nil, pager.hostController.parent === navigator.parent { return }
            removeCurlPager()
        }
        guard let host = navigator.parent, let view = navigator.view else { return }
        // 研究分支默认自研 Metal 卷页；UserDefaults "reading.curl.metal" = false 回退系统卷页对照。
        let useMetal = UserDefaults.standard.object(forKey: "reading.curl.metal") as? Bool ?? true
        let pager: any CurlPaging = (useMetal ? MetalCurlPager.make() : nil) ?? PageCurlPager()
        pager.isRTL = navigator.presentation.readingProgression == .rtl
        pager.canvasColor = effectiveCanvasUIColor
        // 安装阶段处于 SwiftUI makeUIViewController 期间、视图尚未上窗，不能用强制提交截图
        // （会走临时窗口路径触发 UIKit 控制器层级检查异常导致闪退）；初始快照稍后由刷新任务重截。
        pager.setCurrent(view: nil)
        pager.onCommitTurn = { [weak self] forward in
            guard let self else { return }
            CurlLog.log("commit: forward=\(forward) prefetch=\(self.curlPrefetch != nil)")
            self.hideChrome()
            self.curlTurnGeneration += 1
            self.curlPager?.rotate(forward: forward)
            if let prefetch = self.curlPrefetch, prefetch.forward == forward {
                self.curlPrefetch = nil
                self.finishCurlPrefetch(prefetch, pager: pager, generation: self.curlTurnGeneration)
                return
            }
            // 手势卷页的提交：真实翻页与下一轮预捕获在动画结束后串行进行。
            // 记录提交任务：真实翻页落定前到来的点击 / 音量键要等它，
            // 否则会在邻居快照为空时走无卷页兜底并与这次导航并发。
            let previousCommit = self.curlCommitTask
            self.curlCommitID += 1
            let commitID = self.curlCommitID
            self.curlCommitTask = Task { @MainActor [weak self] in
                await previousCommit?.value
                guard let self else { return }
                let options = NavigatorGoOptions(animated: false)
                let moved = forward
                    ? await self.navigator.goForward(options: options)
                    : await self.navigator.goBackward(options: options)
                if self.curlCommitID == commitID { self.curlCommitTask = nil }
                self.resumeCurlTurnContinuation(moved)
                // 翻页失败（如章节加载失败）时快照已轮转，需要按真实画面重新同步。
                self.refreshCurlSnapshots(resyncCurrent: !moved)
            }
        }
        pager.onTurnInterrupted = { [weak self] in
            guard let self else { return }
            guard self.curlPrefetch != nil else {
                self.resumeCurlTurnContinuation(false)
                return
            }
            // 程序化预取已启动（可能已推进/位移 navigator）：作废旧任务并等它退出，
            // 再回到被中断前的确认位置（预取可能停在往返中的邻页），最后按真实画面重同步。
            self.curlPrefetch = nil
            self.curlCaptureToken += 1
            let token = self.curlCaptureToken
            self.curlCaptureTask?.cancel()
            self.curlCaptureTask = nil
            self.isCurlCapturing = false
            self.curlSnapshotLocator = nil
            let previous = self.lastCurlCaptureTask
            let restore = self.currentLocator
            Task { @MainActor [weak self] in
                await previous?.value
                guard let self, self.curlCaptureToken == token else { return }
                if let restore,
                   !Self.isSameCurlPosition(self.navigator.currentLocation ?? restore, restore) {
                    _ = await self.navigator.go(to: restore)
                    await self.waitCurlRender()
                }
                guard self.curlCaptureToken == token else { return }
                self.refreshCurlSnapshots(resyncCurrent: true)
            }
            self.resumeCurlTurnContinuation(false)
        }
        pager.onTap = { [weak self] point in
            guard let self, let bounds = self.navigator.view?.bounds else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 卷页层盖住了 WKWebView，正文里的链接 / 脚注引用收不到触摸：
                // 非翻页热区的点击先探一次可交互元素，命中就交给网页自己处理。
                if await self.activateInteractiveElementIfNeeded(at: point, in: bounds) { return }
                _ = await self.handleTap(at: point, in: bounds)
            }
        }
        pager.onFallbackSwipe = { [weak self] forward in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.hideChrome()
                _ = await self.turnPage(forward: forward)
            }
        }
        host.addChild(pager.hostController)
        pager.hostController.view.frame = view.frame
        pager.hostController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.addSubview(pager.hostController.view)
        pager.hostController.didMove(toParent: host)
        curlPager = pager
        CurlLog.log("pager: installed \(type(of: pager)) metal=\(useMetal)")
        refreshCurlSnapshots()
    }

    /// 阅读宿主上窗后重捕卷页快照：安装阶段视图未上窗不截图，由此钩子补第一帧。
    func curlPagerDidAppear() {
        CurlLog.log("pager: host appeared")
        refreshCurlSnapshots(resyncCurrent: true)
    }

    private func removeCurlPager() {
        guard let pager = curlPager else { return }
        // 先收尾再摘除：Metal 引擎的显示链接与在飞的提交弹簧只认 pager 自己，
        // 不 reset 会让迟到的 onCommitTurn 对 navigator 发一次无动画的真实翻页。
        pager.reset()
        pager.hostController.willMove(toParent: nil)
        pager.hostController.view.removeFromSuperview()
        pager.hostController.removeFromParent()
        curlPager = nil
    }

    /// 程序化卷页开始播放时调用：动画期间下层 navigator 被快照页盖住，
    /// 立即并行执行真实翻页并预捕获同方向下一侧快照，动画结束时结果基本就绪，
    /// 连点或下一次点击不再排队等捕获完成。
    private func beginCurlProgrammaticPrefetch(forward: Bool, ticket: Int) {
        let token = curlCaptureToken
        isCurlCapturing = true
        let prefetch = CurlPrefetch(forward: forward, token: token, ticket: ticket)
        let task = Task { @MainActor [weak self, weak prefetch] in
            var result = CurlPrefetchResult()
            defer {
                prefetch?.result = result
                if let self, token == self.curlCaptureToken {
                    self.isCurlCapturing = false
                    self.curlCaptureTask = nil
                    self.refreshPagination()
                }
            }
            guard let self else { return }
            let options = NavigatorGoOptions(animated: false)
            let moved = forward
                ? await self.navigator.goForward(options: options)
                : await self.navigator.goBackward(options: options)
            result.moved = moved
            guard moved, token == self.curlCaptureToken else { return }
            // 连点积压时跳过中间页的邻居往返预捕获，立即释放串行队列进入快进，避免松手后拖尾。
            guard self.pendingTurns.isEmpty else { return }
            let committed = self.navigator.currentLocation ?? self.currentLocator
            await self.waitCurlRender()
            guard token == self.curlCaptureToken else { return }
            let neighbor = await self.captureCurlNeighbor(forward: forward, token: token)
            result.neighborView = neighbor.view
            result.displaced = neighbor.displaced
            // 返程失败且未被跳转接管时，回到提交后的位置。
            if neighbor.displaced, token == self.curlCaptureToken, let committed {
                _ = await self.navigator.go(to: committed)
                await self.waitCurlRender()
            }
        }
        prefetch.task = task
        curlCaptureTask = task
        lastCurlCaptureTask = task
        curlPrefetch = prefetch
    }

    /// 动画结束（didFinishAnimating 已触发并轮转）后应用预取结果：补位置状态并挂上下一侧邻居快照，
    /// 完成后才释放翻页串行化 continuation，保证紧随其后的点击能直接开始下一次卷页。
    private func finishCurlPrefetch(_ prefetch: CurlPrefetch, pager: any CurlPaging, generation: Int) {
        Task { @MainActor [weak self] in
            await prefetch.task?.value
            guard let self else { return }
            guard prefetch.token == self.curlCaptureToken, self.curlPager === pager else {
                self.resumeCurlTurnContinuation(false, ticket: prefetch.ticket)
                return
            }
            // 预取落地前已有新的卷页提交接管：不再覆盖当前状态。
            guard generation == self.curlTurnGeneration else { return }
            let result = prefetch.result
            if result.moved {
                // 预取期间位置回调被抑制，这里补上真实阅读位置的状态更新。
                if let locator = self.navigator.currentLocation ?? self.currentLocator {
                    self.applyLocationChange(locator, allowCurlResync: false)
                    self.curlSnapshotLocator = locator
                }
                if prefetch.forward {
                    pager.setNext(result.neighborView)
                } else {
                    pager.setPrevious(result.neighborView)
                }
            } else {
                // 翻页失败（如章节加载失败）时快照已轮转，需要按真实画面重新同步。
                self.refreshCurlSnapshots(resyncCurrent: true)
            }
            self.resumeCurlTurnContinuation(result.moved, ticket: prefetch.ticket)
        }
    }

    /// 卷页模式下禁用 Readium 内部分页滚动，横向手势交给卷页引擎；程序化翻页不受影响。
    private func setInternalPagingScrollEnabled(_ enabled: Bool) {
        guard let root = navigator.view else { return }
        func walk(_ view: UIView) {
            if let collectionView = view as? UICollectionView {
                collectionView.isScrollEnabled = enabled
            }
            for child in view.subviews { walk(child) }
        }
        walk(root)
    }

    /// 空闲时预捕获缺失的上/下一页快照：先截当前页盖住画面，再静默往返相邻页截图，
    /// 全程抑制位置保存，结束后回到原页并刷新邻居。翻页轮转后仍有效的一侧直接复用，
    /// 两侧都有效时完全跳过，避免每次翻页都做整轮往返导航。
    /// `resyncCurrent`：位置在卷页引擎之外变化过（跳转 / 无卷页兜底翻页 / 重排 / 视口变化），
    /// 先按真实画面重截当前页并重捕两侧，否则卷页层会一直盖着旧页、看起来「翻不动」。
    private func refreshCurlSnapshots(resyncCurrent: Bool = false) {
        // curlPrefetch != nil 表示程序化卷页动画仍在进行：此时不能动 pager / 往返导航，
        // 否则会清掉正在卷曲动画里的快照页或与预取导航交错。
        guard let pager = curlPager, !isCurlCapturing, curlPrefetch == nil, isSceneActive else {
            CurlLog.log("refresh: skip pager=\(curlPager != nil) capturing=\(isCurlCapturing) prefetch=\(curlPrefetch != nil) scene=\(isSceneActive)")
            return
        }
        let needNext = resyncCurrent || pager.needsNext
        let needPrevious = resyncCurrent || pager.needsPrevious
        guard needNext || needPrevious else { return }
        CurlLog.log("refresh: start resync=\(resyncCurrent) next=\(needNext) prev=\(needPrevious)")
        curlCaptureTask?.cancel()
        curlResyncTask?.cancel()
        curlResyncTask = nil
        let token = curlCaptureToken
        let previousCapture = lastCurlCaptureTask
        isCurlCapturing = true
        let retained = pager.suspendNeighbors()
        let task = Task { @MainActor [weak self] in
            // 被跳转取消的上一轮可能还卡在 await 导航上，等它退出再开始往返，避免两轮导航交错。
            await previousCapture?.value
            guard let self else { return }
            defer {
                // 被跳转取消时状态已由 cancelPendingTurns 接管，避免清掉新任务。
                if token == self.curlCaptureToken {
                    self.isCurlCapturing = false
                    self.curlCaptureTask = nil
                    // 切后台中断的预捕获：回前台时的刷新会因仍在捕获而被跳过，这里补一次，
                    // 否则邻居快照一直为空。
                    if Task.isCancelled, self.isSceneActive, self.curlPager === pager {
                        DispatchQueue.main.async { [weak self] in self?.refreshCurlSnapshots() }
                    }
                    // 当前页快照仍缺失（未上窗 / 渲染未完成 / 栅格化失败）：退避自愈重捕，
                    // 超过 8 次放弃，避免无限循环；用户翻页 / 回前台会重置计数。
                    if !Task.isCancelled, self.isSceneActive, self.curlPager === pager, pager.needsCurrent {
                        self.curlHealAttempts += 1
                        if self.curlHealAttempts <= 8 {
                            let delay = 0.3 * Double(self.curlHealAttempts)
                            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                                self?.refreshCurlSnapshots(resyncCurrent: true)
                            }
                        } else {
                            CurlLog.log("refresh: heal gave up after \(self.curlHealAttempts) attempts")
                        }
                    }
                }
                self.refreshPagination()
            }
            guard token == self.curlCaptureToken else { return }
            let origin = self.navigator.currentLocation ?? self.currentLocator
            if resyncCurrent {
                await self.waitCurlRender()
                guard token == self.curlCaptureToken, self.curlPager === pager else { return }
                pager.setCurrent(view: await self.captureCurlPageView())
            }
            var displaced = false
            var nextView: UIView?
            var previousView: UIView?
            // 降级模式（当前页纹理缺失、Metal 层隐藏露出真实页）：不做往返导航，
            // 否则捕获循环会把真实页面来回翻动，看起来像「界面一直切换」。
            let degraded = pager.needsCurrent
            if degraded {
                CurlLog.log("refresh: degraded, skip neighbor round-trips")
            } else {
                if needNext {
                    let next = await self.captureCurlNeighbor(forward: true, token: token)
                    displaced = next.displaced
                    nextView = next.view
                }
                if needPrevious, !displaced {
                    let previous = await self.captureCurlNeighbor(forward: false, token: token)
                    displaced = previous.displaced
                    previousView = previous.view
                }
                // 被跳转取消时导航归跳转所有；其余取消（切后台 / 退出模式）仍回到原页。
                if displaced, token == self.curlCaptureToken, let origin {
                    _ = await self.navigator.go(to: origin)
                    await self.waitCurlRender()
                }
            }
            guard token == self.curlCaptureToken, self.curlPager === pager else { return }
            if !resyncCurrent {
                await self.waitCurlRender()
                guard token == self.curlCaptureToken, self.curlPager === pager else { return }
                pager.setCurrent(view: await self.captureCurlPageView())
            }
            if !pager.needsCurrent { self.curlHealAttempts = 0 }
            // 未重捕的一侧恢复轮转保留的旧快照，下一轮翻页才能继续复用。
            pager.setNext(needNext && !degraded ? nextView : retained.next)
            pager.setPrevious(needPrevious && !degraded ? previousView : retained.previous)
            self.curlSnapshotLocator = origin
        }
        curlCaptureTask = task
        lastCurlCaptureTask = task
    }

    /// 往返一页截图。只要 token 变了（跳转接管了导航）就不再做任何返程导航，
    /// 否则返程会把跳转目标再挪一页。`displaced` 表示结束时 navigator 可能没回到原页。
    private func captureCurlNeighbor(forward: Bool, token: Int) async -> (view: UIView?, displaced: Bool) {
        guard !Task.isCancelled, token == curlCaptureToken else { return (nil, false) }
        let options = NavigatorGoOptions(animated: false)
        let moved = forward
            ? await navigator.goForward(options: options)
            : await navigator.goBackward(options: options)
        guard moved else {
            CurlLog.log("neighbor: forward=\(forward) move failed")
            return (nil, false)
        }
        await waitCurlRender()
        guard token == curlCaptureToken else { return (nil, true) }
        let view = await captureCurlPageView()
        let returned = forward
            ? await navigator.goBackward(options: options)
            : await navigator.goForward(options: options)
        await waitCurlRender()
        CurlLog.log("neighbor: forward=\(forward) view=\(view != nil) returned=\(returned)")
        return (view, !returned)
    }

    /// 阅读位置在卷页引擎之外发生变化（目录 / 进度条 / 书签跳转、重排后的位置修正等）时，
    /// 防抖后重新同步卷页快照。卷页提交、翻页任务与预捕获自身引起的变化不在这里处理。
    private func scheduleCurlResyncIfNeeded(for locator: Locator) {
        guard curlPager != nil, turnTask == nil, curlCommitTask == nil, !isCurlCapturing else { return }
        if let snapshot = curlSnapshotLocator, Self.isSameCurlPosition(snapshot, locator) { return }
        curlResyncTask?.cancel()
        curlResyncTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled else { return }
            guard self.turnTask == nil, self.curlCommitTask == nil else { return }
            self.curlResyncTask = nil
            self.refreshCurlSnapshots(resyncCurrent: true)
        }
    }

    private static func isSameCurlPosition(_ lhs: Locator, _ rhs: Locator) -> Bool {
        guard lhs.href == rhs.href else { return false }
        let l = lhs.locations.progression ?? -1
        let r = rhs.locations.progression ?? -1
        return abs(l - r) < 0.0001
    }

    private func waitCurlRender() async {
        // 章节切换等场景新 WebView 异步加载，等可见 WebView 不再 loading 再留一小段合成时间，
        // 避免快照截到空白页（白屏 / 白闪）。
        let deadline = ContinuousClock.now + .milliseconds(900)
        while ContinuousClock.now < deadline, !Task.isCancelled, let root = navigator.view {
            let loadingVisible = Self.collectWebViews(in: root).contains { webView in
                guard webView.isLoading else { return false }
                return root.bounds.intersects(webView.convert(webView.bounds, to: root))
            }
            if !loadingVisible { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        try? await Task.sleep(for: .milliseconds(60))
        navigator.view?.layoutIfNeeded()
    }

    /// 用 WKWebView 官方 takeSnapshot 合成当前页快照：snapshotView / drawHierarchy
    /// 都拿不到远程渲染层的新帧（白图或定格加载帧），takeSnapshot 是唯一可靠路径。
    func captureCurlPageView() async -> UIView? {
        guard let view = navigator.view, view.bounds.width > 1, view.bounds.height > 1 else {
            CurlLog.log("capture: no navigator view")
            return nil
        }
        guard view.window != nil else {
            CurlLog.log("capture: skip, not in window")
            return nil
        }
        let visible = Self.collectWebViews(in: view).filter { webView in
            view.bounds.intersects(webView.convert(webView.bounds, to: view))
        }
        guard !visible.isEmpty else {
            CurlLog.log("capture: no visible webview")
            return nil
        }
        // 仍在加载时截到的是加载态帧（白页+spinner），视为无效：露出真实页等自愈重捕。
        guard !visible.contains(where: { $0.isLoading }) else {
            CurlLog.log("capture: webview loading, skip")
            return nil
        }
        var snaps: [(frame: CGRect, image: UIImage)] = []
        for webView in visible {
            guard let image = try? await webView.takeSnapshot(configuration: nil) else { continue }
            snaps.append((webView.convert(webView.bounds, to: view), image))
        }
        guard !snaps.isEmpty else {
            CurlLog.log("capture: takeSnapshot failed")
            return nil
        }
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = view.window?.screen.scale ?? UIScreen.main.scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { _ in
            self.effectiveCanvasUIColor.setFill()
            UIRectFill(view.bounds)
            for snap in snaps {
                snap.image.draw(in: snap.frame)
            }
        }
        CurlLog.log("capture: composite \(snaps.count) webviews px=\(Int(image.size.width * image.scale))x\(Int(image.size.height * image.scale))")
        let imageView = UIImageView(image: image)
        imageView.frame = view.bounds
        imageView.contentMode = .scaleToFill
        return imageView
    }

    private func resumeCurlTurnContinuation(_ moved: Bool, ticket: Int? = nil) {
        if let ticket, ticket != activeCurlTurnTicket { return }
        activeCurlTurnTicket = nil
        curlTurnContinuation?.resume(returning: moved)
        curlTurnContinuation = nil
    }

    func hideChrome() {
        if isChromeVisible {
            isChromeVisible = false
        }
    }

    /// 卷页层吞掉了全部触摸，正文链接与脚注引用无法响应。
    /// 只在「这次点击不会翻页」时探测点击处的可交互元素，命中则派发 click 并吃掉这次点击；
    /// 翻页热区不探测，保证点击翻页仍是 0ms。
    private func activateInteractiveElementIfNeeded(at point: CGPoint, in bounds: CGRect) async -> Bool {
        guard !curlTapWouldTurnPage(at: point, in: bounds) else { return false }
        guard let root = navigator.view else { return false }
        let webViews = Self.collectWebViews(in: root).filter { root.bounds.intersects($0.convert($0.bounds, to: root)) }
        for webView in webViews {
            let local = webView.convert(point, from: root)
            guard webView.bounds.contains(local) else { continue }
            let zoom = webView.scrollView.zoomScale
            let script = """
            (function () {
                var e = document.elementFromPoint(\(local.x / zoom), \(local.y / zoom));
                if (!e) return null;
                var t = e.closest('a[href], [epub\\:type="noteref"], [role="doc-noteref"], [role="link"]');
                if (!t) return null;
                t.click();
                return t.tagName;
            })()
            """
            guard let result = try? await webView.evaluateJavaScript(script), !(result is NSNull) else { continue }
            CurlLog.log("tap: activated \(result)")
            return true
        }
        return false
    }

    /// 这次点击是否会翻页（判定与 handleTap 的热区逻辑保持一致）。
    private func curlTapWouldTurnPage(at point: CGPoint, in bounds: CGRect) -> Bool {
        guard !settingsStore.settings.scroll, bounds.width > 0 else { return false }
        let zones = interaction.layout
        if zones.preset == .custom {
            switch zones.action(at: point, in: bounds.size) {
            case .previousPage, .nextPage: return true
            case .toggleMenu, .none: return false
            }
        }
        let edgeRatio = UserDefaults.standard.object(forKey: "reading.edge") as? Double ?? 0.3
        let xRatio = Double(point.x / bounds.width)
        return xRatio <= edgeRatio || xRatio >= 1.0 - edgeRatio
    }

    private func handleTap(at point: CGPoint, in bounds: CGRect) async -> Bool {
        let zones = interaction.layout
        if !settingsStore.settings.scroll {
            if zones.preset == .custom {
                switch zones.action(at: point, in: bounds.size) {
                case .previousPage:
                    hideChrome()
                    _ = await turnPage(forward: false)
                case .nextPage:
                    hideChrome()
                    _ = await turnPage(forward: true)
                case .toggleMenu:
                    isChromeVisible.toggle()
                case .none:
                    break
                }
                return true
            }

            let style = settingsStore.settings.resolvedPageTurnStyle
            // slide 也自管边缘点击：Readium 内置边缘翻页在动画期间会忽略点击，连点会丢。
            if style == .curl || style == .fastFade || style == .slide, bounds.width > 0 {
                let edgeRatio = UserDefaults.standard.object(forKey: "reading.edge") as? Double ?? 0.3
                let xRatio = Double(point.x / bounds.width)
                let isRTL = navigator.presentation.readingProgression == .rtl
                if xRatio <= edgeRatio {
                    hideChrome()
                    _ = await turnPage(forward: isRTL)
                    return true
                } else if xRatio >= 1.0 - edgeRatio {
                    hideChrome()
                    _ = await turnPage(forward: !isRTL)
                    return true
                }
            }
        }
        isChromeVisible.toggle()
        return true
    }

    // MARK: - 设置

    private func currentPreferences() -> EPUBPreferences {
        settingsStore.preferences(
            for: publication,
            systemIsDark: systemIsDark,
            screenBrightness: Double(UIScreen.main.brightness),
            at: .now,
            landscape: isLandscape
        )
    }

    /// 当前页面的有效整页底色：单页装帧底色优先，否则与当前阅读主题背景色一致。
    var effectiveCanvasUIColor: UIColor {
        if let pageBackground {
            return pageBackground.uiColor
        }
        return settingsStore.settings.effectiveCanvasUIColor(
            systemIsDark: systemIsDark,
            screenBrightness: Double(UIScreen.main.brightness),
            at: .now
        )
    }

    /// 同步更新 navigator 与 WKWebView 祖先容器背景色，消除切换主题时正文与上下留白不同步变色的延迟。
    /// 仅修改包含 WKWebView 的祖先层级，绝不给 iOS 26 UIScrollView 内部浮层/指示器等兄弟视图涂上不透明底色，防止切回前台后遮挡正文变空白。
    func syncCanvasBackgroundColor() {
        let canvasColor = effectiveCanvasUIColor
        let preservesPublisherCanvas = pageBackground != nil
        UIView.performWithoutAnimation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            navigator.view.backgroundColor = canvasColor
            navigator.view.superview?.backgroundColor = canvasColor
            _ = Self.applyCanvasColor(canvasColor, in: navigator.view, preservesPublisherCanvas: preservesPublisherCanvas)
        }
    }

    @discardableResult
    static func applyCanvasColor(_ color: UIColor, in root: UIView, preservesPublisherCanvas: Bool) -> Bool {
        var containsWebView = false
        for child in root.subviews {
            if let webView = child as? WKWebView {
                containsWebView = true
                if #available(iOS 26.0, *) {
                    webView.scrollView.topEdgeEffect.isHidden = true
                    webView.scrollView.bottomEdgeEffect.isHidden = true
                }
                if !preservesPublisherCanvas {
                    webView.superview?.backgroundColor = color
                    webView.scrollView.backgroundColor = color
                    webView.underPageBackgroundColor = color
                }
            } else {
                let childHasWebView = applyCanvasColor(color, in: child, preservesPublisherCanvas: preservesPublisherCanvas)
                if childHasWebView {
                    containsWebView = true
                    if let scrollView = child as? UIScrollView {
                        if #available(iOS 26.0, *) {
                            scrollView.topEdgeEffect.isHidden = true
                            scrollView.bottomEdgeEffect.isHidden = true
                        }
                        scrollView.backgroundColor = color
                    } else if !preservesPublisherCanvas {
                        child.backgroundColor = color
                    }
                }
            }
        }
        return containsWebView
    }

    func applyPreferences() {
        applyInteractionSettings()
        navigationAdapter.animatedTransition = settingsStore.settings.isPageTurnAnimated
            && settingsStore.settings.resolvedPageTurnStyle == .slide
        lastAppliedSystemIsDark = systemIsDark
        syncCanvasBackgroundColor()
        navigator.submitPreferences(currentPreferences())
        refreshPagination()
        syncContentInsets()
        lastAutoNight = settingsStore.settings.isNight(at: .now)
    }

    /// 屏幕亮度变化时刷新「匹配周边环境」颜色模式。
    func updateAmbientBrightness() {
        guard settingsStore.settings.resolvedColorMode == .ambient, isSceneActive else { return }
        applyPreferences()
    }

    /// 横竖屏切换时，按需重新提交双栏偏好。
    func viewportChanged(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let landscape = size.width > size.height
        refreshPagination()
        applyInteractionSettings()
        // 视口尺寸变化后旧快照全部失效：清空并按真实画面重捕。
        if curlPager != nil {
            curlPager?.clearNeighbors()
            curlSnapshotLocator = nil
            refreshCurlSnapshots(resyncCurrent: true)
        }
        guard landscape != isLandscape else { return }
        isLandscape = landscape
        if settingsStore.settings.landscapeTwoColumnsEnabled {
            applyPreferences()
        }
    }

    /// 自动夜间跨过起止时间点时刷新主题。
    func refreshForTimeOfDay(_ date: Date = .now) {
        guard settingsStore.settings.isAutoNightEnabled else { return }
        let night = settingsStore.settings.isNight(at: date)
        guard night != lastAutoNight else { return }
        applyPreferences()
    }

    @discardableResult
    func turnPage(forward: Bool, animated: Bool? = nil) async -> Bool {
        // 串行化：翻页动画进行中把点击逐个排队，每次点击都计数并依次翻页，不丢请求。
        // 卷页连点每击播短卷曲动画（节奏对齐 Books）；非卷页连点批量快闪、速率随请求数。
        if let active = turnTask {
            pendingTurns.append((forward: forward, animated: animated, rapid: true))
            if settingsStore.settings.resolvedPageTurnStyle == .curl, !settingsStore.settings.scroll {
                curlPager?.accelerateActiveTurn()
            }
            return await active.value
        }
        let task = Task { [weak self] () -> Bool in
            guard let self else { return false }
            self.curlHealAttempts = 0
            var moved = await self.performTurn(forward: forward, animated: animated)
            var needsCurlResync = false
            while !Task.isCancelled, !self.pendingTurns.isEmpty {
                let style = self.settingsStore.settings.resolvedPageTurnStyle
                if style == .curl, !self.settingsStore.settings.scroll {
                    // 仅积压 1 次点击且邻页就绪时播一次紧凑卷页；多击积压直接快进合并，松手即停在目标页。
                    if self.pendingTurns.count == 1,
                       let pager = self.curlPager,
                       pager.canAnimateTurn(forward: self.pendingTurns[0].forward) {
                        let next = self.pendingTurns.removeFirst()
                        moved = await self.performTurn(forward: next.forward, animated: next.animated, rapid: true)
                    } else {
                        let batch = self.pendingTurns
                        self.pendingTurns.removeAll()
                        var i = 0
                        while i < batch.count, !Task.isCancelled {
                            let direction = batch[i].forward
                            var j = i
                            while j < batch.count, batch[j].forward == direction { j += 1 }
                            if await self.performCurlBurstTurn(forward: direction, count: j - i) {
                                moved = true
                                needsCurlResync = true
                            }
                            i = j
                        }
                    }
                } else {
                    let batch = self.pendingTurns
                    self.pendingTurns.removeAll()
                    var i = 0
                    while i < batch.count, !Task.isCancelled {
                        let direction = batch[i].forward
                        var j = i
                        while j < batch.count, batch[j].forward == direction { j += 1 }
                        moved = await self.performBurstTurn(forward: direction, count: j - i)
                        i = j
                    }
                }
            }
            self.turnTask = nil
            if needsCurlResync, !Task.isCancelled {
                // 连点快进不经过 onCommitTurn：方向不匹配时残留的 curlPrefetch 会让 refreshCurlSnapshots
                // 的 guard 挡掉重同步，卷页层会一直隐藏。先等残留预捕获收尾，再重同步最终页快照。
                let stale = self.curlPrefetch
                self.curlPrefetch = nil
                await stale?.task?.value
                if self.curlPrefetch == nil { self.isCurlCapturing = false }
                self.refreshCurlSnapshots(resyncCurrent: true)
            }
            return moved
        }
        turnTask = task
        return await task.value
    }

    private func cancelPendingTurns() {
        pendingTurns.removeAll()
        turnTask?.cancel()
        turnTask = nil
        pageTurnOverlay?.removeFromSuperview()
        pageTurnOverlay = nil
        curlCaptureToken += 1
        curlCaptureTask?.cancel()
        curlCaptureTask = nil
        curlResyncTask?.cancel()
        curlResyncTask = nil
        curlSnapshotLocator = nil
        isCurlCapturing = false
        curlPrefetch = nil
        curlPager?.reset()
        curlPager?.clearNeighbors()
        resumeCurlTurnContinuation(false)
    }

    private func performTurn(forward: Bool, animated: Bool?, rapid: Bool = false) async -> Bool {
        guard !Task.isCancelled else { return false }
        let shouldAnimate = (animated ?? settingsStore.settings.isPageTurnAnimated)
            && !UIAccessibility.isReduceMotionEnabled
        let style = settingsStore.settings.resolvedPageTurnStyle

        if shouldAnimate, !settingsStore.settings.scroll, style == .curl, let pager = curlPager {
            // 先等上一次手势卷页的真实翻页落定（它结束时会启动新一轮预捕获），再等预捕获完成。
            await curlCommitTask?.value
            await curlCaptureTask?.value
            guard !Task.isCancelled else { return false }
            if curlPager === pager, pager.canAnimateTurn(forward: forward) {
                resumeCurlTurnContinuation(false)
                curlTurnTicket += 1
                let ticket = curlTurnTicket
                activeCurlTurnTicket = ticket
                var animated = false
                let moved = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    curlTurnContinuation = continuation
                    if pager.animateTurn(forward: forward, duration: rapid ? 0.14 : 0.45) {
                        animated = true
                        beginCurlProgrammaticPrefetch(forward: forward, ticket: ticket)
                    } else {
                        resumeCurlTurnContinuation(false, ticket: ticket)
                    }
                }
                if animated {
                    CurlLog.log("turn: curl animate forward=\(forward) moved=\(moved)")
                    return moved
                }
                // 卷页层暂不可动（系统仍在收尾上一次转场等）：清掉残留动画状态，退回直接翻页并重同步，
                // 避免点击被静默丢弃。
                CurlLog.log("turn: animateTurn refused forward=\(forward)")
                if curlPager === pager { pager.reset() }
            }
            if curlPager === pager {
                // 没有邻居快照（边界 / 捕获失败）：卷页层盖在阅读视图上，
                // 不能在它下面做覆盖层过渡（用户看不到），直接翻页后重新同步快照。
                let options = NavigatorGoOptions(animated: false)
                let moved = forward
                    ? await navigator.goForward(options: options)
                    : await navigator.goBackward(options: options)
                CurlLog.log("turn: curl no-snapshot direct forward=\(forward) moved=\(moved)")
                if moved { refreshCurlSnapshots(resyncCurrent: true) }
                return moved
            }
        }

        if shouldAnimate, !settingsStore.settings.scroll, (style == .curl || style == .fastFade) {
            return await turnPageWithSnapshotTransition(forward: forward, style: style)
        }

        let options = NavigatorGoOptions(animated: shouldAnimate)
        CurlLog.log("turn: navigator direct forward=\(forward) animated=\(shouldAnimate) style=\(style)")
        return forward
            ? await navigator.goForward(options: options)
            : await navigator.goBackward(options: options)
    }

    /// 卷页模式连点快进：先收起旧快照露出底层真实页面，连续直达翻页不做中间页截图，
    /// 队列清空后再异步重同步最终页快照，实现「连点 N 下、松手即停在第 N 页」。
    private func performCurlBurstTurn(forward: Bool, count: Int) async -> Bool {
        CurlLog.log("curlBurst: forward=\(forward) count=\(count)")
        if let pager = curlPager {
            pager.reset()
            pager.clearNeighbors()
            pager.setCurrent(view: nil)
        }
        let options = NavigatorGoOptions(animated: false)
        var moved = false
        // 与非卷页批量翻页一致：页间留出节流，避免 WebView 位置尚未解析时 goForward 提前返回 false 而少翻页。
        let interval = max(0.03, 0.3 / Double(max(count, 1)))
        for i in 0..<count {
            guard !Task.isCancelled else { break }
            let step = forward
                ? await navigator.goForward(options: options)
                : await navigator.goBackward(options: options)
            if !step { break }
            moved = true
            if i < count - 1 {
                try? await Task.sleep(for: .seconds(interval))
            }
        }
        return moved
    }

    /// 非卷页连点批量翻页：逐页快闪，间隔随请求数收紧——连点越多翻得越快，松手即停。
    private func performBurstTurn(forward: Bool, count: Int) async -> Bool {
        CurlLog.log("burst: forward=\(forward) count=\(count)")
        let options = NavigatorGoOptions(animated: false)
        var moved = false
        let interval = max(0.03, 0.3 / Double(count))
        for i in 0..<count {
            guard !Task.isCancelled else { break }
            moved = forward
                ? await navigator.goForward(options: options)
                : await navigator.goBackward(options: options)
            if !moved { break }
            if i < count - 1 {
                try? await Task.sleep(for: .seconds(interval))
            }
        }
        return moved
    }

    /// 卷页 / 快速淡入淡出翻页：先把当前画面截成覆盖层盖在阅读视图上，无动画翻页后再让覆盖层退场。
    /// 这样 `UIView.transition` 的「旧状态」一定是翻页前的画面，而不会变成翻页完成后自己过渡到自己。
    private func turnPageWithSnapshotTransition(forward: Bool, style: ReaderPageTurnStyle) async -> Bool {
        let options = NavigatorGoOptions(animated: false)
        guard let view = navigator.view,
              view.bounds.width > 1, view.bounds.height > 1,
              let overlay = view.snapshotView(afterScreenUpdates: false) else {
            // 截不到旧画面时退回无动画翻页，避免出现空白闪帧。
            return forward
                ? await navigator.goForward(options: options)
                : await navigator.goBackward(options: options)
        }

        // 上一次翻页的覆盖层若还在退场，先移除，避免两层旧画面叠加。
        pageTurnOverlay?.removeFromSuperview()
        pageTurnOverlay = nil

        overlay.frame = view.bounds
        overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlay.isUserInteractionEnabled = false
        view.addSubview(overlay)
        pageTurnOverlay = overlay

        let moved = forward
            ? await navigator.goForward(options: options)
            : await navigator.goBackward(options: options)
        guard moved else {
            // 已在边界：底下画面没变，直接撤掉覆盖层。
            overlay.removeFromSuperview()
            if pageTurnOverlay === overlay { pageTurnOverlay = nil }
            return false
        }

        // 覆盖层挡住了新页，等 WebView 把新页提交到图层后再开始过渡，
        // 否则过渡的「新状态」仍是旧画面，退场后会再跳一次。
        view.layoutIfNeeded()
        try? await Task.sleep(for: .milliseconds(34))
        guard pageTurnOverlay === overlay, overlay.superview === view else { return true }
        guard !Task.isCancelled else {
            overlay.removeFromSuperview()
            if pageTurnOverlay === overlay { pageTurnOverlay = nil }
            return true
        }

        let transitionOptions: UIView.AnimationOptions = style == .curl
            ? [forward ? .transitionCurlUp : .transitionCurlDown, .curveEaseInOut]
            : [.transitionCrossDissolve, .curveEaseOut]
        let duration: TimeInterval = style == .curl ? 0.34 : 0.16
        UIView.transition(with: view, duration: duration, options: transitionOptions) {
            overlay.removeFromSuperview()
        } completion: { [weak self] _ in
            if self?.pageTurnOverlay === overlay { self?.pageTurnOverlay = nil }
        }
        // 等过渡播完再返回，让排队的下一次翻页不会打断这次过渡（不依赖 completion，避免悬空）。
        try? await Task.sleep(for: .milliseconds(Int(duration * 1000) + 20))
        return true
    }

    /// 自动翻页与音量键共用：分页模式翻一页；连续滚动按可见屏高前进约一屏
    /// （保留 10% 重叠），到达资源边界后再切换资源，书末返回 false 停止。
    @discardableResult
    func advance(forward: Bool) async -> Bool {
        hideChrome()
        guard settingsStore.settings.scroll, publication.metadata.layout != .fixed else {
            // 分页模式交给 turnPage 的 turnTask / pendingTurn 串行合并，连续按音量键不会被挡掉。
            return await turnPage(forward: forward)
        }
        guard !advancing else { return false }
        advancing = true
        defer { advancing = false }
        return await scrollByScreen(forward: forward)
    }

    private func scrollByScreen(forward: Bool) async -> Bool {
        guard let resource = navigator.viewport?.resources.first,
              let current = navigator.currentLocation ?? currentLocator,
              current.href == resource.href else { return false }
        let range = resource.progression
        let screen = range.upperBound - range.lowerBound
        // 章节切换、重排期间可能尚未收到有效视口。此时调用 goForward 会跳过整章。
        guard screen > 0 else { return false }
        let height = max(1, navigator.view.bounds.height)
        let inset = navigatorContentInset(navigator) ?? .zero
        let step = screen * 0.9 * Double(max(0.2, 1 - (inset.top + inset.bottom) / height))
        let target: Double
        if forward {
            if range.upperBound >= 1 - screen * 0.001 { return await turnPage(forward: true) }
            target = range.upperBound + step >= 1 ? 1 : range.lowerBound + step
        } else {
            if range.lowerBound <= screen * 0.001 { return await turnPage(forward: false) }
            target = max(0, range.lowerBound - step)
        }
        let destination = current.copy(locations: {
            $0.progression = target
            $0.position = nil
            $0.fragments = []
        }, text: {
            $0.highlight = nil
        })
        navigationTask?.cancel()
        scrollNavigationTask?.cancel()
        let task = Task { [navigator] in await navigator.go(to: destination) }
        scrollNavigationTask = task
        return await task.value
    }

    /// 根据沉浸状态栏开关计算顶部/底部正文基础留白：
    /// 工具栏悬浮叠加在正文上方，沉浸阅读时底部避开 32pt 状态行（关闭全部 HUD 时缩至 8pt）。
    static func verticalHUDInsets(
        showProgress: Bool,
        showBattery: Bool,
        showTime: Bool
    ) -> (top: CGFloat, bottom: CGFloat) {
        let hasBottomHUD = showProgress || showBattery || showTime
        return (top: 8, bottom: hasBottomHUD ? 32 : 8)
    }

    private var currentVerticalHUDInsets: (top: CGFloat, bottom: CGFloat) {
        let defaults = UserDefaults.standard
        return Self.verticalHUDInsets(
            showProgress: defaults.object(forKey: "hud.showProgress") as? Bool ?? true,
            showBattery: defaults.object(forKey: "hud.showBattery") as? Bool ?? true,
            showTime: defaults.object(forKey: "hud.showTime") as? Bool ?? true
        )
    }

    /// Readium 仅在安全区变化时重算正文内边距；上下边距或 HUD 开关变化时通过
    /// additionalSafeAreaInsets 触发一次刷新，避免重建整个 navigator。
    func syncContentInsets() {
        guard publication.metadata.layout != .fixed else { return }
        let hud = currentVerticalHUDInsets
        let gap = CGFloat(settingsStore.settings.verticalMarginPoints)
        let inset = UIEdgeInsets(
            top: hud.top + gap,
            left: 0,
            bottom: hud.bottom + gap,
            right: 0
        )
        if navigator.additionalSafeAreaInsets != inset {
            navigator.additionalSafeAreaInsets = inset
        }
    }

    /// 系统外观变化（主题「跟随系统」时重新提交）。
    /// 后台期间不提交偏好，避免 WebView 在非激活状态重排；回前台时再提交。
    func updateSystemAppearance(isDark: Bool) {
        guard systemIsDark != isDark else { return }
        systemIsDark = isDark
        guard settingsStore.settings.theme == .auto else { return }
        guard isSceneActive else {
            pendingAppearanceUpdate = true
            return
        }
        applyPreferences()
    }

    private var windowSize: CGSize? {
        guard let view = navigator.view else { return nil }
        return view.window?.bounds.size ?? view.bounds.size
    }

    /// 前后台切换。后台期间窗口尺寸变化（转屏、iPad 分屏调整）时，回前台重建
    /// navigator 以当前视口重新排版并保留阅读位置；尺寸未变时保留原 navigator，
    /// 避免每次切回前台都重新加载页面。
    func scenePhaseChanged(isActive: Bool, background: Bool = false) {
        if background { backgroundWindowSize = windowSize }
        isSceneActive = isActive
        guard isActive else {
            curlCaptureTask?.cancel()
            flushProgress()
            return
        }
        session.resume()
        if saveFailed { persist() }
        let sizeChanged = backgroundWindowSize != nil && backgroundWindowSize != windowSize
        backgroundWindowSize = nil
        if sizeChanged {
            pendingAppearanceUpdate = false
            rebuildNavigator()
        } else if pendingAppearanceUpdate {
            pendingAppearanceUpdate = false
            // iOS 切后台截屏会短暂来回切换浅色/深色；仅在实际外观真的变化时才提交偏好，
            // 且延后到下一帧待 Readium 收到 didBecomeActive 后再提交。
            if systemIsDark != lastAppliedSystemIsDark {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.isSceneActive, self.systemIsDark != self.lastAppliedSystemIsDark else { return }
                    self.applyPreferences()
                }
            }
        }
        DispatchQueue.main.async { [weak self] in
            self?.recoverTerminatedWebViewsIfNeeded()
        }
        curlHealAttempts = 0
        refreshCurlSnapshots()
    }

    private func recoverTerminatedWebViewsIfNeeded() {
        guard isSceneActive, let root = navigator.view else { return }
        let webViews = Self.collectWebViews(in: root)
        guard !webViews.isEmpty else { return }
        let hasUnloadedActiveWebView = webViews.contains { webView in
            !webView.isLoading && webView.url == nil
        }
        if hasUnloadedActiveWebView {
            rebuildNavigator()
        }
    }

    private static func collectWebViews(in root: UIView) -> [WKWebView] {
        var result: [WKWebView] = []
        for child in root.subviews {
            if let webView = child as? WKWebView {
                result.append(webView)
            } else {
                result.append(contentsOf: collectWebViews(in: child))
            }
        }
        return result
    }

    /// 重建 navigator，使 CJK 注入开关对当前章节、已预加载章节和后续新章节
    /// 全部一致生效（setupUserScripts 在每个 WebView 创建时读取最新开关）。
    /// 通过 currentLocation 保留阅读位置。
    func rebuildNavigator() {
        // 预捕获期间 navigator 可能停在相邻页，真实位置以被抑制更新的 currentLocator 为准。
        let location = isCurlCapturing ? currentLocator : (navigator.currentLocation ?? currentLocator)
        guard let rebuilt = try? EPUBNavigatorViewController(
            publication: publication,
            initialLocation: location,
            config: .init(preferences: currentPreferences(), fontFamilyDeclarations: settingsStore.settings.fontDeclarations)
        ) else { return }
        saveTask?.cancel()
        navigationTask?.cancel()
        scrollNavigationTask?.cancel()
        cancelPendingTurns()
        navigator.delegate = nil
        tapToken = nil
        paginationTask?.cancel()
        pagination = nil
        paginationHref = nil
        pageBackgrounds.removeAll()
        pageBackground = nil
        lastAppliedSystemIsDark = systemIsDark
        navigator = rebuilt
        bind(rebuilt)
        syncContentInsets()
        syncCanvasBackgroundColor()
    }

    // MARK: - 阅读位置与书签

    func loadPositionCount() async {
        guard positionCount == 0, let positions = try? await publication.positions().get() else { return }
        publicationPositions = positions
        positionCount = positions.count
        var starts: [Double] = []
        var lastHref: String?
        for position in positions {
            guard let total = position.locations.totalProgression else { continue }
            if position.href.string != lastHref {
                if total > 0 { starts.append(total) }
                lastHref = position.href.string
            }
        }
        chapterStarts = starts
        if tocEntries.isEmpty {
            tocEntries = await tableOfContents()
        }
        chapterIndex = buildChapterIndex()
        updateChapterRemaining()
    }

    private func refreshPagination() {
        paginationTask?.cancel()
        guard settingsStore.settings.resolvedProgressUnit == .chapterPage,
              !settingsStore.settings.scroll, publication.metadata.layout != .fixed,
              let current = currentLocator else {
            if pagination != nil { pagination = nil }
            paginationHref = nil
            return
        }
        let href = current.href.string
        // 同章翻页保留旧页码直到异步测量返回，避免 HUD 在“本章页码”和“位置”间闪烁。
        if paginationHref != href, pagination != nil {
            pagination = nil
            paginationHref = nil
        }
        paginationTask = Task { [weak self, navigator] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            let script = """
            (() => {
              const root = document.scrollingElement;
              if (!root || getComputedStyle(document.documentElement)
                  .getPropertyValue('--USER__view').trim() === 'readium-scroll-on') return [];
              return [window.innerWidth, root.scrollWidth, Math.abs(window.scrollX)];
            })()
            """
            guard case let .success(result) = await navigator.evaluateJavaScript(script),
                  let values = result as? [NSNumber],
                  values.count == 3, !Task.isCancelled, let self, self.navigator === navigator,
                  navigator.viewport?.resources.first?.href == current.href else { return }
            let computed = ChapterPagination(width: values[0].doubleValue, content: values[1].doubleValue,
                                             offset: values[2].doubleValue)
            self.pagination = computed
            self.paginationHref = computed != nil ? href : nil
        }
    }

    /// 提取当前可见页面的正文片段，供「自定义主题」顶部预览区实时渲染（与 Apple Books 一致）。
    func currentPagePreviewText() async -> String? {
        guard publication.metadata.layout != .fixed else { return nil }
        let script = """
        (() => {
          const vw = window.innerWidth || 0;
          const vh = window.innerHeight || 0;
          if (!vw || !vh) return '';
          const intersects = (r) => r.width > 0 && r.height > 0 && r.right > 2 && r.left < vw - 2 && r.bottom > 2 && r.top < vh - 2;
          const blocks = document.querySelectorAll('p, blockquote, li, h1, h2, h3, h4, div');
          const lines = [];
          let total = 0;
          for (const el of blocks) {
            if (el.tagName === 'DIV' && el.querySelector('p, blockquote, li, div, h1, h2, h3, h4')) continue;
            const raw = (el.innerText || '').replace(/[ \\t]+/g, ' ').replace(/\\n+/g, '\\n').trim();
            if (!raw) continue;
            const rects = el.getClientRects();
            let anyVisible = false;
            for (const r of rects) { if (intersects(r)) { anyVisible = true; break; } }
            if (!anyVisible) continue;
            if (lines.length === 0 && rects.length > 1 && !intersects(rects[0])) {
              const range = document.createRange();
              const walker = document.createTreeWalker(el, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
              let slice = '';
              let node;
              while ((node = walker.nextNode())) {
                if (node.nodeType === 1) {
                  if (node.tagName === 'BR' && slice.length > 0 && !slice.endsWith('\\n')) {
                    slice += '\\n';
                  }
                  continue;
                }
                const str = node.nodeValue || '';
                if (!str.trim()) continue;
                range.selectNodeContents(node);
                const nr = range.getClientRects();
                let nodeVis = false;
                for (const r of nr) { if (intersects(r)) { nodeVis = true; break; } }
                if (!nodeVis) continue;
                let lo = 0, hi = str.length;
                range.setStart(node, 0);
                range.setEnd(node, Math.min(1, str.length));
                if (!intersects(range.getBoundingClientRect())) {
                  while (lo < hi) {
                    const mid = (lo + hi) >> 1;
                    range.setStart(node, mid);
                    range.setEnd(node, Math.min(mid + 1, str.length));
                    const b = range.getBoundingClientRect();
                    if (b.right <= 2 || b.bottom <= 2) lo = mid + 1; else hi = mid;
                  }
                }
                slice += str.slice(lo);
                if (slice.length >= 320) break;
              }
              const cleaned = slice.replace(/[ \\t]+/g, ' ').replace(/\\n[ \\t]+/g, '\\n').replace(/\\n+/g, '\\n').trim();
              if (cleaned) {
                lines.push(cleaned);
                total += cleaned.length;
              }
            } else {
              lines.push(raw);
              total += raw.length;
            }
            if (total >= 320) break;
          }
          if (lines.length > 0) return lines.join('\\n');
          return (document.body ? (document.body.innerText || '') : '').replace(/[ \\t]+/g, ' ').trim().slice(0, 320);
        })()
        """
        guard case let .success(result) = await navigator.evaluateJavaScript(script),
              let raw = result as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func updateChapterRemaining() {
        guard let current = currentLocator else { chapterRemainingPages = 0; return }
        chapterRemainingPages = publicationPositions.lazy.filter {
            guard $0.href == current.href else { return false }
            if let position = current.locations.position { return ($0.locations.position ?? 0) > position }
            return ($0.locations.progression ?? 0) > (current.locations.progression ?? 0)
        }.count
    }

    var chapterRemainingLabel: String {
        if let pagination { return "本章还剩 \(pagination.count - pagination.page) 页" }
        return chapterRemainingPages > 0 ? "本章还剩 \(chapterRemainingPages) 个位置" : ""
    }

    var progressUnit: ReaderProgressUnit {
        let preferred = settingsStore.settings.resolvedProgressUnit
        if preferred == .chapterPage, pagination != nil { return .chapterPage }
        return preferred != .percent && positionCount > 0 ? .position : .percent
    }

    func progressLabel() -> String {
        if progressUnit == .chapterPage, let pagination {
            return "本章 \(pagination.page)/\(pagination.count) 页"
        }
        if progressUnit == .position {
            let estimate = min(positionCount, Int(min(1, max(0, totalProgression)) * Double(positionCount)) + 1)
            return "位置 \(currentLocator?.locations.position ?? estimate)/\(positionCount)"
        }
        return totalProgression.formatted(.percent.precision(.fractionLength(1)))
    }

    /// 紧凑单行底栏下方使用的精简页码（如「20/246」或「73.6%」）。
    func compactProgressLabel() -> String {
        if progressUnit == .chapterPage, let pagination {
            return "\(pagination.page)/\(pagination.count)"
        }
        if progressUnit == .position {
            let estimate = min(positionCount, Int(min(1, max(0, totalProgression)) * Double(positionCount)) + 1)
            return "\(currentLocator?.locations.position ?? estimate)/\(positionCount)"
        }
        return totalProgression.formatted(.percent.precision(.fractionLength(1)))
    }

    func seek(number: Int, unit: ReaderProgressUnit) {
        switch unit {
        case .position:
            guard (1...max(1, positionCount)).contains(number), number <= publicationPositions.count else { return }
            seek(to: publicationPositions[number - 1])
        case .chapterPage:
            guard let pagination, (1...pagination.count).contains(number), let current = currentLocator else { return }
            let target = current.copy(locations: {
                $0.progression = pagination.progression(for: number)
                $0.position = nil
                $0.fragments = []
                $0.totalProgression = nil
            }, text: { $0.highlight = nil })
            seek(to: target, forceReturn: abs(number - pagination.page) > 1)
        case .percent: break
        }
    }

    private func seek(to target: Locator, forceReturn: Bool = false) {
        let origin = currentLocator
        clearJumpBack()
        navigationTask?.cancel()
        navigationTask = Task { [weak self, navigator] in
            guard !Task.isCancelled, await navigator.go(to: target), !Task.isCancelled,
                  let self, let origin else { return }
            if forceReturn || origin.href != target.href ||
                abs((origin.locations.totalProgression ?? 0) - (target.locations.totalProgression ?? self.totalProgression)) > 0.02 {
                self.offerJumpBack(to: origin)
            }
        }
    }

    /// 拖动预览：目标章节名 + 百分比，章节名按阅读位置表就近匹配。
    func scrubPreviewLabel(_ progression: Double) -> String {
        let value = min(1, max(0, progression))
        let percent = value.formatted(.percent.precision(.fractionLength(1)))
        if let title = chapterTitle(atProgression: value), !title.isEmpty {
            return "\(title) · \(percent)"
        }
        return percent
    }

    /// 拖动预览第一行：目标章节名。
    func scrubPreviewChapterTitle(_ progression: Double) -> String? {
        chapterTitle(atProgression: min(1, max(0, progression)))
    }

    /// 拖动预览第二行：目标位置（与底栏页码同一口径）。
    func scrubPreviewPositionLabel(_ progression: Double) -> String {
        let value = min(1, max(0, progression))
        guard positionCount > 0 else { return value.formatted(.percent.precision(.fractionLength(1))) }
        return "位置 \(scrubPreviewPosition(value))/\(positionCount)"
    }

    /// 目标进度对应的位置编号：按阅读位置表就近取整，位置表缺失时按比例估算。
    private func scrubPreviewPosition(_ progression: Double) -> Int {
        let estimate = max(1, min(positionCount, Int(progression * Double(positionCount)) + 1))
        var match: Locator?
        for position in publicationPositions {
            guard let total = position.locations.totalProgression else { continue }
            if total <= progression { match = position } else { break }
        }
        return match?.locations.position ?? estimate
    }

    /// 拖动预览的章节名：优先按目录条目的起始进度定位所在章节，任何位置都能命中；
    /// 目录不可用时回退到位置自身、所在资源首个位置或目录匹配。
    private func chapterTitle(atProgression progression: Double) -> String? {
        let value = min(1, max(0, progression))
        if let hit = chapterIndex.last(where: { $0.start <= value }) ?? chapterIndex.first {
            return hit.title
        }
        guard !publicationPositions.isEmpty else { return nil }
        var match: Locator?
        for position in publicationPositions {
            guard let total = position.locations.totalProgression else { continue }
            if total <= value { match = position } else { break }
        }
        guard let locator = match ?? publicationPositions.first else { return nil }
        let title = locator.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !title.isEmpty { return title }
        // 同一资源（章节文件）的首个位置常带资源标题。
        let resource = Self.resourcePath(locator.href.string)
        if let first = publicationPositions.first(where: { Self.resourcePath($0.href.string) == resource }),
           let firstTitle = first.title?.trimmingCharacters(in: .whitespacesAndNewlines),
           !firstTitle.isEmpty {
            return firstTitle
        }
        return ReaderContentsIndex.currentEntry(in: tocEntries, locator: locator)?.title
    }

    /// 目录条目 → 起始进度：取条目所在资源（带锚点时要求命中锚点）的首个位置。
    private func buildChapterIndex() -> [(title: String, start: Double)] {
        guard !publicationPositions.isEmpty, !tocEntries.isEmpty else { return [] }
        var result: [(title: String, start: Double)] = []
        for entry in tocEntries {
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let href = entry.link.url().string
            let resource = Self.resourcePath(href)
            let anchor = Self.fragment(of: href)
            var start: Double?
            for position in publicationPositions {
                guard Self.resourcePath(position.href.string) == resource else { continue }
                if let anchor, !position.locations.fragments.contains(anchor) { continue }
                start = position.locations.totalProgression
                break
            }
            guard let start else { continue }
            result.append((title, start))
        }
        return result.sorted { $0.start < $1.start }
    }

    /// 返回目录条目对应的起始页码/位置编号（用于章节列表右侧页码显示）。
    func startingPosition(for entry: TOCEntry) -> Int? {
        guard !publicationPositions.isEmpty else { return nil }
        let href = entry.link.url().string
        let resource = Self.resourcePath(href)
        let anchor = Self.fragment(of: href)
        if let anchor,
           let exact = publicationPositions.first(where: {
               Self.resourcePath($0.href.string) == resource && $0.locations.fragments.contains(anchor)
           }),
           let pos = exact.locations.position {
            return pos
        }
        if let first = publicationPositions.first(where: { Self.resourcePath($0.href.string) == resource }),
           let pos = first.locations.position {
            return pos
        }
        return nil
    }

    /// 目录顶部副标题（如「第 268/347 页」；位置表未就绪时回退百分比）。
    var headerPageSummary: String {
        if positionCount > 0 {
            let estimate = max(1, min(positionCount, Int(min(1, max(0, totalProgression)) * Double(positionCount)) + 1))
            let current = currentLocator?.locations.position ?? estimate
            return "第 \(current)/\(positionCount) 页"
        }
        return totalProgression.formatted(.percent.precision(.fractionLength(1)))
    }

    private static func resourcePath(_ href: String) -> String {
        let value = href.components(separatedBy: "#").first ?? ""
        return value.removingPercentEncoding ?? value
    }

    private static func fragment(of href: String) -> String? {
        guard let index = href.firstIndex(of: "#") else { return nil }
        let value = String(href[href.index(after: index)...])
        return value.removingPercentEncoding ?? value
    }

    /// 按 EPUB 阅读顺序定位相邻章节，也能到达目录未列出的插图和番外。
    func adjacentSection(_ offset: Int) -> Link? {
        let order = publication.readingOrder
        guard let currentLocator, let index = order.firstIndexWithHREF(currentLocator.href),
              order.indices.contains(index + offset) else { return nil }
        return order[index + offset]
    }

    var visibleBookmark: Locator? {
        guard let currentLocator else { return nil }
        return bookmarks.first { mark in
            guard mark.href == currentLocator.href else { return false }
            let point = mark.locations.progression ?? 0
            let start = currentLocator.locations.progression ?? 0
            if abs(point - start) < 0.000001 { return true }
            // 字号变化后，同一个书签可能已经不在屏幕的第一行。
            guard let range = navigator.viewport?.resources.first(where: { $0.href == mark.href })?.progression else { return false }
            return point >= range.lowerBound && point < range.upperBound
        }
    }

    func toggleBookmark() {
        guard let currentLocator else { return }
        var updated = bookmarks
        if let mark = visibleBookmark {
            updated.removeAll { $0 == mark }
        } else {
            updated.append(currentLocator)
            updated.sort { ($0.locations.totalProgression ?? 0) < ($1.locations.totalProgression ?? 0) }
        }
        saveBookmarks(updated)
    }

    func deleteBookmark(_ mark: Locator) {
        saveBookmarks(bookmarks.filter { $0 != mark })
    }

    private func saveBookmarks(_ updated: [Locator]) {
        guard canSaveBookmarks else {
            bookmarkError = "原有书签无法完整读取，暂时无法修改。"
            return
        }
        let previous = book.bookmarkData
        do {
            book.bookmarkData = try JSONEncoder().encode(updated.map { try $0.jsonData() })
            try context.save()
            bookmarks = updated
        } catch {
            book.bookmarkData = previous
            bookmarkError = "无法保存书签，请稍后重试。"
        }
    }

    // MARK: - 目录

    func tableOfContents() async -> [TOCEntry] {
        let links = (try? await publication.tableOfContents().get()) ?? []
        var entries: [TOCEntry] = []
        func flatten(_ links: [Link], depth: Int) {
            for link in links {
                entries.append(TOCEntry(
                    title: link.title ?? link.url().string,
                    link: link,
                    depth: depth
                ))
                flatten(link.children, depth: depth + 1)
            }
        }
        flatten(links, depth: 0)

        // 没有目录时回退到 spine（readingOrder）。
        if entries.isEmpty {
            entries = publication.readingOrder.enumerated().map { index, link in
                TOCEntry(
                    title: link.title ?? "第 \(index + 1) 节",
                    link: link,
                    depth: 0
                )
            }
        }
        return entries
    }

    func go(to link: Link) {
        clearJumpBack()
        navigationTask?.cancel()
        navigationTask = Task { [navigator] in _ = await navigator.go(to: link) }
    }

    func go(to locator: Locator) {
        clearJumpBack()
        navigationTask?.cancel()
        navigationTask = Task { [navigator] in _ = await navigator.go(to: locator) }
    }

    func seek(toProgression progression: Double) {
        clearJumpBack()
        let origin = currentLocator
        let target = min(1, max(0, progression))
        navigationTask?.cancel()
        navigationTask = Task { [weak self, navigator, publication] in
            if let locator = await publication.locate(progression: target), !Task.isCancelled {
                let moved = await navigator.go(to: locator)
                if moved, !Task.isCancelled, let self, let origin,
                   abs((origin.locations.totalProgression ?? 0) - target) > 0.02 {
                    self.offerJumpBack(to: origin)
                }
            }
        }
    }

    /// 大幅跳转后 6 秒内可一键回到原章节原位置。
    func offerJumpBack(to locator: Locator) {
        jumpBackTask?.cancel()
        jumpBackLocator = locator
        jumpBackTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            self?.jumpBackLocator = nil
        }
    }

    func jumpBack() {
        guard let locator = jumpBackLocator else { return }
        clearJumpBack()
        navigationTask?.cancel()
        navigationTask = Task { [navigator] in _ = await navigator.go(to: locator) }
    }

    private func clearJumpBack() {
        jumpBackTask?.cancel()
        jumpBackLocator = nil
        // 任何新的导航（进度条跳转、目录、书签、返回原位置）都要取消进行中的滚动导航与排队翻页。
        scrollNavigationTask?.cancel()
        cancelPendingTurns()
    }

    // MARK: - 防抖进度持久化

    private func scheduleSave() {
        saveTask?.cancel()
        let delay = saveDebounce
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    func persist() {
        do {
            if isSceneActive { session.checkpoint() }
            let data = try currentLocator?.jsonData()
            try session.save(book: book, context: context, locator: data,
                             progress: currentLocator?.locations.totalProgression)
            saveFailed = false
        } catch { saveFailed = true }
    }

    @discardableResult
    func flushProgress() -> Bool {
        saveTask?.cancel()
        session.pause()
        persist()
        if saveFailed && isSceneActive { session.resume() }
        return !saveFailed
    }
}

// MARK: - EPUBNavigatorDelegate

extension ReaderViewModel: EPUBNavigatorDelegate {
    func navigator(_ navigator: any ViewportObservingNavigator, viewportDidChange viewport: NavigatorViewport?) {
        guard (navigator as? EPUBNavigatorViewController) === self.navigator else { return }
        refreshPagination()
    }

    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        guard (navigator as? EPUBNavigatorViewController) === self.navigator else { return }
        // 卷页预捕获的往返导航不产生真实阅读位置，跳过保存与 HUD 刷新。
        guard !isCurlCapturing else { return }
        applyLocationChange(locator, allowCurlResync: true)
    }

    /// 真实阅读位置变化后的统一状态更新（位置回调与卷页程序化提交共用）。
    private func applyLocationChange(_ locator: Locator, allowCurlResync: Bool) {
        currentLocator = locator
        if allowCurlResync { scheduleCurlResyncIfNeeded(for: locator) }
        syncCurrentPageBackground()
        refreshPagination()
        chapterTitle = locator.title
        if let progression = locator.locations.totalProgression {
            totalProgression = progression
        }
        updateChapterRemaining()
        scheduleSave()
    }

    private func handlePageBackgroundMessage(_ message: WKScriptMessage) {
        let background = PageCanvasBackground(messageBody: message.body)
        let color = background?.uiColor
        if let webView = message.webView {
            // EPUBReflowableSpreadView 会用上下 contentInset 缩进 webView；
            // 把整页底色同步到 spreadView（webView.superview）与 scrollView，
            // 使底色自然延伸到顶部章节栏与底部状态栏区域，且随翻页平滑滑入滑出。
            webView.superview?.backgroundColor = color ?? .clear
            webView.scrollView.backgroundColor = color ?? .clear
            webView.underPageBackgroundColor = color
        }
        let bodyHref = (message.body as? [String: Any])?["href"] as? String
        let rawPath = message.webView?.url?.path ?? bodyHref ?? ""
        let orderHrefs = publication.readingOrder.map { $0.url().string }
        if let key = PublisherPanel.matchedHref(forWebViewPath: rawPath, readingOrderHrefs: orderHrefs) {
            pageBackgrounds[key] = background
        }
        syncCurrentPageBackground()
    }

    private func syncCurrentPageBackground() {
        let next = currentLocator.flatMap { pageBackgrounds[PublisherPanel.normalizedHref($0.href.string)] }
        if pageBackground != next {
            pageBackground = next
            syncCanvasBackgroundColor()
        }
    }

    /// 弹窗式脚注骨架：拦截 noteref 点击，用弹窗展示注释内容而不是跳转。
    func navigator(
        _ navigator: Navigator,
        shouldNavigateToNoteAt link: Link,
        content: String,
        referrer: String?
    ) -> Bool {
        guard (navigator as? EPUBNavigatorViewController) === self.navigator else { return false }
        footnote = Footnote(link: link, html: content, referrer: referrer)
        return false
    }

    /// 纯离线：不在阅读器内打开外部链接。
    func navigator(_ navigator: Navigator, presentExternalURL url: URL) {}

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}

    /// 给顶部章节标签和底部状态行留出空间；沉浸前后保持一致，避免切换工具栏时正文重排跳动。
    func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
        guard (navigator as? EPUBNavigatorViewController) === self.navigator else { return nil }
        var insets = navigator.view?.window?.safeAreaInsets ?? .zero
        if publication.metadata.layout == .fixed {
            if UIDevice.current.userInterfaceIdiom != .phone { insets = .zero }
            return insets
        }
        // 顶部与底部仅预留沉浸状态栏高度（各约 32pt，隐藏对应项时缩至 8pt），再叠加用户上下边距。
        let hud = currentVerticalHUDInsets
        let gap = CGFloat(settingsStore.settings.verticalMarginPoints)
        insets.top = max(insets.top, 0) + hud.top + gap
        insets.bottom = max(insets.bottom, 0) + hud.bottom + gap
        return insets
    }

    /// 为每个 EPUB 资源 WebView 注入用户脚本（每次新 WebView 创建时调用，读取实时开关状态）。
    /// - 图片页居中：流式排版书籍始终注入；
    /// - 东亚排版 CSS：仅在开启 CJK 优化且关闭「原始排版」时注入。
    /// - 独立装帧页：仅在关闭「原始排版」时注入，用于恢复原书色块与文字层级并同步整页底色。
    func navigator(
        _ navigator: EPUBNavigatorViewController,
        setupUserScripts userContentController: WKUserContentController
    ) {
        let isReflowable = publication.metadata.layout != .fixed
        if isReflowable {
            userContentController.addUserScript(ImageCentering.userScript())
        }
        if settingsStore.settings.isCJKStyleEnabled {
            userContentController.addUserScript(EastAsianCSS.userScript())
        }
        if isReflowable && !settingsStore.settings.usePublisherStyles {
            userContentController.removeScriptMessageHandler(forName: PublisherPanel.backgroundMessageName)
            userContentController.add(
                PublisherPanelMessageBridge { [weak self, weak navigator] message in
                    guard let self, let navigator, self.navigator === navigator else { return }
                    self.handlePageBackgroundMessage(message)
                },
                name: PublisherPanel.backgroundMessageName
            )
            userContentController.addUserScript(PublisherPanel.userScript())
        }
    }
}
