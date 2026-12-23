import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var reader: ReaderSettingsStore
    @EnvironmentObject private var comics: ComicSettingsStore
    @EnvironmentObject private var cloud: CloudDriveStore
    @AppStorage("shelf.style") private var shelf = "标准"

    private var signedInProviders: String {
        CloudProvider.allCases.filter { cloud.isSignedIn($0) }.map(\.displayName).joined(separator: "、")
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink { AppearanceSettings() } label: {
                        row("外观与书架", "paintpalette.fill", .indigo, shelf)
                    }
                }
                Section("阅读") {
                    NavigationLink { ReaderSettingsForm().navigationTitle("电子书阅读") } label: {
                        row("电子书阅读", "book.fill", .blue, reader.settings.theme.displayName)
                    }
                    NavigationLink { InteractionSettings() } label: {
                        row("翻页与操作", "hand.tap.fill", .teal)
                    }
                    NavigationLink { ReadingHUDSettings().navigationTitle("HUD 与状态栏") } label: {
                        row("HUD 与状态栏", "rectangle.grid.1x2.fill", .purple)
                    }
                    NavigationLink { ComicPreferencesForm(settingsStore: comics).navigationTitle("漫画阅读") } label: {
                        row("漫画阅读", "rectangle.split.2x1.fill", .orange, comics.settings.layout.displayName)
                    }
                }
                Section {
                    NavigationLink { CloudAccountsView() } label: {
                        row("网盘导入", "icloud.and.arrow.down.fill", .cyan, signedInProviders)
                    }
                } footer: {
                    Text("使用自己的开放平台凭证登录百度网盘或阿里云盘，把网盘里的书籍下载到本机。")
                }
                Section {
                    NavigationLink { StorageSettings() } label: {
                        row("数据与存储", "externaldrive.fill", .green)
                    }
                    NavigationLink { AboutView() } label: {
                        row("关于与帮助", "info.circle.fill", .gray, Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                    }
                } footer: {
                    Text("书籍、进度和书签保存在本机。换机或卸载前，请先导出备份。")
                }
            }
            .navigationTitle("设置")
        }
    }

    private func row(_ title: String, _ icon: String, _ color: Color, _ detail: String = "") -> some View {
        LabeledContent {
            if !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium)).foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(color.gradient, in: RoundedRectangle(cornerRadius: 9))
                Text(title)
            }
        }
        .padding(.vertical, 3)
    }
}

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

