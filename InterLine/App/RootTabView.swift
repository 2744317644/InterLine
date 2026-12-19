import SwiftUI

/// 根 TabView：书架 / 统计 / 设置。
/// iOS 26+ 原生 TabView 自动呈现液态玻璃悬浮胶囊底栏；旧版本使用系统传统底栏。
struct RootTabView: View {
    @Binding var pendingImportURL: URL?

    var body: some View {
        TabView {
            LibraryView(pendingImportURL: $pendingImportURL)
                .tabItem { Label("书架", systemImage: "books.vertical.fill") }

            StatsView()
                .tabItem { Label("统计", systemImage: "chart.bar.fill") }

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
        }
    }
}
