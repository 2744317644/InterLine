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

/// 漫画阅读设置两级流程：一级快捷菜单 → 二级分类设置，均展示在底部悬浮小窗内。
struct ComicSettingsFlow: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @Binding var isPresented: Bool
    @State private var openedTab: ComicSettingsCategory?

    var body: some View {
        ReadingFloatingWindow(
            height: openedTab == nil ? 440 : 580,
            onDismiss: { isPresented = false }
        ) {
            Group {
                if let tab = openedTab {
                    ComicTabbedSettings(
                        settingsStore: settingsStore,
                        initialTab: tab,
                        onBack: {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                openedTab = nil
                            }
                        },
                        onDone: { isPresented = false }
                    )
                    .transition(.asymmetric(
                        insertion: .move(edge: .trailing).combined(with: .opacity),
                        removal: .move(edge: .trailing).combined(with: .opacity)
                    ))
                } else {
                    ComicSettingsMenu(settingsStore: settingsStore) { tab in
                        withAnimation(.easeInOut(duration: 0.2)) {
                            openedTab = tab
                        }
                    }
                    .transition(.asymmetric(
                        insertion: .move(edge: .leading).combined(with: .opacity),
                        removal: .move(edge: .leading).combined(with: .opacity)
                    ))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: openedTab)
        }
        .onAppear { openedTab = nil }
    }
}

private struct ComicSettingsMenu: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    let onOpen: (ComicSettingsCategory) -> Void

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                ReadingBrightnessRow()
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                ReadingMenuGroup {
                    Button {
                        onOpen(.appearance)
                    } label: {
                        ReadingMenuRow(icon: "paintpalette.fill", title: "背景颜色", detail: settings.resolvedBackground.displayName, showsChevron: true)
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 54)
                    Button {
                        onOpen(.appearance)
                    } label: {
                        ReadingMenuRow(icon: "slider.horizontal.3", title: "阅读设置", showsChevron: true)
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 54)
                    Button {
                        settingsStore.settings.rightToLeft.toggle()
                    } label: {
                        ReadingMenuRow(icon: "arrow.left.arrow.right", title: "从右到左（日漫）", isMarked: settings.rightToLeft)
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 54)
                    Button {
                        settingsStore.settings.autoTurnInterval = settings.isAutoTurnEnabled ? nil : 8
                    } label: {
                        ReadingMenuRow(icon: "timer", title: "自动翻页", isMarked: settings.isAutoTurnEnabled)
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 54)
                    Button {
                        lockPortrait.toggle()
                    } label: {
                        ReadingMenuRow(icon: "lock.rotation", title: "锁定竖屏", isMarked: lockPortrait)
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 54)
                    Button {
                        awake.toggle()
                    } label: {
                        ReadingMenuRow(icon: "sun.max.fill", title: "保持屏幕常亮", isMarked: awake)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
    }
}

private struct ComicTabbedSettings: View {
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
    let onBack: () -> Void
    let onDone: () -> Void

    init(settingsStore: ComicSettingsStore, initialTab: ComicSettingsCategory, onBack: @escaping () -> Void, onDone: @escaping () -> Void) {
        self.settingsStore = settingsStore
        self.onBack = onBack
        self.onDone = onDone
        _selected = State(initialValue: initialTab)
    }

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        VStack(spacing: 0) {
            ReadingSecondaryHeader(title: "阅读设置", onBack: onBack, onDone: onDone)
            ReadingSegmentedTabs(items: ComicSettingsCategory.allCases, selection: $selected) { $0.displayName }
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
            set: { settingsStore.settings.autoTurnInterval = $0 ? 8 : nil }
        )
    }

    private var autoTurnBindingValue: Binding<Double> {
        Binding(
            get: { max(2, settingsStore.settings.autoTurnInterval ?? 8) },
            set: { settingsStore.settings.autoTurnInterval = $0 }
        )
    }
}
