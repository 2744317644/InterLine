import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let mobiComic = UTType(importedAs: "com.interline.mobi")
}

enum RootTab: Hashable {
    case library, comics, stats, settings
}

/// 根 TabView：书架 / 漫画 / 统计 / 设置。
/// iOS 26+ 原生 TabView 自动呈现液态玻璃悬浮胶囊底栏；旧版本使用系统传统底栏。
struct RootTabView: View {
    @Binding var pendingImportURL: URL?

    @State private var selectedTab: RootTab = .library
    @State private var pendingBookURL: URL?
    @State private var pendingComicURL: URL?

    var body: some View {
        TabView(selection: $selectedTab) {
            LibraryView(pendingImportURL: $pendingBookURL)
                .tabItem { Label("书架", systemImage: "books.vertical.fill") }
                .tag(RootTab.library)

            ComicLibraryView(pendingImportURL: $pendingComicURL)
                .tabItem { Label("漫画", systemImage: "photo.stack.fill") }
                .tag(RootTab.comics)

            StatsView()
                .tabItem { Label("统计", systemImage: "chart.bar.fill") }
                .tag(RootTab.stats)

            SettingsView()
                .tabItem { Label("设置", systemImage: "gearshape.fill") }
                .tag(RootTab.settings)
        }
        // “用其他应用打开”：按扩展名分流到书架或漫画页签，两边导入互不相通。
        .onChange(of: pendingImportURL, initial: true) { _, url in
            guard let url else { return }
            let ext = url.pathExtension.lowercased()
            if ext == "pdf" || ext == "mobi" {
                pendingComicURL = url
                selectedTab = .comics
            } else {
                pendingBookURL = url
                selectedTab = .library
            }
            pendingImportURL = nil
        }
    }
}
