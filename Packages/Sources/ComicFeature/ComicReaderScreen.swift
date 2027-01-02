import SwiftData
import SwiftUI
import UIKit
import InterLineCore

/// 漫画阅读入口：按格式构建 ComicPageSource（PDF / MOBI / EPUB 图片包），失败展示原因。
public struct ComicReaderScreen: View {
    public let book: Book
    public let sync: any ReadingSyncTriggering

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.exitReader) private var exitReader
    @EnvironmentObject private var sharedSettings: ComicSettingsStore

    @State private var viewModel: ComicReaderViewModel?
    @State private var bookSettings: ComicSettingsStore?
    @State private var errorMessage: String?
    @State private var attempt = 0

    public var body: some View {
        Group {
            if let viewModel, let bookSettings {
                ComicReaderContent(viewModel: viewModel, globalComicSettings: sharedSettings, sync: sync)
                    .environmentObject(bookSettings)
                    .readingAwake()
            } else if let message = errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("打开失败")
                        .font(.headline)
                    Text(message)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Button("重试") { errorMessage = nil; attempt += 1 }
                    Button("返回") { closeReader() }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView("打开中…")
            }
        }
        .task(id: attempt) {
            guard viewModel == nil, errorMessage == nil else { return }
            do {
                let source = try await Self.makePageSource(
                    for: book.fileHash,
                    format: book.fileFormat,
                    pageCount: book.pageCount
                )
                bookSettings = ComicSettingsStore(book: book, shared: sharedSettings, context: context)
                viewModel = ComicReaderViewModel(book: book, source: source, context: context)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .readingBrightness()
        .readingOrientationLock()
        .onAppear {
            sync.beginReading(book: book)
        }
        .onDisappear {
            sync.endReading(book: book)
        }
    }

    private func closeReader() {
        if let exitReader {
            exitReader()
        } else {
            dismiss()
        }
    }

    private nonisolated static func makePageSource(for hash: String, format: String, pageCount: Int) async throws -> ComicPageSource {
        let fileURL = BookStorage.fileURL(forHash: hash, fileFormat: format)
        switch format.lowercased() {
        case "pdf":
            guard let source = PDFComicPageSource(fileURL: fileURL), source.pageCount > 0 else {
                throw ComicImportError.invalidPDF
            }
            return source
        case "mobi", "epub":
            return try await ComicCache.open(file: fileURL, hash: hash, count: pageCount)
        default:
            throw ComicImportError.unsupportedFormat
        }
    }

    public init(
        book: Book,
        sync: any ReadingSyncTriggering
    ) {
        self.book = book
        self.sync = sync
    }
}

