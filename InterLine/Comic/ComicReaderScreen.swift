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
    @State private var isSettingsPresented = false
    @State private var isBookmarksPresented = false
    @State private var isChromeVisible = true
    @State private var pendingDismissAfterSaveFailure = false
    @AppStorage("reader.statusBarMode") private var statusBarMode: ReaderStatusBarMode = .immersive
    @AppStorage("reading.volumeKeys") private var volumeKeys = false

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        canvas
        .preferredColorScheme(settings.resolvedBackground.isDark ? .dark : .light)
        .statusBarHidden(statusBarMode.isHidden(chromeVisible: isChromeVisible))
        .task(id: autoTurnKey) { await runAutoTurn() }
        .onChange(of: scenePhase, initial: true) { _, phase in
            viewModel.sceneChanged(active: phase == .active)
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
        .onDisappear {
            _ = viewModel.flush()
        }
        .sheet(isPresented: $isBookmarksPresented) {
            ComicBookmarksView(viewModel: viewModel)
                .preferredColorScheme(settings.resolvedBackground.isDark ? .dark : .light)
        }
        .sheet(isPresented: $isSettingsPresented) {
            ComicSettingsFlow(settingsStore: settingsStore)
                .preferredColorScheme(settings.resolvedBackground.isDark ? .dark : .light)
        }
    }

    private var canvas: some View {
        ZStack {
            settings.resolvedBackground.color.ignoresSafeArea()

            GeometryReader { geo in
                pageContent(size: geo.size)
            }
            .ignoresSafeArea()

            ComicReaderHUD(viewModel: viewModel)
                .opacity(isChromeVisible ? 0 : 1)
                .animation(.easeInOut(duration: 0.2), value: isChromeVisible)

            chrome

            if volumeKeys {
                VolumeKeyControl(enabled: scenePhase == .active) { forward in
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
            blocked: isBookmarksPresented || isSettingsPresented
        )
    }

    @MainActor
    private func runAutoTurn() async {
        guard settings.isAutoTurnEnabled,
              !isChromeVisible,
              scenePhase == .active,
              !isBookmarksPresented, !isSettingsPresented else { return }
        let interval = settings.autoTurnSeconds
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            guard !Task.isCancelled else { return }
            guard !isChromeVisible, scenePhase == .active,
                  !isBookmarksPresented, !isSettingsPresented else { return }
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
                onToggleChrome: toggleChrome,
                onHideChrome: hideChrome
            )
        }
    }

    private func toggleChrome() {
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
            viewModel: viewModel,
            settingsStore: settingsStore,
            marked: marked,
            onBack: {
                if viewModel.flush() {
                    dismiss()
                } else {
                    pendingDismissAfterSaveFailure = true
                }
            },
            onBookmarks: { isBookmarksPresented = true },
            onToggleBookmark: viewModel.toggleBookmark,
            onSettings: { isSettingsPresented = true }
        )
        .appSensoryFeedback(.impact(weight: .light), trigger: marked)
    }
}

/// 漫画阅读器悬浮工具栏：顶部左返回圆钮 + 右分组胶囊（书签列表 / 收藏 / 菜单），底部全宽缩略图胶片进度条。
private struct ComicChromeOverlay: View {
    let isVisible: Bool
    @ObservedObject var viewModel: ComicReaderViewModel
    @ObservedObject var settingsStore: ComicSettingsStore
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

