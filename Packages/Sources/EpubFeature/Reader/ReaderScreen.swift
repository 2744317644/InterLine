import ReadiumShared
import SwiftData
import SwiftUI
import InterLineCore

/// 阅读入口：异步打开 EPUB，成功后展示 ReaderContent。
public struct ReaderScreen: View {
    public let book: Book
    public let sync: any ReadingSyncTriggering

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.exitReader) private var exitReader
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var settingsStore: ReaderSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @EnvironmentObject private var highRefresh: HighRefreshManager

    @State private var viewModel: ReaderViewModel?
    @State private var errorMessage: String?

    public var body: some View {
        Group {
            if let viewModel {
                ReaderContent(viewModel: viewModel, globalReaderSettings: settingsStore, sync: sync)
                    .environmentObject(viewModel.settingsStore)
                    .readingAwake()
            } else if let errorMessage {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("打开失败")
                        .font(.headline)
                    Text(errorMessage)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("返回书架") { closeReader() }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                ProgressView("打开中…")
            }
        }
        .task {
            guard viewModel == nil, errorMessage == nil else { return }
            do {
                let publication = try await ReadiumService.shared.open(
                    fileURL: BookStorage.fileURL(forHash: book.fileHash, fileFormat: book.fileFormat)
                )
                viewModel = try ReaderViewModel(
                    book: book,
                    publication: publication,
                    context: context,
                    settingsStore: ReaderSettingsStore(book: book, shared: settingsStore, context: context),
                    systemIsDark: colorScheme == .dark,
                    interaction: interaction,
                    highRefresh: highRefresh
                )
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
            if viewModel == nil {
                sync.endReading(book: book)
            }
        }
    }

    private func closeReader() {
        if let exitReader {
            exitReader()
        } else {
            dismiss()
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

private struct ReaderContent: View {
    @Bindable var viewModel: ReaderViewModel
    let globalReaderSettings: ReaderSettingsStore
    let sync: any ReadingSyncTriggering
    @EnvironmentObject private var settingsStore: ReaderSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @EnvironmentObject private var highRefresh: HighRefreshManager
    @Environment(\.dismiss) private var dismiss
    @Environment(\.exitReader) private var exitReader
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    @State private var isTOCPresented = false
    @State private var isSettingsPresented = false
    @State private var pendingDismissAfterSaveFailure = false
    @State private var clock = Date()
    @Environment(AppConfigStore.self) private var config
    private var statusBarMode: ReaderStatusBarMode {
        MainActor.assumeIsolated { config[AppConfigKeys.readerStatusBarMode] }
    }
    private var volumeKeys: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.readingVolumeKeys] }
    }
    private var isVolumeKeysEnabled: Bool {
        volumeKeys && scenePhase == .active
            && !isTOCPresented && !isSettingsPresented && viewModel.footnote == nil
    }
    private var edgeWidth: Double {
        MainActor.assumeIsolated { config[AppConfigKeys.readingEdge] }
    }
    private var hudShowProgress: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.hudShowProgress] }
    }
    private var hudShowBattery: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.hudShowBattery] }
    }
    private var hudShowTime: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.hudShowTime] }
    }

    private var hapticsEnabled: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.appHaptics] }
    }

    private var hasBottomHUD: Bool { hudShowProgress || hudShowBattery || hudShowTime }

    private var canvasColor: Color {
        if let background = viewModel.pageBackground {
            return Color(uiColor: background.uiColor)
        }
        return Color(uiColor: settingsStore.settings.effectiveCanvasUIColor(
            systemIsDark: colorScheme == .dark,
            screenBrightness: Double(UIScreen.main.brightness),
            at: clock
        ))
    }

    private var canvas: some View {
        ZStack {
            canvasColor
                .ignoresSafeArea()

            NavigatorContainer(navigator: viewModel.navigator) {
                viewModel.hideChrome()
            } onUserPan: { recognizer in
                viewModel.handleScrollChapterPan(recognizer)
            } onNavigatorInstalled: {
                viewModel.applyInteractionSettings()
            } onNavigatorDidAppear: {
                viewModel.curlPagerDidAppear()
            }
            .ignoresSafeArea()

            if let pull = viewModel.scrollChapterPull {
                ScrollChapterPullBanner(state: pull)
                    .environment(\.colorScheme, pageScheme)
                    .transition(.opacity)
            }

            ReaderHUD(viewModel: viewModel)
                .environment(\.colorScheme, pageScheme)
                .opacity(viewModel.isChromeVisible ? 0 : 1)
                .animation(.easeInOut(duration: 0.2), value: viewModel.isChromeVisible)

            // 沉浸阅读期间工具栏完全隐藏，保持 controlsScheme 稳定，避免跨特殊背景页时触发隐藏的 Liquid Glass 浅/深色重建掉帧。
            chrome.environment(\.colorScheme, viewModel.isChromeVisible ? pageScheme : controlsScheme)

            if volumeKeys {
                VolumeKeyControl(enabled: isVolumeKeysEnabled) { forward in
                    guard isVolumeKeysEnabled else { return }
                    Task { await viewModel.advance(forward: forward) }
                }
                .frame(width: 1, height: 1)
                .opacity(0.01)
                .allowsHitTesting(false)
            }
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onChange(of: proxy.size, initial: true) { _, size in
                        viewModel.viewportChanged(size)
                    }
            }
        }
        .statusBarHidden(statusBarMode.isHidden(chromeVisible: viewModel.isChromeVisible))
        .task { await viewModel.loadPositionCount() }
        .alert("书签", isPresented: Binding(
            get: { viewModel.bookmarkError != nil && !isTOCPresented },
            set: { if !$0 { viewModel.bookmarkError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(viewModel.bookmarkError ?? "")
        }
    }

    private var settingsObservation: some View {
        canvas
        .onChange(of: settingsStore.settings) { old, new in
            // CJK 注入 / 原始排版 / 导入字体变化：重建 navigator，保证当前章节、已预加载章节
            // 与后续新章节全部一致生效；其余设置热提交即可。
            if old.isCJKStyleEnabled != new.isCJKStyleEnabled
                || old.usePublisherStyles != new.usePublisherStyles
                || old.importedFont != new.importedFont
            {
                viewModel.rebuildNavigator()
            } else {
                viewModel.applyPreferences()
            }
        }
        .onChange(of: interaction.layout) { _, _ in
            viewModel.applyInteractionSettings()
        }
        .onChange(of: edgeWidth) { _, _ in
            viewModel.applyInteractionSettings()
        }
        .onChange(of: hasBottomHUD) { _, _ in
            viewModel.syncContentInsets()
        }
        .onChange(of: colorScheme) { _, scheme in
            viewModel.updateSystemAppearance(isDark: scheme == .dark)
        }
        .onChange(of: hapticsEnabled, initial: true) { _, enabled in
            viewModel.hapticsEnabled = enabled
            viewModel.curlPager?.hapticsEnabled = enabled
        }
        .onChange(of: highRefresh.isEnabled, initial: true) { _, enabled in
            viewModel.curlPager?.highRefreshEnabled = enabled
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in
            viewModel.updateAmbientBrightness()
        }
    }

    private var lifecycle: some View {
        settingsObservation
            .onChange(of: scenePhase, initial: true) { (oldPhase: ScenePhase, phase: ScenePhase) in
                viewModel.scenePhaseChanged(isActive: phase == ScenePhase.active, background: phase == ScenePhase.background)
                if oldPhase == .active && phase != .active {
                    sync.triggerAutoSyncOnBackground(
                        container: viewModel.context.container,
                        minimumInterval: 5,
                        now: Date()
                    )
                }
            }
            .onDisappear(perform: saveOnDisappear)
    }

    private func closeReader() {
        if let exitReader {
            exitReader()
        } else {
            dismiss()
        }
    }

    private func saveOnDisappear() {
        _ = viewModel.flushProgress()
        sync.endReading(book: viewModel.book)
        sync.triggerAutoSyncOnExit(container: viewModel.context.container)
    }

    private var saveAlert: some View {
        lifecycle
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
    }

    var body: some View {
        saveAlert
        .task(id: autoTurnKey) { await runAutoTurn() }
        .task { await runClock() }
        .sheet(isPresented: $isTOCPresented) {
            TableOfContentsView(viewModel: viewModel)
                .preferredColorScheme(controlsScheme)
        }
        .sheet(item: $viewModel.footnote) { footnote in
            // CR-408：关闭弹窗即回到打开脚注前的阅读位置，不再跳到注释本体而丢失返回位置。
            FootnotePopupView(
                footnote: footnote,
                publication: viewModel.publication,
                colorScheme: controlsScheme
            ) {}
            .preferredColorScheme(controlsScheme)
        }
        .sheet(isPresented: $isSettingsPresented) {
            ReaderSettingsFlow(previewTextProvider: {
                await viewModel.currentPagePreviewText()
            })
            .preferredColorScheme(controlsScheme)
        }
    }

    private var controlsScheme: ColorScheme {
        settingsStore.settings.isDarkAppearance(
            systemIsDark: colorScheme == .dark,
            screenBrightness: Double(UIScreen.main.brightness),
            at: clock
        ) ? .dark : .light
    }

    private var pageScheme: ColorScheme {
        if let background = viewModel.pageBackground {
            return background.isDark ? .dark : .light
        }
        return controlsScheme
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
            enabled: settingsStore.settings.isAutoTurnEnabled,
            seconds: settingsStore.settings.autoTurnSeconds,
            hidden: !viewModel.isChromeVisible,
            active: scenePhase == .active,
            blocked: isTOCPresented || isSettingsPresented || viewModel.footnote != nil
        )
    }

    @MainActor
    private func runAutoTurn() async {
        guard settingsStore.settings.isAutoTurnEnabled,
              !viewModel.isChromeVisible,
              scenePhase == .active,
              !isTOCPresented, !isSettingsPresented,
              viewModel.footnote == nil else { return }
        let interval = settingsStore.settings.autoTurnSeconds
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            guard !Task.isCancelled else { return }
            let moved = await viewModel.advance(forward: true)
            // 到书末后不再翻页，但保持任务存活：用户往回翻后下一轮继续自动翻页。
            if !moved { continue }
        }
    }

    @MainActor
    private func runClock() async {
        while !Task.isCancelled {
            clock = .now
            viewModel.refreshForTimeOfDay(clock)
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
    }

    private var chrome: some View {
        let marked = viewModel.visibleBookmark != nil

        return ReaderControls(
            isVisible: viewModel.isChromeVisible,
            onBack: {
                if viewModel.flushProgress() {
                    closeReader()
                } else {
                    pendingDismissAfterSaveFailure = true
                }
            },
            trailingLabel: marked ? "移除书签" : "添加书签",
            trailingIcon: marked ? "bookmark.fill" : "bookmark",
            trailingEnabled: viewModel.currentLocator != nil,
            onTrailing: viewModel.toggleBookmark
        ) {
            ReadingBar(
                viewModel: viewModel,
                onContents: { isTOCPresented = true },
                onSettings: { isSettingsPresented = true }
            )
        }
        .appSensoryFeedback(.impact(weight: .light), trigger: marked)
    }
}

