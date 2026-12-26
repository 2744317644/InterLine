import SwiftData
import SwiftUI
import UIKit

/// 漫画阅读入口：按格式构建 ComicPageSource（PDF / MOBI / EPUB 图片包），失败展示原因。
struct ComicReaderScreen: View {
    let book: Book

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var sharedSettings: ComicSettingsStore

    @State private var viewModel: ComicReaderViewModel?
    @State private var bookSettings: ComicSettingsStore?
    @State private var errorMessage: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let viewModel, let bookSettings {
                ComicReaderContent(viewModel: viewModel)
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
                    Button("返回") { dismiss() }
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
                bookSettings = ComicSettingsStore(book: book, shared: sharedSettings)
                viewModel = ComicReaderViewModel(book: book, source: source, context: context)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .suppressHighRefreshLock()
        .readingBrightness()
        .readingOrientationLock()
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
}

private struct ComicReaderContent: View {
    @ObservedObject var viewModel: ComicReaderViewModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    @EnvironmentObject private var settingsStore: ComicSettingsStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var isSettingsPresented = false
    @State private var isBookmarksPresented = false
    @State private var isChromeVisible = true
    @State private var isVerticalSidebarOpen = false
    @State private var isScrolling = false
    @State private var showRecentProgressPill = false
    @State private var progressPillHideTask: Task<Void, Never>?
    @State private var jumpInputPresented = false
    @State private var jumpText = ""
    @State private var pendingDismissAfterSaveFailure = false
    @Namespace private var sheetTransition
    @AppStorage("reader.statusBarMode") private var statusBarMode: ReaderStatusBarMode = .immersive
    @AppStorage("reading.volumeKeys") private var volumeKeys = false

    private var settings: ComicReaderSettings { settingsStore.settings }
    private var isSidebarVisible: Bool { settings.layout == .vertical && isVerticalSidebarOpen }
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
        .preferredColorScheme(settings.resolvedBackground.isDark ? .dark : .light)
        .statusBarHidden(statusBarMode.isHidden(chromeVisible: isChromeVisible || isBookmarksPresented))
        .task(id: autoTurnKey) { await runAutoTurn() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            viewModel.sceneChanged(active: phase == .active)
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
                    dismiss()
                }
            }
            if pendingDismissAfterSaveFailure {
                Button("放弃保存并退出", role: .destructive) {
                    pendingDismissAfterSaveFailure = false
                    dismiss()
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
            _ = viewModel.flush()
        }
        .sheet(isPresented: $isSettingsPresented) {
            ComicSettingsFlow(settingsStore: settingsStore)
                .preferredColorScheme(settings.resolvedBackground.isDark ? .dark : .light)
                .adaptiveZoomSheetTransition(sourceID: "comicSettings", in: sheetTransition)
        }
    }

    private var gridZoomAnchor: UnitPoint {
        ComicBookmarksView.zoomAnchor(
            forPage: viewModel.currentPageIndex,
            rightToLeft: settings.rightToLeft
        )
    }

