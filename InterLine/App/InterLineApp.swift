import SwiftData
import SwiftUI

@main
struct InterLineApp: App {
    @StateObject private var settingsStore = ReaderSettingsStore()

    @StateObject private var comics = ComicSettingsStore()
    @StateObject private var highRefresh = HighRefreshManager()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(settingsStore)
                .environmentObject(comics)
                .environmentObject(highRefresh)
        }
        .modelContainer(for: [Book.self, ReadingRecord.self, BookFolder.self])
    }
}