            if isVisible {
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
            Button(action: onBack) {
                Image(systemName: "chevron.backward")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 48, height: 48)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .toolbarGlass(in: Circle(), interactive: true)
            .accessibilityLabel("返回")

            Spacer(minLength: 0)

            HStack(spacing: 2) {
                Button(action: onBookmarks) {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看书签列表")

                Button(action: onToggleBookmark) {
                    Image(systemName: marked ? "bookmark.fill" : "bookmark")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 44, height: 48)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(viewModel.pageCount == 0)
                .accessibilityLabel(marked ? "移除书签" : "添加书签")

                ComicQuickMenu(
                    settingsStore: settingsStore,
                    compact: true,
                    onOpenSettings: onSettings
                )
            }
            .padding(.horizontal, 4)
            .frame(height: 48)
            .toolbarGlass(in: Capsule(), interactive: true)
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
                title: viewModel.book.title,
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
            }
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

// MARK: - 连续纵向滚动（条漫）

private struct ComicBottom: PreferenceKey {
    static let defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = min(value, nextValue()) }
}

private struct ComicVerticalView: View {
    @ObservedObject var viewModel: ComicReaderViewModel
    let settings: ComicReaderSettings
    let size: CGSize
    let onToggleChrome: () -> Void
    let onHideChrome: () -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var scrolledID: Int?

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(spacing: settings.verticalSpacingPoints) {
                ForEach(0 ..< max(viewModel.pageCount, 0), id: \.self) { index in
                    let aspect = pageAspect(index)
                    ComicPageImageView(
                        source: viewModel.source,
                        index: index,
                        targetSize: CGSize(width: size.width * displayScale, height: size.width * aspect * displayScale),
                        options: settings.renderOptions,
                        isDarkBackground: settings.resolvedBackground.isDark
                    )
                    .frame(width: size.width, height: size.width * aspect)
                    .background(settings.resolvedBackground.color)
                    .id(index)
                }
            }
            .scrollTargetLayout()
            .background {
                GeometryReader { proxy in
                    Color.clear.preference(key: ComicBottom.self, value: proxy.frame(in: .named("comicViewport")).maxY)
                }
            }
        }
        .background(settings.resolvedBackground.color)
        .coordinateSpace(name: "comicViewport")
        .onPreferenceChange(ComicBottom.self) { bottom in
            // 避免首帧视口尚未布局（size.height == 0 或 LazyVStack 高度未展开）时误判已触底。
            guard size.height > 1, bottom.isFinite, bottom > 0 else { return }
            guard viewModel.pageCount <= 1 || scrolledID != nil else { return }
            viewModel.setBottom(bottom <= size.height + 1)
        }
        .scrollPosition(id: $scrolledID, anchor: .top)
        .simultaneousGesture(
            DragGesture(minimumDistance: 12).onChanged { _ in
                onHideChrome()
            }
        )
        .simultaneousGesture(
            SpatialTapGesture().onEnded { _ in
                onToggleChrome()
            }
        )
        .onAppear {
            viewModel.configure(ComicSpread(count: viewModel.pageCount, double: false, coverAlone: false))
            let target = viewModel.currentPageIndex
            prefetchWindow(around: target)
            DispatchQueue.main.async {
                scrolledID = target
            }
        }
        .onChange(of: scrolledID) { _, newValue in
            if let newValue {
                viewModel.setPage(newValue)
                prefetchWindow(around: newValue)
            }
        }
        .onChange(of: viewModel.currentPageIndex) { _, newValue in
            if scrolledID != newValue {
                withAnimation(.easeInOut(duration: 0.2)) {
                    scrolledID = newValue
                }
            }
        }
        .onChange(of: settings.renderOptions) { _, _ in
            prefetchWindow(around: viewModel.currentPageIndex)
        }
    }

    private func pageAspect(_ index: Int) -> CGFloat {
        let pageSize = viewModel.source.pageSize(at: index)
        guard pageSize.width > 0, pageSize.height > 0 else { return 1.4 }
        return pageSize.height / pageSize.width
    }

    /// 纵向滚动时提前解码当前页附近若干页，避免快速滑动出现黑屏。
    private func prefetchWindow(around index: Int) {
        let count = viewModel.pageCount
        guard count > 0 else { return }
        let highQuality = settings.resolvedImageQuality == .high
        let lower = max(index - (highQuality ? 1 : 4), 0)
        let upper = min(index + (highQuality ? 2 : 6), count - 1)
        guard lower <= upper else { return }
        let options = settings.renderOptions
        for i in lower ... upper {
            let aspect = pageAspect(i)
            viewModel.source.prefetch(
                indices: [i],
                targetSize: CGSize(width: size.width * displayScale, height: size.width * aspect * displayScale),
                options: options
            )
        }
    }
}

// MARK: - 单页图片视图

private struct ComicPageImageView: View {
    let source: ComicPageSource
    let index: Int
    let targetSize: CGSize
    let options: ComicPageRenderOptions
    let isDarkBackground: Bool

    @State private var image: UIImage?
    @State private var failed = false

    init(
        source: ComicPageSource,
        index: Int,
        targetSize: CGSize,
        options: ComicPageRenderOptions,
        isDarkBackground: Bool
    ) {
        self.source = source
        self.index = index
        self.targetSize = targetSize
        self.options = options
        self.isDarkBackground = isDarkBackground
        _image = State(initialValue: source.cachedImage(at: index, targetSize: targetSize, options: options))
    }

    private var taskKey: String {
        "\(index)-\(Int(targetSize.width))x\(Int(targetSize.height))-\(options.quality.rawValue)-\(options.trimWhiteBorders ? 1 : 0)"
    }

    var body: some View {
        let displayed = image ?? source.cachedImage(at: index, targetSize: targetSize, options: options)
        Group {
            if let displayed {
                Image(uiImage: displayed)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fit)
            } else if failed {
                Image(systemName: "photo")
                    .font(.largeTitle)
                    .foregroundStyle(isDarkBackground ? Color.white.opacity(0.55) : Color.secondary)
            } else {
                ProgressView()
                    .tint(isDarkBackground ? .white : .gray)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: taskKey) {
            if let cached = source.cachedImage(at: index, targetSize: targetSize, options: options) {
                image = cached
                failed = false
                return
            }
            let width = targetSize.width
            let height = targetSize.height
            let loaded = await source.image(
                at: index,
                targetSize: CGSize(width: width, height: height),
                options: options
            )
            guard !Task.isCancelled else { return }
            if let loaded {
                image = loaded
                failed = false
            } else {
                failed = true
            }
        }
    }
}
