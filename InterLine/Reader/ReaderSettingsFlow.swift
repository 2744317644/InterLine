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
            return "将重置字体、字号、行距、字间距、页边距、上下边距、段落缩进与间距、对齐、字重、东亚排版与原始排版。主题、配色、自动夜间、翻页方式与自动翻页保持不变。"
        case .appearance:
            return "将重置主题、自定义配色与自动夜间时间。排版与翻页设置保持不变。"
        case .all:
            return "将重置全部阅读设置，包括主题、配色、自动夜间、排版、翻页方式、翻页动画与自动翻页间隔。"
        }
    }
}

/// 阅读界面一级原生 Menu 按钮：依托系统原生 Menu（iOS 26 无箭头 Liquid Glass 原地变形展开），点击「阅读设置」立即弹出二级面板。
struct ReaderQuickMenu: View {
    @ObservedObject var store: ReaderSettingsStore
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    let systemIsDark: Bool
    let onOpenSettings: () -> Void

    var body: some View {
        ReadingCircleMenu(label: "阅读设置", icon: "ellipsis") {
            Section {
                Menu {
                    ForEach(ReaderTheme.allCases) { theme in
                        let active = !store.settings.customColorsEnabled && store.settings.theme == theme
                        Toggle(isOn: Binding(
                            get: { active },
                            set: { _ in
                                var next = store.settings
                                next.customColorsEnabled = false
                                next.theme = theme
                                store.settings = next
                            }
                        )) {
                            Label(theme.displayName, systemImage: themeIcon(theme))
                        }
                    }
                } label: {
                    Label {
                        Text("主题模式")
                        Text(store.settings.themeDescription(systemIsDark: systemIsDark))
                    } icon: {
                        Image(systemName: "circle.lefthalf.filled")
                    }
                }
                Button(action: onOpenSettings) {
                    Label("阅读设置", systemImage: "paintbrush")
                }
            }
            Section {
                Toggle(isOn: autoTurnBinding) {
                    Label(
                        store.settings.isAutoTurnEnabled
                            ? "自动翻页 · \(Int(store.settings.autoTurnSeconds.rounded()))秒"
                            : "自动翻页",
                        systemImage: "timer"
                    )
                }
                Toggle(isOn: $lockPortrait) {
                    Label("锁定竖屏", systemImage: "lock.rotation")
                }
                Toggle(isOn: $awake) {
                    Label("保持常亮", systemImage: "sun.max")
                }
            }
        }
    }

    private func themeIcon(_ theme: ReaderTheme) -> String {
        switch theme {
        case .auto: return "arrow.triangle.2.circlepath"
        case .light: return "sun.max"
        case .sepia: return "book"
        case .dark: return "moon"
        }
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
}

/// 阅读界面二级分类设置面板（同时复用于全局「设置 → 电子书阅读」）：顶部分段切换「外观 / 排版 / 页面 / 手势」，内部复用原生分组 Form。
struct ReaderSettingsFlow: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @AppStorage("reading.edge") private var edge = 0.3
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("reading.volumeKeys") private var volumeKeys = false
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    @Environment(\.colorScheme) private var scheme
    @State private var selectedTab: ReaderSettingsCategory
    @State private var resetKind: ReaderSettingsResetKind?
    @State private var useDefaults = false
    @State private var pickingFont = false
    @State private var fontFailed = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private let embedded: Bool

    private var panelRow: Color? {
        embedded ? nil : ReadingSheetBackground.rowColor(reduceTransparency: reduceTransparency)
    }

    init(initialCategory: ReaderSettingsCategory? = nil, embedded: Bool = false) {
        _selectedTab = State(initialValue: initialCategory ?? .appearance)
        self.embedded = embedded
    }

