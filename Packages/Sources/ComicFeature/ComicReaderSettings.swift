import Combine
import Foundation
import SwiftData
import SwiftUI
import UIKit
import InterLineCore

public enum ComicLayoutMode: String, Codable, CaseIterable, Identifiable {
    case single
    case doublePage
    case vertical

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .single: return "单页"
        case .doublePage: return "双页对开"
        case .vertical: return "连续纵向"
        }
    }
}

public enum ComicBackground: String, Codable, CaseIterable, Identifiable {
    case system, white, darkGray, black

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .white: return "白色"
        case .darkGray: return "深灰"
        case .black: return "黑色"
        }
    }

    /// 供 SwiftUI 使用的原生动态背景色：`.system` 自动跟随系统浅色/深色（浅色纯白、深色纯黑）。
    public var color: Color {
        Color(uiColor: uiColor)
    }

    /// 供 UIKit 使用的动态背景色，系统外观切换时自动实时生效。
    public var uiColor: UIColor {
        switch self {
        case .system:
            return UIColor { traits in
                traits.userInterfaceStyle == .dark ? .black : .white
            }
        case .white:
            return .white
        case .darkGray:
            return UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1)
        case .black:
            return .black
        }
    }

    /// 固定偏好外观；`.system` 返回 `nil` 以原生跟随系统浅色/深色模式。
    public var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .white: return .light
        case .darkGray, .black: return .dark
        }
    }

    public func isDark(for colorScheme: ColorScheme) -> Bool {
        switch self {
        case .system: return colorScheme == .dark
        case .white: return false
        case .darkGray, .black: return true
        }
    }
}

public enum ComicImageQuality: String, Codable, CaseIterable, Identifiable, Sendable {
    case standard, high

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .standard: return "流畅"
        case .high: return "高清"
        }
    }
}

public enum ComicPageTurnStyle: String, Codable, CaseIterable, Identifiable {
    case slide
    case curl
    case none

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .slide: return "滑动"
        case .curl: return "卷页"
        case .none: return "无动画"
        }
    }

    public var symbolName: String {
        switch self {
        case .slide: return "rectangle.on.rectangle"
        case .curl: return "book.pages"
        case .none: return "bolt.slash"
        }
    }
}

/// 四项原本位于全局 `AppConfigKeys` 的漫画偏好：本书独立设置未覆盖时的回退值。
public struct ComicExternalPreferences: Equatable {
    public var fit: String
    public var doubleTapZoomEnabled: Bool
    public var doubleZoom: Double
    public var autoDoublePage: Bool

    public init(
        fit: String = "完整显示",
        doubleTapZoomEnabled: Bool = false,
        doubleZoom: Double = 2.0,
        autoDoublePage: Bool = false
    ) {
        self.fit = fit
        self.doubleTapZoomEnabled = doubleTapZoomEnabled
        self.doubleZoom = doubleZoom
        self.autoDoublePage = autoDoublePage
    }
}

public struct ComicReaderSettings: Codable, Equatable {
    public var layout: ComicLayoutMode = .vertical
    /// true = RTL（日漫从右到左）。
    public var rightToLeft: Bool = false
    /// 双页模式下封面单独一页。
    public var coverAlone: Bool = true
    /// 连续纵向页间距（pt）；nil = 默认 0。
    public var verticalSpacing: Double?
    /// 阅读器背景；nil = 跟随系统。
    public var background: ComicBackground?
    /// 图片解码清晰度；nil = 流畅。
    public var imageQuality: ComicImageQuality?
    /// 自动裁掉页面四周接近纯白的边缘；nil = 关闭。
    public var trimWhiteBorders: Bool?
    /// 自动翻页间隔（秒）；nil = 未设置过，首次开启默认 8 秒。
    public var autoTurnInterval: Double?
    /// 自动翻页开关；nil = 旧数据，按 autoTurnInterval 是否存在推断。关闭时保留间隔。
    public var autoTurnEnabled: Bool?
    /// 单页/双页翻页动画（兼容旧数据）；nil = 开启。
    public var animatePageTurn: Bool?
    /// 单页/双页翻页效果（滑动 / 卷页 / 无动画）；nil = 按 animatePageTurn 推断。
    public var pageTurnStyle: ComicPageTurnStyle?
    /// 单页适配（完整显示 / 适宽 / 适高）；nil = 回退全局 `comic.fit`。
    public var fit: String?
    /// 双击放大开关；nil = 回退全局 `comic.doubleTapZoom`。
    public var doubleTapZoomEnabled: Bool?
    /// 双击放大倍数；nil = 回退全局 `comic.zoom`。
    public var doubleZoom: Double?
    /// 横屏自动双页；nil = 回退全局 `comic.autoDouble`。
    public var autoDoublePage: Bool?

    public var verticalSpacingPoints: CGFloat {
        CGFloat(min(24, max(0, verticalSpacing ?? 0)))
    }

