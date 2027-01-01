import Foundation
import Combine
import ReadiumNavigator
import ReadiumShared
import SwiftData
import UIKit
import InterLineCore

public enum ReaderTheme: String, Codable, CaseIterable, Identifiable {
    case auto, light, sepia, dark
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .auto: return "系统"
        case .light: return "浅色"
        case .sepia: return "米黄"
        case .dark: return "深色"
        }
    }

    /// auto 跟随系统外观。
    public func readiumTheme(systemIsDark: Bool) -> Theme {
        switch self {
        case .auto: return systemIsDark ? .dark : .light
        case .light: return .light
        case .sepia: return .sepia
        case .dark: return .dark
        }
    }
}

/// 翻页方式与动画风格（对应 Apple Books 翻页菜单：滑动 / 卷页 / 快速淡入淡出 / 滚动）。
public enum ReaderPageTurnStyle: String, Codable, CaseIterable, Identifiable {
    case slide
    case curl
    case fastFade
    case scroll

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .slide: return "滑动"
        case .curl: return "卷页"
        case .fastFade: return "快速淡入淡出"
        case .scroll: return "滚动"
        }
    }

    public var symbolName: String {
        switch self {
        case .slide: return "arrow.left.square"
        case .curl: return "doc"
        case .fastFade: return "bolt.square"
        case .scroll: return "doc.plaintext"
        }
    }
}

/// 颜色模式匹配（对应 Apple Books 颜色模式菜单：浅色 / 深色 / 匹配设备 / 匹配周边环境）。
public enum ReaderColorMode: String, Codable, CaseIterable, Identifiable {
    case light
    case dark
    case device
    case ambient

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "浅色"
        case .dark: return "深色"
        case .device: return "匹配设备"
        case .ambient: return "匹配周边环境"
        }
    }

    public var symbolName: String {
        switch self {
        case .light: return "sun.horizon.fill"
        case .dark: return "moon.stars.fill"
        case .device: return "circle.lefthalf.filled"
        case .ambient: return "sun.max.circle"
        }
    }
}

/// Apple Books 风格六大阅读主题预设（原始 / 安静 / 纸张 / 粗体 / 平静 / 专注）。
public enum ReaderThemePreset: String, Codable, CaseIterable, Identifiable {
    case original
    case quiet
    case paper
    case bold
    case calm
    case focus

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .original: return "原始"
        case .quiet: return "安静"
        case .paper: return "纸张"
        case .bold: return "粗体"
        case .calm: return "平静"
        case .focus: return "专注"
        }
    }

    public var defaultFont: ReaderFont {
        switch self {
        case .original, .quiet, .bold: return .pingFang
        case .paper: return .songti
        case .calm: return .serif
        case .focus: return .sansSerif
        }
    }

    public var defaultFontWeight: ReaderFontWeight? {
        self == .bold ? .bold : nil
    }

    /// 主题在当前浅/深色下对应的背景与正文十六进制配色。
    public func palette(isDark: Bool) -> (backgroundHex: String, textHex: String) {
        switch self {
        case .original:
            return isDark ? ("#000000", "#F2F2F7") : ("#FFFFFF", "#1C1C1E")
        case .quiet:
            return isDark ? ("#1C1C1E", "#98989D") : ("#4A4A4D", "#B8B8BD")
        case .paper:
            return isDark ? ("#242426", "#DCDCDE") : ("#EFEFEF", "#1C1C1E")
        case .bold:
            return isDark ? ("#111111", "#F5F5F7") : ("#FFFFFF", "#111111")
        case .calm:
            return isDark ? ("#2B251E", "#D9CBB6") : ("#EFE2C7", "#3B3226")
        case .focus:
            return isDark ? ("#1B1A17", "#E6E1D6") : ("#FAF7EE", "#1F1E1C")
        }
    }

    /// 卡片与工具栏是否属于深色外观（安静主题在浅色模式下本身也为深灰底）。
    public func isDarkPalette(isDark: Bool) -> Bool {
        self == .quiet ? true : isDark
    }
}

