import Foundation
import Observation
import ReadiumNavigator
import ReadiumShared
import SwiftData
import UIKit
import WebKit
import InterLineCore
import CurlEngine

public struct TOCEntry: Identifiable {
    public let id = UUID()
    public let title: String
    public let link: Link
    public let depth: Int

    public init(
        title: String,
        link: Link,
        depth: Int
    ) {
        self.title = title
        self.link = link
        self.depth = depth
    }
}

public struct Footnote: Identifiable {
    public let id = UUID()
    public let link: Link
    /// 注释正文 HTML（Readium 从 EPUB 中提取的 aside/section 内容）。
    public let html: String
    /// 触发脚注的引用元素 HTML。
    public let referrer: String?

    public init(
        link: Link,
        html: String,
        referrer: String? = nil
    ) {
        self.link = link
        self.html = html
        self.referrer = referrer
    }
}

/// 横向分页时用实际可见宽度核对页数。中间滚动帧、未完成的重排不显示页码。
public struct ChapterPagination: Equatable {
    public let page: Int
    public let count: Int

    public init?(width: Double, content: Double, offset: Double) {
        guard width.isFinite, content.isFinite, offset.isFinite,
              width > 0, content >= width, content / width < 1_000_000 else { return nil }
        let pages = (content / width).rounded()
        let index = (abs(offset) / width).rounded()
        guard index < pages, abs(pages * width - content) <= 2,
              abs(index * width - abs(offset)) <= 2 else { return nil }
        page = Int(index) + 1
        count = Int(pages)
    }

    public func progression(for number: Int) -> Double {
        (Double(number - 1) + 0.01) / Double(count)
    }
}

@MainActor
@Observable
public final class ReaderViewModel {
    public let book: Book
    public let publication: Publication
    /// CJK 注入开关切换时会重建 navigator（保留阅读位置），因此是可变的。
    public private(set) var navigator: EPUBNavigatorViewController

    public var currentLocator: Locator?
    public var totalProgression: Double
    public var chapterTitle: String?
    public var isChromeVisible = true
    public var footnote: Footnote?
    public var positionCount = 0
    /// 各章节起点在全书的进度（0...1），供进度条在拖动时绘制刻度。
    public var chapterStarts: [Double] = []
    public var chapterRemainingPages = 0
    public var pagination: ChapterPagination?
    /// 下滑阅读模式下触底/触顶继续拉动时的切章提示状态。
    public var scrollChapterPull: ScrollChapterPullState?
    @ObservationIgnored public var isScrollChapterTransitioning = false
    @ObservationIgnored public var scrollPullBoundaryOriginY: CGFloat?
    @ObservationIgnored public let scrollChapterHaptic = UIImpactFeedbackGenerator(style: .light)
    @ObservationIgnored public var hapticsEnabled: Bool = AppConfigKeys.appHaptics.defaultValue
    /// 当前页面若声明了整页底色（如简介红底、扉页黑底），用于让 HUD 与工具栏自适应明暗对比度。
    public private(set) var pageBackground: PageCanvasBackground?
    /// 整页装帧底色缓存与章节分页查询协调器（已从 ReaderViewModel 职责剥离）。
    @ObservationIgnored let canvasCoordinator: PageCanvasCoordinator
    @ObservationIgnored public var advancing = false
    /// 卷页 / 快速淡入淡出翻页时盖在阅读视图上的旧页快照，用于在翻页完成后做真实过渡。
    @ObservationIgnored public weak var pageTurnOverlay: UIView?

    // MARK: - 卷页协同状态（由 CurlSyncCoordinator 独占维护）

    @ObservationIgnored let curlSync = CurlSyncCoordinator()

    public var curlPager: MetalCurlPager? {
        get { curlSync.pager }
        set { curlSync.pager = newValue }
    }
    public var isFinishingCurlPrefetch: Bool {
        get { curlSync.isFinishingPrefetch }
        set { curlSync.isFinishingPrefetch = newValue }
    }
    public var curlSkippedNextForRapid: Bool {
        get { curlSync.skippedNextForRapid }
        set { curlSync.skippedNextForRapid = newValue }
    }
    public var curlSkippedPreviousForRapid: Bool {
        get { curlSync.skippedPreviousForRapid }
        set { curlSync.skippedPreviousForRapid = newValue }
    }

