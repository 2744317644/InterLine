import Combine
import Foundation
import SwiftUI
import UIKit
import InterLineCore
import CurlEngine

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

public enum ComicImageQuality: String, Codable, CaseIterable, Identifiable {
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
        max(2, autoTurnInterval ?? 8)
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
        pageTurnStyle: ComicPageTurnStyle? = nil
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
    }
}

@MainActor
public final class ComicSettingsStore: ObservableObject {
    @Published public var settings: ComicReaderSettings {
        didSet { persist() }
    }

    private let book: Book?
    private let shared: ComicSettingsStore?
    @Published public private(set) var isIndependent: Bool
    public var supportsOverride: Bool { book != nil }

    private let defaultsKey = "comic.settings.v1"

    public init(book: Book, shared: ComicSettingsStore) {
        self.book = book
        self.shared = shared
        let custom = book.readingPreferences.flatMap { try? JSONDecoder().decode(ComicReaderSettings.self, from: $0) }
        self.isIndependent = custom != nil
        self.settings = custom ?? shared.settings
    }

    public init() {
        book = nil
        shared = nil
        isIndependent = false
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let stored = try? JSONDecoder().decode(ComicReaderSettings.self, from: data) {
            settings = stored
        } else {
            settings = ComicReaderSettings()
        }
    }

    public func setIndependent(_ enabled: Bool) {
        guard let book, let shared else { return }
        isIndependent = enabled
        if enabled {
            persist()
        } else {
            book.readingPreferences = nil
            settings = shared.settings
        }
    }

    public func reloadFromDefaults() {
        guard book == nil else { return }
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let stored = try? JSONDecoder().decode(ComicReaderSettings.self, from: data) {
            settings = stored
        } else {
            settings = ComicReaderSettings()
        }
    }

    private func persist() {
        if let shared {
            if isIndependent {
                book?.readingPreferences = try? JSONEncoder().encode(settings)
            } else {
                shared.settings = settings
            }
            return
        }
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }
}