public enum ReaderFont: String, Codable, CaseIterable, Identifiable {
    case serif, sansSerif, pingFang, songti
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .serif: return "衬线"
        case .sansSerif: return "无衬线"
        case .pingFang: return "苹方"
        case .songti: return "宋体"
        }
    }

    public var fontFamily: FontFamily {
        switch self {
        case .serif: return .serif
        case .sansSerif: return .sansSerif
        case .pingFang: return "PingFang SC"
        case .songti: return "Songti SC"
        }
    }
}

public enum ReaderParagraphIndent: String, Codable, CaseIterable, Identifiable {
    case automatic, none, one, two
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .automatic: return "默认"
        case .none: return "无"
        case .one: return "1 字"
        case .two: return "2 字"
        }
    }

    /// 传给 Readium 的缩进值（rem）；nil 表示不覆盖，留给默认/东亚排版处理。
    public var rem: Double? {
        switch self {
        case .automatic: return nil
        case .none: return 0
        case .one: return 1
        case .two: return 2
        }
    }
}

public enum ReaderTextAlign: String, Codable, CaseIterable, Identifiable {
    case justify, left
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .justify: return "两端对齐"
        case .left: return "左对齐"
        }
    }

    public var readium: TextAlignment {
        switch self {
        case .justify: return .justify
        case .left: return .left
        }
    }
}

public enum ReaderFontWeight: String, Codable, CaseIterable, Identifiable {
    case light, regular, medium, bold
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .light: return "细"
        case .regular: return "常规"
        case .medium: return "中粗"
        case .bold: return "粗"
        }
    }

    public var value: Double {
        switch self {
        case .light: return 0.8
        case .regular: return 1.0
        case .medium: return 1.2
        case .bold: return 1.4
        }
    }
}

/// 阅读进度显示单位。位置编号来自 EPUB 阅读顺序，不等于当前版式的实际页数。
public enum ReaderProgressUnit: String, Codable, CaseIterable, Identifiable {
    case position
    case percent
    case chapterPage

    public var id: Self { self }
    public var label: String {
        switch self {
        case .position: return "位置"
        case .percent: return "百分比"
        case .chapterPage: return "本章页码"
        }
    }
}

/// 全局阅读设置（Codable，持久化到 UserDefaults）。
/// 新增字段保持可选，确保旧设置与按书偏好可继续解码。
public struct ReaderSettings: Codable, Equatable {
    public var theme: ReaderTheme = .auto
    /// 1.0 = 100%。
    public var fontSize: Double = 1.0
    /// 行距倍数；nil = 跟随 Readium 默认。
    public var lineHeight: Double?
    // 未写入开关的旧配置由存量数值推断开关状态。
    public var lineHeightOn: Bool?
    public var paragraphSpacingOn: Bool?
    public var customColorsOn: Bool?
    /// 页边距因子，1.0 = 默认。
    public var pageMargins: Double = 1.0
    /// 正文与 HUD 之间的上下边距（pt）；nil = 默认 24pt。
    public var verticalMargins: Double?
    /// false = 横滑分页；true = 连续滚动。
    public var scroll: Bool = false
    /// 「原始排版」开关：true 时尊重出版商 CSS，忽略字体/字号等用户样式。
    public var usePublisherStyles: Bool = false
    public var font: ReaderFont = .serif
    public var importedFont: ImportedFont?
    /// 东亚排版 CSS 注入开关（仅在关闭「原始排版」时生效）。
    public var cjkEnhancement: Bool = true
    /// 段落首行缩进；nil = 默认（由排版/CJK 增强决定）。
    public var paragraphIndent: ReaderParagraphIndent?
    /// 段落上下间距（rem）；nil = 默认（CJK 增强固定值）。
    public var paragraphSpacing: Double?
    /// 段落对齐方式；nil = 默认两端对齐。
    public var textAlign: ReaderTextAlign?
    /// 字重；nil = 常规。
    public var fontWeight: ReaderFontWeight?
    /// 横屏时双栏分页；nil = 关闭。
    public var landscapeTwoColumns: Bool?
    /// 翻页/滚动动画；nil = 开启。
    public var animatePageTurn: Bool?
    /// 自动翻页间隔（秒）；nil = 未设置过，首次开启默认 8 秒。
    public var autoTurnInterval: Double?
    /// 自动翻页开关；nil = 旧数据，按 autoTurnInterval 是否存在推断。关闭时保留间隔。
    public var autoTurnEnabled: Bool?
    /// 自定义阅读配色（十六进制字符串）；两者同时存在时生效。
    public var customBackgroundHex: String?
    public var customTextColorHex: String?
    /// 夜间按时间自动切换深色主题；nil = 关闭。
    public var autoNight: Bool?
    /// 自动夜间开始时间（当天分钟数）；nil = 22:00。
    public var nightStartMinutes: Int?
    /// 自动夜间结束时间（当天分钟数）；nil = 07:00。
    public var nightEndMinutes: Int?
    /// 字间距（em）；nil = 跟随默认。
    public var letterSpacing: Double?
    public var letterSpacingOn: Bool?
    /// 进度显示单位；nil = 位置。
    public var progressUnit: ReaderProgressUnit?
    /// 翻页动画/方式（滑动 / 卷页 / 快速淡入淡出 / 滚动）；nil 时按 scroll 与 animatePageTurn 推断。
    public var pageTurnStyle: ReaderPageTurnStyle?
    /// 颜色模式匹配（浅色 / 深色 / 匹配设备 / 匹配周边环境）；nil 时按 theme 推断。
    public var colorMode: ReaderColorMode?
    /// Apple Books 风格六大主题预设（原始 / 安静 / 纸张 / 粗体 / 平静 / 专注）。
    public var themePreset: ReaderThemePreset?

