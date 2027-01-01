import Foundation
import SwiftData
import InterLineCore
import ComicFeature
import EpubFeature
import RemoteSources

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
        let settings = settingsStore ?? ReaderSettingsStore()
        let comicSettings = comics ?? ComicSettingsStore()
        let highRefreshStore = highRefresh ?? HighRefreshManager()
        let interactionStore = interaction ?? ReaderInteractionStore()
        let webdavStore = webdav ?? WebDAVStore()
        let config = configStore ?? AppConfigStore.shared
        self.modelContainer = modelContainer
        self.configStore = config
        self.settingsStore = settings
        self.comics = comicSettings
        self.highRefresh = highRefreshStore
        self.interaction = interactionStore
        self.webdav = webdavStore
        self.cloud = cloud ?? CloudDriveStore()
        webdavStore.reloadDefaults = {
            settings.reloadFromDefaults()
            comicSettings.reloadFromDefaults()
            interactionStore.reloadFromDefaults()
            highRefreshStore.reloadFromDefaults()
            config.reloadFromDefaults()
        }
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