    // MARK: - 翻页队列与书签索引状态（连点队列由 TurnQueueCoordinator 独占维护）

    @ObservationIgnored let turnQueue = TurnQueueCoordinator()

    public var turnTask: Task<Bool, Never>? {
        get { turnQueue.activeTask }
        set { turnQueue.activeTask = newValue }
    }
    public var pendingTurns: [(forward: Bool, animated: Bool?, originYRatio: Float?, pace: PageTurnPaceTracker.Pace)] {
        get {
            turnQueue.pending.map {
                (forward: $0.forward, animated: $0.animated, originYRatio: $0.originYRatio, pace: $0.pace)
            }
        }
        set {
            turnQueue.pending = newValue.map {
                TurnQueueCoordinator.Request(
                    forward: $0.forward,
                    animated: $0.animated,
                    originYRatio: $0.originYRatio,
                    pace: $0.pace
                )
            }
        }
    }
    public var hasDeferredRapidLocationUI: Bool {
        get { turnQueue.hasDeferredRapidLocationUI }
        set { turnQueue.hasDeferredRapidLocationUI = newValue }
    }
    /// 可控时长滑动翻页动画器（支持连点中途无级单调加速，避免 UIViewPropertyAnimator 换曲线倒退回跳）。
    @ObservationIgnored public var slideAnimator: UIViewPropertyAnimator?
    @ObservationIgnored public var slideTransitionContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored public var activeSlideTargetX: CGFloat = 0
    /// 大幅跳转后短暂提供的「返回原位置」目标。
    public var jumpBackLocator: Locator?
    @ObservationIgnored public var jumpBackTask: Task<Void, Never>?
    @ObservationIgnored public var publicationPositions: [Locator] = []
    /// 目录缓存，供拖动预览按位置匹配章节名。
    @ObservationIgnored public var tocEntries: [TOCEntry] = []
    /// 目录条目按起始进度排序的索引：拖动预览用它定位「所在章节」，任何位置都能给出章节名。
    @ObservationIgnored public var chapterIndex: [(title: String, start: Double)] = []
    /// 目录条目起始位置编号缓存（Key 为 `TOCEntry.id`）。
    @ObservationIgnored public var tocStartingPositions: [UUID: Int] = [:]
    /// 位置表总进度数组（-1 表示缺失），与 `publicationPositions` 同序，用于二分查找。
    @ObservationIgnored public var positionTotalProgressions: [Double] = []
    /// 资源路径 → 位置下标列表（规范化路径），用于本章剩余位置等按资源查询。
    @ObservationIgnored public var positionsByResourcePath: [String: [Int]] = [:]
    public var bookmarks: [Locator] = []
    public var bookmarkError: String?
    @ObservationIgnored public var canSaveBookmarks = true

    @ObservationIgnored public let context: ModelContext
    @ObservationIgnored public let settingsStore: ReaderSettingsStore
    /// 注入的偏好域（默认 `.standard`），避免引擎层直读全局标准域（CR-411/CR-502）。
    @ObservationIgnored public var defaults: UserDefaults = .standard
    @ObservationIgnored public let interaction: ReaderInteractionStore
    @ObservationIgnored public weak var highRefresh: HighRefreshManager?
    @ObservationIgnored private lazy var navigationAdapter = DirectionalNavigationAdapter(
        pointerPolicy: .init(minimumHorizontalEdgeSize: 0, horizontalEdgeThresholdPercent: self.defaults.object(forKey: AppConfigKeys.readingEdge.rawKey) as? Double ?? AppConfigKeys.readingEdge.defaultValue),
        animatedTransition: true,
        onNavigation: { [weak self] in
            self?.hideChrome()
        }
    )
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var tapToken: InputObservableToken?
    @ObservationIgnored private var systemIsDark: Bool
    @ObservationIgnored private var lastAppliedSystemIsDark: Bool
    @ObservationIgnored public var isSceneActive = true