private struct ComicReaderContent: View {
    @Bindable var viewModel: ComicReaderViewModel
    let globalComicSettings: ComicSettingsStore
    let sync: any ReadingSyncTriggering
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.exitReader) private var exitReader
    @Environment(\.scenePhase) private var scenePhase

    @EnvironmentObject private var settingsStore: ComicSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @EnvironmentObject private var highRefresh: HighRefreshManager
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var isSettingsPresented = false
    @State private var isBookmarksPresented = false
    @State private var bookmarksInitialPage = 0
    @State private var bookmarksInitialMatchedPages: [Int] = []
    @State private var bookmarksHiddenPages: Set<Int> = []
    @State private var directoryOpacity: Double = 1
    @State private var exitVeilOpacity: Double = 0
    @State private var canvasSnapshotter = ComicCanvasSnapshotter()
    @State private var directoryGridBridge = ComicBookmarksGridBridge()
    @State private var heroImage: UIImage?
    @State private var heroCropAlignment: Alignment = .center
    @State private var heroWindowFrame: CGRect = .zero
    @State private var heroCornerRadius: CGFloat = 0
    @State private var heroShadowOpacity: Double = 0
    @State private var heroOpacity: Double = 1
    @State private var transitionToken = UUID()
    @State private var pendingEnterCapture: ComicHeroCapture?
    @State private var pendingEnterToken: UUID?
    @State private var isChromeVisible = true
    @State private var scrollHighRefreshLease: HighRefreshManager.Lease?
    @State private var isVerticalSidebarOpen = false
    @State private var isScrolling = false
    @State private var showRecentProgressPill = false
    @State private var progressPillHideTask: Task<Void, Never>?
    @State private var jumpInputPresented = false
    @State private var jumpText = ""
    @State private var pendingDismissAfterSaveFailure = false
    @Environment(AppConfigStore.self) private var config
    private var statusBarMode: ReaderStatusBarMode {
        MainActor.assumeIsolated { config[AppConfigKeys.readerStatusBarMode] }
    }
    private var volumeKeys: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.readingVolumeKeys] }
    }
    private var isVolumeKeysEnabled: Bool {
        volumeKeys && scenePhase == .active
            && !isBookmarksPresented && !isSettingsPresented
            && !jumpInputPresented && !isSidebarVisible
    }

    private var settings: ComicReaderSettings { settingsStore.settings }
    private var isSidebarVisible: Bool { settings.layout == .vertical && isVerticalSidebarOpen }
    private var isGridActive: Bool { isBookmarksPresented || heroImage != nil }
    private var showsProgressPill: Bool {
        viewModel.pageCount > 0 && (isChromeVisible || isSidebarVisible || isScrolling || showRecentProgressPill)
    }
    private var count: Int { max(viewModel.pageCount, 1) }
    private var parsedJumpPage: Int? {
        let trimmed = jumpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let page = Int(trimmed), (1...count).contains(page) else { return nil }
        return page
    }

    var body: some View {
        canvas
        .preferredColorScheme(settings.resolvedBackground.preferredColorScheme)
        .statusBarHidden(statusBarMode.isHidden(chromeVisible: isChromeVisible || isBookmarksPresented))
        .task(id: autoTurnKey) { await runAutoTurn() }
        .onChange(of: scenePhase, initial: true) { oldPhase, phase in
            viewModel.sceneChanged(active: phase == .active)
            if oldPhase == .active && phase != .active {
                sync.triggerAutoSyncOnBackground(
                    container: context.container,
                    minimumInterval: 5,
                    now: Date()
                )
            }
        }
        .onChange(of: settings.layout) { _, newLayout in
            if newLayout != .vertical, isVerticalSidebarOpen {
                isVerticalSidebarOpen = false
            }
        }
        .onChange(of: viewModel.currentPageIndex) { _, _ in
            if !isChromeVisible {
                pulseProgressPill()
            }
        }
        .alert("未能保存阅读进度和时长", isPresented: $viewModel.saveFailed) {
            Button("重试") {
                viewModel.persist()
                if pendingDismissAfterSaveFailure, !viewModel.saveFailed {
                    pendingDismissAfterSaveFailure = false
                    closeReader()
                }
            }
            if pendingDismissAfterSaveFailure {
                Button("放弃保存并退出", role: .destructive) {
                    pendingDismissAfterSaveFailure = false
                    closeReader()
                }
            }
            Button("继续阅读", role: .cancel) {
                pendingDismissAfterSaveFailure = false
            }
        }
        .alert("跳转页码", isPresented: $jumpInputPresented) {
            TextField("页码（1–\(count)）", text: $jumpText)
                .keyboardType(.numberPad)
            Button("跳转") {
                if let page = parsedJumpPage {
                    viewModel.setPage(page - 1)
                }
            }
            .disabled(parsedJumpPage == nil)
            Button("取消", role: .cancel) {}
        } message: {
            Text("请输入目标页码（1–\(count)）")
        }
        .onDisappear {
            progressPillHideTask?.cancel()
            scrollHighRefreshLease?.release()
            scrollHighRefreshLease = nil
            _ = viewModel.flush()
            sync.endReading(book: viewModel.book)
            sync.triggerAutoSyncOnExit(container: context.container)
        }
        .sheet(isPresented: $isSettingsPresented) {
            ComicSettingsFlow(settingsStore: settingsStore)
                .preferredColorScheme(settings.resolvedBackground.preferredColorScheme)
        }
    }

    private func openBookmarks() {
        guard !isBookmarksPresented else { return }
        let token = UUID()
        transitionToken = token
        pendingEnterCapture = nil
        pendingEnterToken = nil
        isVerticalSidebarOpen = false

        let currentPage = viewModel.currentPageIndex
        bookmarksInitialPage = currentPage
        exitVeilOpacity = 0

        if reduceMotion {
            bookmarksInitialMatchedPages = [currentPage]
            bookmarksHiddenPages = []
            heroImage = nil
            directoryOpacity = 0
            isBookmarksPresented = true
            withAnimation(.easeInOut(duration: 0.2)) {
                directoryOpacity = 1
            }
            return
        }

        guard let capture = canvasSnapshotter.capturePage(at: currentPage, afterUpdates: false) else {
            bookmarksInitialMatchedPages = [currentPage]
            bookmarksHiddenPages = []
            heroImage = nil
            directoryOpacity = 0
            isBookmarksPresented = true
            withAnimation(.easeInOut(duration: 0.22)) {
                directoryOpacity = 1
            }
            return
        }

        // 当前漫画页立刻以浮窗固定在原始屏幕位置（零跳变），目录页在下方透明挂载并同步滚动定位到该页。
        bookmarksInitialMatchedPages = capture.matchedPages
        bookmarksHiddenPages = Set(capture.matchedPages)
        heroImage = capture.image
        heroCropAlignment = capture.cropAlignment
        heroWindowFrame = capture.windowFrame
        heroCornerRadius = 0
        heroShadowOpacity = 0
        heroOpacity = 1
        directoryOpacity = 0
        pendingEnterCapture = capture
        pendingEnterToken = token
        isBookmarksPresented = true

        // 极端保底：若视图树在挂载瞬间被系统打断未触发回调，确保目录正常显示不卡死。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard transitionToken == token, pendingEnterToken == token else { return }
            let fallbackTarget = directoryGridBridge.visibleTarget(forPages: capture.matchedPages)
                ?? directoryGridBridge.visibleTarget(forPages: [currentPage])
            handleInitialDirectoryLayoutReady(fallbackTarget, token: token)
        }
    }

    private func handleInitialDirectoryLayoutReady(_ match: ComicDirectoryTargetMatch?, token: UUID) {
        guard transitionToken == token,
              pendingEnterToken == token,
              let capture = pendingEnterCapture else {
            return
        }
        pendingEnterToken = nil
        pendingEnterCapture = nil

        guard let match else {
            bookmarksHiddenPages = []
            directoryGridBridge.setHiddenPages([])
            withAnimation(.easeInOut(duration: 0.22)) {
                directoryOpacity = 1
                heroOpacity = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.24) {
                guard transitionToken == token else { return }
                heroImage = nil
                heroOpacity = 1
                heroShadowOpacity = 0
            }
            return
        }

        // 双页模式遇到跨卡对开时，降级为单页浮窗精准飞入单页格。
        if !match.isWholeSpread,
           capture.matchedPages.count >= 2,
           let single = capture.singlePageFallback {
            heroImage = single.image
            heroWindowFrame = single.windowFrame
            heroCropAlignment = .center
        }

        let targetHidden = Set(match.matchedPages)
        bookmarksHiddenPages = targetHidden
        directoryGridBridge.setHiddenPages(targetHidden)

        DispatchQueue.main.async {
            guard transitionToken == token else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                directoryOpacity = 1
            }
            withAnimation(.spring(response: 0.40, dampingFraction: 0.86)) {
                heroWindowFrame = match.windowFrame
                heroCornerRadius = match.isWholeSpread ? 8 : 6
                heroShadowOpacity = 0.26
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.36) {
                guard transitionToken == token else { return }
                bookmarksHiddenPages = []
                directoryGridBridge.setHiddenPages([])
                withAnimation(.easeOut(duration: 0.08)) {
                    heroOpacity = 0
                    heroShadowOpacity = 0
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.09) {
                    guard transitionToken == token else { return }
                    heroImage = nil
                    heroOpacity = 1
                    heroShadowOpacity = 0
                }
            }
        }
    }

    private func closeBookmarks(selectingPage page: Int?) {
        guard isBookmarksPresented else { return }
        let token = UUID()
        transitionToken = token
        pendingEnterCapture = nil
        pendingEnterToken = nil

        let targetPage = page ?? viewModel.currentPageIndex
        let queryPages = (page == nil && targetPage == bookmarksInitialPage && !bookmarksInitialMatchedPages.isEmpty)
            ? bookmarksInitialMatchedPages
            : [targetPage]
        let startMatch = directoryGridBridge.visibleTarget(forPages: queryPages)

        if let page, page != viewModel.currentPageIndex {
            viewModel.setPage(page, animated: false)
        }
        canvasSnapshotter.preparePage?(targetPage)

        if reduceMotion {
            finishDismissImmediately()
            return
        }

        // 若点关闭按钮且当前页已滚出目录可视区域，则直接柔和淡出目录，不从屏外闪飞。
        guard let startMatch,
              let destCapture = canvasSnapshotter.capturePage(at: targetPage, afterUpdates: true) else {
            withAnimation(.easeInOut(duration: 0.22)) {
                directoryOpacity = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.23) {
                guard transitionToken == token else { return }
                finishDismissImmediately()
            }
            return
        }

        let resolvedDestFrame: CGRect
        let resolvedDestImage: UIImage
        if !startMatch.isWholeSpread,
           destCapture.matchedPages.count >= 2,
           let single = destCapture.singlePageFallback {
            resolvedDestFrame = single.windowFrame
            resolvedDestImage = single.image
        } else {
            resolvedDestFrame = destCapture.windowFrame
            resolvedDestImage = destCapture.image
        }

        let hidden = Set(startMatch.matchedPages)
        bookmarksHiddenPages = hidden
        directoryGridBridge.setHiddenPages(hidden)

        heroImage = resolvedDestImage
        heroCropAlignment = destCapture.cropAlignment
        heroWindowFrame = startMatch.windowFrame
        heroCornerRadius = startMatch.isWholeSpread ? 8 : 6
        heroShadowOpacity = 0.26
        heroOpacity = 1
        exitVeilOpacity = 1
        directoryOpacity = 1

        DispatchQueue.main.async {
            guard transitionToken == token else { return }
            withAnimation(.easeOut(duration: 0.20)) {
                directoryOpacity = 0
            }
            withAnimation(.spring(response: 0.38, dampingFraction: 0.88)) {
                heroWindowFrame = resolvedDestFrame
                heroCornerRadius = 0
                heroShadowOpacity = 0
            }
            withAnimation(.easeOut(duration: 0.14).delay(0.20)) {
                exitVeilOpacity = 0
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.39) {
                guard transitionToken == token else { return }
                finishDismissImmediately()
            }
        }
    }

    private func finishDismissImmediately() {
        isBookmarksPresented = false
        heroImage = nil
        heroOpacity = 1
        heroShadowOpacity = 0
        directoryOpacity = 1
        exitVeilOpacity = 0
        bookmarksHiddenPages = []
        directoryGridBridge.setHiddenPages([])
    }

    private var canvas: some View {
        ZStack {
            settings.resolvedBackground.color.ignoresSafeArea()

            HStack(spacing: 0) {
                ZStack {
                    GeometryReader { geo in
                        pageContent(size: geo.size)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: isSidebarVisible ? 12 : 0, style: .continuous))
                    .comicScrollEdgeEffectsHidden()
                    .ignoresSafeArea()

                    ComicReaderHUD(viewModel: viewModel)
                        .opacity(isChromeVisible || isSidebarVisible || isGridActive ? 0 : 1)
                        .animation(.easeInOut(duration: 0.2), value: isChromeVisible || isSidebarVisible || isGridActive)

                    chrome
                        .opacity(isGridActive ? 0 : 1)
                        .animation(.easeInOut(duration: 0.18), value: isGridActive)

                    floatingProgressPillOverlay
                        .opacity(isGridActive ? 0 : 1)
                        .animation(.easeInOut(duration: 0.18), value: isGridActive)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isSidebarVisible {
                    ComicVerticalFilmstripSidebar(
                        source: viewModel.source,
                        currentPage: viewModel.lastVisible,
                        progress: viewModel.visibleProgress,
                        onSelectPage: { page in
                            if page != viewModel.currentPageIndex {
                                viewModel.setPage(page, animated: false)
                            }
                        }
                    )
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .allowsHitTesting(!isGridActive)
            .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86), value: isSidebarVisible)
            .zIndex(0)

            if exitVeilOpacity > 0.001 {
                settings.resolvedBackground.color
                    .opacity(exitVeilOpacity)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                    .zIndex(0.5)
            }

            if isBookmarksPresented {
                ComicBookmarksView(
                    viewModel: viewModel,
                    rightToLeft: settings.layout != .vertical && settings.rightToLeft,
                    background: settings.resolvedBackground,
                    initialScrollPage: bookmarksInitialPage,
                    initialMatchedPages: bookmarksInitialMatchedPages,
                    hiddenPages: bookmarksHiddenPages,
                    gridBridge: directoryGridBridge,
                    onInitialLayoutReady: { match in
                        handleInitialDirectoryLayoutReady(match, token: transitionToken)
                    },
                    onSelectPage: { page in
                        closeBookmarks(selectingPage: page)
                    },
                    onClose: {
                        closeBookmarks(selectingPage: nil)
                    }
                )
                .opacity(directoryOpacity)
                .allowsHitTesting(heroImage == nil)
                .zIndex(1)
            }

            if let heroImage,
               heroWindowFrame.width > 1,
               heroWindowFrame.height > 1 {
                GeometryReader { overlayGeo in
                    let origin = overlayGeo.frame(in: .global).origin
                    Image(uiImage: heroImage)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(
                            width: heroWindowFrame.width,
                            height: heroWindowFrame.height,
                            alignment: heroCropAlignment
                        )
                        .clipShape(RoundedRectangle(cornerRadius: heroCornerRadius, style: .continuous))
                        .shadow(color: .black.opacity(heroShadowOpacity), radius: 14, y: 6)
                        .position(
                            x: heroWindowFrame.midX - origin.x,
                            y: heroWindowFrame.midY - origin.y
                        )
                        .opacity(heroOpacity)
                }
                .ignoresSafeArea()
                .allowsHitTesting(false)
                .zIndex(2)
            }

            if volumeKeys {
                VolumeKeyControl(enabled: isVolumeKeysEnabled) { forward in
                    guard isVolumeKeysEnabled else { return }
                    Task { @MainActor in
                        hideChrome()
                        _ = viewModel.turnPage(forward: forward)
                    }
                }
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
            }
        }
        .alert("书签", isPresented: Binding(
            get: { viewModel.bookmarkError != nil },
            set: { if !$0 { viewModel.bookmarkError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(viewModel.bookmarkError ?? "")
        }
    }

    private var floatingProgressPillOverlay: some View {
        let isCompact = verticalSizeClass == .compact
        let topOffset: CGFloat = isChromeVisible ? (isCompact ? 68 : 78) : (isCompact ? 4 : 6)
        return VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                if showsProgressPill {
                    GlassToolbar {
                        Button(action: handleProgressPillTap) {
                            HStack(spacing: 8) {
                                Text("\(viewModel.rangeLabel)/\(viewModel.pageCount) 页")
                                    .font(.system(size: isCompact ? 14 : 15, weight: .medium))
                                    .monospacedDigit()
                                if settings.layout == .vertical {
                                    Image(systemName: "sidebar.right")
                                        .font(.system(size: isCompact ? 14 : 15, weight: .regular))
                                        .symbolVariant(isSidebarVisible ? .fill : .none)
                                }
                            }
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 14)
                            .frame(height: isCompact ? 32 : 36)
                            .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .toolbarGlass(in: Capsule(), interactive: true)
                    }
                    .appSensoryFeedback(.selection, trigger: isSidebarVisible)
                    .transition(.opacity)
                    .accessibilityLabel(
                        settings.layout == .vertical
                            ? "第 \(viewModel.rangeLabel) 页，共 \(viewModel.pageCount) 页，点击\(isSidebarVisible ? "收起" : "展开")右侧竖向缩略图"
                            : "第 \(viewModel.rangeLabel) 页，共 \(viewModel.pageCount) 页，点击跳转页码"
                    )
                }
            }
            .padding(.top, topOffset)
            .padding(.horizontal, 16)
            .frame(maxWidth: 620)

            Spacer(minLength: 0)
        }
        .animation(.easeInOut(duration: 0.2), value: showsProgressPill)
        .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86), value: isChromeVisible)
    }

    private func handleProgressPillTap() {
        if settings.layout == .vertical {
            withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)) {
                isVerticalSidebarOpen.toggle()
                if isVerticalSidebarOpen {
                    isChromeVisible = false
                }
            }
        } else {
            jumpText = ""
            jumpInputPresented = true
        }
    }

    private func handleScrollActivity(_ active: Bool) {
        isScrolling = active
        if active {
            if let lease = scrollHighRefreshLease {
                lease.renew()
            } else {
                scrollHighRefreshLease = highRefresh.acquire(reason: .comicScroll)
            }
            progressPillHideTask?.cancel()
            showRecentProgressPill = true
        } else {
            scrollHighRefreshLease?.release()
            scrollHighRefreshLease = nil
            pulseProgressPill()
        }
    }

    private func pulseProgressPill() {
        showRecentProgressPill = true
        progressPillHideTask?.cancel()
        progressPillHideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled else { return }
            if !isScrolling {
                showRecentProgressPill = false
            }
        }
    }

    private struct AutoTurnKey: Hashable {
        let enabled: Bool
        let seconds: Double
        let hidden: Bool
        let active: Bool
        let blocked: Bool
    }

    private var autoTurnKey: AutoTurnKey {
        AutoTurnKey(
            enabled: settings.isAutoTurnEnabled,
            seconds: settings.autoTurnSeconds,
            hidden: !isChromeVisible,
            active: scenePhase == .active,
            blocked: isBookmarksPresented || isSettingsPresented || isSidebarVisible
        )
    }

    @MainActor
    private func runAutoTurn() async {
        guard settings.isAutoTurnEnabled,
              !isChromeVisible,
              scenePhase == .active,
              !isBookmarksPresented, !isSettingsPresented, !isSidebarVisible else { return }
        let interval = settings.autoTurnSeconds
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            guard !Task.isCancelled else { return }
            guard !isChromeVisible, scenePhase == .active,
                  !isBookmarksPresented, !isSettingsPresented, !isSidebarVisible else { return }
            // 到末页后不再翻页，但保持任务存活：用户往回翻后下一轮继续自动翻页。
            if !viewModel.turnPage(forward: true) { continue }
        }
    }

    @ViewBuilder
    private func pageContent(size: CGSize) -> some View {
        switch settings.layout {
        case .single, .doublePage:
            ComicPagedView(
                viewModel: viewModel,
                settings: settings,
                settingsStore: settingsStore,
                size: size,
                snapshotter: canvasSnapshotter,
                onToggleChrome: toggleChrome,
                onHideChrome: hideChrome
            )
        case .vertical:
            ComicVerticalView(
                viewModel: viewModel,
                settings: settings,
                settingsStore: settingsStore,
                size: size,
                snapshotter: canvasSnapshotter,
                onScrollActivity: handleScrollActivity,
                onToggleChrome: toggleChrome,
                onHideChrome: hideChrome
            )
        }
    }

    private func toggleChrome() {
        if isVerticalSidebarOpen {
            withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86)) {
                isVerticalSidebarOpen = false
            }
            return
        }
        isChromeVisible.toggle()
    }

    private func hideChrome() {
        if isChromeVisible {
            isChromeVisible = false
        }
    }

    private var chrome: some View {
        let marked = viewModel.visibleBookmark != nil
        return ComicChromeOverlay(
            isVisible: isChromeVisible,
            showsBottomScrubber: settings.layout != .vertical,
            viewModel: viewModel,
            settingsStore: settingsStore,
            marked: marked,
            onBack: {
                if viewModel.flush() {
                    closeReader()
                } else {
                    pendingDismissAfterSaveFailure = true
                }
            },
            onBookmarks: { openBookmarks() },
            onToggleBookmark: viewModel.toggleBookmark,
            onSettings: { isSettingsPresented = true }
        )
        .appSensoryFeedback(.impact(weight: .light), trigger: marked)
    }
    private func closeReader() {
        if let exitReader {
            exitReader()
        } else {
            dismiss()
        }
    }
}

