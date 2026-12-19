import SwiftData
import SwiftUI

@main
struct InterLineApp: App {
    @StateObject private var settingsStore = ReaderSettingsStore()

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(settingsStore)
        }
        .modelContainer(for: [Book.self, ReadingRecord.self, BookFolder.self])
    }
}