    public var resolvedBackground: ComicBackground {
        background ?? .system
    }

    public var resolvedImageQuality: ComicImageQuality {
        imageQuality ?? .standard
    }

    public var trimsWhiteBorders: Bool {
        trimWhiteBorders ?? false
    }

    public var renderOptions: ComicPageRenderOptions {
        ComicPageRenderOptions(quality: resolvedImageQuality, trimWhiteBorders: trimsWhiteBorders)
    }

    public var isAutoTurnEnabled: Bool {
        autoTurnEnabled ?? (autoTurnInterval != nil)
    }

    public var autoTurnSeconds: Double {
        Self.clampedAutoTurnSeconds(autoTurnInterval)
    }

    /// 自动翻页间隔统一夹取到 2–30 秒，避免解码得到的非有限/超大值引发定时器异常或整数转换溢出。
    public static func clampedAutoTurnSeconds(_ raw: Double?) -> Double {
        guard let raw, raw.isFinite else { return 8 }
        return min(30, max(2, raw))
    }

    public var isPageTurnAnimated: Bool {
        if let pageTurnStyle { return pageTurnStyle != .none }
        return animatePageTurn ?? true
    }

    public var resolvedPageTurnStyle: ComicPageTurnStyle {
        get {
            if let pageTurnStyle { return pageTurnStyle }
            return (animatePageTurn ?? true) ? .slide : .none
        }
        set {
            pageTurnStyle = newValue
            animatePageTurn = newValue != .none
        }
    }

    public init(
        layout: ComicLayoutMode = .vertical,
        rightToLeft: Bool = false,
        coverAlone: Bool = true,
        verticalSpacing: Double? = nil,
        background: ComicBackground? = nil,
        imageQuality: ComicImageQuality? = nil,
        trimWhiteBorders: Bool? = nil,
        autoTurnInterval: Double? = nil,
        autoTurnEnabled: Bool? = nil,
        animatePageTurn: Bool? = nil,
        pageTurnStyle: ComicPageTurnStyle? = nil,
        fit: String? = nil,
        doubleTapZoomEnabled: Bool? = nil,
        doubleZoom: Double? = nil,
        autoDoublePage: Bool? = nil
    ) {
        self.layout = layout
        self.rightToLeft = rightToLeft
        self.coverAlone = coverAlone
        self.verticalSpacing = verticalSpacing
        self.background = background
        self.imageQuality = imageQuality
        self.trimWhiteBorders = trimWhiteBorders
        self.autoTurnInterval = autoTurnInterval
        self.autoTurnEnabled = autoTurnEnabled
        self.animatePageTurn = animatePageTurn
        self.pageTurnStyle = pageTurnStyle
        self.fit = fit
        self.doubleTapZoomEnabled = doubleTapZoomEnabled
        self.doubleZoom = doubleZoom
        self.autoDoublePage = autoDoublePage
    }
}

@MainActor
public final class ComicSettingsStore: ObservableObject {
    @Published public var settings: ComicReaderSettings {
        didSet {
            guard !isApplyingExternal else { return }
            persist()
        }
    }

    private let book: Book?
    private let shared: ComicSettingsStore?
    private let context: ModelContext?
    private let defaults: UserDefaults
    @Published public private(set) var isIndependent: Bool
    @Published public private(set) var isDrafting = false
    public var supportsOverride: Bool { book != nil }

    private var subscription: AnyCancellable?
    private var isApplyingExternal = false
    private var draftSnapshot: (settings: ComicReaderSettings, isIndependent: Bool)?
    private var saveTask: Task<Void, Never>?

    private let defaultsKey = AppConfigKeys.comicSettingsV1.rawKey

    public init(book: Book, shared: ComicSettingsStore, context: ModelContext? = nil, defaults: UserDefaults = .standard) {
        self.book = book
        self.shared = shared
        self.context = context
        self.defaults = defaults
        let custom = book.readingPreferences.flatMap { try? JSONDecoder().decode(ComicReaderSettings.self, from: $0) }
        self.isIndependent = custom != nil
        self.settings = custom ?? shared.settings
        // 非独立时实时跟随全局设置：备份恢复、WebDAV 同步或全局页改动都会经 shared.settings 转发到这里。
        self.subscription = shared.$settings
            .dropFirst()
            .sink { [weak self] newValue in
                MainActor.assumeIsolated {
                    self?.sharedSettingsChanged(newValue)
                }
            }
        if custom != nil {
            observeBookPreferences()
        }
    }

    public init(defaults: UserDefaults = .standard) {
        book = nil
        shared = nil
        context = nil
        self.defaults = defaults
        isIndependent = false
        if let data = defaults.data(forKey: defaultsKey),
           let stored = try? JSONDecoder().decode(ComicReaderSettings.self, from: data) {
            settings = stored
        } else {
            settings = ComicReaderSettings()
        }
    }

