import Foundation
import ReadiumNavigator
import ReadiumShared

enum ReaderTheme: String, Codable, CaseIterable, Identifiable {
    case auto, light, sepia, dark
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "系统"
        case .light: return "浅色"
        case .sepia: return "米黄"
        case .dark: return "深色"
        }
    }

    /// auto 跟随系统外观。
    func readiumTheme(systemIsDark: Bool) -> Theme {
        switch self {
        case .auto: return systemIsDark ? .dark : .light
        case .light: return .light
        case .sepia: return .sepia
        case .dark: return .dark
        }
    }
}

enum ReaderFont: String, Codable, CaseIterable, Identifiable {
    case serif, sansSerif, pingFang, songti
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .serif: return "衬线"
        case .sansSerif: return "无衬线"
        case .pingFang: return "苹方"
        case .songti: return "宋体"
        }
    }

    var fontFamily: FontFamily {
        switch self {
        case .serif: return .serif
        case .sansSerif: return .sansSerif
        case .pingFang: return "PingFang SC"
        case .songti: return "Songti SC"
        }
    }
}

/// 全局阅读设置（Codable，持久化到 UserDefaults）。
struct ReaderSettings: Codable, Equatable {
    var theme: ReaderTheme = .auto
    /// 1.0 = 100%。
    var fontSize: Double = 1.0
    /// 行距倍数；nil = 跟随 Readium 默认。
    var lineHeight: Double?
    /// 页边距因子，1.0 = 默认。
    var pageMargins: Double = 1.0
    /// 正文与 HUD 之间的上下边距（pt）；nil = 默认 24pt。
    var verticalMargins: Double?
    /// false = 横滑分页；true = 连续滚动。
    var scroll: Bool = false
    /// 「原始排版」开关：true 时尊重出版商 CSS，忽略字体/字号等用户样式。
    var usePublisherStyles: Bool = false
    var font: ReaderFont = .serif
    var importedFont: ImportedFont?
    /// 东亚排版 CSS 注入开关（仅在关闭「原始排版」时生效）。
    var cjkEnhancement: Bool = true

    /// 实际上下边距（pt）。
    var verticalMarginPoints: Double {
        min(64, max(0, verticalMargins ?? 24))
    }

    /// 东亚排版 CSS 是否应生效。
    var isCJKStyleEnabled: Bool {
        cjkEnhancement && !usePublisherStyles
    }
}

@MainActor
final class ReaderSettingsStore: ObservableObject {
    @Published var settings: ReaderSettings {
        didSet { persist() }
    }

    private let book: Book?
    private let shared: ReaderSettingsStore?
    @Published private(set) var isIndependent: Bool
    var supportsOverride: Bool { book != nil }

    init(book: Book, shared: ReaderSettingsStore) {
        self.book = book
        self.shared = shared
        let custom = book.readingPreferences.flatMap { try? JSONDecoder().decode(ReaderSettings.self, from: $0) }
        self.isIndependent = custom != nil
        self.settings = custom ?? shared.settings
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

    // v2：新增 lineHeight / pageMargins / theme.auto。
    private let defaultsKey = "reader.settings.v2"

    init() {
        book = nil
        shared = nil
        isIndependent = false
        if let data = UserDefaults.standard.data(forKey: defaultsKey),
           let stored = try? JSONDecoder().decode(ReaderSettings.self, from: data)
        {
            settings = stored
        } else {
            settings = ReaderSettings()
        }
    }

    private func persist() {
        if let shared {
            if isIndependent { book?.readingPreferences = try? JSONEncoder().encode(settings) }
            else { shared.settings = settings }
            return
        }
        if let data = try? JSONEncoder().encode(settings) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        }
    }

    /// 把应用层设置映射为 Readium EPUBPreferences。
    func preferences(for publication: Publication, systemIsDark: Bool) -> EPUBPreferences {
        EPUBPreferences(
            columnCount: .one,
            fontFamily: settings.importedFont?.url == nil ? settings.font.fontFamily : "InterLineLocal",
            fontSize: settings.fontSize,
            lineHeight: settings.lineHeight,
            pageMargins: settings.pageMargins,
            publisherStyles: settings.usePublisherStyles,
            scroll: settings.scroll,
            theme: settings.theme.readiumTheme(systemIsDark: systemIsDark)
        )
    }
}
