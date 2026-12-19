import SwiftData
import SwiftUI

@main
struct InterLineApp: App {
    @StateObject private var settingsStore = ReaderSettingsStore()
    @State private var pendingImportURL: URL?

    var body: some Scene {
        WindowGroup {
            RootTabView(pendingImportURL: $pendingImportURL)
                .environmentObject(settingsStore)
                // “用其他应用打开”：系统把 .epub 文件交给本 App 时回调。
                .onOpenURL { url in
                    pendingImportURL = url
                }
        }
        .modelContainer(for: [Book.self, ReadingRecord.self, BookFolder.self])
    }
}
