import Foundation
import Observation
import SwiftUI

/// 可直接落盘至 `UserDefaults` 的配置值协议：保证键不存在时严格回退默认值（避免 `bool(forKey:)` / `double(forKey:)` 返回 0/false 掩盖真实默认配置）。
public protocol AppConfigStorable: Equatable, Sendable {
    static func read(from defaults: UserDefaults, forKey key: String) -> Self?
    func write(to defaults: UserDefaults, forKey key: String)
}

extension Bool: AppConfigStorable {
    public static func read(from defaults: UserDefaults, forKey key: String) -> Bool? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.bool(forKey: key)
    }

    public func write(to defaults: UserDefaults, forKey key: String) {
        defaults.set(self, forKey: key)
    }
}

extension Int: AppConfigStorable {
    public static func read(from defaults: UserDefaults, forKey key: String) -> Int? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.integer(forKey: key)
    }

    public func write(to defaults: UserDefaults, forKey key: String) {
        defaults.set(self, forKey: key)
    }
}

extension Double: AppConfigStorable {
    public static func read(from defaults: UserDefaults, forKey key: String) -> Double? {
        guard defaults.object(forKey: key) != nil else { return nil }
        return defaults.double(forKey: key)
    }

    public func write(to defaults: UserDefaults, forKey key: String) {
        defaults.set(self, forKey: key)
    }
}

extension String: AppConfigStorable {
    public static func read(from defaults: UserDefaults, forKey key: String) -> String? {
        defaults.string(forKey: key)
    }

    public func write(to defaults: UserDefaults, forKey key: String) {
        defaults.set(self, forKey: key)
    }
}

extension Data: AppConfigStorable {
    public static func read(from defaults: UserDefaults, forKey key: String) -> Data? {
        defaults.data(forKey: key)
    }

    public func write(to defaults: UserDefaults, forKey key: String) {
        defaults.set(self, forKey: key)
    }
}

/// `String` 原始值枚举（`HUDBatteryStyle` / `ReaderStatusBarMode` / `ShelfSort` 等）的统一读写实现，
/// 与 `@AppStorage` 对 `RawRepresentable` 的落盘格式完全一致（存 `rawValue`）。
public extension AppConfigStorable where Self: RawRepresentable, Self.RawValue == String {
    static func read(from defaults: UserDefaults, forKey key: String) -> Self? {
        defaults.string(forKey: key).flatMap(Self.init(rawValue:))
    }

    func write(to defaults: UserDefaults, forKey key: String) {
        defaults.set(rawValue, forKey: key)
    }
}

extension HUDBatteryStyle: AppConfigStorable {}
extension HUDProgressStyle: AppConfigStorable {}
extension ReaderStatusBarMode: AppConfigStorable {}
extension ShelfSort: AppConfigStorable {}
extension ShelfReadingFilter: AppConfigStorable {}

/// 类型安全的应用配置键定义：收敛全工程散落的 `UserDefaults` / `@AppStorage` 字符串键与默认值，防止拼写漂移。
public struct AppConfigKey<Value: AppConfigStorable>: Sendable {
    public let rawKey: String
    public let defaultValue: Value

    public init(_ rawKey: String, default defaultValue: Value) {
        self.rawKey = rawKey
        self.defaultValue = defaultValue
    }
}

/// 全工程核心用户偏好键注册表（与既有 `@AppStorage` 原始字符串键 100% 一致，无缝兼容历史配置）。
public enum AppConfigKeys {
    // 外观与系统交互
    public static let appTheme = AppConfigKey<String>("app.theme", default: "auto")
    public static let appTint = AppConfigKey<String>("app.tint", default: "默认")
    public static let appHaptics = AppConfigKey<Bool>("app.haptics", default: true)
    /// 与 `HighRefreshManager` 键不存在时默认开启（`isEnabled = true`）保持一致；运行期 UI 应读取 `HighRefreshManager.isEnabled`。
    public static let highRefreshLock = AppConfigKey<Bool>("display.highRefreshLock", default: true)

    // 书架显示
    public static let shelfStyle = AppConfigKey<String>("shelf.style", default: "标准")
    public static let shelfLastReadCard = AppConfigKey<Bool>("shelf.lastReadCard", default: true)
    public static let shelfRotateFolderCover = AppConfigKey<Bool>("shelf.rotateFolderCover", default: true)
    public static let shelfShowFormatBadge = AppConfigKey<Bool>("shelf.showFormatBadge", default: true)
    public static let shelfShowProgressBadge = AppConfigKey<Bool>("shelf.showProgressBadge", default: false)
    public static let libraryDetailOnOpen = AppConfigKey<Bool>("library.detailOnOpen", default: true)

