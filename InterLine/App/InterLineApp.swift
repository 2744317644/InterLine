import SwiftData
import SwiftUI
import UIKit
import InterLineCore

@main
struct InterLineApp: App {
    @UIApplicationDelegateAdaptor(AppOrientation.self) private var appDelegate
    private let dependencies: AppDependencies

    init() {
        dependencies = AppDependencies.makeProduction()
    }

    var body: some Scene {
        WindowGroup {
            RootTabView()
                .environmentObject(dependencies.settingsStore)
                .environmentObject(dependencies.comics)
                .environmentObject(dependencies.highRefresh)
                .environmentObject(dependencies.interaction)
                .environmentObject(dependencies.webdav)
                .environmentObject(dependencies.smb)
                .environmentObject(dependencies.cloud)
                .environment(dependencies.configStore)
        }
        .modelContainer(dependencies.modelContainer)
    }
}
