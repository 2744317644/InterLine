import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import InterLineCore
import RemoteSources
import ComicFeature

enum RootTab: Hashable {
    case library, stats, settings, search
}

/// 根 TabView：书架 / 统计 / 设置 / 搜索。
/// iOS 26+ 原生 TabView 自动呈现液态玻璃悬浮胶囊底栏，并将搜索页签分离为右下角圆形玻璃搜索钮。
struct RootTabView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var webdav: WebDAVStore
    @EnvironmentObject private var cloud: CloudDriveStore
    @Environment(AppConfigStore.self) private var config
    private var theme: String {
        MainActor.assumeIsolated { config[AppConfigKeys.appTheme] }
    }
    private var tint: String {
        MainActor.assumeIsolated { config[AppConfigKeys.appTint] }
    }
    private var hapticsEnabled: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.appHaptics] }
    }
    @State private var selectedTab: RootTab = .library
    @StateObject private var shelf = ShelfModel()
    @StateObject private var pendingDeletion = PendingDeletion()

    var body: some View {
        tabs
        .accessibilityHidden(shelf.progress != nil)
        .modifier(TabBarMinimizeModifier())
        .preferredColorScheme(theme == "auto" ? nil : (theme == "dark" ? .dark : .light))
        .tint(AppAppearance.color(tint))
        .environmentObject(shelf)
        .environmentObject(pendingDeletion)
        .onChange(of: scenePhase, initial: true) { _, phase in
            // 只有真正进入后台才提交待删除；`.inactive`（下拉通知中心、来电、切换器预览）
            // 不代表用户离开，不应提前提交删除或触发前台同步。
            switch phase {
            case .background:
                pendingDeletion.flush()
            case .active:
                webdav.triggerAutoSyncOnForeground(container: context.container)
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .overlay {
            if let progress = shelf.progress {
                // 导入期间挡住书架与标签栏，避免重复导入或中途切换造成的状态错乱。
                ZStack {
                    Color.black.opacity(0.32)
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .accessibilityHidden(true)

                    ImportProgressCard(progress: progress) {
                        shelf.cancelImport()
                    }
                    .accessibilityAddTraits(.isModal)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94)))
                }
            }
        }
        .animation(reduceMotion ? .easeInOut(duration: 0.16) : .smooth(duration: 0.24), value: shelf.progress != nil)
        .alert(
            shelf.importSummary?.title ?? "导入完成",
            isPresented: Binding(
                get: { shelf.importSummary != nil },
                set: { if !$0 { shelf.dismissSummary() } }
            ),
            presenting: shelf.importSummary
        ) { summary in
            if summary.failed > 0 {
                Button("查看失败明细") { shelf.presentReport() }
                Button("确定", role: .cancel) { shelf.dismissSummary() }
            } else {
                Button("确定", role: .cancel) { shelf.dismissSummary() }
            }
        } message: { summary in
            Text(summary.message)
        }
        .sensoryFeedback(trigger: shelf.importSummary?.id) { _, id in
            guard hapticsEnabled, id != nil, let summary = shelf.importSummary else { return nil }
            return summary.failed > 0 ? .warning : .success
        }
        .onAppear {
            LibraryChanges.collect(in: context.container)
            // CR-345：启动时后台回收孤儿/暂存缓存目录并执行容量 LRU（跳过仍在阅读的缓存）。
            let books = (try? context.fetch(FetchDescriptor<Book>())) ?? []
            let comicHashes = Set(books.filter { $0.contentKind == "comic" }.map(\.fileHash))
            let protected = comicHashes.union(ImageDirectoryComicPageSource.activeComicCacheDirectories)
            Task.detached(priority: .utility) {
                ComicCache.cleanupOrphans(validHashes: protected)
            }
        }
        .onOpenURL { url in
            selectedTab = .library
            let section: ShelfSection = ["pdf", "mobi"].contains(url.pathExtension.lowercased()) ? .comics : .books
            shelf.section = section
            shelf.enqueue([url], in: section, context: context)
        }
    }

    @ViewBuilder
    private var tabs: some View {
        if #available(iOS 18.0, *) {
            TabView(selection: $selectedTab) {
                Tab("书架", systemImage: "books.vertical.fill", value: RootTab.library) {
                    ShelfView()
                }
                Tab("统计", systemImage: "chart.bar.fill", value: RootTab.stats) {
                    StatsView()
                }
                Tab("设置", systemImage: "gearshape.fill", value: RootTab.settings) {
                    SettingsView()
                }
                Tab("搜索", systemImage: "magnifyingglass", value: RootTab.search, role: .search) {
                    LibrarySearchView()
                }
            }
        } else {
            TabView(selection: $selectedTab) {
                ShelfView()
                    .tabItem { Label("书架", systemImage: "books.vertical.fill") }
                    .tag(RootTab.library)

                StatsView()
                    .tabItem { Label("统计", systemImage: "chart.bar.fill") }
                    .tag(RootTab.stats)

                SettingsView()
                    .tabItem { Label("设置", systemImage: "gearshape.fill") }
                    .tag(RootTab.settings)

                LibrarySearchView()
                    .tabItem { Label("搜索", systemImage: "magnifyingglass") }
                    .tag(RootTab.search)
            }
        }
    }
}

/// 导入进度浮层卡片：保持标题与副标题稳定不闪烁，仅平滑推进计数、进度条与百分比。
private struct ImportProgressCard: View {
    let progress: ShelfModel.ImportProgress
    let onCancel: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 24, style: .continuous)
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("导入中")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)

                Text(progress.subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: progress.subtitle)
            }

            HStack(spacing: 6) {
                Image(systemName: "doc")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(progress.filename)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            VStack(spacing: 8) {
                ProgressView(value: progress.fraction, total: 1)
                    .progressViewStyle(.linear)
                    .tint(Color.accentColor)
                    .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: progress.fraction)

                HStack(spacing: 6) {
                    Button("取消导入", action: onCancel)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .disabled(progress.completed >= progress.total)
                    Spacer(minLength: 0)
                    if let speedText = progress.speedText {
                        Text(speedText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: speedText)
                        Text("·")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                    Text("\(progress.percent)%")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: progress.percent)
                }
            }
        }
        .padding(22)
        .frame(maxWidth: 320, alignment: .leading)
        .background {
            shape
                .fill(Color(.secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.16), radius: 22, y: 10)
        }
        .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
        .padding(.horizontal, 24)
        .accessibilityElement(children: .contain)
    }
}

/// iOS 26+ 悬浮标签栏在向下滚动时收起到左下角为当前标签圆钮，向上滚动或轻点恢复。
private struct TabBarMinimizeModifier: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
    }
}