private struct ReadingBar: View {
    let viewModel: ReaderViewModel
    let onContents: () -> Void
    let onSettings: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var isScrubbing = false
    @State private var dismissingAfterScrub = false

    private var progress: Double { min(1, max(0, viewModel.totalProgression)) }
    private var buttonDiameter: CGFloat { verticalSizeClass == .compact ? 46 : 56 }
    private var idleSideInset: CGFloat { buttonDiameter + 12 }
    private var hidesFlankingButtons: Bool { isScrubbing || dismissingAfterScrub }

    var body: some View {
        GlassToolbar {
            VStack(spacing: 8) {
                if viewModel.jumpBackLocator != nil && !hidesFlankingButtons {
                    Button {
                        viewModel.jumpBack()
                    } label: {
                        Label("返回原位置", systemImage: "arrow.uturn.backward")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 30)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .adaptiveGlass(in: Capsule(), interactive: true)
                    .transition(.opacity)
                }

                ZStack {
                    ReadingScrubber(
                        progress: progress,
                        label: viewModel.compactProgressLabel(),
                        chapterStarts: viewModel.chapterStarts,
                        accessibilityStep: viewModel.positionCount > 0 ? 1.0 / Double(viewModel.positionCount) : 0.01,
                        idleSideInset: idleSideInset,
                        keepExpanded: dismissingAfterScrub,
                        isScrubbing: $isScrubbing,
                        previewTitle: { viewModel.scrubPreviewChapterTitle($0) },
                        previewPosition: { viewModel.scrubPreviewPositionLabel($0) },
                        onSeek: { target in
                            dismissingAfterScrub = true
                            viewModel.seek(toProgression: target)
                            viewModel.hideChrome()
                        }
                    )

                    if !hidesFlankingButtons {
                        HStack(spacing: 0) {
                            ReadingCircleButton(label: "目录与书签", icon: "list.bullet", action: onContents)
                            Spacer(minLength: 0)
                            ReaderQuickMenu(
                                store: viewModel.settingsStore,
                                onOpenSettings: onSettings
                            )
                        }
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.85).combined(with: .opacity))
                    }
                }
                .frame(height: buttonDiameter)
                .animation(
                    reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.84),
                    value: hidesFlankingButtons
                )
            }
        }
        .onChange(of: viewModel.isChromeVisible) { _, visible in
            if visible, dismissingAfterScrub {
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    dismissingAfterScrub = false
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: viewModel.jumpBackLocator != nil)
    }
}

