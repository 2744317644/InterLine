import SwiftUI
import UIKit
import UniformTypeIdentifiers

enum ReaderSettingsCategory: String, CaseIterable, Hashable {
    case appearance, typography, page, gesture

    var displayName: String {
        switch self {
        case .appearance: return "外观"
        case .typography: return "排版"
        case .page: return "页面"
        case .gesture: return "手势"
        }
    }
}

/// 阅读设置流程：右下角一级快捷小窗 → 二级分类大面板。
struct ReaderSettingsFlow: View {
    @Binding var isPresented: Bool
    @State private var openedTab: ReaderSettingsCategory?
    @State private var showSheet = false

    var body: some View {
        ReadingMenuPopup(width: 264, height: 360, onDismiss: { isPresented = false }) {
            ReaderSettingsMenu { tab in
                openedTab = tab
                showSheet = true
            }
        }
        .opacity(showSheet ? 0 : 1)
        .sheet(isPresented: $showSheet, onDismiss: { isPresented = false }) {
            ReaderTabbedSettings(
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

private struct ReaderSettingsMenu: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    @State private var themeExpanded = false
    let onOpen: (ReaderSettingsCategory) -> Void

    var body: some View {
        ZStack(alignment: .bottom) {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 0) {
                    ReadingBrightnessRow()
                        .padding(.horizontal, 18)
                        .padding(.top, 10)
                        .padding(.bottom, 8)
                    row(icon: "arrow.triangle.2.circlepath", title: "跟随系统", isMarked: store.settings.theme == .auto) {
                        store.settings.theme = .auto
                    }
                    menuDivider
                    row(icon: "circle.righthalf.filled", title: "主题模式", showsChevron: true) {
                        withAnimation(.easeInOut(duration: 0.18)) { themeExpanded = true }
                    }
                    menuDivider
                    row(icon: "paintbrush.fill", title: "阅读设置", showsChevron: true) {
                        onOpen(.appearance)
                    }
                    menuDivider
                    row(icon: "timer", title: "自动翻页", isMarked: store.settings.isAutoTurnEnabled) {
                        store.settings.autoTurnInterval = store.settings.isAutoTurnEnabled ? nil : 8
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
            .opacity(themeExpanded ? 0.22 : 1)
            .allowsHitTesting(!themeExpanded)
            .accessibilityHidden(themeExpanded)

            if themeExpanded {
                themeSubmenu
                    .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
            }
        }
        .animation(.easeInOut(duration: 0.18), value: themeExpanded)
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

    private var themeSubmenu: some View {
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Image(systemName: "circle.righthalf.filled")
                    .font(.system(size: 18, weight: .medium))
                    .frame(width: 24)
                Text("主题模式")
                    .font(.system(size: 17))
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 18)
            .frame(height: 48)
            Divider().padding(.leading, 56)
            ForEach(ReaderTheme.allCases) { theme in
                Button {
                    store.settings.theme = theme
                    withAnimation(.easeInOut(duration: 0.18)) { themeExpanded = false }
                } label: {
                    HStack {
                        Text(theme == .auto ? "跟随系统" : theme.displayName)
                            .font(.system(size: 17))
                        Spacer()
                        if store.settings.theme == theme {
                            Image(systemName: "checkmark")
                                .font(.system(size: 15, weight: .semibold))
                        }
                    }
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(store.settings.theme == theme ? .isSelected : [])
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

private struct ReaderTabbedSettings: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @AppStorage("reading.edge") private var edge = 0.3
    @AppStorage("reading.volumeKeys") private var volumeKeys = false
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    @State private var selected: ReaderSettingsCategory
    @State private var reset = false
    @State private var useDefaults = false
    @State private var pickingFont = false
    @State private var fontFailed = false
    @State private var managingFonts = false
    let onClose: () -> Void

    init(initialTab: ReaderSettingsCategory, onClose: @escaping () -> Void) {
        self.onClose = onClose
        _selected = State(initialValue: initialTab)
    }

    var body: some View {
        VStack(spacing: 0) {
            ReadingSecondaryHeader(title: "阅读设置", onClose: onClose)
            ReadingSegmentedTabs(items: ReaderSettingsCategory.allCases, selection: $selected) { $0.displayName }
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 12) {
                    switch selected {
                    case .appearance: appearanceTab
                    case .typography: typographyTab
                    case .page: pageTab
                    case .gesture: gestureTab
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 28)
            }
        }
        .fileImporter(isPresented: $pickingFont, allowedContentTypes: [.font]) { result in
            Task { @MainActor in
                do {
                    let font = try await ImportedFont.install(result.get())
                    font.registerPreview()
                    store.settings.importedFont = font
                } catch {
                    fontFailed = true
                }
            }
        }
        .alert("无法读取字体，请选择有效的 TTF 或 OTF 文件。", isPresented: $fontFailed) {
            Button("好", role: .cancel) {}
        }
        .confirmationDialog("恢复初始排版？", isPresented: $reset, titleVisibility: .visible) {
            Button("恢复默认排版", role: .destructive) { store.settings = ReaderSettings() }
        }
        .confirmationDialog("清除本书的独立排版并使用全局设置？", isPresented: $useDefaults, titleVisibility: .visible) {
            Button("使用全局设置", role: .destructive) { store.setIndependent(false) }
        }
        .sheet(isPresented: $managingFonts) {
            ReadingSettingsPanel(title: "导入字体") {
                ImportedFontsView()
            }
        }
    }

    private var previewCard: some View {
        ReadingSample(settings: store.settings, compact: true)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
    }

    @ViewBuilder
    private var appearanceTab: some View {
        previewCard
        DeckCard {
            ReaderThemeSwatches(selection: $store.settings.theme)
        }
        DeckCard {
            VStack(alignment: .leading, spacing: 12) {
                if store.supportsOverride {
                    Toggle("仅对本书生效", isOn: Binding(
                        get: { store.isIndependent },
                        set: { enabled in
                            if enabled { store.setIndependent(true) } else { useDefaults = true }
                        }
                    ))
                    Text(store.isIndependent ? "本书的排版单独保存。" : "当前修改会影响使用默认排版的书籍。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Divider()
                }
                Toggle("自定义配色", isOn: customColorsBinding)
                if store.settings.customColorsEnabled {
                    ColorPicker("背景颜色", selection: hexBinding(\.customBackgroundHex, fallback: "#FBF6EA"))
                    ColorPicker("文字颜色", selection: hexBinding(\.customTextColorHex, fallback: "#2B2B2B"))
                }
                Toggle("自动夜间", isOn: autoNightBinding)
                if store.settings.isAutoNightEnabled {
                    DatePicker("开始时间", selection: minuteBinding(\.nightStartMinutes, fallback: 22 * 60), displayedComponents: .hourAndMinute)
                    DatePicker("结束时间", selection: minuteBinding(\.nightEndMinutes, fallback: 7 * 60), displayedComponents: .hourAndMinute)
                }
            }
        }
        ReadingSettingsNote("自动夜间在设定时间段内切换到深色主题；自定义配色开启时以自定义背景与文字颜色为准。")
    }

    @ViewBuilder
    private var typographyTab: some View {
        previewCard
        DeckCard {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Text("字号").font(.subheadline)
                    ReaderFontSizeControl(value: $store.settings.fontSize)
                }
                HStack(spacing: 10) {
                    Text("字体").font(.subheadline)
                    ReaderFontChips(settings: $store.settings)
                }
            }
            .disabled(store.settings.usePublisherStyles)
        }
        if store.settings.usePublisherStyles {
            ReadingSettingsNote("书内原始排版已开启，字号与字体不会生效。")
        }
        DeckCard {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("自定义行距", isOn: lineHeightEnabledBinding)
                if let height = store.settings.lineHeight {
                    HStack {
                        Slider(value: lineHeightBinding, in: 1.2...2.2, step: 0.05)
                        Text("\(height.formatted()) 倍")
                            .monospacedDigit()
                            .font(.subheadline)
                    }
                }
                Picker("首行缩进", selection: indentBinding) {
                    ForEach(ReaderParagraphIndent.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("自定义段落间距", isOn: paragraphSpacingEnabledBinding)
                if let spacing = store.settings.paragraphSpacing {
                    HStack {
                        Slider(value: paragraphSpacingBinding, in: 0...1.5, step: 0.05)
                        Text(spacing.formatted(.number.precision(.fractionLength(2))))
                            .monospacedDigit()
                            .font(.subheadline)
                    }
                }
                Picker("对齐方式", selection: textAlignBinding) {
                    ForEach(ReaderTextAlign.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                Picker("字重", selection: fontWeightBinding) {
                    ForEach(ReaderFontWeight.allCases) { weight in
                        Text(weight.displayName).tag(weight)
                    }
                }
                .pickerStyle(.segmented)
                Toggle("东亚排版优化", isOn: $store.settings.cjkEnhancement)
            }
            .disabled(store.settings.usePublisherStyles)
        }
        DeckCard {
            VStack(alignment: .leading, spacing: 10) {
                if let custom = store.settings.importedFont {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("当前导入字体")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(custom.url == nil ? "请重新导入" : custom.name)
                                .font(.subheadline)
                        }
                        Spacer(minLength: 8)
                        Button("切换到内置字体") {
                            store.settings.importedFont = nil
                        }
                        .font(.footnote)
                        .foregroundStyle(Color.accentColor)
                    }
                }
                ReadingCardButtonRow(icon: "plus.circle", title: "从文件导入字体（TTF / OTF）") {
                    pickingFont = true
                }
                Divider()
                ReadingCardButtonRow(icon: "textformat", title: "管理导入字体", detail: "\(ImportedFont.installed().count) 个") {
                    managingFonts = true
                }
            }
        }
    }

    @ViewBuilder
    private var pageTab: some View {
        DeckCard {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("翻页方式").font(.subheadline)
                    Picker("翻页方式", selection: $store.settings.scroll) {
                        Text("分页").tag(false)
                        Text("连续滚动").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("页边距 \(store.settings.pageMargins.formatted()) 倍").font(.subheadline)
                    Slider(value: $store.settings.pageMargins, in: 0.5...2.5, step: 0.1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("上下边距 \(Int(store.settings.verticalMarginPoints.rounded())) pt").font(.subheadline)
                    Slider(value: verticalMarginsBinding, in: 0...64, step: 2)
                }
                Toggle("横屏双栏", isOn: landscapeBinding)
                    .disabled(store.settings.scroll)
                Toggle("原始排版", isOn: $store.settings.usePublisherStyles)
            }
        }
        DeckCard {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("翻页动画", isOn: animateBinding)
                Toggle("自动翻页", isOn: autoTurnBinding)
                if store.settings.isAutoTurnEnabled {
                    HStack {
                        Slider(value: autoTurnBindingValue, in: 2...30, step: 1)
                        Text("每 \(Int(store.settings.autoTurnSeconds.rounded())) 秒")
                            .monospacedDigit()
                            .font(.subheadline)
                    }
                }
            }
        }
        ReadingSettingsNote("原始排版使用书内样式，停用自定义字体、字号、行距、段落与东亚排版。横屏双栏仅在分页阅读时生效。自动翻页在隐藏工具栏后开始，页末停止；连续滚动模式下每次前进一屏。")
        DeckCard {
            ReadingCardButtonRow(icon: "arrow.counterclockwise", title: "恢复默认排版") {
                reset = true
            }
        }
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
                        Text("左右边缘翻页，中间区域切换工具栏。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ReaderTapZoneGridEditor(layout: $interaction.layout)
                    Text(store.settings.scroll ? "当前为连续滚动，点击仍只切换工具栏。" : "点击对应区域执行所选操作，分页阅读时生效。")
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
        ReadingSettingsNote("连续滚动时点击仍只切换工具栏；音量键与锁定竖屏仅阅读时生效。")
    }

    // MARK: - 绑定

    private var verticalMarginsBinding: Binding<Double> {
        Binding(
            get: { store.settings.verticalMarginPoints },
            set: { store.settings.verticalMargins = $0 }
        )
    }

    private var landscapeBinding: Binding<Bool> {
        Binding(
            get: { store.settings.landscapeTwoColumnsEnabled },
            set: { store.settings.landscapeTwoColumns = $0 }
        )
    }

    private var lineHeightEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.settings.lineHeight != nil },
            set: { store.settings.lineHeight = $0 ? 1.6 : nil }
        )
    }

    private var lineHeightBinding: Binding<Double> {
        Binding(
            get: { store.settings.lineHeight ?? 1.6 },
            set: { store.settings.lineHeight = $0 }
        )
    }

    private var indentBinding: Binding<ReaderParagraphIndent> {
        Binding(
            get: { store.settings.paragraphIndent ?? .automatic },
            set: { store.settings.paragraphIndent = $0 == .automatic ? nil : $0 }
        )
    }

    private var paragraphSpacingEnabledBinding: Binding<Bool> {
        Binding(
            get: { store.settings.paragraphSpacing != nil },
            set: { store.settings.paragraphSpacing = $0 ? 0.35 : nil }
        )
    }

    private var paragraphSpacingBinding: Binding<Double> {
        Binding(
            get: { store.settings.paragraphSpacing ?? 0.35 },
            set: { store.settings.paragraphSpacing = $0 }
        )
    }

    private var textAlignBinding: Binding<ReaderTextAlign> {
        Binding(
            get: { store.settings.textAlign ?? .justify },
            set: { store.settings.textAlign = $0 }
        )
    }

    private var fontWeightBinding: Binding<ReaderFontWeight> {
        Binding(
            get: { store.settings.fontWeight ?? .regular },
            set: { store.settings.fontWeight = $0 }
        )
    }

    private var customColorsBinding: Binding<Bool> {
        Binding(
            get: { store.settings.customColorsEnabled },
            set: { enabled in
                if enabled {
                    if store.settings.customBackgroundHex == nil {
                        store.settings.customBackgroundHex = "#FBF6EA"
                    }
                    if store.settings.customTextColorHex == nil {
                        store.settings.customTextColorHex = "#2B2B2B"
                    }
                } else {
                    store.settings.customBackgroundHex = nil
                    store.settings.customTextColorHex = nil
                }
            }
        )
    }

    private var autoNightBinding: Binding<Bool> {
        Binding(
            get: { store.settings.isAutoNightEnabled },
            set: { store.settings.autoNight = $0 }
        )
    }

    private var animateBinding: Binding<Bool> {
        Binding(
            get: { store.settings.isPageTurnAnimated },
            set: { store.settings.animatePageTurn = $0 }
        )
    }

    private var autoTurnBinding: Binding<Bool> {
        Binding(
            get: { store.settings.isAutoTurnEnabled },
            set: { store.settings.autoTurnInterval = $0 ? 8 : nil }
        )
    }

    private var autoTurnBindingValue: Binding<Double> {
        Binding(
            get: { max(2, store.settings.autoTurnInterval ?? 8) },
            set: { store.settings.autoTurnInterval = $0 }
        )
    }

    private func hexBinding(_ keyPath: WritableKeyPath<ReaderSettings, String?>, fallback: String) -> Binding<Color> {
        Binding(
            get: { Color(readerHex: store.settings[keyPath: keyPath] ?? fallback) },
            set: { color in
                if let hex = color.readerHexString { store.settings[keyPath: keyPath] = hex }
            }
        )
    }

    private func minuteBinding(_ keyPath: WritableKeyPath<ReaderSettings, Int?>, fallback: Int) -> Binding<Date> {
        Binding(
            get: {
                let minutes = store.settings[keyPath: keyPath] ?? fallback
                return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                store.settings[keyPath: keyPath] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }
}