    public func setIndependent(_ enabled: Bool, seedingFrom global: ComicExternalPreferences? = nil) {
        guard let book, let shared else { return }
        if isDrafting {
            isIndependent = enabled
            if enabled {
                applySeeding(global ?? ComicExternalPreferences())
            } else {
                applyExternal(shared.settings)
            }
            return
        }
        isIndependent = enabled
        if enabled {
            applySeeding(global ?? ComicExternalPreferences())
            persist()
        } else {
            book.readingPreferences = nil
            applyExternal(shared.settings)
            scheduleContextSave()
        }
    }

    /// 开启本书独立设置时，用当前生效的全局值作为四项外置偏好的初值；已有覆盖值保持不变。
    private func applySeeding(_ global: ComicExternalPreferences) {
        var next = settings
        if next.fit == nil { next.fit = global.fit }
        if next.doubleTapZoomEnabled == nil { next.doubleTapZoomEnabled = global.doubleTapZoomEnabled }
        if next.doubleZoom == nil { next.doubleZoom = global.doubleZoom }
        if next.autoDoublePage == nil { next.autoDoublePage = global.autoDoublePage }
        if next != settings { settings = next }
    }

    // MARK: - 四项外置偏好解析（独立覆盖优先，否则回退全局）

    public func resolvedFit(using global: ComicExternalPreferences) -> String {
        if isIndependent, let value = settings.fit { return value }
        return global.fit
    }

    public func resolvedDoubleTapZoomEnabled(using global: ComicExternalPreferences) -> Bool {
        if isIndependent, let value = settings.doubleTapZoomEnabled { return value }
        return global.doubleTapZoomEnabled
    }

    public func resolvedDoubleZoom(using global: ComicExternalPreferences) -> Double {
        if isIndependent, let value = settings.doubleZoom { return value }
        return global.doubleZoom
    }

    public func resolvedAutoDoublePage(using global: ComicExternalPreferences) -> Bool {
        if isIndependent, let value = settings.autoDoublePage { return value }
        return global.autoDoublePage
    }

    // MARK: - 草稿（设置面板：仅「完成」提交，取消/下滑全部丢弃）

    public func beginDraft() {
        guard !isDrafting else { return }
        draftSnapshot = (settings, isIndependent)
        isDrafting = true
    }

    public func commitDraft() {
        guard isDrafting else { return }
        isDrafting = false
        draftSnapshot = nil
        persist()
    }

    public func discardDraft() {
        guard isDrafting, let snapshot = draftSnapshot else { return }
        isDrafting = false
        draftSnapshot = nil
        isIndependent = snapshot.isIndependent
        applyExternal(snapshot.settings)
    }

    public func reloadFromDefaults() {
        guard book == nil else { return }
        let stored = defaults.data(forKey: defaultsKey)
            .flatMap { try? JSONDecoder().decode(ComicReaderSettings.self, from: $0) } ?? ComicReaderSettings()
        applyExternal(stored)
    }

    // MARK: - 同步

    private func sharedSettingsChanged(_ newValue: ComicReaderSettings) {
        guard !isIndependent, !isDrafting else { return }
        applyExternal(newValue)
    }

    private func applyExternal(_ newValue: ComicReaderSettings) {
        guard settings != newValue else { return }
        isApplyingExternal = true
        settings = newValue
        isApplyingExternal = false
    }

    /// 独立模式：本书 `readingPreferences` 被外部改写（备份恢复 / WebDAV / 另一界面）时刷新内存副本。
    private func observeBookPreferences() {
        guard let book else { return }
        withObservationTracking {
            _ = book.readingPreferences
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.bookPreferencesChanged()
                self.observeBookPreferences()
            }
        }
    }

    private func bookPreferencesChanged() {
        guard let book, !isDrafting, isIndependent else { return }
        guard let stored = book.readingPreferences
            .flatMap({ try? JSONDecoder().decode(ComicReaderSettings.self, from: $0) }) else { return }
        applyExternal(stored)
    }

    private func persist() {
        guard !isDrafting else { return }
        if let shared {
            if isIndependent {
                book?.readingPreferences = try? JSONEncoder().encode(settings)
                scheduleContextSave()
            } else {
                // 非独立：本界面改动同步到全局；订阅保证内存里始终是最新全局值，不会把过期快照写回。
                if shared.settings != settings { shared.settings = settings }
                scheduleContextSave()
            }
            return
        }
        if let data = try? JSONEncoder().encode(settings) {
            defaults.set(data, forKey: defaultsKey)
        }
    }

    /// 单书设置改动不会触发翻页/退出保存，这里做一次防抖落盘，避免退出 App 前丢失。
    private func scheduleContextSave() {
        guard let context else { return }
        saveTask?.cancel()
        saveTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            try? context.save()
        }
    }
}