    var body: some View {
        Group {
            if embedded {
                settingsBody
                    .navigationTitle("电子书阅读")
                    .navigationBarTitleDisplayMode(.inline)
            } else {
                NavigationStack {
                    settingsBody
                        .toolbarBackground(.hidden, for: .navigationBar)
                        .navigationTitle("阅读设置")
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
        .confirmationDialog("清除本书的外观、排版和翻页偏好，改用全局设置？", isPresented: $useDefaults, titleVisibility: .visible) {
            Button("使用全局设置", role: .destructive) { store.setIndependent(false) }
        }
    }

    private var settingsBody: some View {
        VStack(spacing: 0) {
            Picker("设置分类", selection: $selectedTab) {
                ForEach(ReaderSettingsCategory.allCases, id: \.self) { category in
                    Text(category.displayName).tag(category)
                }
            }
            .pickerStyle(.segmented)
            .appSensoryFeedback(.selection, trigger: selectedTab)
            .padding(.horizontal, 16)
            .padding(.top, 4)
            .padding(.bottom, 8)

            Form {
                Group {
                    switch selectedTab {
                    case .appearance: appearanceTab
                    case .typography: typographyTab
                    case .page: pageTab
                    case .gesture: gestureTab
                    }
                }
                .listItemTint(.fixed(.primary))
            }
            .scrollContentBackground(panelRow == nil ? .automatic : .hidden)
        }
    }

    private var bookScopeBinding: Binding<Bool> {
        Binding(
            get: { store.isIndependent },
            set: { enabled in
                if enabled {
                    store.setIndependent(true)
                } else {
                    useDefaults = true
                }
            }
        )
    }

    private var followSystemBinding: Binding<Bool> {
        Binding(
            get: { !store.settings.customColorsEnabled && store.settings.theme == .auto },
            set: { enabled in
                var next = store.settings
                next.customColorsEnabled = false
                next.theme = enabled ? .auto : (scheme == .dark ? .dark : .light)
                store.settings = next
            }
        )
    }

    private var modePicker: some View {
        let layout = typeSize > .xLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Label("翻页方式", systemImage: "book.pages").font(.subheadline)
            Picker("翻页方式", selection: $store.settings.scroll) {
                Text("分页").tag(false)
                Text("连续滚动").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("翻页方式")
            .appSensoryFeedback(.selection, trigger: store.settings.scroll)
        }
    }

    private var themeBinding: Binding<ReaderTheme> {
        Binding(get: { store.settings.theme }, set: { theme in
            var next = store.settings
            next.customColorsEnabled = false
            next.theme = theme
            store.settings = next
        })
    }

    private func previewSection(compact: Bool = false) -> some View {
        Section {
            ReadingSample(settings: store.settings, compact: compact, showsHeading: false)
                .accessibilityIdentifier("reading.preview")
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
        }
        .listRowInsets(EdgeInsets())
        .listRowBackground(Color.clear)
    }

    @ViewBuilder
    private var appearanceTab: some View {
        if store.supportsOverride {
            Section {
                Toggle(isOn: bookScopeBinding) {
                    Label("本书独立样式", systemImage: "book")
                }
            } footer: {
                Text(store.isIndependent
                     ? "外观、排版与翻页偏好仅保存在本书，不影响其他电子书。"
                     : "当前修改同步应用于所有使用全局默认设置的电子书。")
            }
            .listRowBackground(panelRow)
        }

        Section {
            VStack(alignment: .leading, spacing: 12) {
                Label("阅读主题色", systemImage: "paintbrush")
                    .font(.subheadline)
                ReaderThemeSwatches(
                    selection: themeBinding,
                    overridden: store.settings.customColorsEnabled,
                    includesAuto: false
                )
            }
            .padding(.vertical, 4)
        } footer: {
            if store.settings.customColorsEnabled || store.settings.isNight(at: .now) {
                Text("当前使用\(store.settings.themeDescription(systemIsDark: scheme == .dark))。")
            }
        }
        .listRowBackground(panelRow)

        if !embedded {
            Section {
                ReadingBrightnessControls()
            } footer: {
                Text("拖动滑杆即可启用独立阅读亮度，退出阅读后自动恢复系统亮度。")
            }
            .listRowBackground(panelRow)
        }

        Section {
            Toggle(isOn: followSystemBinding) {
                Label("主题跟随系统", systemImage: "arrow.triangle.2.circlepath")
            }
            Toggle(isOn: autoNightBinding) {
                Label("自动夜间", systemImage: "moon")
            }
            if store.settings.isAutoNightEnabled {
                DatePicker(selection: minuteBinding(\.nightStartMinutes, fallback: 22 * 60), displayedComponents: .hourAndMinute) {
                    Label("开始时间", systemImage: "sunset")
                }
                DatePicker(selection: minuteBinding(\.nightEndMinutes, fallback: 7 * 60), displayedComponents: .hourAndMinute) {
                    Label("结束时间", systemImage: "sunrise")
                }
            }
        } footer: {
            Text("自动夜间在设定时间段内切换为深色主题。")
        }
        .listRowBackground(panelRow)

        Section {
            Toggle(isOn: $store.settings.customColorsEnabled) {
                Label("自定义配色", systemImage: "square.on.square")
            }
            if store.settings.customColorsEnabled {
                ColorPicker(selection: hexBinding(\.customBackgroundHex, fallback: "#FBF6EA")) {
                    Label("背景颜色", systemImage: "rectangle.fill")
                }
                ColorPicker(selection: hexBinding(\.customTextColorHex, fallback: "#2B2B2B")) {
                    Label("文字颜色", systemImage: "character")
                }
            }
        } footer: {
            Text("开启后以自定义背景与文字颜色为准，不影响已保存的主题选择。")
        }
        .listRowBackground(panelRow)

        if !embedded {
            Section {
                NavigationLink {
                    ReadingHUDSettings()
                        .navigationTitle("HUD 与状态栏")
                        .environment(\.readingPanelRow, panelRow)
                } label: {
                    Label("HUD 与状态栏", systemImage: "rectangle.grid.1x2")
                }
            }
            .listRowBackground(panelRow)
        }
    }

    @ViewBuilder
    private var typographyTab: some View {
        previewSection(compact: true)

        Section {
            Toggle(isOn: $store.settings.usePublisherStyles) {
                Label("原始排版", systemImage: "doc.plaintext")
            }
        } footer: {
            Text("使用书内出版商样式，停用下方的字号、字体、行距与段落调整。")
        }
        .listRowBackground(panelRow)

        Section {
            let layout = typeSize > .xLarge
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Text("字号").font(.subheadline).fixedSize()
                ReaderFontSizeControl(value: $store.settings.fontSize)
            }
            layout {
                Text("字体").font(.subheadline).fixedSize()
                ReaderFontChips(settings: $store.settings)
            }
        }
        .disabled(store.settings.usePublisherStyles)
        .listRowBackground(panelRow)

        Section {
            Toggle(isOn: $store.settings.isLineHeightEnabled) {
                Label("自定义行距", systemImage: "text.alignleft")
            }
            if let height = store.settings.activeLineHeight {
                HStack {
                    Slider(value: lineHeightBinding, in: 1.2...2.2, step: 0.05)
                        .appSensoryFeedback(.selection, trigger: height)
                    Text("\(height.formatted()) 倍")
                        .monospacedDigit()
                        .font(.subheadline)
                }
            }
            Toggle(isOn: $store.settings.isLetterSpacingEnabled) {
                Label("自定义字间距", systemImage: "arrow.left.and.right")
            }
            if let spacing = store.settings.activeLetterSpacing {
                HStack {
                    Slider(value: letterSpacingBinding, in: 0...0.3, step: 0.02)
                        .appSensoryFeedback(.selection, trigger: spacing)
                    Text("\(spacing.formatted(.number.precision(.fractionLength(2)))) em")
                        .monospacedDigit()
                        .font(.subheadline)
                }
            }
            ReadingOptionPicker(title: "首行缩进", selection: indentBinding)
            Toggle(isOn: $store.settings.isParagraphSpacingEnabled) {
                Label("自定义段落间距", systemImage: "arrow.up.and.down.text.horizontal")
            }
            if let spacing = store.settings.resolvedParagraphSpacing {
                HStack {
                    Slider(value: paragraphSpacingBinding, in: 0...1.5, step: 0.05)
                        .appSensoryFeedback(.selection, trigger: spacing)
                    Text(spacing.formatted(.number.precision(.fractionLength(2))))
                        .monospacedDigit()
                        .font(.subheadline)
                }
            }
            ReadingOptionPicker(title: "对齐方式", selection: textAlignBinding)
            ReadingOptionPicker(title: "字重", selection: fontWeightBinding)
            Toggle(isOn: $store.settings.cjkEnhancement) {
                Label("东亚排版优化", systemImage: "character.book.closed")
            }
        }
        .disabled(store.settings.usePublisherStyles)
        .listRowBackground(panelRow)

        Section {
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
                }
            }
            Button {
                pickingFont = true
            } label: {
                Label("从文件导入字体（TTF / OTF）", systemImage: "plus.circle")
            }
            NavigationLink {
                ImportedFontsView()
                    .environment(\.readingPanelRow, panelRow)
            } label: {
                LabeledContent {
                    Text("\(ImportedFont.installed().count) 个")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } label: {
                    Label("管理导入字体", systemImage: "textformat")
                }
            }
        }
        .listRowBackground(panelRow)
    }

