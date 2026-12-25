import SwiftData
import SwiftUI

struct SettingsView: View {
    @Query private var allBooks: [Book]
    @EnvironmentObject private var reader: ReaderSettingsStore
    @EnvironmentObject private var comics: ComicSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @EnvironmentObject private var cloud: CloudDriveStore
    @EnvironmentObject private var pendingDeletion: PendingDeletion
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("app.theme") private var appTheme = "auto"
    @AppStorage("shelf.style") private var shelfStyle = "标准"
    @AppStorage("reader.statusBarMode") private var statusBarMode: ReaderStatusBarMode = .immersive
    @AppStorage("stats.dailyGoalMinutes") private var dailyGoalMinutes = 0

    @State private var path = NavigationPath()
    @State private var searchText = ""
    @State private var storage: StorageBreakdown?

    private var visibleBooks: [Book] {
        allBooks.filter { !pendingDeletion.hiddenBookIDs.contains($0.id) }
    }

    private var bookCount: Int {
        visibleBooks.filter { $0.contentKind == "book" }.count
    }

    private var comicCount: Int {
        visibleBooks.filter { $0.contentKind == "comic" }.count
    }

    private var appearanceSummary: String {
        switch appTheme {
        case "light": return "浅色"
        case "dark": return "深色"
        default: return "跟随系统"
        }
    }

    private var goalSummary: String {
        dailyGoalMinutes > 0 ? "\(dailyGoalMinutes) 分钟/天" : "关闭"
    }

    private var signedInProviders: String {
        let names = CloudProvider.allCases.filter { cloud.isSignedIn($0) }.map(\.displayName)
        return names.isEmpty ? "未登录" : names.joined(separator: "、")
    }

    private var storageSummary: String {
        guard let storage else { return "" }
        return storage.formatted(storage.total)
    }

