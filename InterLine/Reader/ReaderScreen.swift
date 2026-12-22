import ReadiumShared
import SwiftData
import SwiftUI

/// 阅读入口：异步打开 EPUB，成功后展示 ReaderContent。
struct ReaderScreen: View {
    let book: Book

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @EnvironmentObject private var settingsStore: ReaderSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore

    @State private var viewModel: ReaderViewModel?
    @State private var errorMessage: String?

    var body: some View {
        Group {
            if let viewModel {
                ReaderContent(viewModel: viewModel)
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
                    Button("返回书架") { dismiss() }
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
                    settingsStore: ReaderSettingsStore(book: book, shared: settingsStore),
                    systemIsDark: colorScheme == .dark,
                    interaction: interaction
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .suppressHighRefreshLock()
        .readingBrightness()
        .readingOrientationLock()
    }
}

private struct ReaderContent: View {
    @ObservedObject var viewModel: ReaderViewModel
    @EnvironmentObject private var settingsStore: ReaderSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    @State private var isTOCPresented = false
    @State private var isMenuPresented = false
    @State private var isSettingsPresented = false
    @State private var pendingSettings = false
    @State private var clock = Date()
    @AppStorage("reader.statusBarMode") private var statusBarMode: ReaderStatusBarMode = .immersive
    @AppStorage("reading.volumeKeys") private var volumeKeys = false
    @AppStorage("reading.edge") private var edgeWidth = 0.3

    private var canvas: some View {
        ZStack {
            NavigatorContainer(navigator: viewModel.navigator) {
                viewModel.hideChrome()
            }
            .ignoresSafeArea()

            ReaderHUD(viewModel: viewModel)
                .environment(\.colorScheme, pageScheme)
                .opacity(viewModel.isChromeVisible ? 0 : 1)
                .animation(.easeInOut(duration: 0.2), value: viewModel.isChromeVisible)

            chrome.environment(\.colorScheme, pageScheme)

            if volumeKeys {
                VolumeKeyControl(enabled: true) { forward in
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
            // CJK 注入开关变化：重建 navigator，保证当前章节、已预加载章节
            // 与后续新章节全部一致生效；其余设置热提交即可。
            if old.isCJKStyleEnabled != new.isCJKStyleEnabled || old.importedFont != new.importedFont {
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
        .onChange(of: colorScheme) { _, scheme in
            viewModel.updateSystemAppearance(isDark: scheme == .dark)
        }
    }

    private var lifecycle: some View {
        settingsObservation
            .onChange(of: scenePhase, initial: true) { (_: ScenePhase, phase: ScenePhase) in
                viewModel.scenePhaseChanged(isActive: phase == ScenePhase.active, background: phase == ScenePhase.background)
            }
            .onDisappear(perform: saveOnDisappear)
    }

    private func saveOnDisappear() {
        _ = viewModel.flushProgress()
    }

    private var saveAlert: some View {
        lifecycle
        .alert("未能保存阅读进度和时长", isPresented: $viewModel.saveFailed) {
            Button("重试") { viewModel.persist() }
            Button("继续阅读", role: .cancel) {}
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
            FootnotePopupView(footnote: footnote) {
                viewModel.go(to: footnote.link)
            }
            .preferredColorScheme(controlsScheme)
        }
        .sheet(isPresented: $isSettingsPresented) {
            ReaderSettingsFlow()
                .preferredColorScheme(controlsScheme)
        }
    }

    private var controlsScheme: ColorScheme {
        settingsStore.settings.isDarkAppearance(systemIsDark: colorScheme == .dark, at: clock) ? .dark : .light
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
            blocked: isTOCPresented || isMenuPresented || isSettingsPresented || viewModel.footnote != nil
        )
    }

    @MainActor
    private func runAutoTurn() async {
        guard settingsStore.settings.isAutoTurnEnabled,
              !viewModel.isChromeVisible,
              scenePhase == .active,
              !isTOCPresented, !isMenuPresented, !isSettingsPresented,
              viewModel.footnote == nil else { return }
        let interval = settingsStore.settings.autoTurnSeconds
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            guard !Task.isCancelled else { return }
            let moved = await viewModel.advance(forward: true)
            if !moved { return }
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
                if viewModel.flushProgress() { dismiss() }
            },
            trailingLabel: marked ? "移除书签" : "添加书签",
            trailingIcon: marked ? "bookmark.fill" : "bookmark",
            trailingEnabled: viewModel.currentLocator != nil,
            onTrailing: viewModel.toggleBookmark
        ) {
            ReadingBar(
                viewModel: viewModel,
                controlsScheme: controlsScheme,
                onContents: { isTOCPresented = true },
                isMenuPresented: $isMenuPresented,
                isSettingsPresented: $isSettingsPresented,
                pendingSettings: $pendingSettings
            )
        }
        .sensoryFeedback(.impact(weight: .light), trigger: marked)
    }
}

private struct ReadingBar: View {
    @ObservedObject var viewModel: ReaderViewModel
    let controlsScheme: ColorScheme
    let onContents: () -> Void
    @Binding var isMenuPresented: Bool
    @Binding var isSettingsPresented: Bool
    @Binding var pendingSettings: Bool

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var jumpInputPresented = false
    @State private var jumpText = ""

    private var progress: Double { min(1, max(0, viewModel.totalProgression)) }
    @State private var inputUnit = ReaderProgressUnit.position
    private var inputPrompt: String {
        switch inputUnit {
        case .position: return "位置（1–\(viewModel.positionCount)）"
        case .chapterPage: return "本章页码（1–\(viewModel.pagination?.count ?? 0)）"
        case .percent: return "百分比（0–100）"
        }
    }

    private var inputValue: Double? {
        let text = jumpText.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(text), value.isFinite else { return nil }
        if inputUnit == .percent { return (0...100).contains(value) ? value : nil }
        let limit = inputUnit == .position ? viewModel.positionCount : viewModel.pagination?.count ?? 0
        return value >= 1 && value <= Double(limit) && value.rounded() == value ? value : nil
    }

    var body: some View {
        VStack(spacing: 2) {
            if viewModel.jumpBackLocator != nil {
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
            scrubber
            HStack(spacing: 0) {
                ReadingCircleButton(label: "目录与书签", icon: "list.bullet", action: onContents)
                sectionButton(-1)
                    .padding(.leading, verticalSizeClass == .compact ? 4 : 8)
                Spacer(minLength: 0)
                positionButton
                Spacer(minLength: 0)
                sectionButton(1)
                    .padding(.trailing, verticalSizeClass == .compact ? 4 : 8)
                ReadingCircleButton(label: "阅读设置", icon: "ellipsis") {
                    isMenuPresented = true
                }
                .popover(isPresented: $isMenuPresented, attachmentAnchor: .rect(.bounds), arrowEdge: .bottom) {
                    ReaderQuickMenu {
                        pendingSettings = true
                        isMenuPresented = false
                    }
                    .environmentObject(viewModel.settingsStore)
                    .preferredColorScheme(controlsScheme)
                    .presentationCompactAdaptation(.popover)
                    .onDisappear {
                        if pendingSettings {
                            pendingSettings = false
                            Task { @MainActor in
                                isSettingsPresented = true
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .animation(.easeInOut(duration: 0.2), value: viewModel.jumpBackLocator != nil)
        .alert("跳转阅读位置", isPresented: $jumpInputPresented) {
            TextField(inputPrompt, text: $jumpText)
                .keyboardType(inputUnit == .percent ? .decimalPad : .numberPad)
            Button("跳转") { commitJumpInput() }.disabled(inputValue == nil)
            Button("取消", role: .cancel) {}
        } message: {
            Text("请输入\(inputPrompt)")
        }
    }

    private var positionButton: some View {
        Button {
            inputUnit = viewModel.progressUnit
            jumpText = ""
            jumpInputPresented = true
        } label: {
            Text(viewModel.progressLabel())
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .frame(minWidth: 64, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary.opacity(0.85))
        .accessibilityLabel("阅读进度：\(viewModel.progressLabel())")
        .accessibilityHint("点按输入目标位置")
    }

    private func commitJumpInput() {
        guard let value = inputValue else { return }
        if inputUnit == .percent {
            viewModel.seek(toProgression: value / 100)
        } else {
            viewModel.seek(number: Int(value), unit: inputUnit)
        }
    }

    private func sectionButton(_ offset: Int) -> some View {
        let link = viewModel.adjacentSection(offset)
        return Button {
            if let link { viewModel.go(to: link) }
        } label: {
            Image(systemName: offset < 0 ? "backward.end.fill" : "forward.end.fill")
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary.opacity(0.72))
        .disabled(link == nil)
        .accessibilityLabel(offset < 0 ? "上一章" : "下一章")
    }

    private var scrubber: some View {
        ReadingScrubber(
            progress: progress,
            label: viewModel.progressLabel(),
            accessibilityStep: viewModel.positionCount > 0 ? 1.0 / Double(viewModel.positionCount) : 0.01,
            previewLabel: { viewModel.scrubPreviewLabel($0) },
            onSeek: { viewModel.seek(toProgression: $0) },
            showsIdleLabel: false
        )
    }
}
