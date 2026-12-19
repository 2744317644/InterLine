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
                    settingsStore: settingsStore,
                    systemIsDark: colorScheme == .dark
                )
            } catch {
                errorMessage = error.localizedDescription
            }
        }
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
    @State private var seekValue: Double?

    var body: some View {
        ZStack {
            NavigatorContainer(navigator: viewModel.navigator)
                .ignoresSafeArea()

            chrome.environment(\.colorScheme, controlsScheme)
        }
        .statusBarHidden(!viewModel.isChromeVisible)
        .onChange(of: settingsStore.settings) { old, new in
            // CJK 注入开关变化：重建 navigator，保证当前章节、已预加载章节
            // 与后续新章节全部一致生效；其余设置热提交即可。
            if old.isCJKStyleEnabled != new.isCJKStyleEnabled {
                viewModel.rebuildNavigator()
            } else {
                viewModel.applyPreferences()
            }
        }
        .onChange(of: colorScheme) { _, scheme in
            viewModel.updateSystemAppearance(isDark: scheme == .dark)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                viewModel.scenePhaseChanged(isActive: true)
            } else {
                viewModel.scenePhaseChanged(isActive: false)
                viewModel.flushProgress()
            }
        }
        .onDisappear {
            viewModel.flushProgress()
        }
        .sheet(isPresented: $isTOCPresented) {
            TableOfContentsView(viewModel: viewModel)
        }
        .sheet(isPresented: $isSettingsPresented) {
            ReaderSettingsView()
        }
        .sheet(item: $viewModel.footnote) { footnote in
            FootnotePopupView(footnote: footnote) {
                viewModel.go(to: footnote.link)
            }
        }
    }

    private var controlsScheme: ColorScheme {
        switch settingsStore.settings.theme {
        case .auto: return colorScheme
        case .light, .sepia: return .light
        case .dark: return .dark
        }
    }

    private var chrome: some View {
        let book = viewModel.book.title
        let chapter = viewModel.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasChapter = !chapter.isEmpty && chapter != book
        let progress = seekValue ?? viewModel.totalProgression

        return ReaderControls(
            isVisible: viewModel.isChromeVisible,
            title: hasChapter ? chapter : book,
            subtitle: hasChapter ? book : nil,
            progress: progress.formatted(.percent.precision(.fractionLength(1))),
            maximumProgress: Double(1).formatted(.percent.precision(.fractionLength(1))),
            settingsIcon: "textformat.size",
            onBack: {
                viewModel.flushProgress()
                dismiss()
            },
            onSettings: { isSettingsPresented = true },
            onContents: { isTOCPresented = true }
        ) {
            Slider(
                value: Binding(
                    get: { seekValue ?? viewModel.totalProgression },
                    set: { seekValue = $0 }
                ),
                in: 0 ... 1,
                onEditingChanged: { editing in
                    if !editing, let value = seekValue {
                        viewModel.seek(toProgression: value)
                        seekValue = nil
                    }
                }
            )
        }
    }
}
