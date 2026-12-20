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
                    systemIsDark: colorScheme == .dark
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        .suppressHighRefreshLock()
    }
}

private struct ReaderContent: View {
    @ObservedObject var viewModel: ReaderViewModel
    @EnvironmentObject private var settingsStore: ReaderSettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme

    @State private var isTOCPresented = false
    @State private var isSettingsPresented = false
    @State private var clock = Date()
    @AppStorage("reader.statusBarMode") private var statusBarMode: ReaderStatusBarMode = .immersive
    @AppStorage("reading.volumeKeys") private var volumeKeys = false

    private var canvas: some View {
        ZStack {
            NavigatorContainer(navigator: viewModel.navigator)
                .ignoresSafeArea()

            ReaderHUD(viewModel: viewModel)
                .environment(\.colorScheme, controlsScheme)
                .opacity(viewModel.isChromeVisible ? 0 : 1)
                .animation(.easeInOut(duration: 0.2), value: viewModel.isChromeVisible)

            chrome.environment(\.colorScheme, controlsScheme)

            if volumeKeys {
                VolumeKeyControl(enabled: true) { forward in
                    Task { await viewModel.turnPage(forward: forward) }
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
        .sheet(isPresented: $isSettingsPresented) {
            ReadingSettingsPanel(title: "阅读设置") {
                ReaderSettingsForm(quick: true)
            }
            .preferredColorScheme(controlsScheme)
        }
        .sheet(item: $viewModel.footnote) { footnote in
            FootnotePopupView(footnote: footnote) {
                viewModel.go(to: footnote.link)
            }
        }
    }

    private var controlsScheme: ColorScheme {
        settingsStore.settings.isDarkAppearance(systemIsDark: colorScheme == .dark, at: clock) ? .dark : .light
    }

    private struct AutoTurnKey: Hashable {
        let interval: Double?
        let hidden: Bool
        let active: Bool
    }

    private var autoTurnKey: AutoTurnKey {
        AutoTurnKey(
            interval: settingsStore.settings.autoTurnInterval,
            hidden: !viewModel.isChromeVisible,
            active: scenePhase == .active
        )
    }

    @MainActor
    private func runAutoTurn() async {
        guard let interval = settingsStore.settings.autoTurnInterval,
              interval > 0,
              !viewModel.isChromeVisible,
              scenePhase == .active else { return }
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(max(2, interval))) } catch { return }
            guard !Task.isCancelled else { return }
            let moved = await viewModel.turnPage(forward: true)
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
            centerText: viewModel.chapterRemainingLabel,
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
                onContents: { isTOCPresented = true },
                onSettings: { isSettingsPresented = true }
            )
        }
        .sensoryFeedback(.impact(weight: .light), trigger: marked)
    }
}

private struct ReadingBar: View {
    @ObservedObject var viewModel: ReaderViewModel
    let onContents: () -> Void
    let onSettings: () -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @GestureState private var preview: Double?

    private var diameter: CGFloat { verticalSizeClass == .compact ? 46 : 56 }
    private var progress: Double { min(1, max(0, preview ?? viewModel.totalProgression)) }

    var body: some View {
        HStack(spacing: 0) {
            circle("目录与书签", icon: "list.bullet", action: onContents)
            sectionButton(-1)
                .padding(.leading, verticalSizeClass == .compact ? 8 : 12)
            scrubber
            sectionButton(1)
                .padding(.trailing, verticalSizeClass == .compact ? 8 : 12)
            circle("阅读设置", icon: "ellipsis", action: onSettings)
        }
        .padding(.horizontal, 4)
        .background {
            // 底部渐变遮住正文笔画，保持中间的进度条和数字清晰。
            Rectangle()
                .fill(.regularMaterial)
                .mask(LinearGradient(colors: [.clear, .black, .black], startPoint: .top, endPoint: .bottom))
                .padding(.horizontal, -600)
                .padding(.top, -42)
                .padding(.bottom, -54)
                .allowsHitTesting(false)
        }
    }

    private func circle(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 21, weight: .medium))
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .adaptiveGlass(in: Circle(), interactive: true)
        .accessibilityLabel(Text(label))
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
        let label = viewModel.progressLabel(preview: preview)
        return GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            ZStack {
                Capsule()
                    .fill(.primary.opacity(0.13))
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(.primary.opacity(0.55))
                            .frame(width: width * CGFloat(progress))
                    }
                    .clipShape(Capsule())
                    .frame(height: preview == nil ? 8 : 12)
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.7))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
                    .offset(y: 18)
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($preview) { gesture, value, _ in
                        value = Double(min(1, max(0, gesture.location.x / width)))
                    }
                    .onEnded { gesture in
                        viewModel.seek(toProgression: Double(min(1, max(0, gesture.location.x / width))))
                    }
            )
        }
        .frame(height: 52)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("阅读进度")
        .accessibilityValue(label)
        .accessibilityAdjustableAction { direction in
            let step = viewModel.positionCount > 0 ? 1.0 / Double(viewModel.positionCount) : 0.01
            switch direction {
            case .increment: viewModel.seek(toProgression: min(1, progress + step))
            case .decrement: viewModel.seek(toProgression: max(0, progress - step))
            @unknown default: break
            }
        }
    }
}