    @ViewBuilder
    private var pageTab: some View {
        Section {
            modePicker
            VStack(alignment: .leading, spacing: 4) {
                Text("页边距 \(store.settings.pageMargins.formatted()) 倍").font(.subheadline)
                Slider(value: $store.settings.pageMargins, in: 0.5...2.5, step: 0.1)
                    .appSensoryFeedback(.selection, trigger: store.settings.pageMargins)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("上下边距 \(Int(store.settings.verticalMarginPoints.rounded())) pt").font(.subheadline)
                Slider(value: verticalMarginsBinding, in: 0...64, step: 2)
                    .appSensoryFeedback(.selection, trigger: store.settings.verticalMarginPoints)
            }
            Toggle(isOn: landscapeBinding) {
                Label("横屏双栏", systemImage: "rectangle.split.2x1")
            }
            .disabled(store.settings.scroll)
        } footer: {
            Text("横屏双栏仅在分页阅读时生效。")
        }
        .listRowBackground(panelRow)

        Section {
            Toggle(isOn: animateBinding) {
                Label("翻页动画", systemImage: "rectangle.on.rectangle")
            }
            ReadingOptionPicker(title: "进度单位", selection: progressUnitBinding)
            Toggle(isOn: autoTurnBinding) {
                Label("自动翻页 · \(Int(store.settings.autoTurnSeconds.rounded())) 秒", systemImage: "timer")
            }
            if store.settings.isAutoTurnEnabled {
                Slider(value: autoTurnBindingValue, in: 2...30, step: 1)
                    .accessibilityLabel("自动翻页间隔")
                    .appSensoryFeedback(.selection, trigger: store.settings.autoTurnSeconds)
            }
        } footer: {
            Text("位置编号与字号无关；本章页码按当前版式计算。自动翻页在隐藏工具栏后开始，页末停止；连续滚动模式下每次前进一屏。")
        }
        .listRowBackground(panelRow)

        Section {
            Button {
                resetKind = .typography
            } label: {
                Label("恢复排版", systemImage: "textformat")
            }
            Button {
                resetKind = .appearance
            } label: {
                Label("恢复外观", systemImage: "paintbrush")
            }
            Button(role: .destructive) {
                resetKind = .all
            } label: {
                Label("恢复全部阅读设置", systemImage: "arrow.counterclockwise")
            }
        }
        .listRowBackground(panelRow)
    }