/// 捕获漫画阅读画布中当前页的精确画面与屏幕坐标，并同步预定位目标页，供目录双向浮窗转场使用。
@MainActor
public final class ComicCanvasSnapshotter {
    private weak var hostController: UIViewController?
    public var preparePage: ((Int) -> Void)?
    private var capturePageHandler: ((Int, Bool) -> ComicHeroCapture?)?

    public func attach(
        viewController: UIViewController,
        preparePage: @escaping (Int) -> Void,
        capturePage: @escaping (Int, Bool) -> ComicHeroCapture?
    ) {
        self.hostController = viewController
        self.preparePage = preparePage
        self.capturePageHandler = capturePage
    }

    public func capturePage(at page: Int, afterUpdates: Bool = false) -> ComicHeroCapture? {
        if let exact = capturePageHandler?(page, afterUpdates) {
            return exact
        }
        guard let view = hostController?.view,
              view.window != nil,
              view.bounds.width > 1,
              view.bounds.height > 1 else {
            return nil
        }
        if afterUpdates {
            view.layoutIfNeeded()
        }
        let format = UIGraphicsImageRendererFormat()
        format.opaque = true
        format.scale = view.traitCollection.displayScale > 0 ? view.traitCollection.displayScale : 2
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds, format: format)
        let image = renderer.image { _ in
            view.drawHierarchy(in: view.bounds, afterScreenUpdates: afterUpdates)
        }
        let windowFrame = view.convert(view.bounds, to: nil)
        return ComicHeroCapture(image: image, windowFrame: windowFrame, matchedPages: [page])
    }

    public init() {
    }
}

