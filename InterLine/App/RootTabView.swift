import SwiftData
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let mobiComic = UTType(importedAs: "com.interline.mobi")
}

enum RootTab: Hashable {
    case library, stats, settings, search
}

/// 根 TabView：书架 / 统计 / 设置 / 搜索。
/// iOS 26+ 原生 TabView 自动呈现液态玻璃悬浮胶囊底栏，并将搜索页签分离为右下角圆形玻璃搜索钮。
struct RootTabView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("app.theme") private var theme = "auto"
    @AppStorage("app.tint") private var tint = "默认"
    @State private var selectedTab: RootTab = .library
    @StateObject private var shelf = ShelfModel()
    @StateObject private var cloud = CloudDriveStore()
    @StateObject private var pendingDeletion = PendingDeletion()

    var body: some View {
        tabs
        .modifier(TabBarMinimizeModifier())
        .preferredColorScheme(theme == "auto" ? nil : (theme == "dark" ? .dark : .light))
        .tint(AppAppearance.color(tint))
        .environmentObject(shelf)
        .environmentObject(cloud)
        .environmentObject(pendingDeletion)
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { pendingDeletion.flush() }
        }
        .overlay {
            if let progress = shelf.progress {
                // 导入期间挡住书架与标签栏，避免重复导入或中途切换造成的状态错乱。
                ZStack {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .accessibilityHidden(true)
                    VStack(spacing: 12) {
                        HStack {
                            ProgressView().controlSize(.small)
                            Text(progress.stage).font(.headline)
                            Spacer()
                            Text("第 \(progress.completed + 1) / \(progress.total) 本")
                                .monospacedDigit().foregroundStyle(.secondary)
                        }
                        ProgressView(value: Double(progress.completed), total: Double(progress.total))
                            .progressViewStyle(.linear)
                        Text(progress.filename).lineLimit(1).truncationMode(.middle)
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("取消导入") { shelf.cancelImport() }
                            .font(.subheadline)
                    }
                    .padding(22)
                    .frame(maxWidth: 320)
                    .adaptiveGlass(in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                    .padding()
                    .accessibilityElement(children: .contain)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: shelf.progress != nil)
        .onAppear { LibraryChanges.collect(in: context.container) }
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
