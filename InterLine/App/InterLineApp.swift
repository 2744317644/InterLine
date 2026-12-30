import SwiftData
import SwiftUI
import UIKit

@main
struct InterLineApp: App {
    @UIApplicationDelegateAdaptor(AppOrientation.self) private var appDelegate
    @StateObject private var settingsStore = ReaderSettingsStore()

    @StateObject private var comics = ComicSettingsStore()
    @StateObject private var highRefresh = HighRefreshManager()
    @StateObject private var interaction = ReaderInteractionStore()
    @StateObject private var webdav = WebDAVStore()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(settingsStore)
                .environmentObject(comics)
                .environmentObject(highRefresh)
                .environmentObject(interaction)
                .environmentObject(webdav)
        }
        .modelContainer(for: [Book.self, ReadingRecord.self, BookFolder.self])
    }
}
