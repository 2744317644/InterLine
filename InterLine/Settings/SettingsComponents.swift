import SwiftUI
import UIKit

/// 全局「设置」的强类型导航路由，同时服务一级列表、设置内搜索与二级页头卡的统一图标配色。
enum SettingsDestination: Hashable {
    case display
    case shelf
    case ebook
    case comic
    case gestures
    case hud
    case goal
    case cloud
    case storage
    case about

    var symbolName: String {
        switch self {
        case .cloud: return "icloud.fill"
        case .storage: return "internaldrive.fill"
        case .display: return "circle.lefthalf.filled"
        case .shelf: return "books.vertical.fill"
        case .ebook: return "book.closed.fill"
        case .comic: return "photo.stack.fill"
        case .gestures: return "hand.point.up.left.fill"
        case .hud: return "rectangle.bottomthird.inset.filled"
        case .goal: return "flame.fill"
        case .about: return "info.circle.fill"
        }
    }

    var badgeStyle: SettingsBadgeStyle {
        switch self {
        case .cloud:
            return .lightSurface(tint: Color(red: 0.14, green: 0.56, blue: 1.0))
        case .storage:
            return .filled(
                top: Color(red: 0.47, green: 0.47, blue: 0.51),
                bottom: Color(red: 0.30, green: 0.30, blue: 0.34)
            )
        case .display:
            return .filled(
                top: SettingsIconBadge.obsidianTop,
                bottom: SettingsIconBadge.obsidianBottom
            )
        case .shelf:
            return .filled(
                top: Color(red: 0.43, green: 0.42, blue: 0.95),
                bottom: Color(red: 0.29, green: 0.27, blue: 0.84)
            )
        case .ebook:
            return .filled(
                top: Color(red: 0.15, green: 0.58, blue: 1.0),
                bottom: Color(red: 0.00, green: 0.40, blue: 0.90)
            )
        case .comic:
            return .filled(
                top: Color(red: 1.00, green: 0.66, blue: 0.16),
                bottom: Color(red: 0.95, green: 0.42, blue: 0.05)
            )
        case .gestures:
            return .filled(
                top: Color(red: 0.18, green: 0.79, blue: 0.72),
                bottom: Color(red: 0.05, green: 0.60, blue: 0.57)
            )
        case .hud:
            return .filled(
                top: Color(red: 0.77, green: 0.42, blue: 0.94),
                bottom: Color(red: 0.56, green: 0.23, blue: 0.85)
            )
        case .goal:
            return .filled(
                top: Color(red: 1.00, green: 0.33, blue: 0.29),
                bottom: Color(red: 0.87, green: 0.16, blue: 0.22)
            )
        case .about:
            return .filled(
                top: Color(red: 0.57, green: 0.57, blue: 0.61),
                bottom: Color(red: 0.39, green: 0.39, blue: 0.43)
            )
        }
    }
}

/// 系统设置图标底色风格：支持精致双色纵深渐变与类似系统 iCloud 的浅色底彩标风格。
enum SettingsBadgeStyle {
    case filled(top: Color, bottom: Color)
    case lightSurface(tint: Color)

    var shadowTint: Color {
        switch self {
        case .filled(_, let bottom): return bottom
        case .lightSurface(let tint): return tint
        }
    }
}

/// iOS 系统设置标准图标徽章：默认 29×29 连续圆角，带柔和纵深渐变与顶部高光描边；子页头卡可放大至 56×56。
struct SettingsIconBadge: View {
    let icon: String
    let style: SettingsBadgeStyle
    var size: CGFloat = 29

