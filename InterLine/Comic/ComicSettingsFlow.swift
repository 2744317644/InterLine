import SwiftUI

enum ComicSettingsCategory: String, CaseIterable, Hashable {
    case page, image, gesture

    var displayName: String {
        switch self {
        case .page: return "翻页"
        case .image: return "画面"
        case .gesture: return "手势"
        }
    }
}

struct ComicSettingsFlow: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @Environment(\.readingPanelRow) private var panelRow
    @AppStorage("comic.autoDouble") private var autoDouble = false
    @AppStorage("comic.zoom") private var zoom = 2.0
    @AppStorage("comic.fit") private var fit = "完整显示"
    @Environment(\.dismiss) private var dismiss
    @AppStorage("reading.volumeKeys") private var volumeKeys = false
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ReadingBrightnessRow()
                    Picker("背景颜色", selection: backgroundBinding) {
                        ForEach(ComicBackground.allCases) { Text($0.displayName).tag($0) }
                    }
                    Picker("阅读模式", selection: $settingsStore.settings.layout) {
                        ForEach(ComicLayoutMode.allCases) { Text($0.displayName).tag($0) }
                    }
                    if settings.layout == .single {
                        Picker("单页适配", selection: $fit) {
                            ForEach(["完整显示", "适宽", "适高"], id: \.self) { Text($0) }
                        }
                    }
                    if settings.layout != .vertical {
                        Toggle("从右到左（日漫）", isOn: $settingsStore.settings.rightToLeft)
                    }
                } footer: {
                    Text("阅读模式和画面设置适用于所有漫画。")
                }
                .listRowBackground(panelRow)
                Section {
                    NavigationLink(value: ComicSettingsCategory.page) {
                        Label("翻页与布局", systemImage: "book")
                    }
                    NavigationLink(value: ComicSettingsCategory.image) {
                        Label("画面与缩放", systemImage: "photo")
                    }
                    NavigationLink(value: ComicSettingsCategory.gesture) {
                        Label("手势与屏幕", systemImage: "hand.tap")
                    }
                }
                .listRowBackground(panelRow)
                Section {
                    Toggle("自动翻页 · \(Int(settings.autoTurnSeconds.rounded())) 秒", isOn: autoTurnBinding)
                    if settings.isAutoTurnEnabled {
                        Slider(value: autoTurnBindingValue, in: 2...30, step: 1)
                            .accessibilityLabel("自动翻页间隔")
                    }
                }
                .listRowBackground(panelRow)
            }
            .scrollContentBackground(panelRow == nil ? .automatic : .hidden)
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationTitle("漫画设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ReaderSettingsDone { dismiss() } }
            .navigationDestination(for: ComicSettingsCategory.self) { category in
                Form {
                    switch category {
                    case .page: pageTab
                    case .image: imageTab
                    case .gesture: gestureTab
                    }
                }
                .scrollContentBackground(panelRow == nil ? .automatic : .hidden)
                .toolbarBackground(.hidden, for: .navigationBar)
                .navigationTitle(category.displayName)
                .toolbar { ReaderSettingsDone { dismiss() } }
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    @ViewBuilder
    private var pageTab: some View {
        Section {
            if settings.layout == .single {
                Toggle("横屏自动双页", isOn: $autoDouble)
            }
            if settings.layout == .doublePage || (settings.layout == .single && autoDouble) {
                Toggle("封面单独一页", isOn: $settingsStore.settings.coverAlone)
            }
            if settings.layout == .vertical {
                HStack {
                    Text("页间距")
                    Slider(value: verticalSpacingBinding, in: 0...24, step: 2)
                    Text("\(Int(settings.verticalSpacingPoints.rounded())) pt")
                        .monospacedDigit()
                        .font(.subheadline)
                }
            }
        } footer: {
            Text(settings.layout == .vertical
                 ? "纵向阅读无需设置翻页方向，切回分页后沿用上次方向；自动翻页在隐藏工具栏后开始，到达末尾停止。"
                 : "单页/双页的左右翻转方向由「从右到左」决定；自动翻页在隐藏工具栏后开始，到达末尾停止。")
        }
        .listRowBackground(panelRow)
    }

    @ViewBuilder
    private var imageTab: some View {
        Section {
            Picker("图片清晰度", selection: imageQualityBinding) {
                ForEach(ComicImageQuality.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            }
            Toggle("自动裁白边", isOn: trimWhiteBordersBinding)
            if settings.layout == .single {
                Stepper("双击放大 \(zoom.formatted()) 倍", value: $zoom, in: 1.5...4, step: 0.5)
            }
        } footer: {
            Text("流畅模式按屏幕展示尺寸下采样以节省内存；高清模式保留原图分辨率，加载更慢、占用更高。自动裁白边会裁掉页面四周接近纯白的边缘。")
        }
        .listRowBackground(panelRow)
    }

    @ViewBuilder
    private var gestureTab: some View {
        Section {
            if settings.layout == .vertical {
                Text("连续纵向模式点击只切换工具栏。切回单页或双页后可编辑原有配置。")
                    .foregroundStyle(.secondary)
            } else {
                ComicTapZoneSettings()
            }
        } header: {
            Text("点击区域")
        }
        .listRowBackground(panelRow)

        Section {
            Toggle("音量键翻页", isOn: $volumeKeys)
            Toggle("阅读时锁定竖屏", isOn: $lockPortrait)
            Toggle("阅读时保持屏幕常亮", isOn: $awake)
        } footer: {
            Text("音量键、锁定竖屏与屏幕常亮与电子书共用，仅在阅读时生效。")
        }
        .listRowBackground(panelRow)
    }

    // MARK: - 绑定

    private var backgroundBinding: Binding<ComicBackground> {
        Binding(
            get: { settingsStore.settings.resolvedBackground },
            set: { settingsStore.settings.background = $0 }
        )
    }

    private var imageQualityBinding: Binding<ComicImageQuality> {
        Binding(
            get: { settingsStore.settings.resolvedImageQuality },
            set: { settingsStore.settings.imageQuality = $0 }
        )
    }

    private var trimWhiteBordersBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.trimsWhiteBorders },
            set: { settingsStore.settings.trimWhiteBorders = $0 }
        )
    }

    private var verticalSpacingBinding: Binding<Double> {
        Binding(
            get: { Double(settingsStore.settings.verticalSpacingPoints) },
            set: { settingsStore.settings.verticalSpacing = $0 }
        )
    }

    private var autoTurnBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.isAutoTurnEnabled },
            set: { enabled in
                settingsStore.settings.autoTurnEnabled = enabled
                if enabled, settingsStore.settings.autoTurnInterval == nil {
                    settingsStore.settings.autoTurnInterval = 8
                }
            }
        )
    }

    private var autoTurnBindingValue: Binding<Double> {
        Binding(
            get: { max(2, settingsStore.settings.autoTurnInterval ?? 8) },
            set: { settingsStore.settings.autoTurnInterval = $0 }
        )
    }
}
