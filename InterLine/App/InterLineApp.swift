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
    @StateObject private var cloud = CloudDriveStore()

    private let modelContainer: ModelContainer

    init() {
        do {
            modelContainer = try InterLineModelContainer.make()
        } catch {
            DiagnosticsLog.log(.lifecycle, "SwiftData container init failed: \(error)")
            fatalError("Failed to initialize SwiftData ModelContainer: \(error)")
        }
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(settingsStore)
                .environmentObject(comics)
                .environmentObject(highRefresh)
                .environmentObject(interaction)
                .environmentObject(webdav)
                .environmentObject(cloud)
        }
        .modelContainer(modelContainer)
    }
}