    // 阅读交互与环境
    public static let readingEdge = AppConfigKey<Double>("reading.edge", default: 0.3)
    public static let readingVolumeKeys = AppConfigKey<Bool>("reading.volumeKeys", default: false)
    public static let readingAwake = AppConfigKey<Bool>("reading.awake", default: false)
    public static let readingLockPortrait = AppConfigKey<Bool>("reading.lockPortrait", default: false)
    public static let readingBrightness = AppConfigKey<Double>("reading.brightness", default: -1.0)

    // 沉浸 HUD
    public static let hudShowProgress = AppConfigKey<Bool>("hud.showProgress", default: true)
    public static let hudShowBattery = AppConfigKey<Bool>("hud.showBattery", default: true)
    public static let hudShowTime = AppConfigKey<Bool>("hud.showTime", default: true)

    // 漫画分页与缩放
    public static let comicAutoDouble = AppConfigKey<Bool>("comic.autoDouble", default: false)
    public static let comicDoubleTapZoom = AppConfigKey<Bool>("comic.doubleTapZoom", default: false)
    public static let comicZoom = AppConfigKey<Double>("comic.zoom", default: 2.0)
    public static let comicFit = AppConfigKey<String>("comic.fit", default: "完整显示")

    // 沉浸 HUD 细节与状态栏
    public static let hudBatteryStyle = AppConfigKey<HUDBatteryStyle>("hud.batteryStyle", default: .percent)
    public static let hudProgressStyle = AppConfigKey<HUDProgressStyle>("hud.progressStyle", default: .combined)
    public static let readerStatusBarMode = AppConfigKey<ReaderStatusBarMode>("reader.statusBarMode", default: .immersive)

    // 书架排序与筛选（视图状态，不进入整库备份）
    public static let shelfSort = AppConfigKey<ShelfSort>("shelf.sort", default: .title)
    public static let shelfFilter = AppConfigKey<ShelfReadingFilter>("shelf.filter", default: .all)
    public static let shelfLastSection = AppConfigKey<String>("shelf.lastSection", default: "book")

    // 阅读统计
    public static let dailyGoalMinutes = AppConfigKey<Int>("stats.dailyGoalMinutes", default: 0)

    // 阅读器快照与诊断（CR-502：收敛散落的字符串字面量）
    public static let readerSettingsV2 = AppConfigKey<Data>("reader.settings.v2", default: Data())
    public static let comicSettingsV1 = AppConfigKey<Data>("comic.settings.v1", default: Data())
    public static let curlLogEnabled = AppConfigKey<Bool>("reading.curl.log.enabled", default: false)

    /// 全部已注册偏好键（新增键必须同步加入本列表，整库备份覆盖测试会逐键校验）。
    public static let allRawKeys: [String] = [
        appTheme.rawKey, appTint.rawKey, appHaptics.rawKey, highRefreshLock.rawKey,
        shelfStyle.rawKey, shelfLastReadCard.rawKey, shelfRotateFolderCover.rawKey,
        shelfShowFormatBadge.rawKey, shelfShowProgressBadge.rawKey, libraryDetailOnOpen.rawKey,
        readingEdge.rawKey, readingVolumeKeys.rawKey, readingAwake.rawKey,
        readingLockPortrait.rawKey, readingBrightness.rawKey,
        hudShowProgress.rawKey, hudShowBattery.rawKey, hudShowTime.rawKey,
        comicAutoDouble.rawKey, comicDoubleTapZoom.rawKey, comicZoom.rawKey, comicFit.rawKey,
        hudBatteryStyle.rawKey, hudProgressStyle.rawKey, readerStatusBarMode.rawKey,
        shelfSort.rawKey, shelfFilter.rawKey, shelfLastSection.rawKey, dailyGoalMinutes.rawKey,
        readerSettingsV2.rawKey, comicSettingsV1.rawKey, curlLogEnabled.rawKey,
    ]

    /// 显式不进入整库备份的键（设备本地状态 / 视图状态 / 诊断开关），与 `PreferencesSnapshot` 字段一一对应排除。
    public static let excludedFromBackupRawKeys: Set<String> = [
        readingBrightness.rawKey,    // 屏幕亮度：按设备本地保存
        libraryDetailOnOpen.rawKey,  // 点开书籍的默认去向：设备视图偏好
        shelfSort.rawKey,            // 书架排序：视图状态
        shelfFilter.rawKey,          // 书架筛选：视图状态
        shelfLastSection.rawKey,     // 上次退出书架分区：视图状态
        curlLogEnabled.rawKey,       // 卷页日志开关：诊断用，不跨设备同步
    ]
}

@MainActor
@Observable
private final class KeyObserverSlot {
    var generation = 0
}