    public var resolvedProgressUnit: ReaderProgressUnit {
        progressUnit ?? .position
    }

    public var resolvedPageTurnStyle: ReaderPageTurnStyle {
        get {
            if scroll { return .scroll }
            if let pageTurnStyle, pageTurnStyle != .scroll {
                return pageTurnStyle
            }
            return isPageTurnAnimated ? .slide : .fastFade
        }
        set {
            pageTurnStyle = newValue
            if newValue == .scroll {
                scroll = true
            } else {
                scroll = false
                animatePageTurn = true
            }
        }
    }

    public var resolvedColorMode: ReaderColorMode {
        get {
            if let colorMode { return colorMode }
            switch theme {
            case .light, .sepia: return .light
            case .dark: return .dark
            case .auto: return .device
            }
        }
        set {
            colorMode = newValue
            switch newValue {
            case .light: theme = .light
            case .dark: theme = .dark
            case .device, .ambient: theme = .auto
            }
        }
    }

    public var resolvedThemePreset: ReaderThemePreset {
        themePreset ?? (theme == .sepia ? .calm : .original)
    }

    /// 应用六大阅读主题预设之一，同时关闭自定义覆盖并写入该主题的默认字体与字重。
    public mutating func applyThemePreset(_ preset: ReaderThemePreset) {
        themePreset = preset
        customColorsOn = false
        font = preset.defaultFont
        importedFont = nil
        fontWeight = preset.defaultFontWeight
    }

    /// 当前主题是否在字体、字重或间距上做过个性化微调（用于卡片右上角 `*` 标记）。
    public var isActivePresetCustomized: Bool {
        let preset = resolvedThemePreset
        return importedFont?.url != nil
            || font != preset.defaultFont
            || fontWeight != preset.defaultFontWeight
            || isLineHeightEnabled
            || isLetterSpacingEnabled
            || isParagraphSpacingEnabled
            || customColorsEnabled
    }

    public var isLetterSpacingEnabled: Bool {
        get { letterSpacingOn ?? (letterSpacing != nil) }
        set { letterSpacingOn = newValue }
    }

    public var activeLetterSpacing: Double? {
        isLetterSpacingEnabled ? min(0.3, max(0, letterSpacing ?? 0.05)) : nil
    }

    /// Readium 在手机端实测有效页边距范围（超过 1.7 会被 Readium CSS 钳制不再变化）。
    public static let pageMarginRange: ClosedRange<Double> = 0.5...1.7

    public var clampedPageMargins: Double {
        min(Self.pageMarginRange.upperBound, max(Self.pageMarginRange.lowerBound, pageMargins))
    }

