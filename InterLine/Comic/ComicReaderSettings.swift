import Combine
import Foundation
import SwiftUI
import UIKit
import InterLineCore
import CurlEngine

enum ComicLayoutMode: String, Codable, CaseIterable, Identifiable {
    case single
    case doublePage
    case vertical

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .single: return "单页"
        case .doublePage: return "双页对开"
        case .vertical: return "连续纵向"
        }
    }
}

enum ComicBackground: String, Codable, CaseIterable, Identifiable {
    case system, white, darkGray, black

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .white: return "白色"
        case .darkGray: return "深灰"
        case .black: return "黑色"
        }
    }

    /// 供 SwiftUI 使用的原生动态背景色：`.system` 自动跟随系统浅色/深色（浅色纯白、深色纯黑）。
    var color: Color {
        Color(uiColor: uiColor)
    }

    /// 供 UIKit 使用的动态背景色，系统外观切换时自动实时生效。
    var uiColor: UIColor {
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
    var preferredColorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .white: return .light
        case .darkGray, .black: return .dark
        }
    }

    func isDark(for colorScheme: ColorScheme) -> Bool {
        switch self {
        case .system: return colorScheme == .dark
        case .white: return false
        case .darkGray, .black: return true
        }
    }
}

enum ComicImageQuality: String, Codable, CaseIterable, Identifiable {
    case standard, high

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .standard: return "流畅"
        case .high: return "高清"
        }
    }
}

enum ComicPageTurnStyle: String, Codable, CaseIterable, Identifiable {
    case slide
    case curl
    case none

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .slide: return "滑动"
        case .curl: return "卷页"
        case .none: return "无动画"
        }
    }

    var symbolName: String {
        switch self {
        case .slide: return "rectangle.on.rectangle"
        case .curl: return "book.pages"
        case .none: return "bolt.slash"
        }
    }
}

struct ComicReaderSettings: Codable, Equatable {
    var layout: ComicLayoutMode = .vertical
    /// true = RTL（日漫从右到左）。
    var rightToLeft: Bool = false
    /// 双页模式下封面单独一页。
    var coverAlone: Bool = true
    /// 连续纵向页间距（pt）；nil = 默认 0。
    var verticalSpacing: Double?
    /// 阅读器背景；nil = 跟随系统。
    var background: ComicBackground?
    /// 图片解码清晰度；nil = 流畅。
    var imageQuality: ComicImageQuality?
    /// 自动裁掉页面四周接近纯白的边缘；nil = 关闭。
    var trimWhiteBorders: Bool?
    /// 自动翻页间隔（秒）；nil = 未设置过，首次开启默认 8 秒。
    var autoTurnInterval: Double?
    /// 自动翻页开关；nil = 旧数据，按 autoTurnInterval 是否存在推断。关闭时保留间隔。
    var autoTurnEnabled: Bool?
    /// 单页/双页翻页动画（兼容旧数据）；nil = 开启。
    var animatePageTurn: Bool?
    /// 单页/双页翻页效果（滑动 / 卷页 / 无动画）；nil = 按 animatePageTurn 推断。
    var pageTurnStyle: ComicPageTurnStyle?

    var verticalSpacingPoints: CGFloat {
        CGFloat(min(24, max(0, verticalSpacing ?? 0)))
    }

    var resolvedBackground: ComicBackground {
        background ?? .system
    }

    var resolvedImageQuality: ComicImageQuality {
        imageQuality ?? .standard
    }

    var trimsWhiteBorders: Bool {
        trimWhiteBorders ?? false
    }

    var renderOptions: ComicPageRenderOptions {
        ComicPageRenderOptions(quality: resolvedImageQuality, trimWhiteBorders: trimsWhiteBorders)
    }

    var isAutoTurnEnabled: Bool {
        autoTurnEnabled ?? (autoTurnInterval != nil)
    }

    var autoTurnSeconds: Double {
        max(2, autoTurnInterval ?? 8)
    }

    var isPageTurnAnimated: Bool {
        if let pageTurnStyle { return pageTurnStyle != .none }
        return animatePageTurn ?? true
    }

    var resolvedPageTurnStyle: ComicPageTurnStyle {
        get {
            if let pageTurnStyle { return pageTurnStyle }
            return (animatePageTurn ?? true) ? .slide : .none
        }
        set {
            pageTurnStyle = newValue
            animatePageTurn = newValue != .none
        }
    }
}

@MainActor
final class ComicSettingsStore: ObservableObject {
    @Published var settings: ComicReaderSettings {
        didSet { persist() }
    }

    private let book: Book?
    private let shared: ComicSettingsStore?
    @Published private(set) var isIndependent: Bool
    var supportsOverride: Bool { book != nil }

    private let defaultsKey = "comic.settings.v1"

    init(book: Book, shared: ComicSettingsStore) {
        self.book = book
        self.shared = shared
        let custom = book.readingPreferences.flatMap { try? JSONDecoder().decode(ComicReaderSettings.self, from: $0) }
        self.isIndependent = custom != nil
        self.settings = custom ?? shared.settings
    }

    init() {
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

    func setIndependent(_ enabled: Bool) {
        guard let book, let shared else { return }
        isIndependent = enabled
        if enabled {
            persist()
        } else {
            book.readingPreferences = nil
            settings = shared.settings
        }
    }

    func reloadFromDefaults() {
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