/// 下滑阅读模式触底/触顶继续拉动时的原生切章提示胶囊：
/// 随越界距离柔和浮现，达松手阈值时箭头翻转并触发轻触觉反馈。
private struct ScrollChapterPullBanner: View {
    let state: ScrollChapterPullState

    private var label: String {
        let action: String
        if state.forward {
            action = state.armed ? "松手进入下一章" : "上拉进入下一章"
        } else {
            action = state.armed ? "松手返回上一章" : "下拉返回上一章"
        }
        if let title = state.targetTitle, !title.isEmpty {
            return "\(action) · \(title)"
        }
        return action
    }

    var body: some View {
        VStack(spacing: 0) {
            if state.forward { Spacer(minLength: 0) }
            HStack(spacing: 6) {
                Image(systemName: state.forward ? "arrow.up" : "arrow.down")
                    .font(.caption.weight(.semibold))
                    .rotationEffect(.degrees(state.armed ? 180 : 0))
                    .animation(.spring(response: 0.24, dampingFraction: 0.78), value: state.armed)
                Text(label)
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .toolbarGlass(in: Capsule())
            .opacity(0.35 + 0.65 * state.progress)
            .scaleEffect(0.92 + 0.08 * state.progress)
            .offset(y: (state.forward ? -1 : 1) * CGFloat(state.progress * 6))
            .padding(.horizontal, 24)
            .padding(.top, state.forward ? 0 : 18)
            .padding(.bottom, state.forward ? 44 : 0)
            if !state.forward { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