    /// Apple Books 风格「页边空白」百分比文案（默认 1.0 为 0%，左滑收窄、右滑留白加大）。
    public var pageMarginPercentText: String {
        let percent = Int(((clampedPageMargins - 1.0) * 100).rounded())
        if percent == 0 { return "0%" }
        return percent > 0 ? "+\(percent)%" : "\(percent)%"
    }

    /// 实际上下边距（pt）。
    public var verticalMarginPoints: Double {
        min(64, max(0, verticalMargins ?? 24))
    }

    /// 东亚排版 CSS 是否应生效。
    public var isCJKStyleEnabled: Bool {
        cjkEnhancement && !usePublisherStyles
    }

    public var resolvedParagraphSpacing: Double? {
        isParagraphSpacingEnabled ? min(1.5, max(0, paragraphSpacing ?? 0.35)) : nil
    }

    public var isParagraphSpacingEnabled: Bool {
        get { paragraphSpacingOn ?? (paragraphSpacing != nil) }
        set { paragraphSpacingOn = newValue }
    }

    public var isLineHeightEnabled: Bool {
        get { lineHeightOn ?? (lineHeight != nil) }
        set { lineHeightOn = newValue }
    }

    public var activeLineHeight: Double? {
        isLineHeightEnabled ? min(2.2, max(1.2, lineHeight ?? 1.6)) : nil
    }

    public var resolvedFontWeight: Double? {
        fontWeight?.value
    }

    public var resolvedTextAlign: TextAlignment? {
        textAlign?.readium
    }

    public var landscapeTwoColumnsEnabled: Bool {
        landscapeTwoColumns ?? false
    }

    public var isPageTurnAnimated: Bool {
        animatePageTurn ?? true
    }

    public var isAutoTurnEnabled: Bool {
        autoTurnEnabled ?? (autoTurnInterval != nil)
    }

    public var autoTurnSeconds: Double {
        max(2, autoTurnInterval ?? 8)
    }

    /// 恢复排版默认：字体、字号、行距、字间距、边距、段落与原始排版；不影响外观、翻页与自动翻页。
    public mutating func resetTypography() {
        fontSize = 1.0
        font = .serif
        importedFont = nil
        lineHeight = nil
        lineHeightOn = nil
        letterSpacing = nil
        letterSpacingOn = nil
        paragraphSpacingOn = nil
        pageMargins = 1.0
        verticalMargins = nil
        usePublisherStyles = false
        cjkEnhancement = true
        paragraphIndent = nil
        paragraphSpacing = nil
        textAlign = nil
        fontWeight = nil
    }

    /// 恢复外观默认：主题、自定义配色与自动夜间；不影响排版与翻页行为。
    public mutating func resetAppearance() {
        theme = .auto
        colorMode = nil
        themePreset = nil
        customColorsOn = nil
        customBackgroundHex = nil
        customTextColorHex = nil
        autoNight = nil
        nightStartMinutes = nil
        nightEndMinutes = nil
    }

    public var customColorsEnabled: Bool {
        get { customColorsOn != false && customBackgroundHex != nil && customTextColorHex != nil }
        set {
            customColorsOn = newValue
            if newValue {
                if customBackgroundHex == nil { customBackgroundHex = "#FBF6EA" }
                if customTextColorHex == nil { customTextColorHex = "#2B2B2B" }
            }
        }
    }

    public var isAutoNightEnabled: Bool {
        autoNight ?? false
    }

    public var nightStartMinute: Int {
        min(1439, max(0, nightStartMinutes ?? 22 * 60))
    }

    public var nightEndMinute: Int {
        min(1439, max(0, nightEndMinutes ?? 7 * 60))
    }

    public func isNight(at date: Date, calendar: Calendar = .current) -> Bool {
        guard isAutoNightEnabled else { return false }
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let start = nightStartMinute
        let end = nightEndMinute
        guard start != end else { return false }
        return start < end ? (minute >= start && minute < end) : (minute >= start || minute < end)
    }