    static let obsidianTop = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.31, alpha: 1)
            : UIColor(white: 0.19, alpha: 1)
    })

    static let obsidianBottom = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.18, alpha: 1)
            : UIColor(white: 0.08, alpha: 1)
    })

    private static let lightBadgeSurface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.20, alpha: 1)
            : UIColor.white
    })

    init(icon: String, style: SettingsBadgeStyle, size: CGFloat = 29) {
        self.icon = icon
        self.style = style
        self.size = size
    }

    init(icon: String, color: Color, size: CGFloat = 29) {
        self.icon = icon
        self.style = .filled(top: color, bottom: color)
        self.size = size
    }

    init(destination: SettingsDestination, size: CGFloat = 29) {
        self.icon = destination.symbolName
        self.style = destination.badgeStyle
        self.size = size
    }

    private var cornerRadius: CGFloat {
        (size * 0.25).rounded()
    }

    private var symbolSize: CGFloat {
        (size * 0.49).rounded()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            switch style {
            case .filled(let top, let bottom):
                shape
                    .fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
                    .overlay {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.32), .white.opacity(0.06), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.6
                        )
                    }
                Image(systemName: icon)
                    .font(.system(size: symbolSize, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.14), radius: 1, y: 0.5)

            case .lightSurface(let tint):
                shape
                    .fill(Self.lightBadgeSurface)
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.6)
                    }
                Image(systemName: icon)
                    .font(.system(size: symbolSize, weight: .medium))
                    .foregroundStyle(tint.gradient)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// iOS 系统设置标准列表行：左侧 29×29 图标徽章 + 标题，分割线精准对齐文字左边缘，保持一级目录清爽留白。
struct SettingsRow: View {
    let title: String
    let destination: SettingsDestination

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBadge(destination: destination)
            Text(title)
                .foregroundStyle(.primary)
                .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
        }
    }
}

/// iOS 18 / 26 系统设置子页标准顶部说明卡：居中大圆角图标 + 粗体标题 + 简短功能介绍。
struct SettingsHeaderCard: View {
    let icon: String
    let style: SettingsBadgeStyle
    let title: String
    let description: String

    init(destination: SettingsDestination, title: String, description: String) {
        self.icon = destination.symbolName
        self.style = destination.badgeStyle
        self.title = title
        self.description = description
    }

    init(icon: String, color: Color, title: String, description: String) {
        self.icon = icon
        self.style = .filled(top: color, bottom: color)
        self.title = title
        self.description = description
    }

    var body: some View {
        Section {
            VStack(spacing: 10) {
                SettingsIconBadge(icon: icon, style: style, size: 56)
                    .shadow(color: style.shadowTint.opacity(0.22), radius: 9, y: 4)
                Text(title)
                    .font(.title2.bold())
                    .multilineTextAlignment(.center)
                Text(description)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 8)
        }
    }
}

/// 本机各目录占用统计，供「数据与存储」页展示与清理后刷新。
struct StorageBreakdown: Equatable, Sendable {
    let books: Int64
    let covers: Int64
    let comicCache: Int64
    let fonts: Int64

    var total: Int64 { books + covers + comicCache + fonts }

    func formatted(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    static func measure() async -> StorageBreakdown {
        let booksDir = BookStorage.booksDirectory
        let coversDir = BookStorage.coversDirectory
        let comicDir = BookStorage.comicPagesRoot
        let fontsDir = ImportedFont.directory
        return await Task.detached(priority: .utility) {
            func bytes(in directory: URL) -> Int64 {
                let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey])
                var total: Int64 = 0
                while let file = files?.nextObject() as? URL {
                    total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
                return total
            }
            return StorageBreakdown(
                books: bytes(in: booksDir),
                covers: bytes(in: coversDir),
                comicCache: bytes(in: comicDir),
                fonts: bytes(in: fontsDir)
            )
        }.value
    }
}

/// 设置内搜索索引条目。
struct SettingsSearchItem: Identifiable, Hashable {
    let id: String
    let title: String
    let path: String
    let icon: String
    let keywords: [String]
    let destination: SettingsDestination
}