    @ObservationIgnored private let session = ReadingSession()
    @ObservationIgnored private var backgroundWindowSize: CGSize?
    @ObservationIgnored private var pendingAppearanceUpdate = false
    @ObservationIgnored public var navigationTask: Task<Void, Never>?
    /// 连续滚动模式下自动翻页 / 音量键发起的 `go(to:)`：同样要被后续导航取消。
    @ObservationIgnored public var scrollNavigationTask: Task<Bool, Never>?
    /// 纵向滚动切章过渡的在途任务、动画与等待者：重建/退后台/新章节切换时必须统一作废，
    /// 否则动画完成回调迟到会覆盖新章节画面，或 continuation 永不恢复导致过渡状态卡死。
    @ObservationIgnored public var scrollChapterTransitionTask: Task<Void, Never>?
    @ObservationIgnored public var scrollChapterTransitionAnimator: UIViewPropertyAnimator?
    @ObservationIgnored public var scrollChapterTransitionFallbackTask: Task<Void, Never>?
    @ObservationIgnored public var scrollChapterTransitionContinuation: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var isLandscape = false
    @ObservationIgnored private var lastAutoNight = false
    public var saveFailed = false

    /// 进度持久化防抖间隔。
    @ObservationIgnored private let saveDebounce: Duration = .milliseconds(800)

