import SwiftUI

/// 全局「设置」的强类型导航路由，同时服务一级列表与设置内搜索结果直达。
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
}

/// iOS 系统设置标准图标徽章：默认 29×29 连续圆角 7pt，子页头卡可放大至 56×56。
struct SettingsIconBadge: View {
    let icon: String
    let color: Color
    var size: CGFloat = 29

    private var cornerRadius: CGFloat {
        (size * 0.24).rounded()
    }

    private var symbolSize: CGFloat {
        (size * 0.52).rounded()
    }

    var body: some View {
        Image(systemName: icon)
            .font(.system(size: symbolSize, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// iOS 系统设置标准列表行：左侧 29×29 图标徽章、中间标题、右侧灰色状态摘要，分割线精准对齐文字左边缘。
struct SettingsRow: View {
    let title: String
    let icon: String
    let color: Color
    var detail: String = ""

    var body: some View {
        HStack(spacing: 12) {
            SettingsIconBadge(icon: icon, color: color)
            Text(title)
                .foregroundStyle(.primary)
                .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
            Spacer(minLength: 8)
            if !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

/// iOS 18 / 26 系统设置子页标准顶部说明卡：居中大圆角图标 + 粗体标题 + 简短功能介绍。
struct SettingsHeaderCard: View {
    let icon: String
    let color: Color
    let title: String
    let description: String

    var body: some View {
        Section {
            VStack(spacing: 10) {
                SettingsIconBadge(icon: icon, color: color, size: 56)
                    .shadow(color: color.opacity(0.22), radius: 8, y: 4)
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

/// 本机各目录占用统计，供设置首页概览卡与「数据与存储」页共用。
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
    let colorName: String
    let keywords: [String]
    let destination: SettingsDestination

    var tintColor: Color {
        switch colorName {
        case "blue": return .blue
        case "indigo": return .indigo
        case "orange": return .orange
        case "teal": return .teal
        case "purple": return .purple
        case "pink": return .pink
        case "cyan": return .cyan
        case "green": return .green
        default: return .gray
        }
    }
}

/// 设置内全局静态搜索索引：支持中文名称、英文缩写及常见别名。
enum SettingsSearchIndex {
    static let allItems: [SettingsSearchItem] = [
        // 显示与外观
        .init(id: "display.appearance", title: "浅色与深色外观", path: "显示与外观", icon: "sun.max.fill", colorName: "blue",
              keywords: ["深色", "暗黑", "浅色", "跟随系统", "外观", "主题", "dark", "light"], destination: .display),
        .init(id: "display.tint", title: "主题色", path: "显示与外观", icon: "paintpalette.fill", colorName: "blue",
              keywords: ["颜色", "配色", "海蓝", "松绿", "琥珀", "紫藤", "玫瑰", "强调色"], destination: .display),
        .init(id: "display.brightness", title: "独立阅读亮度", path: "显示与外观 · 亮度", icon: "sun.max.fill", colorName: "blue",
              keywords: ["亮度", "屏幕亮度", "跟随系统亮度", "护眼"], destination: .display),
        .init(id: "display.highRefresh", title: "高刷锁定", path: "显示与外观 · 刷新率", icon: "gauge.with.needle.fill", colorName: "blue",
              keywords: ["高刷", "刷新率", "120", "120hz", "promotion", "帧率"], destination: .display),

        // 书架
        .init(id: "shelf.layout", title: "书架布局", path: "书架", icon: "books.vertical.fill", colorName: "indigo",
              keywords: ["紧凑", "标准", "大图", "列表", "网格", "书架样式"], destination: .shelf),
        .init(id: "shelf.lastRead", title: "上次阅读卡片", path: "书架 · 显示内容", icon: "books.vertical.fill", colorName: "indigo",
              keywords: ["继续阅读", "最近阅读", "顶部卡片"], destination: .shelf),
        .init(id: "shelf.rotate", title: "文件夹封面自动轮换", path: "书架 · 显示内容", icon: "books.vertical.fill", colorName: "indigo",
              keywords: ["文件夹", "系列", "轮换", "封面"], destination: .shelf),
        .init(id: "shelf.badges", title: "封面角标", path: "书架 · 显示内容", icon: "books.vertical.fill", colorName: "indigo",
              keywords: ["格式角标", "百分比角标", "进度角标", "epub", "pdf"], destination: .shelf),
        .init(id: "shelf.detailOnOpen", title: "打开书籍时先显示详情页", path: "书架 · 显示内容", icon: "books.vertical.fill", colorName: "indigo",
              keywords: ["详情页", "书籍详情", "直接阅读", "字数"], destination: .shelf),

        // 电子书
        .init(id: "ebook.theme", title: "电子书主题与配色", path: "电子书 · 外观", icon: "book.fill", colorName: "blue",
              keywords: ["米黄", "护眼", "自定义配色", "背景颜色", "文字颜色", "电子书"], destination: .ebook),
        .init(id: "ebook.autoNight", title: "自动夜间模式", path: "电子书 · 外观", icon: "moon.fill", colorName: "blue",
              keywords: ["夜间", "定时深色", "晚上", "护眼"], destination: .ebook),
        .init(id: "ebook.typography", title: "字号、字体与排版", path: "电子书 · 排版", icon: "textformat", colorName: "blue",
              keywords: ["字体", "字号", "行距", "字间距", "缩进", "段距", "对齐", "字重", "原始排版", "东亚排版", "cjk", "衬线", "苹方", "宋体"], destination: .ebook),
        .init(id: "ebook.fonts", title: "导入字体（TTF / OTF）", path: "电子书 · 排版", icon: "textformat", colorName: "blue",
              keywords: ["导入字体", "自定义字体", "ttf", "otf", "管理字体"], destination: .ebook),
        .init(id: "ebook.page", title: "翻页方式与页边距", path: "电子书 · 页面与翻页", icon: "book.pages", colorName: "blue",
              keywords: ["分页", "连续滚动", "边距", "上下边距", "横屏双栏", "翻页动画", "自动翻页", "进度单位", "位置", "本章页码"], destination: .ebook),

        // 漫画
        .init(id: "comic.mode", title: "漫画阅读模式与方向", path: "漫画 · 阅读模式", icon: "rectangle.split.2x1.fill", colorName: "orange",
              keywords: ["单页", "双页", "对开", "连续纵向", "条漫", "日漫", "从右到左", "rtl", "封面单独一页", "横屏自动双页", "页间距"], destination: .comic),
        .init(id: "comic.image", title: "漫画画质与裁白边", path: "漫画 · 画面与缩放", icon: "sparkles", colorName: "orange",
              keywords: ["清晰度", "高清", "流畅", "白边", "裁白边", "自动裁白边", "漫画背景", "单页适配", "适宽", "适高"], destination: .comic),
        .init(id: "comic.zoom", title: "漫画双击放大", path: "漫画 · 画面与缩放", icon: "plus.magnifyingglass", colorName: "orange",
              keywords: ["双击", "放大", "缩放", "倍数", "漫画翻页动画", "自动翻页"], destination: .comic),

        // 手势与操作
        .init(id: "gestures.tapZones", title: "点击区域与九宫格", path: "手势与操作", icon: "hand.tap.fill", colorName: "teal",
              keywords: ["热区", "点击区域", "九宫格", "翻页区域", "边缘宽度", "自定义比例", "漫画点击区域"], destination: .gestures),
        .init(id: "gestures.volume", title: "音量键翻页", path: "手势与操作 · 实体按键", icon: "speaker.wave.2.fill", colorName: "teal",
              keywords: ["音量", "实体按键", "按键翻页"], destination: .gestures),
        .init(id: "gestures.screen", title: "屏幕常亮与锁定竖屏", path: "手势与操作 · 屏幕", icon: "lock.rotation", colorName: "teal",
              keywords: ["常亮", "亮屏", "息屏", "竖屏", "方向锁定", "横屏"], destination: .gestures),
        .init(id: "gestures.haptics", title: "触觉反馈", path: "手势与操作 · 反馈", icon: "hand.tap.fill", colorName: "teal",
              keywords: ["震动", "振动", "haptic", "反馈"], destination: .gestures),

        // HUD 与状态栏
        .init(id: "hud.settings", title: "沉浸式 HUD 与系统状态栏", path: "HUD 与状态栏", icon: "rectangle.grid.1x2.fill", colorName: "purple",
              keywords: ["hud", "电量", "时间", "进度", "状态栏", "沉浸", "剩余页数"], destination: .hud),

        // 阅读目标
        .init(id: "goal.daily", title: "每日阅读目标", path: "阅读目标", icon: "flame.fill", colorName: "pink",
              keywords: ["目标", "打卡", "分钟", "统计", "计划"], destination: .goal),

        // 网盘
        .init(id: "cloud.accounts", title: "百度网盘与阿里云盘", path: "网盘导入", icon: "icloud.and.arrow.down.fill", colorName: "cyan",
              keywords: ["网盘", "百度", "阿里", "云盘", "扫码", "授权", "凭证", "导入"], destination: .cloud),

        // 数据与存储
        .init(id: "storage.usage", title: "存储空间与缓存清理", path: "数据与存储", icon: "externaldrive.fill", colorName: "gray",
              keywords: ["存储", "空间", "缓存", "清理", "漫画缓存", "占用"], destination: .storage),
        .init(id: "storage.backup", title: "书架备份与恢复", path: "数据与存储", icon: "externaldrive.fill", colorName: "gray",
              keywords: ["备份", "导出", "恢复", "迁移", "换机"], destination: .storage),

        // 关于
        .init(id: "about.info", title: "版本与使用帮助", path: "关于行间", icon: "info.circle.fill", colorName: "gray",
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
