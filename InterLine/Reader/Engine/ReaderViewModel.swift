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
    @Published var positionCount = 0
    /// 各章节起点在全书的进度（0...1），供进度条在拖动时绘制刻度。
    @Published var chapterStarts: [Double] = []
    @Published var chapterRemainingPages = 0
    @Published var pagination: ChapterPagination?
    /// 下滑阅读模式下触底/触顶继续拉动时的切章提示状态。
    @Published var scrollChapterPull: ScrollChapterPullState?
    var isScrollChapterTransitioning = false
    var scrollPullBoundaryOriginY: CGFloat?
    let scrollChapterHaptic = UIImpactFeedbackGenerator(style: .light)
    /// 当前页面若声明了整页底色（如简介红底、扉页黑底），用于让 HUD 与工具栏自适应明暗对比度。
    @Published private(set) var pageBackground: PageCanvasBackground?
    private var pageBackgrounds: [String: PageCanvasBackground] = [:]
    /// 预规范化并按长度降序排好的全书章节路径（初始化计算一次，避免每次底色消息/截图做 O(C log C) 排序）。
    private lazy var sortedNormalizedOrderHrefs: [String] = PublisherPanel.sortedNormalizedHrefs(
        publication.readingOrder.map { $0.url().string }
    )
    private var matchedHrefCache: [String: String] = [:]
    /// 120Hz 翻页动画或拖拽期间推迟的整页底色同步标记，等动画收敛后再一次性应用以防掉帧。
    private var hasDeferredPageBackgroundSync = false
    /// 高频连点翻页期间推迟的非关键 UI 刷新（章节名 / 分页查询 / 剩余页数 / 进度防抖落盘）标记。
    var hasDeferredRapidLocationUI = false
    /// 上次实际涂刷到 navigator.view 的底色与装帧状态，用于跳过同色重复子视图树遍历。
    private var lastSyncedCanvasColor: UIColor?
    private var lastSyncedPreservesPublisherCanvas = false
    var paginationTask: Task<Void, Never>?
    var paginationHref: String?
    var advancing = false
    /// 卷页 / 快速淡入淡出翻页时盖在阅读视图上的旧页快照，用于在翻页完成后做真实过渡。
    weak var pageTurnOverlay: UIView?

    // MARK: - 卷页协同状态（由 ReaderViewModel+Curl 维护）

    /// 交互式横向 Metal 卷页引擎（卷页模式且动画开启时挂载）。
    var curlPager: MetalCurlPager?
    var curlCaptureTask: Task<Void, Never>?
    var isCurlCapturing = false
    /// resyncCurrent 重捕当前页期间暂不亮起旧快照遮罩，待新当前页纹理就位后再遮罩邻页往返，避免闪出旧页文字。
    var isDeferringCurlMaskForResync = false
    /// 动画已结束轮转但程序化预取仍在落地收尾中：保持 Metal 遮罩覆盖，避免提前露出尚未返程落稳的底层 WebView。
    var isFinishingCurlPrefetch = false
    /// 跳转 / 重建 / 视觉变更会递增它：被这类取消打断的预捕获不再抢回导航。
    var curlCaptureToken = 0
    var curlTurnContinuation: CheckedContinuation<Bool, Never>?
    /// 卷页提交后真实翻页（navigator.goForward/Backward）的进行中任务；后续翻页需等它落定。
    var curlCommitTask: Task<Void, Never>?
    var curlCommitID = 0
    /// 连续手势提交队列中只要有任意一笔未移动，就在队尾汇总后重同步当前页快照。
    var curlCommitNeedsResync = false
    /// 最近一次预捕获任务（取消后也保留），新一轮预捕获先等它退出，避免两轮往返导航交错。
    var lastCurlCaptureTask: Task<Void, Never>?
    /// 当前快照对应的阅读位置；位置在卷页引擎之外变化（跳转 / 重排）时据此重新同步快照。
    var curlSnapshotLocator: Locator?
    /// 卷页提交后短窗口内吸收 Readium 异步回报的新位置，避免误判为外部跳转并触发 500ms 三页全量重捕。
    var curlSettlingTurnUntil: CFTimeInterval = 0
    var curlResyncTask: Task<Void, Never>?
    /// 降级自愈重捕计数：成功截到当前页或用户翻页 / 回前台时清零。
    var curlHealAttempts = 0
    /// 程序化卷页（点击 / 音量键 / 自动）动画期间并行执行的提交预取；
    /// 动画结束后由 onCommitTurn 应用，把真实翻页与下一侧捕获藏进动画时长。
    var curlPrefetch: CurlPrefetch?
    final class CurlPrefetch {
        let forward: Bool
        let token: Int
        /// 对应的程序化翻页次号：过期预取收尾时不得误恢复下一轮的 continuation。
        let ticket: Int
        /// 是否由快翻纯白占位模式发起（单向捕获目标页并热切底层页，跳过 200ms 邻页往返）。
        let rapidPlaceholder: Bool
        var result = CurlPrefetchResult()
        var task: Task<Void, Never>?
        init(forward: Bool, token: Int, ticket: Int, rapidPlaceholder: Bool = false) {
            self.forward = forward
            self.token = token
            self.ticket = ticket
            self.rapidPlaceholder = rapidPlaceholder
        }
    }
    struct CurlPrefetchResult {
        var moved = false
        var neighborView: UIView?
        var displaced = false
        /// 真实翻页落定后的位置（在邻页往返之前采集，避免返程延迟回报时误用邻章位置导致底色闪烁）。
        var committedLocator: Locator?
        /// 快翻占位模式下单向捕获的新当前页快照。
        var rapidCurrentView: UIView?
        /// 快翻连点时跳过邻页往返预捕获的标记（停手后由后台补齐）。
        var skippedNeighborForRapid = false
    }
    /// 预取或连点跳过邻页往返捕获导致 next/previous 纹理暂缺（而非到达书首/书尾）：
    /// 仅在对应方向标记为 true 且尚未到达全书首末页时才允许快翻占位起飞，彻底杜绝首末页空播翻页动画。
    var curlSkippedNextForRapid = false
    var curlSkippedPreviousForRapid = false
    /// 每次卷页提交递增：预取结果落地前若已有新的交互式卷页接管，丢弃过期结果。
    var curlTurnGeneration = 0
    /// 程序化卷页 continuation 的归属次号：迟到的预取收尾只能恢复自己那一轮。
    var curlTurnTicket = 0
    var activeCurlTurnTicket: Int?

    // MARK: - 翻页与书签索引状态（由 ReaderViewModel+Navigation 维护）

    /// 当前进行中的翻页任务与连点队列（按点击节奏无级调整动画时长，跳转时整体清空取消）。
    var turnTask: Task<Bool, Never>?
    var pendingTurns: [(forward: Bool, animated: Bool?, originYRatio: Float?, pace: PageTurnPaceTracker.Pace)] = []
    /// 连续点击翻页节奏跟踪器：无级映射卷页/滑动/淡入动画时长。
    var pageTurnPace = PageTurnPaceTracker()
    /// 可控时长滑动翻页动画器（支持连点中途无级单调加速，避免 UIViewPropertyAnimator 换曲线倒退回跳）。
    var slideAnimator: UIViewPropertyAnimator?
    var slideTransitionContinuation: CheckedContinuation<Void, Never>?
    var activeSlideTargetX: CGFloat = 0
    /// 大幅跳转后短暂提供的「返回原位置」目标。
    @Published var jumpBackLocator: Locator?
    var jumpBackTask: Task<Void, Never>?
    var publicationPositions: [Locator] = []
    /// 目录缓存，供拖动预览按位置匹配章节名。
    var tocEntries: [TOCEntry] = []
    /// 目录条目按起始进度排序的索引：拖动预览用它定位「所在章节」，任何位置都能给出章节名。
    var chapterIndex: [(title: String, start: Double)] = []
    @Published var bookmarks: [Locator] = []
    @Published var bookmarkError: String?
    var canSaveBookmarks = true

    let context: ModelContext
    let settingsStore: ReaderSettingsStore
    let interaction: ReaderInteractionStore
    weak var highRefresh: HighRefreshManager?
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
    var isSceneActive = true

    private let session = ReadingSession()
    private var backgroundWindowSize: CGSize?
    private var pendingAppearanceUpdate = false
    var navigationTask: Task<Void, Never>?
    /// 连续滚动模式下自动翻页 / 音量键发起的 `go(to:)`：同样要被后续导航取消。
    var scrollNavigationTask: Task<Bool, Never>?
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
        interaction: ReaderInteractionStore = ReaderInteractionStore(),
        highRefresh: HighRefreshManager? = nil
    ) throws {
        self.book = book
        self.publication = publication
        self.context = context
        self.settingsStore = settingsStore
        self.systemIsDark = systemIsDark
        self.lastAppliedSystemIsDark = systemIsDark
        self.interaction = interaction
        self.highRefresh = highRefresh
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
        slideTransitionContinuation?.resume()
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
        let pagerActive = (style == .curl || style == .slide)
            && !settingsStore.settings.scroll
            && settingsStore.settings.isPageTurnAnimated
            && !UIAccessibility.isReduceMotionEnabled
        let mode: MetalCurlPager.TransitionMode = style == .slide ? .slide : .curl
        updateCurlPager(active: pagerActive, mode: mode)
        // 卷页 / 推叠滑页激活时每次都重放一遍禁用：Readium 重建内部 UICollectionView / WKWebView 后，
        // 只在安装时遍历一次是不够的，重新可滚会与 Metal 翻页 pan 同时生效。
        if pagerActive { setInternalPagingScrollEnabled(false) }
        if settingsStore.settings.scroll {
            syncVerticalScrollBounceIfNeeded()
        } else if scrollChapterPull != nil {
            scrollChapterPull = nil
            scrollPullBoundaryOriginY = nil
        }
    }

    func hideChrome() {
        if isChromeVisible {
            isChromeVisible = false
        }
    }

    // MARK: - 设置与画布

    private func currentPreferences() -> EPUBPreferences {
        settingsStore.preferences(
            for: publication,
            systemIsDark: systemIsDark,
            screenBrightness: Double(UIScreen.main.brightness),
            at: .now,
            landscape: isLandscape
        )
    }

    /// 纯阅读主题画布底色（不含单页装帧覆写），用于普通页面的上下留白填充，避免透明露底。
    var themeCanvasUIColor: UIColor {
        settingsStore.settings.effectiveCanvasUIColor(
            systemIsDark: systemIsDark,
            screenBrightness: Double(UIScreen.main.brightness),
            at: .now
        )
    }

    /// 当前页面的有效整页底色：单页装帧底色优先，否则与当前阅读主题背景色一致。
    var effectiveCanvasUIColor: UIColor {
        if let pageBackground {
            return pageBackground.uiColor
        }
        return themeCanvasUIColor
    }

    func matchedReadingOrderHref(forWebViewPath rawPath: String) -> String? {
        guard !rawPath.isEmpty else { return nil }
        if let cached = matchedHrefCache[rawPath] {
            return cached.isEmpty ? nil : cached
        }
        let matched = PublisherPanel.matchedHref(
            forWebViewPath: rawPath,
            sortedNormalizedHrefs: sortedNormalizedOrderHrefs
        )
        matchedHrefCache[rawPath] = matched ?? ""
        return matched
    }

    /// 查询某个具体 WKWebView 所属章节声明的整页装帧底色。
    func pageBackground(for webView: WKWebView) -> PageCanvasBackground? {
        guard let rawPath = webView.url?.path, !rawPath.isEmpty else { return nil }
        guard let key = matchedReadingOrderHref(forWebViewPath: rawPath) else {
            return nil
        }
        return pageBackgrounds[key]
    }

    /// 解析某个具体 WKWebView 自身应使用的画布底色：有单页装帧底色用其自身底色，否则用主题底色，绝不串用相邻页底色。
    func canvasColor(for webView: WKWebView) -> UIColor {
        pageBackground(for: webView)?.uiColor ?? themeCanvasUIColor
    }

    /// 同步更新 navigator 与 WKWebView 祖先容器背景色，消除切换主题时正文与上下留白不同步变色的延迟。
    /// 仅修改包含 WKWebView 的祖先层级，绝不给 iOS 26 UIScrollView 内部浮层/指示器等兄弟视图涂上不透明底色，防止切回前台后遮挡正文变空白。
    func syncCanvasBackgroundColor(force: Bool = false) {
        let canvasColor = effectiveCanvasUIColor
        let preservesPublisherCanvas = pageBackground != nil
        if !force,
           lastSyncedCanvasColor == canvasColor,
           lastSyncedPreservesPublisherCanvas == preservesPublisherCanvas {
            return
        }
        lastSyncedCanvasColor = canvasColor
        lastSyncedPreservesPublisherCanvas = preservesPublisherCanvas
        UIView.performWithoutAnimation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            navigator.view.backgroundColor = canvasColor
            navigator.view.superview?.backgroundColor = canvasColor
            _ = Self.applyCanvasColor(
                canvasColor,
                in: navigator.view,
                preservesPublisherCanvas: preservesPublisherCanvas,
                webViewColor: { [weak self] webView in
                    self?.canvasColor(for: webView) ?? canvasColor
                }
            )
        }
    }

    @discardableResult
    static func applyCanvasColor(
        _ color: UIColor,
        in root: UIView,
        preservesPublisherCanvas: Bool,
        webViewColor: ((WKWebView) -> UIColor)? = nil
    ) -> Bool {
        var containsWebView = false
        for child in root.subviews {
            if let webView = child as? WKWebView {
                containsWebView = true
                if #available(iOS 26.0, *) {
                    webView.scrollView.topEdgeEffect.isHidden = true
                    webView.scrollView.bottomEdgeEffect.isHidden = true
                }
                if let resolved = webViewColor?(webView) {
                    webView.superview?.backgroundColor = resolved
                    webView.scrollView.backgroundColor = resolved
                    webView.underPageBackgroundColor = resolved
                } else if !preservesPublisherCanvas {
                    webView.superview?.backgroundColor = color
                    webView.scrollView.backgroundColor = color
                    webView.underPageBackgroundColor = color
                }
            } else {
                let childHasWebView = applyCanvasColor(
                    color,
                    in: child,
                    preservesPublisherCanvas: preservesPublisherCanvas,
                    webViewColor: webViewColor
                )
                if childHasWebView {
                    containsWebView = true
                    if let scrollView = child as? UIScrollView {
                        if #available(iOS 26.0, *) {
                            scrollView.topEdgeEffect.isHidden = true
                            scrollView.bottomEdgeEffect.isHidden = true
                        }
                        scrollView.backgroundColor = color
                    } else if webViewColor == nil, !preservesPublisherCanvas {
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
        syncCanvasBackgroundColor(force: true)
        navigator.submitPreferences(currentPreferences())
        refreshPagination()
        syncContentInsets()
        lastAutoNight = settingsStore.settings.isNight(at: .now)
        // 卷页模式下主题/字号/排版变化后，立即撤下旧快照露出实时页面并防抖重捕三页纹理。
        invalidateCurlSnapshotsForVisualChange()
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

    var currentVerticalHUDInsets: (top: CGFloat, bottom: CGFloat) {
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
            invalidateCurlSnapshotsForVisualChange()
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

    static func collectWebViews(in root: UIView) -> [WKWebView] {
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
        scrollChapterPull = nil
        scrollPullBoundaryOriginY = nil
        isScrollChapterTransitioning = false
        navigator.delegate = nil
        tapToken = nil
        paginationTask?.cancel()
        pagination = nil
        paginationHref = nil
        pageBackgrounds.removeAll()
        pageBackground = nil
        hasDeferredPageBackgroundSync = false
        lastSyncedCanvasColor = nil
        lastSyncedPreservesPublisherCanvas = false
        lastAppliedSystemIsDark = systemIsDark
        navigator = rebuilt
        bind(rebuilt)
        syncContentInsets()
        syncCanvasBackgroundColor(force: true)
    }

    // MARK: - 防抖进度持久化

    func scheduleSave() {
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
        // 卷页预捕获往返、程序化预取在飞或收尾落定期间，屏蔽 Readium 异步回报的中间页/延迟位置，
        // 防止误改当前页底色、覆盖位置或触发整轮三页重捕。
        guard !isCurlCapturing, curlPrefetch == nil, !isFinishingCurlPrefetch else { return }
        if CACurrentMediaTime() < curlSettlingTurnUntil, turnTask == nil, curlCommitTask == nil {
            // 程序化卷页刚提交后 Readium 异步 JS 回报的最终页位置：
            // 同步阅读位置与基准快照 locator，不再误触发整轮 500ms 三页重捕。
            curlSettlingTurnUntil = 0
            curlSnapshotLocator = locator
            applyLocationChange(locator, allowCurlResync: false)
            if let pager = curlPager, pager.needsNext || pager.needsPrevious {
                refreshCurlSnapshots(resyncCurrent: false)
            }
            return
        }
        applyLocationChange(locator, allowCurlResync: true)
    }

    /// 真实阅读位置变化后的统一状态更新（位置回调与卷页程序化提交共用）。
    /// 当前是否正处于 120Hz 翻页动画、手势拖拽或连续翻页队列执行期间：
    /// 期间推迟整页底色切换与非关键 SwiftUI 重绘，停手落定即刻 0ms 同步。
    var isTurningOrAnimatingCurl: Bool {
        (curlPager?.isAnimatingOrDragging ?? false)
            || turnTask != nil
            || !pendingTurns.isEmpty
            || isFinishingCurlPrefetch
    }

    func applyLocationChange(_ locator: Locator, allowCurlResync: Bool) {
        currentLocator = locator
        if allowCurlResync { scheduleCurlResyncIfNeeded(for: locator) }
        syncCurrentPageBackground()
        // 高频连续翻页中途（pendingTurns 非空）：跳过每页的 JS 分页查询、HUD 章节名重绘与落盘调度，
        // 避免跨章连点时主线程被 SwiftUI 重建打断；停手落定后统一刷新一次。
        if curlPager != nil && !pendingTurns.isEmpty {
            hasDeferredRapidLocationUI = true
            return
        }
        hasDeferredRapidLocationUI = false
        refreshPagination()
        chapterTitle = locator.title
        if let progression = locator.locations.totalProgression {
            totalProgression = progression
        }
        updateChapterRemaining()
        scheduleSave()
    }

    /// 连点翻页队列结束后补齐被合并的非关键 UI 状态与持久化。
    func flushDeferredRapidLocationUIIfNeeded() {
        guard hasDeferredRapidLocationUI, pendingTurns.isEmpty else { return }
        hasDeferredRapidLocationUI = false
        if let locator = currentLocator {
            chapterTitle = locator.title
            if let progression = locator.locations.totalProgression {
                totalProgression = progression
            }
        }
        refreshPagination()
        updateChapterRemaining()
        scheduleSave()
    }

    private func handlePageBackgroundMessage(_ message: WKScriptMessage) {
        let background = PageCanvasBackground(messageBody: message.body)
        let resolvedColor = background?.uiColor ?? themeCanvasUIColor
        if let webView = message.webView {
            // EPUBReflowableSpreadView 会用上下 contentInset 缩进 webView；
            // 把每个页面自身的整页底色（或主题底色，绝不留 .clear）涂在其 spreadView 与 scrollView 上，
            // 使黑底/彩底自然延伸到安全区，同时防止翻向普通白底页时底层深色背景从上下留白透出。
            webView.superview?.backgroundColor = resolvedColor
            webView.scrollView.backgroundColor = resolvedColor
            webView.underPageBackgroundColor = resolvedColor
            // 卷页模式下 Readium 懒加载新章节 WKWebView 时立刻锁住其水平滚动，防止横滑手势被 WebView 抢走；
            // 下滑阅读模式下确保新章始终允许纵向橡皮筋回弹，支持短章触底上拉切章。
            if curlPager != nil {
                webView.scrollView.isScrollEnabled = false
            } else if settingsStore.settings.scroll {
                webView.scrollView.alwaysBounceVertical = true
            }
        }
        let bodyHref = (message.body as? [String: Any])?["href"] as? String
        let rawPath = message.webView?.url?.path ?? bodyHref ?? ""
        let matchedKey = matchedReadingOrderHref(forWebViewPath: rawPath)
        if let key = matchedKey {
            pageBackgrounds[key] = background
        }
        let rgbDesc = background.map { "(\($0.red),\($0.green),\($0.blue))" } ?? "none"
        DiagnosticsLog.log(.canvas, "bgMsg: href=\(matchedKey ?? rawPath) rgb=\(rgbDesc)")
        syncCurrentPageBackground()
    }

    func syncCurrentPageBackground(forceImmediate: Bool = false) {
        // 优先从主可见 WKWebView 的实时 URL 解析当前章节底色（同步准确，与屏幕真实画面 1:1 一致），
        // 避免 Readium 异步滞后的 currentLocator 仍停在上一黑底章，导致停在白底章时闪黑 300ms 再闪白。
        let visibleKey: String? = currentVisibleWebViewHref().flatMap { matchedReadingOrderHref(forWebViewPath: $0) }
        let href = visibleKey ?? currentLocator.map { PublisherPanel.normalizedHref($0.href.string) }
        let next = href.flatMap { pageBackgrounds[$0] }
        guard pageBackground != next else {
            hasDeferredPageBackgroundSync = false
            return
        }
        // 120Hz 翻页动画、拖拽或连续翻页队列进行中：推迟 @Published pageBackground 触发的 SwiftUI 整树与
        // Liquid Glass 深浅色重建，等停手动画收敛后 0ms 立即同步；翻页期间全屏由已烘焙各自底色的 Metal 快照覆盖，视觉完全无缝。
        if !forceImmediate, curlPager != nil, isTurningOrAnimatingCurl {
            hasDeferredPageBackgroundSync = true
            return
        }
        hasDeferredPageBackgroundSync = false
        let prevDesc = pageBackground.map { "(\($0.red),\($0.green),\($0.blue))" } ?? "none"
        let nextDesc = next.map { "(\($0.red),\($0.green),\($0.blue))" } ?? "none"
        DiagnosticsLog.log(.canvas, "syncPageBg: href=\(href ?? "nil") prev=\(prevDesc) next=\(nextDesc)")
        pageBackground = next
        syncCanvasBackgroundColor()
        curlPager?.themePaperColor = themeCanvasUIColor
        curlPager?.canvasColor = effectiveCanvasUIColor
    }

    /// 翻页动画收敛或连续翻页队列落定回到静止阅读后，0ms 立即补齐推迟的整页底色同步。
    func flushDeferredPageBackgroundSyncIfIdle() {
        guard hasDeferredPageBackgroundSync else { return }
        guard !isTurningOrAnimatingCurl else { return }
        syncCurrentPageBackground(forceImmediate: true)
    }

    #if DEBUG
    func debugRegisterPageBackground(_ background: PageCanvasBackground?, forHref href: String) {
        let key = PublisherPanel.normalizedHref(href)
        pageBackgrounds[key] = background
    }
    var debugHasDeferredPageBackgroundSync: Bool { hasDeferredPageBackgroundSync }
    #endif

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
            userContentController.removeScriptMessageHandler(forName: TrailingBlankPageGuard.messageName)
            userContentController.add(
                PublisherPanelMessageBridge { [weak self, weak navigator] message in
                    guard let self, let navigator, self.navigator === navigator else { return }
                    if let dict = message.body as? [String: Any],
                       let trimmed = (dict["trimmed"] as? NSNumber)?.intValue,
                       trimmed > 0 {
                        let href = (dict["href"] as? String) ?? message.webView?.url?.lastPathComponent ?? ""
                        DiagnosticsLog.log(.layout, "trailingGuard: trimmed=\(trimmed) href=\(href)")
                    }
                },
                name: TrailingBlankPageGuard.messageName
            )
            userContentController.addUserScript(TrailingBlankPageGuard.userScript())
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
