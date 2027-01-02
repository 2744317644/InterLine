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
    let smb: SMBStore
    let cloud: CloudDriveStore

    init(
        modelContainer: ModelContainer,
        configStore: AppConfigStore? = nil,
        settingsStore: ReaderSettingsStore? = nil,
        comics: ComicSettingsStore? = nil,
        highRefresh: HighRefreshManager? = nil,
        interaction: ReaderInteractionStore? = nil,
        webdav: WebDAVStore? = nil,
        smb: SMBStore? = nil,
        cloud: CloudDriveStore? = nil
    ) {
        let settings = settingsStore ?? ReaderSettingsStore()
        let comicSettings = comics ?? ComicSettingsStore()
        let highRefreshStore = highRefresh ?? HighRefreshManager()
        let interactionStore = interaction ?? ReaderInteractionStore()
        let config = configStore ?? AppConfigStore()
        let reloadAll = Self.makeReloadDefaults(
            settings: settings,
            comics: comicSettings,
            interaction: interactionStore,
            highRefresh: highRefreshStore,
            config: config
        )
        let webdavStore = webdav ?? WebDAVStore(reloadDefaults: reloadAll)
        self.modelContainer = modelContainer
        self.configStore = config
        self.settingsStore = settings
        self.comics = comicSettings
        self.highRefresh = highRefreshStore
        self.interaction = interactionStore
        self.webdav = webdavStore
        self.smb = smb ?? SMBStore()
        self.cloud = cloud ?? CloudDriveStore()
        // CR-416：清理异常退出的陈年备份/导出临时目录。
        LibraryBackup.cleanupStaleExports()
        // CR-409：启动时统一幂等注册已导入字体，不再散落在各 View body。
        ImportedFont.registerAllInstalled()
    }

    /// 远端同步或整库备份写回 `UserDefaults` 后统一重载全部配置持有者的唯一闭包工厂：
    /// 覆盖 `ReaderSettingsStore`、`ComicSettingsStore`、`ReaderInteractionStore`（含漫画点击热区）、`HighRefreshManager` 与 `AppConfigStore`。
    static func makeReloadDefaults(
        settings: ReaderSettingsStore,
        comics: ComicSettingsStore,
        interaction: ReaderInteractionStore,
        highRefresh: HighRefreshManager,
        config: AppConfigStore
    ) -> @MainActor () -> Void {
        {
            settings.reloadFromDefaults()
            comics.reloadFromDefaults()
            interaction.reloadFromDefaults()
            highRefresh.reloadFromDefaults()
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
