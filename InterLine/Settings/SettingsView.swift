import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var reader: ReaderSettingsStore
    @EnvironmentObject private var comics: ComicSettingsStore
    @AppStorage("shelf.style") private var shelf = "标准"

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
                    NavigationLink { ComicPreferencesForm(settingsStore: comics).navigationTitle("漫画阅读") } label: {
                        row("漫画阅读", "rectangle.split.2x1.fill", .orange, comics.settings.layout.displayName)
                    }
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
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium)).foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 9))
            Text(title)
            Spacer()
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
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

    var body: some View {
        Form {
            Section("应用外观") {
                Picker("外观", selection: $theme) {
                    Text("跟随系统").tag("auto")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }.pickerStyle(.segmented)
                HStack {
                    ForEach(AppAppearance.tints, id: \.self) { name in
                        Button {
                            tint = name
                        } label: {
                            Circle().fill(AppAppearance.color(name).gradient)
                                .frame(width: 30, height: 30)
                                .overlay {
                                    if name == tint { Image(systemName: "checkmark").bold().foregroundStyle(.white) }
                                }
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(name)
                        .accessibilityAddTraits(name == tint ? .isSelected : [])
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
        }.navigationTitle("外观与书架")
    }
}

private struct InteractionSettings: View {
    @AppStorage("reading.awake") private var awake = false
    @AppStorage("reading.edge") private var edge = 0.3
    var body: some View {
        Form {
            Section("屏幕") { Toggle("阅读时保持屏幕常亮", isOn: $awake) }
            Section("电子书左右翻页区域") {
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
                Text("左右各 \(Int((edge * 100).rounded()))%，分页阅读时生效。").foregroundStyle(.secondary).font(.footnote)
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
    @ObservedObject var settingsStore: ComicSettingsStore
    @AppStorage("comic.autoDouble") private var autoDouble = false
    @AppStorage("comic.zoom") private var zoom = 2.0
    @AppStorage("comic.fit") private var fit = "完整显示"

    var body: some View {
        Form {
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
            }
            .listRowBackground(panelRow)
            Section("翻页方向") {
                Toggle("从右到左（日漫）", isOn: $settingsStore.settings.rightToLeft)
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
                    Text("在书架左上角切换书库或漫画，点右上角的加号，再从文件中选择多本书。EPUB 图片包请从漫画导入。默认复制所选文件以兼容文件提供器，准备期间由系统显示状态。较大的本机文件也可长按加号选择「原位导入」。")
                }
                DisclosureGroup("如何添加书签？") {
                    Text("点电子书正文中央，再点右上角书签。打开左下角的目录，切到书签即可跳转或左滑删除。")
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