/// 漫画阅读器悬浮工具栏（对齐 Apple Books 固定版式布局）：
/// 顶部左「关闭 ×」+「目录/书签 ≡」双圆钮，右侧「更多 ... + 书签」组合胶囊；
/// 分页模式底部展示全宽横向缩略图胶片进度条，纵向滚动模式隐藏底栏改由右上进度胶囊展开右侧竖向胶卷。
private struct ComicChromeOverlay: View {
    let isVisible: Bool
    let showsBottomScrubber: Bool
    let viewModel: ComicReaderViewModel
    @ObservedObject var settingsStore: ComicSettingsStore
    let marked: Bool
    let onBack: () -> Void
    let onBookmarks: () -> Void
    let onToggleBookmark: () -> Void
    let onSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var isCompact: Bool { verticalSizeClass == .compact }
    private var barHeight: CGFloat { isCompact ? 40 : 44 }

    var body: some View {
        VStack(spacing: 0) {
            if isVisible {
                GlassToolbar { topBar }
                    .transition(transition(from: .top))
            }

            Spacer(minLength: 0)

            if isVisible && showsBottomScrubber {
                ComicReadingBar(
                    viewModel: viewModel,
                    settingsStore: settingsStore
                )
                .transition(transition(from: .bottom))
            }
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 16)
        .padding(.top, isCompact ? 4 : 6)
        .padding(.bottom, isCompact ? 6 : 10)
        .animation(.easeInOut(duration: 0.2), value: isVisible)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: onBack) {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: barHeight, height: barHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .toolbarGlass(in: Circle(), interactive: true)
                .accessibilityLabel("关闭")

                Button(action: onBookmarks) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 17, weight: .medium))
                        .frame(width: barHeight, height: barHeight)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .toolbarGlass(in: Circle(), interactive: true)
                .accessibilityLabel("查看页面与书签")
            }

            Spacer(minLength: 0)

            HStack(spacing: 4) {
                ComicQuickMenu(
                    settingsStore: settingsStore,
                    compact: true,
                    icon: "ellipsis",
                    onOpenSettings: onSettings
                )

                Button(action: onToggleBookmark) {
                    Image(systemName: marked ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(marked ? Color.red : Color.primary)
                        .frame(width: 38, height: barHeight)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.pageCount == 0)
                .accessibilityLabel(marked ? "移除书签" : "添加书签")
            }
            .padding(.horizontal, 8)
            .frame(height: barHeight)
            .toolbarGlass(in: Capsule())
        }
    }

    private func transition(from edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }
}

