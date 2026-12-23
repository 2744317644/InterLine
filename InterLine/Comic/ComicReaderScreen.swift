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

    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @State private var presentedPage: Int
    @State private var zoomScale: CGFloat = 1
    @State private var baseZoom: CGFloat = 1
    @State private var panOffset: CGSize = .zero
    @State private var dragTranslation: CGSize = .zero
    @State private var slideOffset: CGFloat = 0
    @State private var pendingTarget: Int?
    @State private var pendingUpdateViewModel = false
    @State private var animationToken = UUID()
    @State private var dragAxisLocked: Bool?
    @State private var isMagnifying = false

    private let pageGap: CGFloat = 16
    private var pageCount: Int { viewModel.pageCount }
    @AppStorage("comic.autoDouble") private var autoDouble = false
    @AppStorage("comic.zoom") private var doubleZoom = 2.0
    @AppStorage("comic.fit") private var fit = "完整显示"
    @AppStorage("reading.edge") private var edge = 0.3

    init(
        viewModel: ComicReaderViewModel,
        settings: ComicReaderSettings,
        size: CGSize,
        onToggleChrome: @escaping () -> Void,
        onHideChrome: @escaping () -> Void
    ) {
        _viewModel = ObservedObject(wrappedValue: viewModel)
        self.settings = settings
        self.size = size
        self.onToggleChrome = onToggleChrome
        self.onHideChrome = onHideChrome
        _presentedPage = State(initialValue: viewModel.currentPageIndex)
    }

    private var isDouble: Bool { settings.layout == .doublePage || (autoDouble && size.width > size.height) }
    private var rtl: Bool { settings.rightToLeft }
    private var canZoom: Bool { !isDouble }
    private var stride: CGFloat { max(size.width, 1) + pageGap }
    private var layout: ComicSpread {
        ComicSpread(count: pageCount, double: isDouble, coverAlone: settings.coverAlone)
    }
    private var centerAnchor: Int {
        layout.pages(at: presentedPage).first ?? 0
    }
    private var prevAnchor: Int? {
        let target = layout.target(from: centerAnchor, forward: false)
        return target == centerAnchor ? nil : target
    }
    private var nextAnchor: Int? {
        let target = layout.target(from: centerAnchor, forward: true)
        return target == centerAnchor ? nil : target
    }
    private var leftAnchor: Int? { rtl ? nextAnchor : prevAnchor }
    private var rightAnchor: Int? { rtl ? prevAnchor : nextAnchor }

    private struct SpreadSlot: Identifiable {
        let anchor: Int
        let step: CGFloat
        var id: Int { anchor }
    }

    private var visibleSlots: [SpreadSlot] {
        var slots: [SpreadSlot] = []
        if let leftAnchor { slots.append(SpreadSlot(anchor: leftAnchor, step: -1)) }
        slots.append(SpreadSlot(anchor: centerAnchor, step: 0))
        if let rightAnchor { slots.append(SpreadSlot(anchor: rightAnchor, step: 1)) }
        return slots
    }

    private var pansHorizontally: Bool {
        guard !isDouble, fit == "适高", zoomScale <= 1, pageCount > 0 else { return false }
        let raw = viewModel.source.pageSize(at: centerAnchor)
        return raw.height > 0 && raw.width * size.height > raw.height * size.width
    }

    private func drawingSize(for index: Int) -> CGSize {
        let safeWidth = max(size.width, 1)
        let safeHeight = max(size.height, 1)
        let raw = viewModel.source.pageSize(at: index)
        let aspect = raw.width > 0 && raw.height > 0 ? raw.width / raw.height : safeWidth / safeHeight
        if fit == "适宽" {
            return CGSize(width: safeWidth, height: max(safeHeight, safeWidth / aspect))
        }
        if fit == "适高" {
            return CGSize(width: max(safeWidth, safeHeight * aspect), height: safeHeight)
        }
        return CGSize(width: safeWidth, height: safeHeight)
    }

    var body: some View {
        Group {
            if pageCount == 0 {
                Text("没有可显示的页面")
                    .foregroundStyle(.secondary)
            } else {
                pagedContent
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .clipped()
        .simultaneousGesture(dragGesture)
        .simultaneousGesture(magnifyGesture)
        .simultaneousGesture(tapGesture)
        .onChange(of: layout, initial: true) { _, layout in
            viewModel.configure(layout)
            snapToCurrentPage()
            prefetchNeighbors()
        }
        .onChange(of: viewModel.currentPageIndex) { _, newPage in
            resetZoom()
            syncPresentedPage(to: newPage)
            prefetchNeighbors()
        }
        .onChange(of: isDouble) { _, _ in
            resetZoom()
            snapToCurrentPage()
            prefetchNeighbors()
        }
        .onChange(of: fit) { _, _ in resetZoom() }
        .onChange(of: settings.rightToLeft) { _, _ in
            resetZoom()
            snapToCurrentPage()
        }
        .onChange(of: settings.renderOptions) { _, _ in
            prefetchNeighbors()
        }
    }

    /// 与当前页面实际绘制尺寸一致的目标像素尺寸，保证预取命中同一缓存键。
    private func targetSize(for index: Int) -> CGSize {
        let scale = displayScale
        if isDouble {
            return CGSize(width: max(1, size.width / 2) * scale, height: max(1, size.height) * scale)
        }
        let drawing = drawingSize(for: index)
        return CGSize(width: max(1, drawing.width) * scale, height: max(1, drawing.height) * scale)
    }

    private var pagedContent: some View {
        ZStack {
            ForEach(visibleSlots) { slot in
                spreadView(anchor: slot.anchor, isCurrent: slot.anchor == centerAnchor)
                    .frame(width: size.width, height: size.height)
                    .clipped()
                    .offset(x: slot.step * stride + slideOffset)
            }
        }
        .frame(width: size.width, height: size.height)
    }

    @ViewBuilder
    private func spreadView(anchor: Int, isCurrent: Bool) -> some View {
        let options = settings.renderOptions
        let darkBackground = settings.resolvedBackground.isDark
        if isDouble {
            let spreadPages = layout.pages(at: anchor)
            HStack(spacing: 2) {
                ForEach(spreadPages, id: \.self) { index in
                    ComicPageImageView(
                        source: viewModel.source,
                        index: index,
                        targetSize: targetSize(for: index),
                        options: options,
                        isDarkBackground: darkBackground
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .id(index)
                }
            }
            .environment(\.layoutDirection, rtl ? .rightToLeft : .leftToRight)
            .frame(width: size.width, height: size.height)
        } else {
            let drawing = drawingSize(for: anchor)
            ScrollView(fit == "适宽" ? .vertical : .horizontal, showsIndicators: false) {
                ComicPageImageView(
                    source: viewModel.source,
                    index: anchor,
                    targetSize: targetSize(for: anchor),
                    options: options,
                    isDarkBackground: darkBackground
                )
                .frame(width: drawing.width, height: drawing.height)
                .frame(minWidth: size.width, minHeight: size.height)
            }
            .scrollDisabled(!isCurrent || fit == "完整显示" || zoomScale > 1)
            .frame(width: size.width, height: size.height)
            .scaleEffect(isCurrent ? zoomScale : 1)
            .offset(
                x: isCurrent && zoomScale > 1 ? panOffset.width + dragTranslation.width : 0,
                y: isCurrent && zoomScale > 1 ? panOffset.height + dragTranslation.height : 0
            )
        }
    }

    // MARK: 手势

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                if isMagnifying { return }
                if hypot(value.translation.width, value.translation.height) > 10 {
                    onHideChrome()
                }
                if pansHorizontally { return }
                if canZoom && zoomScale > 1 {
                    dragTranslation = value.translation
                    return
                }
                if dragAxisLocked == nil {
                    dragAxisLocked = abs(value.translation.width) >= abs(value.translation.height)
                }
                if dragAxisLocked == true {
                    flushPendingSlideIfNeeded()
                    let raw = value.translation.width
                    let hasNeighbor = (raw > 0 && leftAnchor != nil) || (raw < 0 && rightAnchor != nil)
                    slideOffset = hasNeighbor ? raw : raw * 0.28
                }
            }
            .onEnded { value in
                if isMagnifying {
                    dragTranslation = .zero
                    dragAxisLocked = nil
                    return
                }
                if pansHorizontally { return }
                let translation = value.translation
                let lockedHorizontal = dragAxisLocked == true
                dragAxisLocked = nil
                if canZoom && zoomScale > 1 {
                    panOffset.width += translation.width
                    panOffset.height += translation.height
                    clampPan()
                    dragTranslation = .zero
                    return
                }
                guard lockedHorizontal else {
                    if slideOffset != 0 {
                        withAnimation(.snappy(duration: 0.24, extraBounce: 0)) {
                            slideOffset = 0
                        }
                    }
                    return
                }
                let threshold = min(size.width * 0.22, 72)
                let predicted = value.predictedEndTranslation.width
                let shouldCommit = (abs(translation.width) > threshold || abs(predicted) > size.width * 0.4)
                    && abs(translation.width) > abs(translation.height) * 0.6
                if shouldCommit, translation.width > 0, let target = leftAnchor {
                    commitSlide(to: target, targetOffset: stride, updateViewModel: true)
                } else if shouldCommit, translation.width < 0, let target = rightAnchor {
                    commitSlide(to: target, targetOffset: -stride, updateViewModel: true)
                } else {
                    withAnimation(.snappy(duration: 0.24, extraBounce: 0)) {
                        slideOffset = 0
                    }
                }
            }
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                guard canZoom else { return }
                isMagnifying = true
                dragTranslation = .zero
                let newScale = min(max(baseZoom * value.magnification, 1), 4)
                zoomScale = newScale
                if newScale <= 1.01 {
                    panOffset = .zero
                    dragTranslation = .zero
                }
            }
            .onEnded { _ in
                defer { isMagnifying = false }
                guard canZoom else { return }
                if zoomScale <= 1.01 {
                    zoomScale = 1
                    baseZoom = 1
                    panOffset = .zero
                } else {
                    baseZoom = zoomScale
                    clampPan()
                }
            }
    }

    private var tapGesture: some Gesture {
        SpatialTapGesture(count: 2)
            .onEnded { _ in
                guard canZoom else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    if zoomScale > 1 {
                        zoomScale = 1
                        baseZoom = 1
                        panOffset = .zero
                    } else {
                        zoomScale = CGFloat(doubleZoom)
                        baseZoom = zoomScale
                        panOffset = .zero
                    }
                }
            }
            .exclusively(before: SpatialTapGesture(count: 1).onEnded { value in
                handleTap(at: value.location)
            })
    }

    private func handleTap(at location: CGPoint) {
        if canZoom && zoomScale > 1 {
            onToggleChrome()
            return
        }
        let zones = interaction.comicLayout
        if zones.preset == .custom {
            switch zones.action(at: location, in: size) {
            case .previousPage:
                goPrev()
            case .nextPage:
                goNext()
            case .toggleMenu:
                onToggleChrome()
            case .none:
                break
            }
            return
        }
        let width = max(size.width, 1)
        let edgeWidth = width * CGFloat(min(max(edge, 0.15), 0.45))
        if location.x < edgeWidth {
            rtl ? goNext() : goPrev()
        } else if location.x > width - edgeWidth {
            rtl ? goPrev() : goNext()
        } else {
            onToggleChrome()
        }
    }

    // MARK: 翻页动画与预取

    private func goNext() {
        onHideChrome()
        flushPendingSlideIfNeeded()
        let target = layout.target(from: viewModel.currentPageIndex, forward: true)
        guard target != viewModel.currentPageIndex else { return }
        viewModel.setPage(target, animated: true)
    }

    private func goPrev() {
        onHideChrome()
        flushPendingSlideIfNeeded()
        let target = layout.target(from: viewModel.currentPageIndex, forward: false)
        guard target != viewModel.currentPageIndex else { return }
        viewModel.setPage(target, animated: true)
    }

    private func syncPresentedPage(to newPage: Int) {
        let normalized = layout.pages(at: newPage).first ?? newPage
        if pendingTarget != nil, pendingTarget != normalized {
            flushPendingSlideIfNeeded()
        }
        guard normalized != presentedPage else { return }
        let shouldAnimate = viewModel.lastChangeAnimated && settings.isPageTurnAnimated && !reduceMotion
        if shouldAnimate {
            if normalized == leftAnchor {
                animateSlide(to: normalized, targetOffset: stride, updateViewModel: false)
                return
            }
            if normalized == rightAnchor {
                animateSlide(to: normalized, targetOffset: -stride, updateViewModel: false)
                return
            }
        }
        finishSlide(target: normalized, updateViewModel: false)
    }

    private func commitSlide(to target: Int, targetOffset: CGFloat, updateViewModel: Bool) {
        if !settings.isPageTurnAnimated || reduceMotion {
            finishSlide(target: target, updateViewModel: updateViewModel)
        } else {
            animateSlide(to: target, targetOffset: targetOffset, updateViewModel: updateViewModel)
        }
    }

    private func animateSlide(to target: Int, targetOffset: CGFloat, updateViewModel: Bool) {
        let token = UUID()
        animationToken = token
        pendingTarget = target
        pendingUpdateViewModel = updateViewModel
        let distance = abs(targetOffset - slideOffset)
        let ratio = min(1, max(0.35, Double(distance / max(stride, 1))))
        let duration = 0.26 * ratio
        withAnimation(.easeOut(duration: duration), completionCriteria: .logicallyComplete) {
            slideOffset = targetOffset
        } completion: {
            guard animationToken == token else { return }
            finishSlide(target: target, updateViewModel: updateViewModel)
        }
    }

    private func finishSlide(target: Int, updateViewModel: Bool) {
        pendingTarget = nil
        pendingUpdateViewModel = false
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            presentedPage = target
            slideOffset = 0
            if updateViewModel, viewModel.currentPageIndex != target {
                viewModel.setPage(target, animated: false)
            }
        }
    }

    private func flushPendingSlideIfNeeded() {
        guard let target = pendingTarget else { return }
        let shouldUpdate = pendingUpdateViewModel
        animationToken = UUID()
        finishSlide(target: target, updateViewModel: shouldUpdate)
    }

    private func snapToCurrentPage() {
        animationToken = UUID()
        pendingTarget = nil
        pendingUpdateViewModel = false
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            presentedPage = layout.pages(at: viewModel.currentPageIndex).first ?? viewModel.currentPageIndex
            slideOffset = 0
        }
    }

    private func prefetchNeighbors() {
        guard pageCount > 0 else { return }
        let activeAnchor = layout.pages(at: viewModel.currentPageIndex).first ?? viewModel.currentPageIndex
        var indices = layout.pages(at: activeAnchor)
        let prev = layout.target(from: activeAnchor, forward: false)
        if prev != activeAnchor {
            indices.append(contentsOf: layout.pages(at: prev))
        }
        let next = layout.target(from: activeAnchor, forward: true)
        if next != activeAnchor {
            indices.append(contentsOf: layout.pages(at: next))
            let nextNext = layout.target(from: next, forward: true)
            if nextNext != next {
                indices.append(contentsOf: layout.pages(at: nextNext))
            }
        }
        let options = settings.renderOptions
        for index in Set(indices) where index >= 0 && index < pageCount {
            viewModel.source.prefetch(indices: [index], targetSize: targetSize(for: index), options: options)
        }
    }

    private func resetZoom() {
        zoomScale = 1
        baseZoom = 1
        panOffset = .zero
        dragTranslation = .zero
        isMagnifying = false
    }

    private func clampPan() {
        let drawing = drawingSize(for: centerAnchor)
        let maxX = max(0, (drawing.width * zoomScale - size.width) / 2)
        let maxY = max(0, (drawing.height * zoomScale - size.height) / 2)
        panOffset.width = min(max(panOffset.width, -maxX), maxX)
        panOffset.height = min(max(panOffset.height, -maxY), maxY)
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