/// 统一类型安全配置仓库：集中读写 `UserDefaults` 偏好，支持单测隔离注入自定义 `UserDefaults(suiteName:)`。
///
/// 以 `@Observable` 配合按 key 独立的观察槽位（`KeyObserverSlot`）发布：
/// 视图通过 `@Environment(AppConfigStore.self)` 读取某个键时只订阅该键的变更，
/// 修改亮度、排序等高频偏好不会广播重绘无关视图；写入 / 重置或外部写回后调用 `reloadFromDefaults()` 即可驱动刷新。
@MainActor
@Observable
public final class AppConfigStore {
    @ObservationIgnored public let defaults: UserDefaults

    /// 按 rawKey 隔离的观察槽位：仅在对应键发生变化或外部重载时递增。
    @ObservationIgnored private var slots: [String: KeyObserverSlot] = [:]
    @ObservationIgnored private let draftStateSlot = KeyObserverSlot()

    private struct DraftEntry {
        let value: Any
        let removesKey: Bool
        let commit: (UserDefaults) -> Void
    }

    /// 设置面板草稿：非 nil 时读写在草稿层进行，不落盘；`commitDraft()` 一次性写回。
    @ObservationIgnored private var draftValues: [String: DraftEntry]?

    private func slot(for rawKey: String) -> KeyObserverSlot {
        if let existing = slots[rawKey] {
            return existing
        }
        let created = KeyObserverSlot()
        slots[rawKey] = created
        return created
    }

    public var isDrafting: Bool {
        _ = draftStateSlot.generation
        return draftValues != nil
    }

    public func beginDraft() {
        if draftValues == nil {
            draftValues = [:]
            draftStateSlot.generation &+= 1
        }
    }

    public func commitDraft() {
        guard let draft = draftValues else { return }
        draftValues = nil
        draftStateSlot.generation &+= 1
        guard !draft.isEmpty else { return }
        for (rawKey, entry) in draft {
            if entry.removesKey {
                defaults.removeObject(forKey: rawKey)
            } else {
                entry.commit(defaults)
            }
        }
    }

    public func discardDraft() {
        guard let draft = draftValues else { return }
        let dirtyKeys = Array(draft.keys)
        draftValues = nil
        draftStateSlot.generation &+= 1
        for rawKey in dirtyKeys {
            slots[rawKey]?.generation &+= 1
        }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public subscript<Value: AppConfigStorable>(_ key: AppConfigKey<Value>) -> Value {
        get {
            _ = slot(for: key.rawKey).generation
            if let entry = draftValues?[key.rawKey], let value = entry.value as? Value {
                return value
            }
            return Value.read(from: defaults, forKey: key.rawKey) ?? key.defaultValue
        }
        set {
            if draftValues != nil {
                let current = self[key]
                guard current != newValue else { return }
                draftValues?[key.rawKey] = DraftEntry(
                    value: newValue,
                    removesKey: false,
                    commit: { newValue.write(to: $0, forKey: key.rawKey) }
                )
                slot(for: key.rawKey).generation &+= 1
                return
            }
            let current = Value.read(from: defaults, forKey: key.rawKey) ?? key.defaultValue
            guard current != newValue else { return }
            newValue.write(to: defaults, forKey: key.rawKey)
            slot(for: key.rawKey).generation &+= 1
        }
    }

    public func contains<Value: AppConfigStorable>(_ key: AppConfigKey<Value>) -> Bool {
        _ = slot(for: key.rawKey).generation
        if let entry = draftValues?[key.rawKey] {
            return !entry.removesKey
        }
        return defaults.object(forKey: key.rawKey) != nil
    }

    public func reset<Value: AppConfigStorable>(_ key: AppConfigKey<Value>) {
        if draftValues != nil {
            let hasEntry = draftValues?[key.rawKey] != nil
            let stored = Value.read(from: defaults, forKey: key.rawKey) ?? key.defaultValue
            guard hasEntry || stored != key.defaultValue || defaults.object(forKey: key.rawKey) != nil else { return }
            draftValues?[key.rawKey] = DraftEntry(
                value: key.defaultValue,
                removesKey: true,
                commit: { _ in }
            )
            slot(for: key.rawKey).generation &+= 1
            return
        }
        guard defaults.object(forKey: key.rawKey) != nil else { return }
        defaults.removeObject(forKey: key.rawKey)
        slot(for: key.rawKey).generation &+= 1
    }

    /// 外部（整库恢复 / WebDAV 同步）直接改写 `UserDefaults` 后调用，驱动观察者刷新。
    public func reloadFromDefaults() {
        for slot in slots.values {
            slot.generation &+= 1
        }
    }

    /// SwiftUI 双向绑定（对应 `$name` 的投影）。
    public func binding<Value: AppConfigStorable>(_ key: AppConfigKey<Value>) -> Binding<Value> {
        Binding(
            get: { MainActor.assumeIsolated { self[key] } },
            set: { newValue in MainActor.assumeIsolated { self[key] = newValue } }
        )
    }
}