private extension View {
    @ViewBuilder
    func comicScrollEdgeEffectsHidden() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .all)
        } else {
            self
        }
    }
}

private struct ComicReaderHUD: View {
    let viewModel: ComicReaderViewModel

    var body: some View {
        let count = max(viewModel.pageCount, 1)
        let progress = viewModel.visibleProgress
        let remaining = viewModel.remainingLabel
        ReadingHUD(
            content: ReadingHUDContent(
                pageLabel: "\(viewModel.rangeLabel)/\(count)",
                percent: progress,
                remainingLabel: remaining
            ),
            overArtwork: true
        )
    }
}

private struct ComicReadingBar: View {
    let viewModel: ComicReaderViewModel
    @ObservedObject var settingsStore: ComicSettingsStore

    @State private var jumpInputPresented = false
    @State private var jumpText = ""

    private var settings: ComicReaderSettings { settingsStore.settings }
    private var count: Int { max(viewModel.pageCount, 1) }
    private var mirrored: Bool { settings.layout != .vertical && settings.rightToLeft }
    private var parsedJumpPage: Int? {
        let trimmed = jumpText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let page = Int(trimmed), (1...count).contains(page) else { return nil }
        return page
    }

    var body: some View {
        ComicThumbnailScrubber(
            source: viewModel.source,
            currentPage: viewModel.lastVisible,
            progress: viewModel.visibleProgress,
            mirrored: mirrored,
            pageLabel: { page in pageLabel(for: page) },
            onSelectPage: { page in
                if page != viewModel.currentPageIndex {
                    viewModel.setPage(page)
                }
            },
            onTapJump: {
                jumpText = ""
                jumpInputPresented = true
            },
            onAdjust: { forward in
                _ = viewModel.turnPage(forward: forward)
            },
            previewPages: { viewModel.spread.pages(at: $0) }
        )
        .alert("跳转页码", isPresented: $jumpInputPresented) {
            TextField("页码（1–\(count)）", text: $jumpText)
                .keyboardType(.numberPad)
            Button("跳转") {
                if let page = parsedJumpPage {
                    viewModel.setPage(page - 1)
                }
            }
            .disabled(parsedJumpPage == nil)
            Button("取消", role: .cancel) {}
        } message: {
            Text("请输入目标页码（1–\(count)）")
        }
    }