    public init(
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
        self.canvasCoordinator = PageCanvasCoordinator(
            readingOrderHrefs: publication.readingOrder.map { $0.url().string }
        )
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
                // 兼容历史或旧版同步可能写入的 `[[String: Any]]` JSON 对象数组格式。
                if let objects = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                    let recovered = objects.compactMap { obj -> Locator? in
                        guard let objData = try? JSONSerialization.data(withJSONObject: obj) else { return nil }
                        return try? Locator(jsonData: objData)
                    }
                    bookmarks = recovered
                    canSaveBookmarks = recovered.count == objects.count
                    if !canSaveBookmarks { bookmarkError = "部分书签无法读取，已暂停写入以保护原有书签。" }
                } else {
                    canSaveBookmarks = false
                    bookmarkError = "无法读取这本书的书签。"
                }
            }
        }

        session.resume()
        persist()
    }

    deinit {
        saveTask?.cancel()
        navigationTask?.cancel()
        scrollNavigationTask?.cancel()
        scrollChapterTransitionTask?.cancel()
        scrollChapterTransitionFallbackTask?.cancel()
        if let animator = scrollChapterTransitionAnimator {
            if Thread.isMainThread {
                MainActor.assumeIsolated { animator.stopAnimation(true) }
            } else {
                DispatchQueue.main.async { animator.stopAnimation(true) }
            }
        }
        scrollChapterTransitionContinuation?.resume(returning: false)
        jumpBackTask?.cancel()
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

    public func applyInteractionSettings() {
        let zones = interaction.layout
        let style = settingsStore.settings.resolvedPageTurnStyle
        let usesCustomTransition = style == .curl || style == .fastFade || style == .slide
        navigationAdapter.pointerPolicy.edges = (zones.preset == .custom || settingsStore.settings.scroll || usesCustomTransition)
            ? [] : .horizontal
        navigationAdapter.pointerPolicy.horizontalEdgeThresholdPercent = defaults.object(forKey: AppConfigKeys.readingEdge.rawKey) as? Double ?? AppConfigKeys.readingEdge.defaultValue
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

    public func hideChrome() {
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
    public var themeCanvasUIColor: UIColor {
        settingsStore.settings.effectiveCanvasUIColor(
            systemIsDark: systemIsDark,
            screenBrightness: Double(UIScreen.main.brightness),
            at: .now
        )
    }

    /// 当前页面的有效整页底色：单页装帧底色优先，否则与当前阅读主题背景色一致。
    public var effectiveCanvasUIColor: UIColor {
        canvasCoordinator.effectiveCanvasColor(themeColor: themeCanvasUIColor)
    }

    public func matchedReadingOrderHref(forWebViewPath rawPath: String) -> String? {
        canvasCoordinator.matchedReadingOrderHref(forWebViewPath: rawPath)
    }

    /// 查询某个具体 WKWebView 所属章节声明的整页装帧底色。
    public func pageBackground(for webView: WKWebView) -> PageCanvasBackground? {
        canvasCoordinator.pageBackground(for: webView)
    }

    /// 解析某个具体 WKWebView 自身应使用的画布底色：有单页装帧底色用其自身底色，否则用主题底色，绝不串用相邻页底色。
    public func canvasColor(for webView: WKWebView) -> UIColor {
        canvasCoordinator.canvasColor(for: webView, themeColor: themeCanvasUIColor)
    }

    /// 同步更新 navigator 与 WKWebView 祖先容器背景色，消除切换主题时正文与上下留白不同步变色的延迟。
    public func syncCanvasBackgroundColor(force: Bool = false) {
        canvasCoordinator.syncCanvasBackgroundColor(
            in: navigator.view,
            themeColor: themeCanvasUIColor,
            force: force
        )
    }

    @discardableResult
    public static func applyCanvasColor(
        _ color: UIColor,
        in root: UIView,
        preservesPublisherCanvas: Bool,
        webViewColor: ((WKWebView) -> UIColor)? = nil
    ) -> Bool {
        PageCanvasCoordinator.applyCanvasColor(
            color,
            in: root,
            preservesPublisherCanvas: preservesPublisherCanvas,
            webViewColor: webViewColor
        )
    }

    public func applyPreferences() {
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
    public func updateAmbientBrightness() {
        guard settingsStore.settings.resolvedColorMode == .ambient, isSceneActive else { return }
        applyPreferences()
    }

    /// 横竖屏切换时，按需重新提交双栏偏好。
    public func viewportChanged(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let landscape = size.width > size.height
        refreshPagination()
        applyInteractionSettings()
        // 视口尺寸变化后旧快照全部失效：清空并按真实画面重捕。
        if curlPager != nil {
            curlPager?.clearNeighbors()
            curlSync.snapshotLocator = nil
            refreshCurlSnapshots(resyncCurrent: true)
        }
        guard landscape != isLandscape else { return }
        isLandscape = landscape
        if settingsStore.settings.landscapeTwoColumnsEnabled {
            applyPreferences()
        }
    }

    /// 自动夜间跨过起止时间点时刷新主题。
    public func refreshForTimeOfDay(_ date: Date = .now) {
        guard settingsStore.settings.isAutoNightEnabled else { return }
        let night = settingsStore.settings.isNight(at: date)
        guard night != lastAutoNight else { return }
        applyPreferences()
    }

    /// 根据沉浸状态栏开关计算顶部/底部正文基础留白：
    /// 工具栏悬浮叠加在正文上方，沉浸阅读时底部避开 32pt 状态行（关闭全部 HUD 时缩至 8pt）。
    public static func verticalHUDInsets(
        showProgress: Bool,
        showBattery: Bool,
        showTime: Bool
    ) -> (top: CGFloat, bottom: CGFloat) {
        let hasBottomHUD = showProgress || showBattery || showTime
        return (top: 8, bottom: hasBottomHUD ? 32 : 8)
    }

    public var currentVerticalHUDInsets: (top: CGFloat, bottom: CGFloat) {
        return Self.verticalHUDInsets(
            showProgress: defaults.object(forKey: AppConfigKeys.hudShowProgress.rawKey) as? Bool ?? AppConfigKeys.hudShowProgress.defaultValue,
            showBattery: defaults.object(forKey: AppConfigKeys.hudShowBattery.rawKey) as? Bool ?? AppConfigKeys.hudShowBattery.defaultValue,
            showTime: defaults.object(forKey: AppConfigKeys.hudShowTime.rawKey) as? Bool ?? AppConfigKeys.hudShowTime.defaultValue
        )
    }

    /// Readium 仅在安全区变化时重算正文内边距；上下边距或 HUD 开关变化时通过
    /// additionalSafeAreaInsets 触发一次刷新，避免重建整个 navigator。
    public func syncContentInsets() {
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
    public func updateSystemAppearance(isDark: Bool) {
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
    public func scenePhaseChanged(isActive: Bool, background: Bool = false) {
        if background { backgroundWindowSize = windowSize }
        isSceneActive = isActive
        guard isActive else {
            curlSync.captureTask?.cancel()
            curlSync.captureTask = nil
            curlSync.captureToken += 1
            curlSync.resyncTask?.cancel()
            curlSync.resyncTask = nil
            curlSync.commitTask?.cancel()
            curlSync.commitTask = nil
            curlSync.commitID += 1
            curlSync.turnWatchdogTask?.cancel()
            curlSync.turnWatchdogTask = nil
            curlSync.resumeTurnContinuation(false)
            if scrollChapterTransitionTask != nil || scrollChapterTransitionContinuation != nil {
                cancelScrollChapterTransition()
            }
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
        curlSync.healAttempts = 0
        refreshCurlSnapshots()
    }

    private func recoverTerminatedWebViewsIfNeeded() {
        guard isSceneActive, let root = navigator.view, root.window != nil else { return }
        // 翻页/卷页提交/快照捕获在途时 WebView 的 URL 可能短暂为空（新章节布局中或预加载中），
        // 此时重建会和当前动画互相踩踏，等到下一次自然回到前台时再检查。
        guard turnTask == nil,
              pendingTurns.isEmpty,
              curlSync.commitTask == nil,
              curlSync.captureTask == nil,
              !curlSync.isCapturing else { return }
        // 只检查真正挂在窗口上、可见且具备非零尺寸的 WebView：转屏时离屏/隐藏的预加载章节
        // （以及 SVG/图片页重建后的短暂空 URL 状态）不应被误判为内容进程已终止。
        let window = root.window
        let webViews = Self.collectWebViews(in: root).filter { webView in
            webView.window === window
                && !webView.isHidden
                && webView.alpha > 0.01
                && webView.bounds.width > 1
                && webView.bounds.height > 1
        }
        guard !webViews.isEmpty else { return }
        let hasUnloadedActiveWebView = webViews.contains { webView in
            !webView.isLoading && webView.url == nil
        }
        if hasUnloadedActiveWebView {
            rebuildNavigator()
        }
    }

    public static func collectWebViews(in root: UIView) -> [WKWebView] {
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
    public func rebuildNavigator() {
        // 预捕获期间 navigator 可能停在相邻页，真实位置以被抑制更新的 currentLocator 为准。
        let location = curlSync.isCapturing ? currentLocator : (navigator.currentLocation ?? currentLocator)
        guard let rebuilt = try? EPUBNavigatorViewController(
            publication: publication,
            initialLocation: location,
            config: .init(preferences: currentPreferences(), fontFamilyDeclarations: settingsStore.settings.fontDeclarations)
        ) else { return }
        saveTask?.cancel()
        navigationTask?.cancel()
        scrollNavigationTask?.cancel()
        cancelScrollChapterTransition()
        cancelPendingTurns()
        scrollChapterPull = nil
        scrollPullBoundaryOriginY = nil
        isScrollChapterTransitioning = false
        navigator.delegate = nil
        tapToken = nil
        canvasCoordinator.reset()
        pagination = nil
        pageBackground = nil
        lastAppliedSystemIsDark = systemIsDark
        navigator = rebuilt
        bind(rebuilt)
        syncContentInsets()
        syncCanvasBackgroundColor(force: true)
    }

    // MARK: - 防抖进度持久化

    public func scheduleSave() {
        saveTask?.cancel()
        let delay = saveDebounce
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    public func persist() {
        do {
            if isSceneActive { session.checkpoint() }
            let locator = currentLocator
            let data = try locator?.jsonData()
            let completed = locator.map {
                ReadingCompletion.isCompleted(
                    totalProgression: $0.locations.totalProgression,
                    pageProgression: $0.locations.progression,
                    position: $0.locations.position,
                    positionCount: positionCount
                )
            }
            try session.save(book: book, context: context, locator: data,
                             progress: locator?.locations.totalProgression,
                             completed: completed)
            saveFailed = false
        } catch { saveFailed = true }
    }

    @discardableResult
    public func flushProgress() -> Bool {
        saveTask?.cancel()
        session.pause()
        persist()
        if saveFailed && isSceneActive { session.resume() }
        return !saveFailed
    }
}

// MARK: - EPUBNavigatorDelegate

extension ReaderViewModel: EPUBNavigatorDelegate {
    public func navigator(_ navigator: any ViewportObservingNavigator, viewportDidChange viewport: NavigatorViewport?) {
        guard (navigator as? EPUBNavigatorViewController) === self.navigator else { return }
        refreshPagination()
    }

    public func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        guard (navigator as? EPUBNavigatorViewController) === self.navigator else { return }
        // 退后台/失活期间丢弃 Readium 的异步位置回调，防止后台页面重排或延迟回报覆盖
        // 本机进度与卷页快照基准；回前台后由 refreshCurlSnapshots 按当前页重新对齐。
        guard isSceneActive else { return }
        // 卷页预捕获往返、程序化预取在飞或收尾落定期间，屏蔽 Readium 异步回报的中间页/延迟位置，
        // 防止误改当前页底色、覆盖位置或触发整轮三页重捕。
        guard !curlSync.isSuppressingLocationCallbacks else { return }
        if curlSync.shouldAbsorbSettlingLocation(turnTaskActive: turnTask != nil) {
            // 程序化卷页刚提交后 Readium 异步 JS 回报的最终页位置：
            // 同步阅读位置与基准快照 locator，不再误触发整轮 500ms 三页重捕。
            curlSync.settlingTurnUntil = 0
            curlSync.snapshotLocator = locator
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
    public var isTurningOrAnimatingCurl: Bool {
        (curlPager?.isAnimatingOrDragging ?? false)
            || turnTask != nil
            || !pendingTurns.isEmpty
            || isFinishingCurlPrefetch
    }

    public func applyLocationChange(_ locator: Locator, allowCurlResync: Bool) {
        guard isSceneActive else { return }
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
    public func flushDeferredRapidLocationUIIfNeeded() {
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
        let matchedKey = canvasCoordinator.recordPublisherBackground(background, forWebViewPath: rawPath)
        let rgbDesc = background.map { "(\($0.red),\($0.green),\($0.blue))" } ?? "none"
        DiagnosticsLog.log(.canvas, "bgMsg: href=\(matchedKey ?? rawPath) rgb=\(rgbDesc)")
        syncCurrentPageBackground()
    }

    public func syncCurrentPageBackground(forceImmediate: Bool = false) {
        let deferSync = curlPager != nil && isTurningOrAnimatingCurl
        guard canvasCoordinator.syncCurrentBackground(
            visibleWebViewPath: currentVisibleWebViewHref(),
            currentLocator: currentLocator,
            deferSync: deferSync,
            forceImmediate: forceImmediate
        ) else { return }
        pageBackground = canvasCoordinator.currentBackground
        syncCanvasBackgroundColor()
        curlPager?.themePaperColor = themeCanvasUIColor
        curlPager?.canvasColor = effectiveCanvasUIColor
    }

    /// 翻页动画收敛或连续翻页队列落定回到静止阅读后，0ms 立即补齐推迟的整页底色同步。
    public func flushDeferredPageBackgroundSyncIfIdle() {
        guard canvasCoordinator.hasDeferredBackgroundSync else { return }
        guard !isTurningOrAnimatingCurl else { return }
        syncCurrentPageBackground(forceImmediate: true)
    }

    #if DEBUG
    public func debugRegisterPageBackground(_ background: PageCanvasBackground?, forHref href: String) {
        canvasCoordinator.debugRegisterPageBackground(background, forHref: href)
    }
    public var debugHasDeferredPageBackgroundSync: Bool { canvasCoordinator.hasDeferredBackgroundSync }
    #endif

    /// 弹窗式脚注骨架：拦截 noteref 点击，用弹窗展示注释内容而不是跳转。
    public func navigator(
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
    public func navigator(_ navigator: Navigator, presentExternalURL url: URL) {}

    public func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}

    /// 给顶部章节标签和底部状态行留出空间；沉浸前后保持一致，避免切换工具栏时正文重排跳动。
    public func navigatorContentInset(_ navigator: VisualNavigator) -> UIEdgeInsets? {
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
    /// - 图片页居中与尾页留白保护：仅在流式排版且关闭「原始排版」时注入（尊重出版方原始版式）；
    /// - 东亚排版 CSS：仅在开启 CJK 优化且关闭「原始排版」时注入。
    /// - 独立装帧页：仅在关闭「原始排版」时注入，用于恢复原书色块与文字层级并同步整页底色。
    public func navigator(
        _ navigator: EPUBNavigatorViewController,
        setupUserScripts userContentController: WKUserContentController
    ) {
        let isReflowable = publication.metadata.layout != .fixed
        if isReflowable && !settingsStore.settings.usePublisherStyles {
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
