import SwiftUI

enum ComicSettingsCategory: String, CaseIterable, Hashable {
    case image, page, gesture

    var displayName: String {
        switch self {
        case .image: return "画面"
        case .page: return "翻页"
        case .gesture: return "手势"
        }
    }
}

/// 漫画阅读界面一级快捷浮窗（锚定在右下角设置按钮的原生 popover）：精简高频操作，不遮挡画面。
struct ComicQuickMenu: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    let onOpenSettings: () -> Void

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Section {
                        ReadingBrightnessRow()
                            .listRowBackground(Color.clear)
                        NavigationLink {
                            backgroundSubmenu
                        } label: {
                            LabeledContent {
                                Text(settings.resolvedBackground.displayName)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } label: {
                                Label("背景颜色", systemImage: "circle.lefthalf.filled")
                            }
                        }
                        .listRowBackground(Color.clear)
                        NavigationLink {
                            layoutSubmenu
                        } label: {
                            LabeledContent {
                                Text(settings.layout.displayName)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } label: {
                                Label("阅读模式", systemImage: "book.pages")
                            }
                        }
                        .listRowBackground(Color.clear)
                        Button(action: onOpenSettings) {
                            Label("漫画设置", systemImage: "paintbrush")
                        }
                        .foregroundStyle(.primary)
                        .listRowBackground(Color.clear)
                    }
                    Section {
                        Toggle(isOn: autoTurnBinding) {
                            Label(
                                settings.isAutoTurnEnabled
                                    ? "自动翻页 · \(Int(settings.autoTurnSeconds.rounded()))秒"
                                    : "自动翻页",
                                systemImage: "timer"
                            )
                        }
                        .listRowBackground(Color.clear)
                        Toggle(isOn: $lockPortrait) {
                            Label("锁定竖屏", systemImage: "lock.rotation")
                        }
                        .listRowBackground(Color.clear)
                        Toggle(isOn: $awake) {
                            Label("保持常亮", systemImage: "sun.max")
                        }
                        .listRowBackground(Color.clear)
                    }
                }
                .listItemTint(.fixed(.primary))
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .toolbar(.hidden, for: .navigationBar)
        }
        .frame(width: 272, height: verticalSizeClass == .compact ? 280 : 376)
    }

    private var backgroundSubmenu: some View {
        List {
            ForEach(ComicBackground.allCases) { option in
                let active = settings.resolvedBackground == option
                Button {
                    settingsStore.settings.background = option
                } label: {
                    HStack {
                        Label(option.displayName, systemImage: backgroundIcon(option))
                        Spacer()
                        if active {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .foregroundStyle(.primary)
                .listRowBackground(Color.clear)
                .listItemTint(.fixed(.primary))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .navigationTitle("背景颜色")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var layoutSubmenu: some View {
        List {
            ForEach(ComicLayoutMode.allCases) { mode in
                let active = settings.layout == mode
                Button {
                    settingsStore.settings.layout = mode
                } label: {
                    HStack {
                        Label(mode.displayName, systemImage: layoutIcon(mode))
                        Spacer()
                        if active {
                            Image(systemName: "checkmark")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                        }
                    }
                }
                .foregroundStyle(.primary)
                .listRowBackground(Color.clear)
                .listItemTint(.fixed(.primary))
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .navigationTitle("阅读模式")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func backgroundIcon(_ background: ComicBackground) -> String {
        switch background {
        case .black: return "moon.fill"
        case .darkGray: return "circle.lefthalf.filled"
        case .white: return "sun.max"
        }
    }

    private func layoutIcon(_ mode: ComicLayoutMode) -> String {
        switch mode {
        case .single: return "doc"
        case .doublePage: return "book"
        case .vertical: return "scroll"
        }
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
}

/// 漫画阅读界面二级分类设置面板：顶部分段切换「画面 / 翻页 / 手势」，内部复用原生分组 Form。
struct ComicSettingsFlow: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @AppStorage("comic.autoDouble") private var autoDouble = false
    @AppStorage("comic.zoom") private var zoom = 2.0
    @AppStorage("comic.fit") private var fit = "完整显示"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("reading.volumeKeys") private var volumeKeys = false
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    @State private var selectedTab: ComicSettingsCategory

    private var settings: ComicReaderSettings { settingsStore.settings }

    private var panelRow: Color? {
        ReadingSheetBackground.rowColor(reduceTransparency: reduceTransparency)
    }

    init(settingsStore: ComicSettingsStore, initialCategory: ComicSettingsCategory? = nil) {
        self.settingsStore = settingsStore
        _selectedTab = State(initialValue: initialCategory ?? .image)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("设置分类", selection: $selectedTab) {
                    ForEach(ComicSettingsCategory.allCases, id: \.self) { category in
                        Text(category.displayName).tag(category)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 8)

                Form {
                    Group {
                        switch selectedTab {
                        case .image: imageTab
                        case .page: pageTab
                        case .gesture: gestureTab
                        }
                    }
                    .listItemTint(.fixed(.primary))
                }
                .scrollContentBackground(panelRow == nil ? .automatic : .hidden)
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .navigationTitle("漫画设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Label("关闭", systemImage: "xmark")
                    }
                }
            }
        }
        .modifier(ReaderSheetStyle())
    }

    @ViewBuilder
    private var imageTab: some View {
        Section {
            Picker(selection: backgroundBinding) {
                ForEach(ComicBackground.allCases) { Text($0.displayName).tag($0) }
            } label: {
                Label("背景颜色", systemImage: "circle.lefthalf.filled")
            }
            Picker(selection: imageQualityBinding) {
                ForEach(ComicImageQuality.allCases) { option in
                    Text(option.displayName).tag(option)
                }
            } label: {
                Label("图片清晰度", systemImage: "sparkles")
            }
            Toggle(isOn: trimWhiteBordersBinding) {
                Label("自动裁白边", systemImage: "crop")
            }
        } footer: {
            Text("流畅模式按屏幕展示尺寸下采样以节省内存；高清模式保留原图分辨率，加载更慢、占用更高。自动裁白边会裁掉页面四周接近纯白的边缘。")
        }
        .listRowBackground(panelRow)

        if settings.layout == .single {
            Section {
                Picker(selection: $fit) {
                    ForEach(["完整显示", "适宽", "适高"], id: \.self) { Text($0) }
                } label: {
                    Label("单页适配", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                Stepper(value: $zoom, in: 1.5...4, step: 0.5) {
                    Label("双击放大 \(zoom.formatted()) 倍", systemImage: "plus.magnifyingglass")
                }
            }
            .listRowBackground(panelRow)
        }
    }

    @ViewBuilder
    private var pageTab: some View {
        Section {
            Picker(selection: $settingsStore.settings.layout) {
                ForEach(ComicLayoutMode.allCases) { Text($0.displayName).tag($0) }
            } label: {
                Label("阅读模式", systemImage: "book.pages")
            }
            if settings.layout != .vertical {
                Toggle(isOn: $settingsStore.settings.rightToLeft) {
                    Label("从右到左（日漫）", systemImage: "arrow.left.to.line")
                }
            }
            if settings.layout == .single {
                Toggle(isOn: $autoDouble) {
                    Label("横屏自动双页", systemImage: "rectangle.split.2x1")
                }
            }
            if settings.layout == .doublePage || (settings.layout == .single && autoDouble) {
                Toggle(isOn: $settingsStore.settings.coverAlone) {
                    Label("封面单独一页", systemImage: "book.closed")
                }
            }
            if settings.layout == .vertical {
                VStack(alignment: .leading, spacing: 4) {
                    Label("页间距 \(Int(settings.verticalSpacingPoints.rounded())) pt", systemImage: "arrow.up.and.down")
                        .font(.subheadline)
                    Slider(value: verticalSpacingBinding, in: 0...24, step: 2)
                }
            }
        } footer: {
            Text(settings.layout == .vertical
                 ? "阅读模式和画面设置适用于所有漫画。纵向阅读无需设置翻页方向，切回分页后沿用上次方向。"
                 : "阅读模式和画面设置适用于所有漫画。单页/双页的左右翻转方向由「从右到左」决定。")
        }
        .listRowBackground(panelRow)

        Section {
            Toggle(isOn: autoTurnBinding) {
                Label("自动翻页 · \(Int(settings.autoTurnSeconds.rounded())) 秒", systemImage: "timer")
            }
            if settings.isAutoTurnEnabled {
                Slider(value: autoTurnBindingValue, in: 2...30, step: 1)
                    .accessibilityLabel("自动翻页间隔")
            }
        } footer: {
            Text("自动翻页在隐藏工具栏后开始，到达末尾停止。")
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
            Toggle(isOn: $volumeKeys) {
                Label("音量键翻页", systemImage: "speaker.wave.2")
            }
            Toggle(isOn: $lockPortrait) {
                Label("阅读时锁定竖屏", systemImage: "lock.rotation")
            }
            Toggle(isOn: $awake) {
                Label("阅读时保持屏幕常亮", systemImage: "sun.max")
            }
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
