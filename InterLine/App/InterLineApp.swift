import SwiftData
import SwiftUI
import UIKit

@main
struct InterLineApp: App {
    @UIApplicationDelegateAdaptor(AppOrientation.self) private var appDelegate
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