    private func pageLabel(for page: Int) -> String {
        let layout = ComicSpread(
            count: viewModel.pageCount,
            double: viewModel.spread.double,
            coverAlone: viewModel.spread.coverAlone
        )
        let pages = layout.pages(at: page)
        guard let first = pages.first, let last = pages.last else { return "1 / \(count)" }
        let percent = count > 1 ? Int((Double(last) / Double(count - 1) * 100).rounded()) : 100
        let range = last == first ? "\(first + 1) / \(count)" : "\(first + 1)–\(last + 1) / \(count)"
        return "\(range) · \(percent)%"
    }
}

// MARK: - 单页 / 双页对开（支持缩放、横滑、RTL、热区）

private struct ComicPagedView: View {
    let viewModel: ComicReaderViewModel
    let settings: ComicReaderSettings
    @ObservedObject var settingsStore: ComicSettingsStore
    let size: CGSize
    let snapshotter: ComicCanvasSnapshotter
    let onToggleChrome: () -> Void
    let onHideChrome: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @EnvironmentObject private var highRefresh: HighRefreshManager
    @Environment(AppConfigStore.self) private var config
    private var globalPreferences: ComicExternalPreferences {
        ComicExternalPreferences(
            fit: MainActor.assumeIsolated { config[AppConfigKeys.comicFit] },
            doubleTapZoomEnabled: MainActor.assumeIsolated { config[AppConfigKeys.comicDoubleTapZoom] },
            doubleZoom: MainActor.assumeIsolated { config[AppConfigKeys.comicZoom] },
            autoDoublePage: MainActor.assumeIsolated { config[AppConfigKeys.comicAutoDouble] }
        )
    }
    private var autoDouble: Bool {
        MainActor.assumeIsolated { settingsStore.resolvedAutoDoublePage(using: globalPreferences) }
    }
    private var doubleTapZoom: Bool {
        MainActor.assumeIsolated { settingsStore.resolvedDoubleTapZoomEnabled(using: globalPreferences) }
    }
    private var doubleZoom: Double {
        MainActor.assumeIsolated { settingsStore.resolvedDoubleZoom(using: globalPreferences) }
    }
    private var fit: String {
        MainActor.assumeIsolated { settingsStore.resolvedFit(using: globalPreferences) }
    }
    private var edge: Double {
        MainActor.assumeIsolated { config[AppConfigKeys.readingEdge] }
    }