/// 设置内全局静态搜索索引：支持中文名称、英文缩写及常见别名。
enum SettingsSearchIndex {
    static let allItems: [SettingsSearchItem] = [
        // 外观
        .init(id: "display.appearance", title: "浅色与深色外观", path: "外观", icon: "circle.lefthalf.filled",
              keywords: ["深色", "暗黑", "浅色", "跟随系统", "外观", "显示", "主题", "dark", "light"], destination: .display),
        .init(id: "display.tint", title: "主题色", path: "外观", icon: "paintpalette.fill",
              keywords: ["颜色", "配色", "海蓝", "松绿", "琥珀", "紫藤", "玫瑰", "强调色"], destination: .display),
        .init(id: "display.brightness", title: "独立阅读亮度", path: "外观 · 亮度", icon: "sun.max.fill",
              keywords: ["亮度", "屏幕亮度", "跟随系统亮度", "护眼"], destination: .display),
        .init(id: "display.highRefresh", title: "高刷锁定", path: "外观 · 刷新率", icon: "gauge.with.needle.fill",
              keywords: ["高刷", "刷新率", "120", "120hz", "promotion", "帧率"], destination: .display),

        // 书架
        .init(id: "shelf.layout", title: "书架布局", path: "书架", icon: "books.vertical.fill",
              keywords: ["紧凑", "标准", "大图", "列表", "网格", "书架样式"], destination: .shelf),
        .init(id: "shelf.lastRead", title: "上次阅读卡片", path: "书架 · 显示内容", icon: "books.vertical.fill",
              keywords: ["继续阅读", "最近阅读", "顶部卡片"], destination: .shelf),
        .init(id: "shelf.rotate", title: "文件夹封面自动轮换", path: "书架 · 显示内容", icon: "books.vertical.fill",
              keywords: ["文件夹", "系列", "轮换", "封面"], destination: .shelf),
        .init(id: "shelf.badges", title: "封面角标", path: "书架 · 显示内容", icon: "books.vertical.fill",
              keywords: ["格式角标", "百分比角标", "进度角标", "epub", "pdf"], destination: .shelf),
        .init(id: "shelf.detailOnOpen", title: "打开书籍时先显示详情页", path: "书架 · 显示内容", icon: "books.vertical.fill",
              keywords: ["详情页", "书籍详情", "直接阅读", "字数"], destination: .shelf),

        // 电子书
        .init(id: "ebook.theme", title: "电子书主题与配色", path: "电子书 · 外观", icon: "book.closed.fill",
              keywords: ["米黄", "护眼", "自定义配色", "背景颜色", "文字颜色", "电子书"], destination: .ebook),
        .init(id: "ebook.autoNight", title: "自动夜间模式", path: "电子书 · 外观", icon: "moon.fill",
              keywords: ["夜间", "定时深色", "晚上", "护眼"], destination: .ebook),
        .init(id: "ebook.typography", title: "字号、字体与排版", path: "电子书 · 排版", icon: "textformat",
              keywords: ["字体", "字号", "行距", "字间距", "缩进", "段距", "对齐", "字重", "原始排版", "东亚排版", "cjk", "衬线", "苹方", "宋体"], destination: .ebook),
        .init(id: "ebook.fonts", title: "导入字体（TTF / OTF）", path: "电子书 · 排版", icon: "textformat",
              keywords: ["导入字体", "自定义字体", "ttf", "otf", "管理字体"], destination: .ebook),
        .init(id: "ebook.page", title: "翻页方式与页边距", path: "电子书 · 页面与翻页", icon: "book.pages",
              keywords: ["分页", "连续滚动", "边距", "上下边距", "横屏双栏", "翻页动画", "自动翻页", "进度单位", "位置", "本章页码"], destination: .ebook),

        // 漫画
        .init(id: "comic.mode", title: "漫画阅读模式与方向", path: "漫画 · 阅读模式", icon: "photo.stack.fill",
              keywords: ["单页", "双页", "对开", "连续纵向", "条漫", "日漫", "从右到左", "rtl", "封面单独一页", "横屏自动双页", "页间距"], destination: .comic),
        .init(id: "comic.image", title: "漫画画质与裁白边", path: "漫画 · 画面与缩放", icon: "sparkles",
              keywords: ["清晰度", "高清", "流畅", "白边", "裁白边", "自动裁白边", "漫画背景", "单页适配", "适宽", "适高"], destination: .comic),
        .init(id: "comic.zoom", title: "漫画双击放大", path: "漫画 · 画面与缩放", icon: "plus.magnifyingglass",
              keywords: ["双击", "放大", "缩放", "倍数", "漫画翻页动画", "自动翻页"], destination: .comic),

        // 手势与操作
        .init(id: "gestures.tapZones", title: "点击区域与九宫格", path: "手势与操作", icon: "hand.point.up.left.fill",
              keywords: ["热区", "点击区域", "九宫格", "翻页区域", "边缘宽度", "自定义比例", "漫画点击区域"], destination: .gestures),
        .init(id: "gestures.volume", title: "音量键翻页", path: "手势与操作 · 实体按键", icon: "speaker.wave.2.fill",
              keywords: ["音量", "实体按键", "按键翻页"], destination: .gestures),
        .init(id: "gestures.screen", title: "屏幕常亮与锁定竖屏", path: "手势与操作 · 屏幕", icon: "lock.rotation",
              keywords: ["常亮", "亮屏", "息屏", "竖屏", "方向锁定", "横屏"], destination: .gestures),
        .init(id: "gestures.haptics", title: "触觉反馈", path: "手势与操作 · 反馈", icon: "hand.point.up.left.fill",
              keywords: ["震动", "振动", "haptic", "反馈"], destination: .gestures),

        // HUD 与状态栏
        .init(id: "hud.settings", title: "沉浸式 HUD 与系统状态栏", path: "HUD 与状态栏", icon: "rectangle.bottomthird.inset.filled",
              keywords: ["hud", "电量", "时间", "进度", "状态栏", "沉浸", "剩余页数"], destination: .hud),

        // 阅读目标
        .init(id: "goal.daily", title: "每日阅读目标", path: "阅读目标", icon: "flame.fill",
              keywords: ["目标", "打卡", "分钟", "统计", "计划"], destination: .goal),

        // 网盘
        .init(id: "cloud.accounts", title: "百度网盘与阿里云盘", path: "网盘导入", icon: "icloud.fill",
              keywords: ["网盘", "百度", "阿里", "云盘", "扫码", "授权", "凭证", "导入"], destination: .cloud),

        // 数据与存储
        .init(id: "storage.usage", title: "存储空间与缓存清理", path: "数据与存储", icon: "internaldrive.fill",
              keywords: ["存储", "空间", "缓存", "清理", "漫画缓存", "占用"], destination: .storage),
        .init(id: "storage.bangumiBatchScrape", title: "批量刮削书库元数据", path: "数据与存储 · 元数据刮削", icon: "sparkles",
              keywords: ["刮削", "bangumi", "元数据", "简介", "批量刮削", "番组计划", "系列"], destination: .storage),
        .init(id: "storage.backup", title: "书架备份与恢复", path: "数据与存储", icon: "internaldrive.fill",
              keywords: ["备份", "导出", "恢复", "迁移", "换机"], destination: .storage),

        // 关于
        .init(id: "about.info", title: "版本与使用帮助", path: "关于行间", icon: "info.circle.fill",
              keywords: ["关于", "版本", "帮助", "readium", "书签", "批量导入"], destination: .about)
    ]

    static func search(_ rawQuery: String) -> [SettingsSearchItem] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let terms = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }

        let scored: [(item: SettingsSearchItem, score: Int)] = allItems.compactMap { item in
            let title = item.title.lowercased()
            let path = item.path.lowercased()
            let keywords = item.keywords.map { $0.lowercased() }

            var score = 0
            for term in terms {
                if title.contains(term) {
                    score += 3
                } else if path.contains(term) {
                    score += 2
                } else if keywords.contains(where: { $0.contains(term) }) {
                    score += 1
                } else {
                    return nil
                }
            }
            return (item, score)
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.item.title < rhs.item.title
            }
            .map(\.item)
    }
}