    /// 颜色模式解析出的明暗结果（不含「安静」主题本身深灰底的强制覆写）。
    public func effectiveColorModeIsDark(
        systemIsDark: Bool,
        screenBrightness: Double = 0.5,
        at date: Date = .now
    ) -> Bool {
        if isNight(at: date) { return true }
        switch resolvedColorMode {
        case .light: return false
        case .dark: return true
        case .device: return systemIsDark
        case .ambient: return screenBrightness < 0.30
        }
    }

    /// 解析后的主题：自动夜间在时间段内切为深色。
    public func resolvedTheme(systemIsDark: Bool, at date: Date = .now) -> ReaderTheme {
        if isNight(at: date) { return .dark }
        return theme
    }

    /// 传给 Readium 的主题；自定义配色或主题预设时按背景亮度选择明暗基础主题。
    public func readiumTheme(
        systemIsDark: Bool,
        screenBrightness: Double = 0.5,
        at date: Date = .now
    ) -> Theme {
        if customColorsEnabled, let background = customBackgroundHex,
           let luminance = Self.hexLuminance(background) {
            return luminance < 0.5 ? .dark : .light
        }
        if let preset = themePreset {
            let dark = effectiveColorModeIsDark(systemIsDark: systemIsDark, screenBrightness: screenBrightness, at: date)
            return preset.isDarkPalette(isDark: dark) ? .dark : .light
        }
        if colorMode != nil {
            return effectiveColorModeIsDark(systemIsDark: systemIsDark, screenBrightness: screenBrightness, at: date) ? .dark : .light
        }
        return resolvedTheme(systemIsDark: systemIsDark, at: date).readiumTheme(systemIsDark: systemIsDark)
    }

    /// HUD/工具栏使用的明暗判断。
    public func isDarkAppearance(
        systemIsDark: Bool,
        screenBrightness: Double = 0.5,
        at date: Date = .now
    ) -> Bool {
        if customColorsEnabled, let background = customBackgroundHex,
           let luminance = Self.hexLuminance(background) {
            return luminance < 0.5
        }
        if let preset = themePreset {
            let dark = effectiveColorModeIsDark(systemIsDark: systemIsDark, screenBrightness: screenBrightness, at: date)
            return preset.isDarkPalette(isDark: dark)
        }
        if colorMode != nil {
            return effectiveColorModeIsDark(systemIsDark: systemIsDark, screenBrightness: screenBrightness, at: date)
        }
        switch resolvedTheme(systemIsDark: systemIsDark, at: date) {
        case .dark: return true
        case .light, .sepia: return false
        case .auto: return systemIsDark
        }
    }

    /// 当前阅读主题对应的整页画布底色十六进制值，与 Readium `preferences(...)` 口径一致。
    public func effectiveCanvasBackgroundHex(
        systemIsDark: Bool,
        screenBrightness: Double = 0.5,
        at date: Date = .now
    ) -> String {
        if customColorsEnabled, let background = customBackgroundHex {
            return background
        }
        if let preset = themePreset {
            let dark = effectiveColorModeIsDark(
                systemIsDark: systemIsDark,
                screenBrightness: screenBrightness,
                at: date
            )
            return preset.palette(isDark: dark).backgroundHex
        }
        switch readiumTheme(systemIsDark: systemIsDark, screenBrightness: screenBrightness, at: date) {
        case .dark: return "#000000"
        case .sepia: return "#FAF4E8"
        case .light: return "#FFFFFF"
        }
    }

    public func effectiveCanvasUIColor(
        systemIsDark: Bool,
        screenBrightness: Double = 0.5,
        at date: Date = .now
    ) -> UIColor {
        let cleaned = effectiveCanvasBackgroundHex(
            systemIsDark: systemIsDark,
            screenBrightness: screenBrightness,
            at: date
        ).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = CGFloat((value >> 16) & 0xFF) / 255
        let g = CGFloat((value >> 8) & 0xFF) / 255
        let b = CGFloat(value & 0xFF) / 255
        return UIColor(red: r, green: g, blue: b, alpha: 1)
    }