private struct AppearanceSettings: View {
    @EnvironmentObject private var highRefresh: HighRefreshManager
    @AppStorage("app.theme") private var theme = "auto"
    @AppStorage("app.tint") private var tint = "默认"
    @AppStorage("shelf.style") private var style = "标准"
    @AppStorage("shelf.lastReadCard") private var lastReadCard = true
    @AppStorage("shelf.showFormatBadge") private var showFormatBadge = true
    @AppStorage("shelf.showProgressBadge") private var showProgressBadge = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Form {
            Section("应用外观") {
                Picker("外观", selection: $theme) {
                    Text("跟随系统").tag("auto")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }.pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 6) {
                    Text("主题色")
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
                                            .bold()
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
                }
            }
            Section {
                Toggle(isOn: $highRefresh.isEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("高刷锁定")
                        Text("仅限阅读时以外")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("刷新率")
            } footer: {
                Text("开启后，书架、系列和设置等非阅读界面会尽量锁定在 ProMotion 最高刷新率；进入电子书或漫画阅读时自动暂停。仅支持 ProMotion 屏幕的设备生效，低电量模式或系统“限制帧速率”开启时由系统接管。")
            }
            Section("书架布局") {
                Picker("书架布局", selection: $style) {
                    ForEach(["紧凑", "标准", "大图", "列表"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented)
                Text("同时应用于书库、系列和漫画。").font(.footnote).foregroundStyle(.secondary)
            }
            Section {
                Toggle("显示上次阅读卡片", isOn: $lastReadCard)
                Toggle("封面格式角标", isOn: $showFormatBadge)
                Toggle("封面百分比角标", isOn: $showProgressBadge)
            } header: {
                Text("书架显示")
            } footer: {
                Text("阅读进度默认以卡片细进度条展示，读完显示勾选标记；开启后封面额外显示百分比角标。")
            }
        }.navigationTitle("外观与书架")
    }
}

private struct InteractionSettings: View {
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @AppStorage("reading.awake") private var awake = false
    @AppStorage("reading.edge") private var edge = 0.3
    @AppStorage("reading.volumeKeys") private var volumeKeys = false
    var body: some View {
        Form {
            Section("屏幕") { Toggle("阅读时保持屏幕常亮", isOn: $awake) }
            Section {
                Toggle("音量键翻页", isOn: $volumeKeys)
            } header: {
                Text("实体按键")
            } footer: {
                Text("音量减为下一页，音量加为上一页；电子书与漫画阅读时生效，停止阅读后恢复系统音量。")
            }
            Section {
                Picker("点击区域", selection: $interaction.layout.preset) {
                    ForEach(ReaderTapZonePreset.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                if interaction.layout.preset == .standard {
                    GeometryReader { g in
                        HStack(spacing: 0) {
                            Text("翻页").frame(width: g.size.width * CGFloat(edge))
                            Text("工具栏").frame(maxWidth: .infinity).background(.background)
                            Text("翻页").frame(width: g.size.width * CGFloat(edge))
                        }
                        .font(.caption).padding(.vertical, 16)
                        .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                    }.frame(height: 50)
                    Slider(value: $edge, in: 0.15...0.4, step: 0.05)
                    Text("左右各 \(Int((edge * 100).rounded()))%，电子书与漫画分页阅读时生效。").foregroundStyle(.secondary).font(.footnote)
                } else {
                    ReaderTapZoneGridEditor(layout: $interaction.layout)
                        .padding(.vertical, 4)
                        .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                    Text("点击对应区域执行所选操作；连续滚动或纵向阅读时点击仍只切换工具栏。")
                        .foregroundStyle(.secondary)
                        .font(.footnote)
                }
            } header: {
                Text("点击区域")
            } footer: {
                Text(interaction.hasComicOverride ? "九宫格仅用于电子书，边缘宽度与漫画共用。" : "电子书与漫画分页阅读时共用，可在漫画设置中单独配置。")
            }
        }.navigationTitle("翻页与操作")
    }
}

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

struct ComicPreferencesForm: View {
    @Environment(\.readingPanelRow) private var panelRow
    @Environment(\.readingPanel) private var isReaderPanel
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @ObservedObject var settingsStore: ComicSettingsStore
    @AppStorage("comic.autoDouble") private var autoDouble = false
    @AppStorage("comic.zoom") private var zoom = 2.0
    @AppStorage("comic.fit") private var fit = "完整显示"

    var body: some View {
        Form {
            if isReaderPanel {
                Section("屏幕") {
                    HStack(spacing: 10) {
                        Text("亮度")
                        ReadingBrightnessRow()
                    }
                    ReadingPortraitLockToggle()
                }
                .listRowBackground(panelRow)
            }
            Section("阅读模式") {
                Picker("阅读模式", selection: $settingsStore.settings.layout) {
                    ForEach(ComicLayoutMode.allCases) { mode in Text(mode.displayName).tag(mode) }
                }.pickerStyle(.segmented)
                if settingsStore.settings.layout == .single {
                    Picker("单页适配", selection: $fit) {
                        ForEach(["完整显示", "适宽", "适高"], id: \.self) { Text($0) }
                    }
                    Toggle("横屏自动双页", isOn: $autoDouble)
                    Stepper("双击放大 \(zoom.formatted()) 倍", value: $zoom, in: 1.5...4, step: 0.5)
                }
                if settingsStore.settings.layout == .doublePage || (settingsStore.settings.layout == .single && autoDouble) {
                    Toggle("封面单独一页", isOn: $settingsStore.settings.coverAlone)
                }
                if settingsStore.settings.layout == .vertical {
                    HStack {
                        Text("页间距")
                        Slider(value: Binding(
                            get: { Double(settingsStore.settings.verticalSpacingPoints) },
                            set: { settingsStore.settings.verticalSpacing = $0 }
                        ), in: 0...24, step: 2)
                        Text("\(Int(settingsStore.settings.verticalSpacingPoints.rounded())) pt")
                            .monospacedDigit()
                            .font(.subheadline)
                    }
                }
            }
            .listRowBackground(panelRow)
            Section("翻页与手势") {
                if settingsStore.settings.layout == .vertical {
                    Text("连续纵向模式点击只切换工具栏。切回分页后可设置翻页方向与点击区域。")
                        .foregroundStyle(.secondary)
                } else {
                    Toggle("从右到左（日漫）", isOn: $settingsStore.settings.rightToLeft)
                    ComicTapZoneSettings()
                }
            }
            .listRowBackground(panelRow)
            Section {
                Picker("背景颜色", selection: Binding(
                    get: { settingsStore.settings.resolvedBackground },
                    set: { settingsStore.settings.background = $0 }
                )) {
                    ForEach(ComicBackground.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                Picker("图片清晰度", selection: Binding(
                    get: { settingsStore.settings.resolvedImageQuality },
                    set: { settingsStore.settings.imageQuality = $0 }
                )) {
                    ForEach(ComicImageQuality.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("自动裁白边", isOn: Binding(
                    get: { settingsStore.settings.trimsWhiteBorders },
                    set: { settingsStore.settings.trimWhiteBorders = $0 }
                ))
            } header: {
                Text("画面与背景")
            } footer: {
                Text("流畅模式按屏幕展示尺寸下采样以节省内存；高清模式保留原图分辨率，加载更慢、占用更高。自动裁白边会裁掉页面四周接近纯白的边缘。")
            }
            .listRowBackground(panelRow)
            Section {
                Toggle("自动翻页", isOn: Binding(
                    get: { settingsStore.settings.isAutoTurnEnabled },
                    set: { enabled in
                        settingsStore.settings.autoTurnEnabled = enabled
                        if enabled, settingsStore.settings.autoTurnInterval == nil {
                            settingsStore.settings.autoTurnInterval = 8
                        }
                    }
                ))
                if settingsStore.settings.isAutoTurnEnabled {
                    HStack {
                        Slider(value: Binding(
                            get: { max(2, settingsStore.settings.autoTurnInterval ?? 8) },
                            set: { settingsStore.settings.autoTurnInterval = $0 }
                        ), in: 2...30, step: 1)
                        Text("每 \(Int(settingsStore.settings.autoTurnSeconds.rounded())) 秒")
                            .monospacedDigit()
                            .font(.subheadline)
                    }
                }
            } header: {
                Text("自动翻页")
            } footer: {
                Text("隐藏工具栏后开始自动翻页，到达末尾停止。")
            }
            .listRowBackground(panelRow)
        }
        .scrollContentBackground(panelRow == nil ? .automatic : .hidden)
        .toolbarBackground(panelRow == nil ? .automatic : .hidden, for: .navigationBar)
    }
}

private struct AboutView: View {
    var body: some View {
        Form {
            Section {
                LabeledContent("行间 · InterLine", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")
                LabeledContent("阅读引擎", value: "Readium Swift Toolkit")
            }
            Section("使用帮助") {
                DisclosureGroup("如何批量导入？") {
                    Text("在书架左上角切换书库或漫画，点右上角的加号，再从文件中选择多本书。EPUB 图片包请从漫画导入。导入时会自动复制所选文件到应用内以保证离线稳定读取。")
                }
                DisclosureGroup("如何添加书签？") {
                    Text("点电子书正文中央，再点右上角书签。打开左下角的目录，切到书签即可跳转或左滑删除。")
                }
                DisclosureGroup("如何从网盘导入？") {
                    Text("在「设置 → 网盘导入」填写你在百度网盘开放平台或阿里云盘开放平台创建的应用凭证，然后登录授权。回到书架点右上角加号，选择「百度网盘」或「阿里云盘」，勾选 EPUB、PDF 或 MOBI 文件并点底部「导入」即可。行间不内置任何开发者凭证，凭证与登录状态仅保存在本机钥匙串，下载通过官方接口直连各网盘，不经过第三方服务器。")
                }
            }
            Section("外部链接") {
                Link("版本更新说明", destination: URL(string: "https://github.com/2744317644/InterLine/releases")!)
                Link("问题反馈", destination: URL(string: "https://github.com/2744317644/InterLine/issues")!)
                Link("Readium 开源许可", destination: URL(string: "https://github.com/readium/swift-toolkit/blob/3.11.1/LICENSE")!)
            }
        }.navigationTitle("关于与帮助")
    }
}