    private func setBookmarksPresented(_ presented: Bool) {
        withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : .spring(response: 0.38, dampingFraction: 0.86)) {
            isBookmarksPresented = presented
        }
    }

    private var canvas: some View {
        ZStack {
            settings.resolvedBackground.color.ignoresSafeArea()

            HStack(spacing: 0) {
                ZStack {
                    GeometryReader { geo in
                        pageContent(size: geo.size)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: isSidebarVisible ? 12 : (isBookmarksPresented ? 16 : 0), style: .continuous))
                    .ignoresSafeArea()

                    ComicReaderHUD(viewModel: viewModel)
                        .opacity(isChromeVisible || isSidebarVisible || isBookmarksPresented ? 0 : 1)
                        .animation(.easeInOut(duration: 0.2), value: isChromeVisible || isSidebarVisible || isBookmarksPresented)

                    chrome
                        .opacity(isBookmarksPresented ? 0 : 1)

                    floatingProgressPillOverlay
                        .opacity(isBookmarksPresented ? 0 : 1)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isSidebarVisible {
                    ComicVerticalFilmstripSidebar(
                        source: viewModel.source,
                        currentPage: viewModel.currentPageIndex,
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
            .scaleEffect(isBookmarksPresented && !reduceMotion ? 0.46 : 1.0, anchor: gridZoomAnchor)
            .opacity(isBookmarksPresented ? 0 : 1)
            .allowsHitTesting(!isBookmarksPresented)
            .animation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86), value: isSidebarVisible)

            if isBookmarksPresented {
                ComicBookmarksView(
                    viewModel: viewModel,
                    rightToLeft: settings.rightToLeft,
                    background: settings.resolvedBackground,
                    onSelectPage: { page in
                        if page != viewModel.currentPageIndex {
                            viewModel.setPage(page, animated: false)
                        }
                        setBookmarksPresented(false)
                    },
                    onClose: {
                        setBookmarksPresented(false)
                    }
                )
                .transition(
                    reduceMotion
                        ? .opacity
                        : .scale(scale: 1.42, anchor: gridZoomAnchor).combined(with: .opacity)
                )
                .zIndex(2)
            }

            if volumeKeys {
                VolumeKeyControl(enabled: scenePhase == .active && !isBookmarksPresented) { forward in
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
        let topOffset: CGFloat = isChromeVisible ? (verticalSizeClass == .compact ? 58 : 66) : 10
        return VStack(spacing: 0) {
            HStack {
                Spacer(minLength: 0)
                if showsProgressPill {
                    Button(action: handleProgressPillTap) {
                        HStack(spacing: 6) {
                            Text("\(viewModel.rangeLabel)/\(viewModel.pageCount) 页")
                                .font(.system(size: 14, weight: .semibold))
                                .monospacedDigit()
                            if settings.layout == .vertical {
                                Image(systemName: "sidebar.right")
                                    .font(.system(size: 14, weight: .medium))
                                    .symbolVariant(isSidebarVisible ? .fill : .none)
                            }
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .toolbarGlass(in: Capsule(), interactive: true)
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
        .animation(.easeInOut(duration: 0.2), value: isChromeVisible)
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
            progressPillHideTask?.cancel()
            showRecentProgressPill = true
        } else {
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
            if !viewModel.turnPage(forward: true) { return }
        }
    }

    @ViewBuilder
    private func pageContent(size: CGSize) -> some View {
        switch settings.layout {
        case .single, .doublePage:
            ComicPagedView(
                viewModel: viewModel,
                settings: settings,
                size: size,
                onToggleChrome: toggleChrome,
                onHideChrome: hideChrome
            )
        case .vertical:
            ComicVerticalView(
                viewModel: viewModel,
                settings: settings,
                size: size,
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
            sheetTransition: sheetTransition,
            marked: marked,
            onBack: {
                if viewModel.flush() {
                    dismiss()
                } else {
                    pendingDismissAfterSaveFailure = true
                }
            },
            onBookmarks: { setBookmarksPresented(true) },
            onToggleBookmark: viewModel.toggleBookmark,
            onSettings: { isSettingsPresented = true }
        )
        .appSensoryFeedback(.impact(weight: .light), trigger: marked)
    }
}

/// 漫画阅读器悬浮工具栏（对齐 Apple Books 固定版式布局）：
/// 顶部左「关闭 ×」+「目录/书签 ≡」双圆钮，右侧「更多 ... + 书签」组合胶囊；
/// 分页模式底部展示全宽横向缩略图胶片进度条，纵向滚动模式隐藏底栏改由右上进度胶囊展开右侧竖向胶卷。
private struct ComicChromeOverlay: View {
    let isVisible: Bool
    let showsBottomScrubber: Bool
    @ObservedObject var viewModel: ComicReaderViewModel
    @ObservedObject var settingsStore: ComicSettingsStore
    let sheetTransition: Namespace.ID
    let marked: Bool
    let onBack: () -> Void
    let onBookmarks: () -> Void
    let onToggleBookmark: () -> Void
    let onSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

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
        .padding(.vertical, verticalSizeClass == .compact ? 6 : 10)
        .animation(.easeInOut(duration: 0.2), value: isVisible)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                Button(action: onBack) {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 48, height: 48)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .toolbarGlass(in: Circle(), interactive: true)
                .accessibilityLabel("关闭")

                Button(action: onBookmarks) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 48, height: 48)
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
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.pageCount == 0)
                .accessibilityLabel(marked ? "移除书签" : "添加书签")
            }
            .padding(.horizontal, 6)
            .frame(height: 48)
            .toolbarGlass(in: Capsule(), interactive: true)
            .adaptiveMatchedTransitionSource(id: "comicSettings", in: sheetTransition)
        }
    }

    private func transition(from edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }
}

private struct ComicReaderHUD: View {
    @ObservedObject var viewModel: ComicReaderViewModel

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
    @ObservedObject var viewModel: ComicReaderViewModel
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
            currentPage: viewModel.currentPageIndex,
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
    @ObservedObject var viewModel: ComicReaderViewModel
    let settings: ComicReaderSettings
    let size: CGSize
    let onToggleChrome: () -> Void
    let onHideChrome: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @AppStorage("comic.autoDouble") private var autoDouble = false
    @AppStorage("comic.doubleTapZoom") private var doubleTapZoom = false
    @AppStorage("comic.zoom") private var doubleZoom = 2.0
    @AppStorage("comic.fit") private var fit = "完整显示"
    @AppStorage("reading.edge") private var edge = 0.3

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
            animatePageTurn: settings.isPageTurnAnimated && !reduceMotion,
            edgeRatio: edge,
            tapZones: interaction.comicLayout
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
    @ObservedObject var viewModel: ComicReaderViewModel
    let settings: ComicReaderSettings
    let size: CGSize
    let onScrollActivity: (Bool) -> Void
    let onToggleChrome: () -> Void
    let onHideChrome: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("comic.doubleTapZoom") private var doubleTapZoom = false
    @AppStorage("comic.zoom") private var doubleZoom = 2.0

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
                    lastChangeAnimated: viewModel.lastChangeAnimated && !reduceMotion,
                    config: verticalConfig,
                    onPageChanged: { page in
                        if page != viewModel.currentPageIndex {
                            viewModel.setPage(page, animated: false)
                        }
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
