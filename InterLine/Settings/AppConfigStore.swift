import Foundation

/// 可直接落盘至 `UserDefaults` 的配置值协议：保证键不存在时严格回退默认值（避免 `bool(forKey:)` / `double(forKey:)` 返回 0/false 掩盖真实默认配置）。
protocol AppConfigStorable: Equatable, Sendable {
    static func read(from defaults: UserDefaults, forKey key: String) -> Self?
    func write(to defaults: UserDefaults, forKey key: String)
}

extension Bool: AppConfigStorable {
    static func read(from defaults: UserDefaults, forKey key: String) -> Bool? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.bool(forKey: key)
    }

    func write(to defaults: UserDefaults, forKey key: String) {
        defaults.set(self, forKey: key)
    }
}

extension Int: AppConfigStorable {
    static func read(from defaults: UserDefaults, forKey key: String) -> Int? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.integer(forKey: key)
    }

    func write(to defaults: UserDefaults, forKey key: String) {
        defaults.set(self, forKey: key)
    }
}

extension Double: AppConfigStorable {
    static func read(from defaults: UserDefaults, forKey key: String) -> Double? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.double(forKey: key)
    }

    func write(to defaults: UserDefaults, forKey key: String) {
        defaults.set(self, forKey: key)
    }
}

extension String: AppConfigStorable {
    static func read(from defaults: UserDefaults, forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    func write(to defaults: UserDefaults, forKey key: String) {
        defaults.set(self, forKey: key)
    }
}

/// 类型安全的应用配置键定义：收敛全工程散落的 `UserDefaults` / `@AppStorage` 字符串键与默认值，防止拼写漂移。
struct AppConfigKey<Value: AppConfigStorable>: Sendable {
    let rawKey: String
    let defaultValue: Value

    init(_ rawKey: String, default defaultValue: Value) {
        self.rawKey = rawKey
        self.defaultValue = defaultValue
    }
}

/// 全工程核心用户偏好键注册表（与既有 `@AppStorage` 原始字符串键 100% 一致，无缝兼容历史配置）。
enum AppConfigKeys {
    // 外观与系统交互
    static let appTheme = AppConfigKey<String>("app.theme", default: "auto")
    static let appTint = AppConfigKey<String>("app.tint", default: "默认")
    static let appHaptics = AppConfigKey<Bool>("app.haptics", default: true)
    static let highRefreshLock = AppConfigKey<Bool>(HighRefreshManager.defaultsKey, default: false)

    // 书架显示
    static let shelfStyle = AppConfigKey<String>("shelf.style", default: "标准")
    static let shelfLastReadCard = AppConfigKey<Bool>("shelf.lastReadCard", default: true)
    static let shelfRotateFolderCover = AppConfigKey<Bool>("shelf.rotateFolderCover", default: true)
    static let shelfShowFormatBadge = AppConfigKey<Bool>("shelf.showFormatBadge", default: true)
    static let shelfShowProgressBadge = AppConfigKey<Bool>("shelf.showProgressBadge", default: false)
    static let libraryDetailOnOpen = AppConfigKey<Bool>("library.detailOnOpen", default: true)

    // 阅读交互与环境
    static let readingEdge = AppConfigKey<Double>("reading.edge", default: 0.3)
    static let readingVolumeKeys = AppConfigKey<Bool>("reading.volumeKeys", default: false)
    static let readingAwake = AppConfigKey<Bool>("reading.awake", default: false)
    static let readingLockPortrait = AppConfigKey<Bool>("reading.lockPortrait", default: false)
    static let readingBrightness = AppConfigKey<Double>("reading.brightness", default: -1.0)

    // 沉浸 HUD
    static let hudShowProgress = AppConfigKey<Bool>("hud.showProgress", default: true)
    static let hudShowBattery = AppConfigKey<Bool>("hud.showBattery", default: true)
    static let hudShowTime = AppConfigKey<Bool>("hud.showTime", default: true)

    // 漫画分页与缩放
    static let comicAutoDouble = AppConfigKey<Bool>("comic.autoDouble", default: false)
    static let comicDoubleTapZoom = AppConfigKey<Bool>("comic.doubleTapZoom", default: false)
    static let comicZoom = AppConfigKey<Double>("comic.zoom", default: 2.0)
    static let comicFit = AppConfigKey<String>("comic.fit", default: "完整显示")

    // 阅读统计
    static let dailyGoalMinutes = AppConfigKey<Int>("stats.dailyGoalMinutes", default: 0)
}

/// 统一类型安全配置仓库：集中读写 `UserDefaults` 偏好，支持单测隔离注入自定义 `UserDefaults(suiteName:)`。
@MainActor
final class AppConfigStore {
    let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    subscript<Value: AppConfigStorable>(_ key: AppConfigKey<Value>) -> Value {
        get {
            Value.read(from: defaults, forKey: key.rawKey) ?? key.defaultValue
        }
        set {
            newValue.write(to: defaults, forKey: key.rawKey)
        }
    }

    func contains<Value: AppConfigStorable>(_ key: AppConfigKey<Value>) -> Bool {
        defaults.object(forKey: key.rawKey) != nil
    }

    func reset<Value: AppConfigStorable>(_ key: AppConfigKey<Value>) {
        defaults.removeObject(forKey: key.rawKey)
    }
}