    private var isDouble: Bool {
        settings.layout == .doublePage || (autoDouble && size.width > size.height)
    }

    private var layout: ComicSpread {
        ComicSpread(count: viewModel.pageCount, double: isDouble, coverAlone: settings.coverAlone)
    }

    private var pagerConfig: ComicPagerConfig {
        ComicPagerConfig(
            layout: layout,
            rtl: settings.rightToLeft,
            fit: fit,
            doubleTapZoomEnabled: doubleTapZoom,
            doubleZoom: CGFloat(doubleZoom),
            renderOptions: settings.renderOptions,
            background: settings.resolvedBackground,
            pageTurnStyle: reduceMotion ? .none : settings.resolvedPageTurnStyle,
            edgeRatio: edge,
            tapZones: interaction.comicLayout,
            hapticsEnabled: config[AppConfigKeys.appHaptics],
            highRefreshEnabled: highRefresh.isEnabled
        )
    }

    var body: some View {
        Group {
            if viewModel.pageCount == 0 {
                Text("没有可显示的页面")
                    .foregroundStyle(.secondary)
            } else {
                ComicPagedRepresentable(
                    source: viewModel.source,
                    pageIndex: viewModel.currentPageIndex,
                    lastChangeAnimated: viewModel.lastChangeAnimated,
                    config: pagerConfig,
                    snapshotter: snapshotter,
                    highRefresh: highRefresh,
                    onPageChanged: { page in
                        if page != viewModel.currentPageIndex {
                            viewModel.setPage(page, animated: false)
                        }
                    },
                    onToggleChrome: onToggleChrome,
                    onHideChrome: onHideChrome
                )
            }
        }
        .frame(width: size.width, height: size.height)
        .onChange(of: layout, initial: true) { _, layout in
            viewModel.configure(layout)
        }
    }
}