    private var resetScopeText: String {
        if store.supportsOverride {
            return store.isIndependent ? "仅作用于本书" : "作用于全局默认设置，影响所有使用默认设置的电子书"
        }
        return "作用于全局阅读设置"
    }

    @ViewBuilder
    private var gestureTab: some View {
        Section {
            ReaderTapZonePickerRow(preset: $interaction.layout.preset)
            if interaction.layout.preset == .standard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("左右翻页区域 \(Int((edge * 100).rounded()))%")
                        .font(.subheadline)
                    Slider(value: $edge, in: 0.15...0.4, step: 0.05)
                        .appSensoryFeedback(.selection, trigger: edge)
                }
            } else {
                ReaderTapZoneGridEditor(layout: $interaction.layout)
            }
        } header: {
            Text("点击区域")
        } footer: {
            Text(interaction.layout.preset == .standard
                 ? "左右边缘翻页，中间区域切换工具栏。\(interaction.hasComicOverride ? "点击区域仅用于电子书，边缘宽度与漫画共用。" : "电子书与漫画共用点击区域。")"
                 : (store.settings.scroll ? "当前为连续滚动，点击仍只切换工具栏。" : "点击对应区域执行所选操作，分页阅读时生效。"))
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
            Text("音量键、锁定竖屏与屏幕常亮与漫画共用，仅在阅读时生效。")
        }
        .listRowBackground(panelRow)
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

    private var lineHeightBinding: Binding<Double> {
        Binding(
            get: { store.settings.lineHeight ?? 1.6 },
            set: { store.settings.lineHeight = $0 }
        )
    }

    private var letterSpacingBinding: Binding<Double> {
        Binding(
            get: { store.settings.letterSpacing ?? 0.05 },
            set: { store.settings.letterSpacing = $0 }
        )
    }

    private var indentBinding: Binding<ReaderParagraphIndent> {
        Binding(
            get: { store.settings.paragraphIndent ?? .automatic },
            set: { store.settings.paragraphIndent = $0 == .automatic ? nil : $0 }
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

    private var progressUnitBinding: Binding<ReaderProgressUnit> {
        Binding(
            get: { store.settings.resolvedProgressUnit },
            set: { store.settings.progressUnit = $0 }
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
