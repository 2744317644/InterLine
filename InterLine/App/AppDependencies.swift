import Foundation
import SwiftData
import InterLineCore
import CurlEngine

/// 应用根级依赖装配容器：
/// 集中管理 SwiftData 版本化 `ModelContainer` 与全部跨页面共享的全局 Store，
/// 消除 `InterLineApp` 与 `RootTabView` 各自散落实例化带来的依赖不对称，并支持内存容器单测装配。
@MainActor
final class AppDependencies {
    let modelContainer: ModelContainer
    let configStore: AppConfigStore
    let settingsStore: ReaderSettingsStore
    let comics: ComicSettingsStore
    let highRefresh: HighRefreshManager
    let interaction: ReaderInteractionStore
    let webdav: WebDAVStore
    let cloud: CloudDriveStore

    init(
        modelContainer: ModelContainer,
        configStore: AppConfigStore? = nil,
        settingsStore: ReaderSettingsStore? = nil,
        comics: ComicSettingsStore? = nil,
        highRefresh: HighRefreshManager? = nil,
        interaction: ReaderInteractionStore? = nil,
        webdav: WebDAVStore? = nil,
        cloud: CloudDriveStore? = nil
    ) {
        self.modelContainer = modelContainer
        self.configStore = configStore ?? AppConfigStore()
        self.settingsStore = settingsStore ?? ReaderSettingsStore()
        self.comics = comics ?? ComicSettingsStore()
        self.highRefresh = highRefresh ?? HighRefreshManager()
        self.interaction = interaction ?? ReaderInteractionStore()
        self.webdav = webdav ?? WebDAVStore()
        self.cloud = cloud ?? CloudDriveStore()
    }

    static func makeProduction() -> AppDependencies {
        do {
            let container = try InterLineModelContainer.make()
            return AppDependencies(modelContainer: container)
        } catch {
            DiagnosticsLog.log(.lifecycle, "SwiftData container init failed: \(error)")
            fatalError("Failed to initialize SwiftData ModelContainer: \(error)")
        }
    }

    static func makeInMemory() throws -> AppDependencies {
        let container = try InterLineModelContainer.make(inMemory: true)
        return AppDependencies(modelContainer: container)
    }
}
