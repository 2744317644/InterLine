import SwiftData
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let mobiComic = UTType(importedAs: "com.interline.mobi")
}

enum RootTab: Hashable {
    case library, stats, settings
}

/// 根 TabView：书架 / 统计 / 设置。
/// iOS 26+ 原生 TabView 自动呈现液态玻璃悬浮胶囊底栏；旧版本使用系统传统底栏。
struct RootTabView: View {
    @Environment(\.modelContext) private var context
    @State private var selectedTab: RootTab = .library
    @StateObject private var shelf = ShelfModel()

    var body: some View {
        TabView(selection: $selectedTab) {
            ShelfView()
                .environmentObject(shelf)
                .tabItem { Label("书架", systemImage: "books.vertical.fill") }
                .tag(RootTab.library)

            StatsView()
                .tabItem { Label("统计", systemImage: "chart.bar.fill") }
                .tag(RootTab.stats)

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(RootTab.settings)
        }
        .onOpenURL { url in
            selectedTab = .library
            let section: ShelfSection = ["pdf", "mobi"].contains(url.pathExtension.lowercased()) ? .comics : .books
            shelf.section = section
            shelf.enqueue([url], in: section, context: context)
        }
    }
}
