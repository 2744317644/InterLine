import SwiftData
import SwiftUI
import UIKit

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
                .environmentObject(dependencies.cloud)
        }
        .modelContainer(dependencies.modelContainer)
    }
}