    private static func hexLuminance(_ hex: String) -> Double? {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard cleaned.count == 6, let value = Int(cleaned, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        return 0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    public init(
        theme: ReaderTheme = .auto,
        fontSize: Double = 1.0,
        lineHeight: Double? = nil,
        lineHeightOn: Bool? = nil,
        paragraphSpacingOn: Bool? = nil,
        customColorsOn: Bool? = nil,
        pageMargins: Double = 1.0,
        verticalMargins: Double? = nil,
        scroll: Bool = false,
        usePublisherStyles: Bool = false,
        font: ReaderFont = .serif,
        importedFont: ImportedFont? = nil,
        cjkEnhancement: Bool = true,
        paragraphIndent: ReaderParagraphIndent? = nil,
        paragraphSpacing: Double? = nil,
        textAlign: ReaderTextAlign? = nil,
        fontWeight: ReaderFontWeight? = nil,
        landscapeTwoColumns: Bool? = nil,
        animatePageTurn: Bool? = nil,
        autoTurnInterval: Double? = nil,
        autoTurnEnabled: Bool? = nil,
        customBackgroundHex: String? = nil,
        customTextColorHex: String? = nil,
        autoNight: Bool? = nil,
        nightStartMinutes: Int? = nil,
        nightEndMinutes: Int? = nil,
        letterSpacing: Double? = nil,
        letterSpacingOn: Bool? = nil,
        progressUnit: ReaderProgressUnit? = nil,
        pageTurnStyle: ReaderPageTurnStyle? = nil,
        colorMode: ReaderColorMode? = nil,
        themePreset: ReaderThemePreset? = nil
    ) {
        self.theme = theme
        self.fontSize = fontSize
        self.lineHeight = lineHeight
        self.lineHeightOn = lineHeightOn
        self.paragraphSpacingOn = paragraphSpacingOn
        self.customColorsOn = customColorsOn
        self.pageMargins = pageMargins
        self.verticalMargins = verticalMargins
        self.scroll = scroll
        self.usePublisherStyles = usePublisherStyles
        self.font = font
        self.importedFont = importedFont
        self.cjkEnhancement = cjkEnhancement
        self.paragraphIndent = paragraphIndent
        self.paragraphSpacing = paragraphSpacing
        self.textAlign = textAlign
        self.fontWeight = fontWeight
        self.landscapeTwoColumns = landscapeTwoColumns
        self.animatePageTurn = animatePageTurn
        self.autoTurnInterval = autoTurnInterval
        self.autoTurnEnabled = autoTurnEnabled
        self.customBackgroundHex = customBackgroundHex
        self.customTextColorHex = customTextColorHex
        self.autoNight = autoNight
        self.nightStartMinutes = nightStartMinutes
        self.nightEndMinutes = nightEndMinutes
        self.letterSpacing = letterSpacing
        self.letterSpacingOn = letterSpacingOn
        self.progressUnit = progressUnit
        self.pageTurnStyle = pageTurnStyle
        self.colorMode = colorMode
        self.themePreset = themePreset
    }
}

@MainActor
public final class ReaderSettingsStore: ObservableObject {
    @Published public var settings: ReaderSettings {
        didSet {
            guard !isApplyingExternal else { return }
            persist()
        }
    }

    private let book: Book?
    private let shared: ReaderSettingsStore?
    private let context: ModelContext?
    private let defaults: UserDefaults
    @Published public private(set) var isIndependent: Bool
    @Published public private(set) var isDrafting = false
    public var supportsOverride: Bool { book != nil }

    private var subscription: AnyCancellable?
    private var isApplyingExternal = false
    private var draftSnapshot: (settings: ReaderSettings, isIndependent: Bool)?
    private var saveTask: Task<Void, Never>?

    public init(book: Book, shared: ReaderSettingsStore, context: ModelContext? = nil, defaults: UserDefaults = .standard) {
        self.book = book
        self.shared = shared
        self.context = context
        self.defaults = defaults
        let custom = book.readingPreferences.flatMap { try? JSONDecoder().decode(ReaderSettings.self, from: $0) }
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

    public func setIndependent(_ enabled: Bool) {
        guard let book, let shared else { return }
        if isDrafting {
            isIndependent = enabled
            if !enabled { applyExternal(shared.settings) }
            return
        }
        isIndependent = enabled
        if enabled {
            persist()
        } else {
            book.readingPreferences = nil
            applyExternal(shared.settings)
            scheduleContextSave()
        }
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

    // v2：新增 lineHeight / pageMargins / theme.auto。
    private let defaultsKey = AppConfigKeys.readerSettingsV2.rawKey

    public init(defaults: UserDefaults = .standard) {
        book = nil
        shared = nil
        context = nil
        self.defaults = defaults
        isIndependent = false
        if let data = defaults.data(forKey: defaultsKey),
           let stored = try? JSONDecoder().decode(ReaderSettings.self, from: data)
        {
            settings = stored
        } else {
            settings = ReaderSettings()
        }
    }

    public func reloadFromDefaults() {
        guard book == nil else { return }
        let stored = defaults.data(forKey: defaultsKey)
            .flatMap { try? JSONDecoder().decode(ReaderSettings.self, from: $0) } ?? ReaderSettings()
        applyExternal(stored)
    }

    // MARK: - 同步

    private func sharedSettingsChanged(_ newValue: ReaderSettings) {
        guard !isIndependent, !isDrafting else { return }
        applyExternal(newValue)
    }

    private func applyExternal(_ newValue: ReaderSettings) {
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
            .flatMap({ try? JSONDecoder().decode(ReaderSettings.self, from: $0) }) else { return }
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
                // 草稿中切回全局后提交（或任何非独立写入）都必须清掉书级覆盖，否则备份/重启后会被误判回独立。
                if let book, book.readingPreferences != nil {
                    book.readingPreferences = nil
                }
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

    /// 把应用层设置映射为 Readium EPUBPreferences。
    public func preferences(
        for publication: Publication,
        systemIsDark: Bool,
        screenBrightness: Double = 0.5,
        at date: Date = .now,
        landscape: Bool = false
    ) -> EPUBPreferences {
        let resolvedBackground: Color?
        let resolvedText: Color?
        if settings.customColorsEnabled {
            resolvedBackground = settings.customBackgroundHex.flatMap { Color(hex: $0) }
            resolvedText = settings.customTextColorHex.flatMap { Color(hex: $0) }
        } else if let preset = settings.themePreset {
            let dark = settings.effectiveColorModeIsDark(
                systemIsDark: systemIsDark,
                screenBrightness: screenBrightness,
                at: date
            )
            let palette = preset.palette(isDark: dark)
            resolvedBackground = Color(hex: palette.backgroundHex)
            resolvedText = Color(hex: palette.textHex)
        } else {
            resolvedBackground = nil
            resolvedText = nil
        }

        let columns: ColumnCount = landscape && settings.landscapeTwoColumnsEnabled && !settings.scroll
            ? .two : .one
        // Readium 会把未声明方向的 zh-TW / zh-Hant 推断为 RTL，继而强制竖排滚动，
        // 导致横排小说无法使用分页和边缘点击。明确指定方向的书和固定版式保留原设置。
        let metadata = publication.metadata
        let language = metadata.language?.code.bcp47.lowercased()
        let isTraditionalChinese = language.map {
            $0 == "zh-tw" || $0 == "zh-hk" || $0 == "zh-mo" || $0 == "zh-hant" || $0.hasPrefix("zh-hant-")
        } ?? false
        let useHorizontalDefault = metadata.layout != .fixed && metadata.readingProgression == .auto
            && isTraditionalChinese
        return EPUBPreferences(
            backgroundColor: resolvedBackground,
            columnCount: columns,
            fontFamily: settings.importedFont?.url == nil ? settings.font.fontFamily : "InterLineLocal",
            fontSize: settings.fontSize,
            fontWeight: settings.resolvedFontWeight,
            letterSpacing: settings.activeLetterSpacing,
            lineHeight: settings.activeLineHeight,
            pageMargins: settings.clampedPageMargins,
            paragraphIndent: settings.paragraphIndent?.rem,
            paragraphSpacing: settings.resolvedParagraphSpacing,
            publisherStyles: settings.usePublisherStyles,
            readingProgression: useHorizontalDefault ? .ltr : nil,
            scroll: settings.scroll,
            textAlign: settings.resolvedTextAlign,
            textColor: resolvedText,
            theme: settings.readiumTheme(systemIsDark: systemIsDark, screenBrightness: screenBrightness, at: date)
        )
    }
}
