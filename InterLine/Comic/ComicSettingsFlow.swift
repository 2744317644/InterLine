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

/// 漫画阅读设置流程：右下角一级快捷小窗 → 二级分类大面板。
struct ComicSettingsFlow: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @Binding var isPresented: Bool
    @State private var openedTab: ComicSettingsCategory?
    @State private var showSheet = false

    var body: some View {
        ReadingMenuPopup(width: 264, height: 360, onDismiss: { isPresented = false }) {
            ComicSettingsMenu(settingsStore: settingsStore) { tab in
                openedTab = tab
                showSheet = true
            }
        }
        .opacity(showSheet ? 0 : 1)
        .sheet(isPresented: $showSheet, onDismiss: { isPresented = false }) {
            ComicTabbedSettings(
                settingsStore: settingsStore,
                initialTab: openedTab ?? .appearance,
                onClose: { showSheet = false }
            )
            .environment(\.readingPanelRow, Color(uiColor: .tertiarySystemBackground))
            .environment(\.readingPanel, true)
            .presentationDetents([.fraction(0.8)])
            .presentationDragIndicator(.hidden)
            .presentationCornerRadius(28)
            .presentationBackground(Color(uiColor: .secondarySystemBackground))
        }
        .onAppear { openedTab = nil }
    }
}

private struct ComicSettingsMenu: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    @State private var backgroundExpanded = false
    let onOpen: (ComicSettingsCategory) -> Void

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        ZStack(alignment: .bottom) {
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
                    row(icon: "arrow.left.arrow.right", title: "从右到左（日漫）", isMarked: settings.rightToLeft) {
                        settingsStore.settings.rightToLeft.toggle()
                    }
                    menuDivider
                    row(icon: "timer", title: "自动翻页", isMarked: settings.isAutoTurnEnabled) {
                        settingsStore.settings.autoTurnInterval = settings.isAutoTurnEnabled ? nil : 8
                    }
                    menuDivider
                    row(icon: "lock.rotation", title: "锁定竖屏", isMarked: lockPortrait) {
                        lockPortrait.toggle()
                    }
                    menuDivider
                    row(icon: "sun.max.fill", title: "保持屏幕常亮", isMarked: awake) {
                        awake.toggle()
                    }
                }
                .padding(.bottom, 8)
            }
            .opacity(backgroundExpanded ? 0.22 : 1)
            .allowsHitTesting(!backgroundExpanded)
            .accessibilityHidden(backgroundExpanded)

            if backgroundExpanded {
                backgroundSubmenu
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: backgroundExpanded)
    }

    private func row(
        icon: String,
        title: String,
        showsChevron: Bool = false,
        isMarked: Bool? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            ReadingMenuRow(icon: icon, title: title, showsChevron: showsChevron, isMarked: isMarked)
        }
        .buttonStyle(.plain)
    }

    private var menuDivider: some View {
        Divider().padding(.leading, 56)
    }

    private var backgroundSubmenu: some View {
        VStack(spacing: 0) {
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
            Divider().padding(.leading, 56)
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
        .background(.thickMaterial, in: RoundedRectangle(cornerRadius: 30, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 30, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.2), radius: 16, y: 6)
        .padding(.bottom, 30)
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
    let onClose: () -> Void

    init(settingsStore: ComicSettingsStore, initialTab: ComicSettingsCategory, onClose: @escaping () -> Void) {
        self.settingsStore = settingsStore
        self.onClose = onClose
        _selected = State(initialValue: initialTab)
    }

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        VStack(spacing: 0) {
            ReadingSecondaryHeader(title: "阅读设置", onClose: onClose)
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