    private var overviewSubtitle: String {
        var parts = ["\(bookCount) 本书", "\(comicCount) 部漫画"]
        if let storage {
            parts.append(storage.formatted(storage.total))
        }
        return parts.joined(separator: " · ")
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    private var searchResults: [SettingsSearchItem] {
        SettingsSearchIndex.search(searchText)
    }

    private var isSearching: Bool {
        !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if isSearching {
                    searchResultList
                } else {
                    mainSettingsList
                }
            }
            .navigationTitle("设置")
            .searchable(text: $searchText, prompt: "搜索")
            .navigationDestination(for: SettingsDestination.self) { destination in
                destinationView(for: destination)
            }
        }
        .task {
            storage = await StorageBreakdown.measure()
        }
        .onChange(of: allBooks.count) { _, _ in
            Task { storage = await StorageBreakdown.measure() }
        }
    }

    // MARK: - 一级设置首页

    private var mainSettingsList: some View {
        List {
            // 顶部概览头卡（对标 iOS 系统设置首卡）
            Section {
                NavigationLink(value: SettingsDestination.storage) {
                    HStack(spacing: 14) {
                        SettingsIconBadge(icon: "books.vertical.fill", color: .accentColor, size: 52)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("行间书库")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(overviewSubtitle)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                NavigationLink(value: SettingsDestination.display) {
                    SettingsRow(title: "显示与外观", icon: "sun.max.fill", color: .blue, detail: appearanceSummary)
                }
                NavigationLink(value: SettingsDestination.shelf) {
                    SettingsRow(title: "书架", icon: "books.vertical.fill", color: .indigo, detail: shelfStyle)
                }
            }

            Section {
                NavigationLink(value: SettingsDestination.ebook) {
                    SettingsRow(
                        title: "电子书",
                        icon: "book.fill",
                        color: .blue,
                        detail: reader.settings.themeDescription(systemIsDark: colorScheme == .dark)
                    )
                }
                NavigationLink(value: SettingsDestination.comic) {
                    SettingsRow(
                        title: "漫画",
                        icon: "rectangle.split.2x1.fill",
                        color: .orange,
                        detail: comics.settings.layout.displayName
                    )
                }
                NavigationLink(value: SettingsDestination.gestures) {
                    SettingsRow(
                        title: "手势与操作",
                        icon: "hand.tap.fill",
                        color: .teal,
                        detail: interaction.layout.preset.displayName
                    )
                }
                NavigationLink(value: SettingsDestination.hud) {
                    SettingsRow(
                        title: "HUD 与状态栏",
                        icon: "rectangle.grid.1x2.fill",
                        color: .purple,
                        detail: statusBarMode.displayName
                    )
                }
            }

            Section {
                NavigationLink(value: SettingsDestination.goal) {
                    SettingsRow(title: "阅读目标", icon: "flame.fill", color: .pink, detail: goalSummary)
                }
                NavigationLink(value: SettingsDestination.cloud) {
                    SettingsRow(title: "网盘导入", icon: "icloud.and.arrow.down.fill", color: .cyan, detail: signedInProviders)
                }
            }

            Section {
                NavigationLink(value: SettingsDestination.storage) {
                    SettingsRow(title: "数据与存储", icon: "externaldrive.fill", color: .gray, detail: storageSummary)
                }
                NavigationLink(value: SettingsDestination.about) {
                    SettingsRow(title: "关于行间", icon: "info.circle.fill", color: .gray, detail: appVersion)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - 设置搜索结果

    @ViewBuilder
    private var searchResultList: some View {
        if searchResults.isEmpty {
            ContentUnavailableView.search(text: searchText.trimmingCharacters(in: .whitespacesAndNewlines))
        } else {
            List {
                ForEach(searchResults) { item in
                    NavigationLink(value: item.destination) {
                        HStack(spacing: 12) {
                            SettingsIconBadge(icon: item.icon, color: item.tintColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title)
                                    .foregroundStyle(.primary)
                                Text(item.path)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    @ViewBuilder
    private func destinationView(for destination: SettingsDestination) -> some View {
        switch destination {
        case .display:
            DisplayAppearanceSettings()
        case .shelf:
            ShelfSettingsView()
        case .ebook:
            GlobalEbookSettingsView()
        case .comic:
            GlobalComicSettingsView(settingsStore: comics)
        case .gestures:
            GesturesAndActionsSettings()
        case .hud:
            ReadingHUDSettings(showsHeader: true)
                .navigationTitle("HUD 与状态栏")
                .navigationBarTitleDisplayMode(.inline)
        case .goal:
            ReadingGoalSettingsView()
        case .cloud:
            CloudAccountsView()
        case .storage:
            StorageSettings()
        case .about:
            AboutView()
        }
    }
}

// MARK: - 全局外观工具

enum AppAppearance {
    static let tints = ["默认", "海蓝", "松绿", "琥珀", "紫藤", "玫瑰"]
    static func color(_ name: String) -> Color {
        switch name {
        case "海蓝": return .blue
        case "松绿": return .teal
        case "琥珀": return .orange
        case "紫藤": return .purple
        case "玫瑰": return .pink
        default: return .accentColor
        }
    }

    static func width(_ style: String) -> CGFloat {
        switch style {
        case "紧凑": return 80
        case "大图": return 138
        case "列表": return 54
        default: return 110
        }
    }

    static func columns(_ style: String) -> [GridItem] {
        style == "列表" ? [GridItem(.flexible())] : [GridItem(.adaptive(minimum: width(style)), spacing: 16, alignment: .top)]
    }
}

// MARK: - 显示与外观（仿 iOS「显示与亮度」）

private struct DisplayAppearanceSettings: View {
    @EnvironmentObject private var highRefresh: HighRefreshManager
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("app.theme") private var theme = "auto"
    @AppStorage("app.tint") private var tint = "默认"
    @State private var appearanceTapTick = 0

    private var isAutomatic: Binding<Bool> {
        Binding(
            get: { theme == "auto" },
            set: { auto in
                theme = auto ? "auto" : (colorScheme == .dark ? "dark" : "light")
            }
        )
    }

    private var effectiveIsDark: Bool {
        theme == "dark" || (theme == "auto" && colorScheme == .dark)
    }

    var body: some View {
        Form {
            SettingsHeaderCard(
                icon: "sun.max.fill",
                color: .blue,
                title: "显示与外观",
                description: "调整应用的明暗外观、主题色、阅读独立亮度与 ProMotion 刷新率策略。"
            )

            Section("外观") {
                HStack(spacing: 24) {
                    appearanceCard(title: "浅色", dark: false, selected: !effectiveIsDark) {
                        if effectiveIsDark || theme == "auto" { appearanceTapTick += 1 }
                        theme = "light"
                    }
                    appearanceCard(title: "深色", dark: true, selected: effectiveIsDark) {
                        if !effectiveIsDark || theme == "auto" { appearanceTapTick += 1 }
                        theme = "dark"
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .appSensoryFeedback(.selection, trigger: appearanceTapTick)

                Toggle("跟随系统", isOn: isAutomatic)
            }

            Section("主题色") {
                HStack {
                    ForEach(AppAppearance.tints, id: \.self) { name in
                        let isSelected = name == tint
                        Button {
                            tint = name
                        } label: {
                            Circle().fill(AppAppearance.color(name).gradient)
                                .frame(width: 30, height: 30)
                                .overlay {
                                    Image(systemName: "checkmark")
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .scaleEffect(isSelected ? 1 : 0.6)
                                        .opacity(isSelected ? 1 : 0)
                                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isSelected)
                                }
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(NoFlashButtonStyle())
                        .accessibilityLabel(name)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .appSensoryFeedback(.selection, trigger: tint)
            }

            Section {
                ReadingBrightnessControls(livePreview: false)
            } header: {
                Text("阅读亮度")
            } footer: {
                Text("关闭跟随系统或拖动滑杆即可启用独立阅读亮度，仅在阅读时生效，退出阅读后自动恢复系统亮度。")
            }

            Section {
                Toggle(isOn: $highRefresh.isEnabled) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("高刷锁定")
                        Text("仅限非阅读界面")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("刷新率")
            } footer: {
                Text("开启后，书架、系列与设置等非阅读界面尽量锁定在 ProMotion 最高刷新率；进入电子书或漫画阅读时自动暂停。低电量模式或系统「限制帧速率」开启时由系统接管。")
            }
        }
        .navigationTitle("显示与外观")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func appearanceCard(title: String, dark: Bool, selected: Bool, action: @escaping () -> Void) -> some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button(action: action) {
            VStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(dark ? Color(red: 0.11, green: 0.11, blue: 0.13) : Color(red: 0.95, green: 0.95, blue: 0.97))

                    VStack(spacing: 6) {
                        HStack(spacing: 5) {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.accentColor.opacity(dark ? 0.85 : 0.78))
                                .frame(width: 22, height: 30)
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(dark ? Color.white.opacity(0.18) : Color.black.opacity(0.10))
                                .frame(width: 22, height: 30)
                        }
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(dark ? Color.white.opacity(0.14) : Color.black.opacity(0.08))
                            .frame(width: 49, height: 10)
                    }
                }
                .frame(width: 72, height: 104)
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(
                        selected ? Color.accentColor : Color.primary.opacity(0.14),
                        lineWidth: selected ? 2.5 : 1
                    )
                }

                Text(title)
                    .font(.subheadline)
                    .foregroundStyle(.primary)

                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary.opacity(0.45))
            }
        }
        .buttonStyle(NoFlashButtonStyle())
        .accessibilityLabel("\(title)外观")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

// MARK: - 书架设置

private struct ShelfSettingsView: View {
    @AppStorage("shelf.style") private var style = "标准"
    @AppStorage("shelf.lastReadCard") private var lastReadCard = true
    @AppStorage("shelf.showFormatBadge") private var showFormatBadge = true
    @AppStorage("shelf.showProgressBadge") private var showProgressBadge = false
    @AppStorage("shelf.rotateFolderCover") private var rotateFolderCover = true
    @AppStorage("library.detailOnOpen") private var detailOnOpen = true

    var body: some View {
        Form {
            SettingsHeaderCard(
                icon: "books.vertical.fill",
                color: .indigo,
                title: "书架",
                description: "控制书库、系列与漫画书架的网格密度、封面角标与继续阅读卡片。"
            )

            Section {
                Picker("书架布局", selection: $style) {
                    ForEach(["紧凑", "标准", "大图", "列表"], id: \.self) { Text($0) }
                }
                .pickerStyle(.segmented)
                .appSensoryFeedback(.selection, trigger: style)
            } header: {
                Text("布局")
            } footer: {
                Text("同时应用于书库、系列和漫画。")
            }

            Section {
                Toggle("显示上次阅读卡片", isOn: $lastReadCard)
                Toggle("文件夹封面自动轮换", isOn: $rotateFolderCover)
                Toggle("封面格式角标", isOn: $showFormatBadge)
                Toggle("封面百分比角标", isOn: $showProgressBadge)
                Toggle("打开书籍时先显示详情页", isOn: $detailOnOpen)
            } header: {
                Text("显示内容")
            } footer: {
                Text("阅读进度默认以封面底部细进度条展示，读完显示勾选标记；开启百分比角标后会在封面额外显示数字进度。关闭「打开书籍时先显示详情页」后，点击书籍会直接进入阅读器。")
            }
        }
        .navigationTitle("书架")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 手势与操作（全局统一入口，消除重复）

private struct GesturesAndActionsSettings: View {
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @AppStorage("reading.awake") private var awake = false
    @AppStorage("reading.edge") private var edge = 0.3
    @AppStorage("reading.volumeKeys") private var volumeKeys = false
    @AppStorage("app.haptics") private var haptics = true

    var body: some View {
        Form {
            SettingsHeaderCard(
                icon: "hand.tap.fill",
                color: .teal,
                title: "手势与操作",
                description: "统一配置电子书与漫画的点击热区、实体音量键翻页、屏幕常亮、方向锁定与触觉反馈。"
            )

            Section {
                Picker("点击区域", selection: $interaction.layout.preset) {
                    ForEach(ReaderTapZonePreset.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .appSensoryFeedback(.selection, trigger: interaction.layout.preset)
                if interaction.layout.preset == .standard {
                    GeometryReader { g in
                        HStack(spacing: 0) {
                            Text("翻页").frame(width: g.size.width * CGFloat(edge))
                            Text("工具栏").frame(maxWidth: .infinity).background(.background)
                            Text("翻页").frame(width: g.size.width * CGFloat(edge))
                        }
                        .font(.caption)
                        .padding(.vertical, 16)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                    }
                    .frame(height: 50)
                    Slider(value: $edge, in: 0.15...0.4, step: 0.05)
                        .appSensoryFeedback(.selection, trigger: edge)
                    Text("左右各 \(Int((edge * 100).rounded()))%，电子书与漫画分页阅读时生效。")
                        .foregroundStyle(.secondary)
                        .font(.footnote)
                } else {
                    ReaderTapZoneGridEditor(layout: $interaction.layout)
                        .padding(.vertical, 4)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    Text("点击对应区域执行所选操作；连续滚动或条漫阅读时点击仍只切换工具栏。")
                        .foregroundStyle(.secondary)
                        .font(.footnote)
                }
                NavigationLink {
                    ComicTapZoneDetailView()
                } label: {
                    LabeledContent("漫画点击区域", value: interaction.hasComicOverride ? "独立配置" : "与电子书共用")
                }
            } header: {
                Text("点击区域")
            } footer: {
                Text(interaction.hasComicOverride ? "当前九宫格仅用于电子书，漫画使用独立配置；左右边缘宽度仍共用。" : "电子书与漫画分页阅读时共用当前点击区域。")
            }

            Section {
                Toggle("音量键翻页", isOn: $volumeKeys)
            } header: {
                Text("实体按键")
            } footer: {
                Text("音量减为下一页，音量加为上一页；电子书与漫画阅读时生效，停止阅读后恢复系统音量。")
            }

            Section("屏幕") {
                Toggle("阅读时保持屏幕常亮", isOn: $awake)
                ReadingPortraitLockToggle()
            }

            Section {
                Toggle("触觉反馈", isOn: $haptics)
            } header: {
                Text("反馈")
            } footer: {
                Text("控制书架操作、设置选项切换、滑杆调节、书签与进度条拖动时的轻微震动反馈。")
            }
        }
        .navigationTitle("手势与操作")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct ComicTapZoneDetailView: View {
    var body: some View {
        Form {
            Section {
                ComicTapZoneSettings()
            } header: {
                Text("漫画点击区域")
            }
        }
        .navigationTitle("漫画点击区域")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 每日阅读目标

private struct ReadingGoalSettingsView: View {
    @AppStorage("stats.dailyGoalMinutes") private var dailyGoalMinutes = 0
    private let presets = [15, 30, 45, 60]

    private var dailyGoalEnabled: Binding<Bool> {
        Binding(
            get: { dailyGoalMinutes > 0 },
            set: { enabled in
                dailyGoalMinutes = enabled ? max(dailyGoalMinutes, 30) : 0
            }
        )
    }

    var body: some View {
        Form {
            SettingsHeaderCard(
                icon: "flame.fill",
                color: .pink,
                title: "阅读目标",
                description: "设定每日阅读时长目标，并在「统计」页追踪每日达成情况与连续阅读天数。"
            )

            Section {
                Toggle("开启每日阅读目标", isOn: dailyGoalEnabled)
                if dailyGoalMinutes > 0 {
                    Stepper(value: $dailyGoalMinutes, in: 5...240, step: 5) {
                        LabeledContent("每日目标", value: "\(dailyGoalMinutes) 分钟")
                    }
                    HStack(spacing: 8) {
                        ForEach(presets, id: \.self) { minutes in
                            let selected = dailyGoalMinutes == minutes
                            Button {
                                dailyGoalMinutes = minutes
                            } label: {
                                Text("\(minutes) 分钟")
                                    .font(.footnote.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(
                                        selected ? Color.accentColor : Color.primary.opacity(0.08),
                                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    )
                                    .foregroundStyle(selected ? .white : .primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } footer: {
                Text("电子书与漫画的阅读时长都会计入今日进度。")
            }
            .appSensoryFeedback(.selection, trigger: dailyGoalMinutes) { old, new in
                old > 0 && new > 0
            }
        }
        .navigationTitle("阅读目标")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - 阅读常亮修饰器

private struct ReadingAwake: ViewModifier {
    @AppStorage("reading.awake") private var awake = false
    @Environment(\.scenePhase) private var phase
    func body(content: Content) -> some View {
        content.onChange(of: phase, initial: true) { _, new in
            UIApplication.shared.isIdleTimerDisabled = awake && new == .active
        }
        .onChange(of: awake) { _, enabled in UIApplication.shared.isIdleTimerDisabled = enabled && phase == .active }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

extension View {
    func readingAwake() -> some View { modifier(ReadingAwake()) }
}

// MARK: - 关于行间

private struct AboutView: View {
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
    }

    var body: some View {
        Form {
            SettingsHeaderCard(
                icon: "book.pages.fill",
                color: .accentColor,
                title: "行间 · InterLine",
                description: "面向 iOS 的本地 EPUB 与漫画阅读器，所有书籍、进度与设置均保存在本机。"
            )

            Section {
                LabeledContent("版本", value: version)
                LabeledContent("电子书引擎", value: "Readium Swift Toolkit")
            }

            Section("使用帮助") {
                DisclosureGroup("如何批量导入？") {
                    Text("在书架左上角切换书库或漫画，点右上角的加号，再从文件中选择多本书。EPUB 图片包请从漫画导入。导入时会自动复制所选文件到应用内以保证离线稳定读取。")
                }
                DisclosureGroup("如何添加书签？") {
                    Text("点电子书正文中央，再点右上角书签。打开左下角的目录，切到书签即可跳转或左滑删除。")
                }
                DisclosureGroup("如何从网盘导入？") {
                    Text("在「设置 → 网盘导入」选择百度网盘或阿里云盘登录授权；显示「内置应用」的平台无需填写凭证，直接扫码授权即可，也可以按需改用你自己的开放平台凭证。授权后回到书架点右上角加号选择对应网盘，勾选 EPUB、PDF 或 MOBI 文件并点底部「导入」即可。凭证与登录状态仅保存在本机钥匙串，下载通过官方接口直连各网盘，不经过第三方服务器。")
                }
                DisclosureGroup("换机前如何备份？") {
                    Text("在「设置 → 数据与存储」选择「导出书架备份」，将生成的整个文件夹保存到 iCloud 云盘或其他位置；换机后在同页面选择「从备份文件夹恢复」即可。")
                }
            }
        }
        .navigationTitle("关于行间")
        .navigationBarTitleDisplayMode(.inline)
    }
}
