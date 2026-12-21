import SwiftUI

enum ComicSettingsCategory: String, CaseIterable, Hashable {
    case appearance, page, image, gesture

    var displayName: String {
        switch self {
        case .appearance: return "外观"
        case .page: return "翻页"
        case .image: return "画面"
        case .gesture: return "手势"
        }
    }
}

/// 漫画设置一级菜单内容，由底栏设置按钮通过原生 popover 呈现。
struct ComicSettingsMenu: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var backgroundExpanded = false
    let onOpen: (ComicSettingsCategory) -> Void

    init(settingsStore: ComicSettingsStore, onOpen: @escaping (ComicSettingsCategory) -> Void) {
        self.settingsStore = settingsStore
        self.onOpen = onOpen
    }

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        ZStack(alignment: .top) {
            if backgroundExpanded {
                backgroundSubmenu
                    .transition(.opacity)
            } else {
                mainMenu
                    .transition(.opacity)
            }
        }
        .frame(width: 264, height: verticalSizeClass == .compact ? 280 : 360)
        .animation(.easeInOut(duration: 0.18), value: backgroundExpanded)
    }

    private var mainMenu: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                ReadingBrightnessRow()
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                row(icon: "paintpalette.fill", title: "背景颜色", showsChevron: true) {
                    withAnimation(.easeInOut(duration: 0.18)) { backgroundExpanded = true }
                }
                menuDivider
                row(icon: "slider.horizontal.3", title: "阅读设置", showsChevron: true) {
                    onOpen(.appearance)
                }
                menuDivider
                toggleRow(icon: "arrow.left.arrow.right", title: "从右到左（日漫）", isOn: rightToLeftBinding)
                menuDivider
                toggleRow(
                    icon: "timer",
                    title: settings.isAutoTurnEnabled
                        ? "自动翻页 · \(Int(settings.autoTurnSeconds.rounded())) 秒"
                        : "自动翻页",
                    isOn: autoTurnBinding
                )
                menuDivider
                toggleRow(icon: "lock.rotation", title: "锁定竖屏", isOn: $lockPortrait)
                menuDivider
                toggleRow(icon: "sun.max.fill", title: "保持屏幕常亮", isOn: $awake)
            }
            .padding(.bottom, 8)
        }
    }

    private func row(
        icon: String,
        title: String,
        showsChevron: Bool = false,
        isSelected: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ReadingMenuRow(icon: icon, title: title, showsChevron: showsChevron, isSelected: isSelected)
        }
        .buttonStyle(.plain)
    }

    private func toggleRow(icon: String, title: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label(title, systemImage: icon)
                .font(.system(size: 17))
        }
        .toggleStyle(.switch)
        .padding(.horizontal, 18)
        .frame(minHeight: 48)
    }

    private var rightToLeftBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.rightToLeft },
            set: { settingsStore.settings.rightToLeft = $0 }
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

    private var menuDivider: some View {
        Divider().padding(.leading, 56)
    }

    private var backgroundSubmenu: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { backgroundExpanded = false }
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "paintpalette.fill")
                        .font(.system(size: 18, weight: .medium))
                        .frame(width: 24)
                    Text("背景颜色")
                        .font(.system(size: 17))
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 18)
                .frame(height: 48)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")
            menuDivider
            ForEach(ComicBackground.allCases) { option in
                Button {
                    settingsStore.settings.background = option
                    withAnimation(.easeInOut(duration: 0.18)) { backgroundExpanded = false }
                } label: {
                    HStack {
                        Text(option.displayName)
                            .font(.system(size: 17))
                        Spacer()
                        if settings.resolvedBackground == option {
                            Image(systemName: "checkmark")
                                .font(.system(size: 15, weight: .semibold))
                        }
                    }
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(settings.resolvedBackground == option ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }
}

struct ComicTabbedSettings: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @AppStorage("comic.autoDouble") private var autoDouble = false
    @AppStorage("comic.zoom") private var zoom = 2.0
    @AppStorage("comic.fit") private var fit = "完整显示"
    @AppStorage("reading.edge") private var edge = 0.3
    @AppStorage("reading.volumeKeys") private var volumeKeys = false
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    @State private var selected: ComicSettingsCategory
    let onClose: () -> Void

    init(settingsStore: ComicSettingsStore, initialTab: ComicSettingsCategory, onClose: @escaping () -> Void) {
        self.settingsStore = settingsStore
        self.onClose = onClose
        _selected = State(initialValue: initialTab)
    }

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("设置分类", selection: $selected) {
                    ForEach(ComicSettingsCategory.allCases, id: \.self) { category in
                        Text(category.displayName).tag(category)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("设置分类")
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                ScrollView {
                    VStack(spacing: 12) {
                        switch selected {
                        case .appearance: appearanceTab
                        case .page: pageTab
                        case .image: imageTab
                        case .gesture: gestureTab
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 4)
                    .padding(.bottom, 28)
                }
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("关闭")
                }
            }
        }
    }

    @ViewBuilder
    private var appearanceTab: some View {
        DeckCard {
            VStack(alignment: .leading, spacing: 12) {
                Text("背景颜色")
                    .font(.subheadline)
                Picker("背景颜色", selection: backgroundBinding) {
                    ForEach(ComicBackground.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
        DeckCard {
            ReadingBrightnessRow()
        }
        ReadingSettingsNote("背景颜色会同步切换阅读界面的深浅外观。")
    }

    @ViewBuilder
    private var pageTab: some View {
        DeckCard {
            VStack(alignment: .leading, spacing: 12) {
                Picker("阅读模式", selection: $settingsStore.settings.layout) {
                    ForEach(ComicLayoutMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                if settings.layout == .single {
                    Picker("单页适配", selection: $fit) {
                        ForEach(["完整显示", "适宽", "适高"], id: \.self) { Text($0) }
                    }
                    .pickerStyle(.segmented)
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
                Toggle("从右到左（日漫）", isOn: $settingsStore.settings.rightToLeft)
            }
        }
        DeckCard {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("自动翻页", isOn: autoTurnBinding)
                if settings.isAutoTurnEnabled {
                    HStack {
                        Slider(value: autoTurnBindingValue, in: 2...30, step: 1)
                        Text("每 \(Int(settings.autoTurnSeconds.rounded())) 秒")
                            .monospacedDigit()
                            .font(.subheadline)
                    }
                }
            }
        }
        ReadingSettingsNote("单页/双页的左右翻转方向由「从右到左」决定；自动翻页在隐藏工具栏后开始，到达末尾停止。")
    }

    @ViewBuilder
    private var imageTab: some View {
        DeckCard {
            VStack(alignment: .leading, spacing: 12) {
                Picker("图片清晰度", selection: imageQualityBinding) {
                    ForEach(ComicImageQuality.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("自动裁白边", isOn: trimWhiteBordersBinding)
                if settings.layout == .single {
                    Stepper("双击放大 \(zoom.formatted()) 倍", value: $zoom, in: 1.5...4, step: 0.5)
                }
            }
        }
        ReadingSettingsNote("流畅模式按屏幕展示尺寸下采样以节省内存；高清模式保留原图分辨率，加载更慢、占用更高。自动裁白边会裁掉页面四周接近纯白的边缘。")
    }

    @ViewBuilder
    private var gestureTab: some View {
        DeckCard {
            VStack(alignment: .leading, spacing: 12) {
                ReaderTapZonePickerRow(preset: $interaction.layout.preset)
                if interaction.layout.preset == .standard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("左右翻页区域 \(Int((edge * 100).rounded()))%")
                            .font(.subheadline)
                        Slider(value: $edge, in: 0.15...0.4, step: 0.05)
                        Text("左右边缘翻页，中间区域切换工具栏；日漫方向由「从右到左」决定。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ReaderTapZoneGridEditor(layout: $interaction.layout)
                    Text("点击对应区域执行所选操作，单页/双页阅读时生效。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        DeckCard {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("音量键翻页", isOn: $volumeKeys)
                Toggle("阅读时锁定竖屏", isOn: $lockPortrait)
                Toggle("阅读时保持屏幕常亮", isOn: $awake)
            }
        }
        ReadingSettingsNote("连续纵向滚动时点击仍只切换工具栏；音量键与锁定竖屏仅阅读时生效。")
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