// MARK: - 连续纵向滚动（条漫，UIKit 原生 UICollectionView + 双指/双击缩放）

private struct ComicVerticalView: View {
    let viewModel: ComicReaderViewModel
    let settings: ComicReaderSettings
    @ObservedObject var settingsStore: ComicSettingsStore
    let size: CGSize
    let snapshotter: ComicCanvasSnapshotter
    let onScrollActivity: (Bool) -> Void
    let onToggleChrome: () -> Void
    let onHideChrome: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppConfigStore.self) private var config
    private var globalPreferences: ComicExternalPreferences {
        ComicExternalPreferences(
            fit: MainActor.assumeIsolated { config[AppConfigKeys.comicFit] },
            doubleTapZoomEnabled: MainActor.assumeIsolated { config[AppConfigKeys.comicDoubleTapZoom] },
            doubleZoom: MainActor.assumeIsolated { config[AppConfigKeys.comicZoom] },
            autoDoublePage: MainActor.assumeIsolated { config[AppConfigKeys.comicAutoDouble] }
        )
    }
    private var doubleTapZoom: Bool {
        MainActor.assumeIsolated { settingsStore.resolvedDoubleTapZoomEnabled(using: globalPreferences) }
    }
    private var doubleZoom: Double {
        MainActor.assumeIsolated { settingsStore.resolvedDoubleZoom(using: globalPreferences) }
    }

    private var verticalConfig: ComicVerticalConfig {
        ComicVerticalConfig(
            pageCount: viewModel.pageCount,
            spacing: settings.verticalSpacingPoints,
            renderOptions: settings.renderOptions,
            background: settings.resolvedBackground,
            doubleTapZoomEnabled: doubleTapZoom,
            doubleZoom: CGFloat(doubleZoom)
        )
    }

    var body: some View {
        Group {
            if viewModel.pageCount == 0 {
                Text("没有可显示的页面")
                    .foregroundStyle(.secondary)
            } else {
                ComicVerticalRepresentable(
                    source: viewModel.source,
                    pageIndex: viewModel.currentPageIndex,
                    initialOffsetFraction: viewModel.currentPageOffsetFraction,
                    lastChangeAnimated: viewModel.lastChangeAnimated && !reduceMotion,
                    config: verticalConfig,
                    snapshotter: snapshotter,
                    onPageChanged: { page in
                        if page != viewModel.currentPageIndex {
                            viewModel.setPage(page, animated: false)
                        }
                    },
                    onOffsetChanged: { fraction in
                        viewModel.setOffsetFraction(fraction)
                    },
                    onBottomChanged: { reached in
                        viewModel.setBottom(reached)
                    },
                    onScrollActivity: onScrollActivity,
                    onToggleChrome: onToggleChrome,
                    onHideChrome: onHideChrome
                )
            }
        }
        .frame(width: size.width, height: size.height)
        .onAppear {
            viewModel.configure(ComicSpread(count: viewModel.pageCount, double: false, coverAlone: false))
        }
    }
}
