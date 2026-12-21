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

/// 恢复默认的三个范围：排版 / 外观 / 全部。
enum ReaderSettingsResetKind {
    case typography, appearance, all

    var actionTitle: String {
        switch self {
        case .typography: return "恢复排版"
        case .appearance: return "恢复外观"
        case .all: return "恢复全部阅读设置"
        }
    }

    var affectedItems: String {
        switch self {
        case .typography:
            return "将重置字体、字号、行距、页边距、上下边距、段落缩进与间距、对齐、字重、东亚排版与原始排版。主题、配色、自动夜间、翻页方式与自动翻页保持不变。"
        case .appearance:
            return "将重置主题、自定义配色与自动夜间时间。排版与翻页设置保持不变。"
        case .all:
            return "将重置全部阅读设置，包括主题、配色、自动夜间、排版、翻页方式、翻页动画与自动翻页间隔。"
        }
    }
}

/// 阅读设置一级菜单内容，由底栏设置按钮通过原生 popover 呈现。
struct ReaderSettingsMenu: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var themeExpanded = false
    let onOpen: (ReaderSettingsCategory) -> Void

    init(onOpen: @escaping (ReaderSettingsCategory) -> Void) {
        self.onOpen = onOpen
    }

    var body: some View {
        ZStack(alignment: .top) {
            if themeExpanded {
                themeSubmenu
                    .transition(.opacity)
            } else {
                mainMenu
                    .transition(.opacity)
            }
        }
        .frame(width: 264, height: verticalSizeClass == .compact ? 280 : 360)
        .animation(.easeInOut(duration: 0.18), value: themeExpanded)
    }

    private var mainMenu: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 0) {
                ReadingBrightnessRow()
                    .padding(.horizontal, 18)
                    .padding(.top, 10)
                    .padding(.bottom, 8)
                row(icon: "arrow.triangle.2.circlepath", title: "跟随系统", isSelected: store.settings.theme == .auto) {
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
                toggleRow(
                    icon: "timer",
                    title: store.settings.isAutoTurnEnabled
                        ? "自动翻页 · \(Int(store.settings.autoTurnSeconds.rounded())) 秒"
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

    private var autoTurnBinding: Binding<Bool> {
        Binding(
            get: { store.settings.isAutoTurnEnabled },
            set: { enabled in
                store.settings.autoTurnEnabled = enabled
                if enabled, store.settings.autoTurnInterval == nil {
                    store.settings.autoTurnInterval = 8
                }
            }
        )
    }

    private var menuDivider: some View {
        Divider().padding(.leading, 56)
    }

    private var themeSubmenu: some View {
        VStack(spacing: 0) {
            Button {
                withAnimation(.easeInOut(duration: 0.18)) { themeExpanded = false }
            } label: {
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
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("返回")
            menuDivider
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
    }
}

struct ReaderTabbedSettings: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @AppStorage("reading.edge") private var edge = 0.3
    @AppStorage("reading.volumeKeys") private var volumeKeys = false
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    @State private var selected: ReaderSettingsCategory
    @State private var resetKind: ReaderSettingsResetKind?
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
        NavigationStack {
            VStack(spacing: 0) {
                Picker("设置分类", selection: $selected) {
                    ForEach(ReaderSettingsCategory.allCases, id: \.self) { category in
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
        .confirmationDialog(
            "恢复默认设置",
            isPresented: Binding(get: { resetKind != nil }, set: { if !$0 { resetKind = nil } }),
            titleVisibility: .visible,
            presenting: resetKind
        ) { kind in
            Button(kind.actionTitle, role: .destructive) {
                switch kind {
                case .typography: store.settings.resetTypography()
                case .appearance: store.settings.resetAppearance()
                case .all: store.settings = ReaderSettings()
                }
            }
            Button("取消", role: .cancel) {}
        } message: { kind in
            Text("\(resetScopeText)。\(kind.affectedItems)")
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
            ReadingCardButtonRow(icon: "textformat", title: "恢复排版") {
                resetKind = .typography
            }
            Divider()
            ReadingCardButtonRow(icon: "paintbrush", title: "恢复外观") {
                resetKind = .appearance
            }
            Divider()
            ReadingCardButtonRow(icon: "arrow.counterclockwise", title: "恢复全部阅读设置") {
                resetKind = .all
            }
        }
    }

    private var resetScopeText: String {
        if store.supportsOverride {
            return store.isIndependent ? "仅作用于本书" : "作用于全局默认设置，影响所有使用默认设置的电子书"
        }
        return "作用于全局阅读设置"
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
            set: { enabled in
                store.settings.autoTurnEnabled = enabled
                if enabled, store.settings.autoTurnInterval == nil {
                    store.settings.autoTurnInterval = 8
                }
            }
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
