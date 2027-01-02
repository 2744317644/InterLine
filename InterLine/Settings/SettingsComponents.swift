import SwiftUI
import UIKit
import InterLineCore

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
    case webdav
    case smb
    case storage
    case about

    var symbolName: String {
        switch self {
        case .cloud: return "icloud.fill"
        case .webdav: return "server.rack"
        case .smb: return "externaldrive.connected.to.line.below"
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
        case .webdav:
            return .filled(
                top: Color(red: 0.20, green: 0.67, blue: 0.86),
                bottom: Color(red: 0.08, green: 0.46, blue: 0.78)
            )
        case .smb:
            return .filled(
                top: Color(red: 0.25, green: 0.52, blue: 0.96),
                bottom: Color(red: 0.14, green: 0.34, blue: 0.82)
            )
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

extension SettingsIconBadge {
    init(destination: SettingsDestination, size: CGFloat = 29) {
        self.init(icon: destination.symbolName, style: destination.badgeStyle, size: size)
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
                let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey, .totalFileAllocatedSizeKey])
                var total: Int64 = 0
                while let file = files?.nextObject() as? URL {
                    // CR-413：目录自身不占文件字节；优先使用磁盘实际分配大小。
                    let values = try? file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .totalFileAllocatedSizeKey])
                    guard values?.isRegularFile == true else { continue }
                    total += Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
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

/// 设置内搜索命中后需要直达的三级子页（CR-412）。
enum SettingsSubpage: String, Hashable {
    case ebookAdvancedTypography
    case ebookImportedFonts
    case comicTapZones
}

/// 设置内搜索索引条目。
struct SettingsSearchItem: Identifiable, Hashable {
    let id: String
    let title: String
    let path: String
    let icon: String
    let keywords: [String]
    let destination: SettingsDestination
    let subpage: SettingsSubpage?

    init(
        id: String,
        title: String,
        path: String,
        icon: String,
        keywords: [String],
        destination: SettingsDestination,
        subpage: SettingsSubpage? = nil
    ) {
        self.id = id
        self.title = title
        self.path = path
        self.icon = icon
        self.keywords = keywords
        self.destination = destination
        self.subpage = subpage
    }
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
              keywords: ["显示上次阅读卡片", "继续阅读", "最近阅读", "顶部卡片"], destination: .shelf),
        .init(id: "shelf.rotate", title: "文件夹封面自动轮换", path: "书架 · 显示内容", icon: "books.vertical.fill",
              keywords: ["文件夹封面自动轮换", "文件夹", "系列", "轮换", "封面"], destination: .shelf),
        .init(id: "shelf.badges", title: "封面角标", path: "书架 · 显示内容", icon: "books.vertical.fill",
              keywords: ["封面格式角标", "封面百分比角标", "格式角标", "百分比角标", "进度角标", "epub", "pdf"], destination: .shelf),
        .init(id: "shelf.detailOnOpen", title: "打开书籍时先显示详情页", path: "书架 · 显示内容", icon: "books.vertical.fill",
              keywords: ["详情页", "书籍详情", "直接阅读", "字数"], destination: .shelf),

        // 电子书
        .init(id: "ebook.theme", title: "电子书主题与配色", path: "电子书 · 外观", icon: "book.closed.fill",
              keywords: ["阅读主题", "主题跟随系统", "自定义配色", "背景颜色", "文字颜色", "电子书", "主题", "米黄", "护眼"], destination: .ebook),
        .init(id: "ebook.autoNight", title: "自动夜间模式", path: "电子书 · 外观", icon: "moon.fill",
              keywords: ["自动夜间", "自动夜间模式", "开始时间", "结束时间", "夜间", "定时深色", "晚上", "护眼"], destination: .ebook),
        .init(id: "ebook.typography", title: "字号、字体与排版", path: "电子书 · 排版", icon: "textformat",
              keywords: ["字体", "字号", "原始排版", "衬线", "苹方", "宋体"], destination: .ebook),
        .init(id: "ebook.advancedTypography", title: "行距与段落", path: "电子书 · 排版 · 行距与段落", icon: "text.alignleft",
              keywords: ["行距", "字间距", "缩进", "段距", "段落间距", "对齐", "对齐方式", "字重", "东亚排版", "行距、字间距与段落", "自定义行距", "自定义字间距", "自定义段落间距", "首行缩进", "东亚排版优化", "cjk"], destination: .ebook, subpage: .ebookAdvancedTypography),
        .init(id: "ebook.fonts", title: "导入字体（TTF / OTF）", path: "电子书 · 排版", icon: "textformat",
              keywords: ["导入字体", "导入字体（TTF / OTF）", "从文件导入字体（TTF / OTF）", "自定义字体", "ttf", "otf", "管理字体"], destination: .ebook),
        .init(id: "ebook.fontsManager", title: "管理导入字体", path: "电子书 · 排版 · 导入字体", icon: "textformat",
              keywords: ["管理导入字体", "导入字体", "自定义字体", "切回内置字体", "当前使用", "ttf", "otf"], destination: .ebook, subpage: .ebookImportedFonts),
        .init(id: "ebook.page", title: "翻页方式与页边距", path: "电子书 · 页面与翻页", icon: "book.pages",
              keywords: ["翻页方式", "页边空白", "上下边距", "页边距", "分页", "连续滚动", "边距", "横屏双栏", "翻页动画", "自动翻页", "翻页间隔", "进度单位", "位置", "本章页码", "卷页", "滑动", "快速淡入淡出", "颜色模式", "无动画"], destination: .ebook),
        .init(id: "ebook.reset", title: "恢复默认设置", path: "电子书", icon: "arrow.counterclockwise",
              keywords: ["恢复排版默认", "恢复外观默认", "恢复全部电子书设置", "恢复默认设置"], destination: .ebook),

        // 漫画
        .init(id: "comic.mode", title: "漫画阅读模式与方向", path: "漫画 · 阅读模式", icon: "photo.stack.fill",
              keywords: ["阅读模式", "单页", "双页", "对开", "连续纵向", "条漫", "日漫", "从右到左", "从右到左（日漫）", "rtl", "封面单独一页", "横屏自动双页", "页间距"], destination: .comic),
        .init(id: "comic.image", title: "漫画画质与裁白边", path: "漫画 · 画面", icon: "sparkles",
              keywords: ["画面", "背景颜色", "图片清晰度", "清晰度", "高清", "流畅", "白边", "裁白边", "自动裁白边", "漫画背景", "单页适配", "适宽", "适高"], destination: .comic),
        .init(id: "comic.zoom", title: "漫画翻页效果与双击放大", path: "漫画 · 适配与缩放 / 翻页", icon: "plus.magnifyingglass",
              keywords: ["适配与缩放", "翻页", "翻页效果", "单页适配", "完整显示", "适宽", "适高", "双击", "双击放大", "放大", "缩放", "倍数", "放大倍数", "漫画翻页动画", "漫画卷页", "卷页", "滑动", "无动画", "自动翻页", "翻页间隔"], destination: .comic),
        .init(id: "comic.reset", title: "恢复漫画默认设置", path: "漫画", icon: "arrow.counterclockwise",
              keywords: ["恢复漫画默认设置", "恢复默认设置"], destination: .comic),

        // 手势与操作
        .init(id: "gestures.tapZones", title: "点击区域与九宫格", path: "手势与操作", icon: "hand.point.up.left.fill",
              keywords: ["热区", "点击区域", "九宫格", "翻页区域", "边缘宽度", "自定义比例"], destination: .gestures),
        .init(id: "gestures.comicTapZones", title: "漫画点击区域", path: "手势与操作 · 点击区域 · 漫画点击区域", icon: "hand.point.up.left.fill",
              keywords: ["漫画点击区域", "九宫格", "点击区域", "热区", "翻页区域", "边缘宽度", "自定义比例", "独立配置"], destination: .gestures, subpage: .comicTapZones),
        .init(id: "gestures.volume", title: "音量键翻页", path: "手势与操作 · 实体按键", icon: "speaker.wave.2.fill",
              keywords: ["音量", "实体按键", "按键翻页"], destination: .gestures),
        .init(id: "gestures.screen", title: "屏幕常亮与锁定竖屏", path: "手势与操作 · 屏幕", icon: "lock.rotation",
              keywords: ["阅读时保持屏幕常亮", "锁定竖屏", "常亮", "亮屏", "息屏", "竖屏", "方向锁定", "横屏"], destination: .gestures),
        .init(id: "gestures.haptics", title: "触觉反馈", path: "手势与操作 · 反馈", icon: "hand.point.up.left.fill",
              keywords: ["震动", "振动", "haptic", "反馈"], destination: .gestures),

        // HUD 与状态栏
        .init(id: "hud.settings", title: "沉浸式 HUD 与系统状态栏", path: "HUD 与状态栏", icon: "rectangle.bottomthird.inset.filled",
              keywords: ["hud", "沉浸式 HUD", "系统状态栏", "显示进度", "显示电量", "显示时间", "进度显示", "电量显示", "状态栏", "状态行", "电量", "时间", "进度", "沉浸", "剩余页数"], destination: .hud),

        // 阅读目标
        .init(id: "goal.daily", title: "每日阅读目标", path: "阅读目标", icon: "flame.fill",
              keywords: ["每日阅读目标", "开启每日阅读目标", "每日目标", "目标", "打卡", "分钟", "统计", "计划"], destination: .goal),

        // 网盘与 WebDAV
        .init(id: "cloud.accounts", title: "百度网盘与阿里云盘", path: "网盘导入", icon: "icloud.fill",
              keywords: ["网盘", "百度", "阿里", "云盘", "扫码", "授权", "凭证", "导入"], destination: .cloud),
        .init(id: "webdav.servers", title: "WebDAV 服务器与导入", path: "WebDAV", icon: "server.rack",
              keywords: ["webdav", "坚果云", "群晖", "nas", "alist", "openlist", "nextcloud", "服务器", "导入"], destination: .webdav),
        .init(id: "webdav.sync", title: "WebDAV 跨设备进度同步", path: "WebDAV · 同步与备份", icon: "arrow.triangle.2.circlepath",
              keywords: ["webdav", "同步", "跨设备", "进度同步", "自动同步", "书签同步", "云端备份", "增量备份"], destination: .webdav),
        .init(id: "smb.servers", title: "SMB 局域网共享与导入", path: "SMB 共享", icon: "externaldrive.connected.to.line.below",
              keywords: ["smb", "samba", "cifs", "局域网", "共享", "共享文件夹", "nas", "群晖", "极空间", "绿联", "windows", "mac", "bonjour"], destination: .smb),

        // 数据与存储
        .init(id: "storage.usage", title: "存储空间与缓存清理", path: "数据与存储", icon: "internaldrive.fill",
              keywords: ["存储", "空间", "缓存", "清理", "漫画缓存", "占用"], destination: .storage),
        .init(id: "storage.bangumiBatchScrape", title: "批量刮削书库元数据", path: "数据与存储 · 元数据刮削与导出", icon: "sparkles",
              keywords: ["刮削", "bangumi", "元数据", "简介", "批量刮削", "番组计划", "系列"], destination: .storage),
        .init(id: "storage.bookExport", title: "导出带元数据的书本", path: "数据与存储 · 元数据刮削与导出", icon: "square.and.arrow.up",
              keywords: ["导出", "书本导出", "epub", "元数据", "写回", "标签", "卷号"], destination: .storage),
        .init(id: "storage.backup", title: "书架备份与恢复", path: "数据与存储", icon: "internaldrive.fill",
              keywords: ["备份", "导出", "恢复", "迁移", "换机"], destination: .storage),

        // 关于
        .init(id: "about.info", title: "版本与使用帮助", path: "关于行间", icon: "info.circle.fill",
              keywords: ["关于", "版本", "帮助", "readium", "书签", "批量导入"], destination: .about),
        .init(id: "about.diagnostics", title: "诊断日志与导出", path: "关于行间 · 诊断", icon: "doc.text.magnifyingglass",
              keywords: ["日志", "诊断", "诊断日志", "导出日志", "卷页日志", "排查", "反馈"], destination: .about)
    ]

    static func search(_ rawQuery: String) -> [SettingsSearchItem] {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let terms = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        guard !terms.isEmpty else { return [] }

        let scored: [(index: Int, item: SettingsSearchItem, score: Int)] = allItems.enumerated().compactMap { index, item in
            let title = item.title.lowercased()
            let path = item.path.lowercased()
            let keywords = item.keywords.map { $0.lowercased() }

            var score = 0
            for term in terms {
                if title.contains(term) {
                    score += 5
                } else if path.contains(term) {
                    score += 4
                } else if keywords.contains(term) {
                    score += 3
                } else if keywords.contains(where: { $0.contains(term) }) {
                    score += 2
                } else if keywords.contains(where: { $0.count >= 2 && term.contains($0) }) {
                    score += 1
                } else {
                    return nil
                }
            }
            return (index, item, score)
        }
        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.index < rhs.index
            }
            .map(\.item)
    }
}
