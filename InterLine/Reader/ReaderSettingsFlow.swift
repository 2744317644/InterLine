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
                                switch theme {
                                case .auto:
                                    next.colorMode = .device
                                case .light:
                                    next.colorMode = .light
                                    if next.themePreset == .quiet { next.themePreset = .original }
                                case .sepia:
                                    next.colorMode = .light
                                    next.themePreset = .calm
                                case .dark:
                                    next.colorMode = .dark
                                }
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

private enum ReaderSettingsRoute: Hashable {
    case customize(ReaderSettingsCategory)
}

/// 阅读界面二级「主题与设置」面板：1:1 复刻 Apple Books 样式——
/// 顶部圆形关闭按钮 + 左对齐标题、字号「小 | 大」胶囊、翻页动画与颜色模式双图标胶囊菜单、
/// 亮度滑块、3×2 六大阅读主题预设卡片与底部「自定义」入口。
struct ReaderSettingsFlow: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @AppStorage("reading.brightness") private var storedBrightness: Double = -1
    @State private var brightnessValue: Double = 0.5
    @State private var isDraggingBrightness = false
    @State private var fontSizeTick = 0
    @State private var themeTapTick = 0
    @State private var path: [ReaderSettingsRoute]
    @State private var sheetDetent: PresentationDetent

    private static let compactHeight: PresentationDetent = .height(478)
    private let fontRange: ClosedRange<Double> = 0.6...2.4

    init(initialCategory: ReaderSettingsCategory? = nil) {
        if let initialCategory {
            _path = State(initialValue: [.customize(initialCategory)])
            _sheetDetent = State(initialValue: .large)
        } else {
            _path = State(initialValue: [])
            _sheetDetent = State(initialValue: Self.compactHeight)
        }
    }

    private var expandedDetent: PresentationDetent {
        AdaptiveSheetDetent.expanded(
            reduceTransparency: reduceTransparency,
            verticalSizeClass: verticalSizeClass
        )
    }

    private var activeDetents: Set<PresentationDetent> {
        if verticalSizeClass == .compact {
            return [.large]
        }
        return path.isEmpty ? [Self.compactHeight] : [Self.compactHeight, expandedDetent]
    }

    private var previewIsDark: Bool {
        store.settings.effectiveColorModeIsDark(
            systemIsDark: colorScheme == .dark,
            screenBrightness: brightnessValue
        )
    }

    private var pageTurnBinding: Binding<ReaderPageTurnStyle> {
        Binding(
            get: { store.settings.resolvedPageTurnStyle },
            set: { store.settings.resolvedPageTurnStyle = $0 }
        )
    }

    private var colorModeBinding: Binding<ReaderColorMode> {
        Binding(
            get: { store.settings.resolvedColorMode },
            set: { store.settings.resolvedColorMode = $0 }
        )
    }

    var body: some View {
        NavigationStack(path: $path) {
            themesAndSettingsBody
                .toolbar(.hidden, for: .navigationBar)
                .glassNavigationContainer()
                .navigationDestination(for: ReaderSettingsRoute.self) { route in
                    switch route {
                    case .customize(let category):
                        ReaderCustomizeSettingsView(initialCategory: category)
                    }
                }
        }
        .environment(\.readingPanelRow, ReadingSheetBackground.rowColor(reduceTransparency: reduceTransparency))
        .presentationDetents(activeDetents, selection: $sheetDetent)
        .presentationDragIndicator(path.isEmpty ? .hidden : .visible)
        .modifier(LegacyThemesSheetBackground())
        .onAppear {
            syncBrightness()
            if !path.isEmpty {
                sheetDetent = expandedDetent
            }
        }
        .onChange(of: path.isEmpty) { _, isRoot in
            withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.86)) {
                sheetDetent = isRoot ? Self.compactHeight : expandedDetent
            }
        }
        .onChange(of: storedBrightness) { _, newValue in
            if newValue >= 0 {
                brightnessValue = min(max(newValue, 0.05), 1)
            } else {
                Task { @MainActor in
                    brightnessValue = min(max(Double(UIScreen.main.brightness), 0.05), 1)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in
            if storedBrightness < 0 {
                brightnessValue = min(max(Double(UIScreen.main.brightness), 0.05), 1)
            }
        }
    }

    // MARK: - 「主题与设置」主体（1:1 Apple Books 布局）

    private var themesAndSettingsBody: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 16) {
                headerRow
                topControlsRow
                brightnessRow
                themePresetGrid
                customizeButton
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .appSensoryFeedback(.selection, trigger: fontSizeTick)
        .appSensoryFeedback(.selection, trigger: themeTapTick)
        .appSensoryFeedback(.selection, trigger: store.settings.resolvedPageTurnStyle)
        .appSensoryFeedback(.selection, trigger: store.settings.resolvedColorMode)
    }

    private var headerRow: some View {
        HStack(spacing: 14) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 42, height: 42)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .adaptiveGlass(in: Circle(), interactive: true)
            .accessibilityLabel("关闭")

            Text("主题与设置")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: 0)
        }
    }

    private var topControlsRow: some View {
        HStack(spacing: 12) {
            // 左胶囊：字号「小 | 大」步进
            HStack(spacing: 0) {
                Button { stepFontSize(by: -0.1) } label: {
                    Text("小")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(store.settings.fontSize <= fontRange.lowerBound + 0.001 ? 0.32 : 1)
                .disabled(store.settings.fontSize <= fontRange.lowerBound + 0.001)
                .accessibilityLabel("减小字号")

                Rectangle()
                    .fill(Color.primary.opacity(0.14))
                    .frame(width: 1, height: 22)

                Button { stepFontSize(by: 0.1) } label: {
                    Text("大")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(store.settings.fontSize >= fontRange.upperBound - 0.001 ? 0.32 : 1)
                .disabled(store.settings.fontSize >= fontRange.upperBound - 0.001)
                .accessibilityLabel("增大字号")
            }
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(Color.primary.opacity(0.08), in: Capsule())

            // 右胶囊：翻页动画 Menu + 颜色模式匹配 Menu
            HStack(spacing: 0) {
                Menu {
                    Picker("翻页动画", selection: pageTurnBinding) {
                        ForEach(ReaderPageTurnStyle.allCases) { style in
                            Label(style.displayName, systemImage: style.symbolName)
                                .tag(style)
                        }
                    }
                } label: {
                    Image(systemName: store.settings.resolvedPageTurnStyle.symbolName)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .menuOrder(.fixed)
                .buttonStyle(.plain)
                .accessibilityLabel("翻页动画，当前为\(store.settings.resolvedPageTurnStyle.displayName)")

                Menu {
                    Picker("颜色模式", selection: colorModeBinding) {
                        ForEach(ReaderColorMode.allCases) { mode in
                            Label(mode.displayName, systemImage: mode.symbolName)
                                .tag(mode)
                        }
                    }
                } label: {
                    Image(systemName: store.settings.resolvedColorMode.symbolName)
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .menuOrder(.fixed)
                .buttonStyle(.plain)
                .accessibilityLabel("颜色模式，当前为\(store.settings.resolvedColorMode.displayName)")
            }
            .frame(width: 132, height: 48)
            .background(Color.primary.opacity(0.08), in: Capsule())
        }
    }

    private var brightnessRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "sun.min.fill")
                .font(.system(size: 16))
                .foregroundStyle(.primary)
                .accessibilityHidden(true)

            Slider(
                value: Binding(
                    get: { brightnessValue },
                    set: {
                        brightnessValue = $0
                        storedBrightness = $0
                        UIScreen.main.brightness = CGFloat($0)
                    }
                ),
                in: 0.05 ... 1,
                onEditingChanged: { editing in
                    isDraggingBrightness = editing
                }
            )
            .tint(.primary)
            .accessibilityLabel("屏幕亮度")
            .appSliderBoundaryHaptics(value: brightnessValue, in: 0.05 ... 1, isActive: isDraggingBrightness)

            Image(systemName: "sun.max.fill")
                .font(.system(size: 21))
                .foregroundStyle(.primary)
                .accessibilityHidden(true)
        }
        .padding(.vertical, 2)
    }

    private var themePresetGrid: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 3)
        let activePreset = store.settings.resolvedThemePreset
        let isCustomized = store.settings.isActivePresetCustomized

        return LazyVGrid(columns: columns, spacing: 12) {
            ForEach(ReaderThemePreset.allCases) { preset in
                let selected = !store.settings.customColorsEnabled && activePreset == preset
                let palette = preset.palette(isDark: previewIsDark)
                let bg = Color(readerHex: palette.backgroundHex)
                let fg = Color(readerHex: palette.textHex)
                let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

                Button {
                    if !selected || isCustomized {
                        themeTapTick += 1
                    }
                    store.settings.applyThemePreset(preset)
                } label: {
                    VStack(spacing: 4) {
                        HStack(alignment: .firstTextBaseline, spacing: 1) {
                            Text("大")
                                .font(presetBigFont(preset))
                            Text("小")
                                .font(presetSmallFont(preset))
                        }
                        Text(preset.displayName)
                            .font(.system(size: 14, weight: .medium))
                    }
                    .foregroundStyle(fg)
                    .frame(maxWidth: .infinity)
                    .frame(height: 88)
                    .background(bg, in: shape)
                    .overlay {
                        shape.strokeBorder(
                            selected ? Color.primary : Color.primary.opacity(0.08),
                            lineWidth: selected ? 2.5 : 0.5
                        )
                    }
                    .overlay(alignment: .topTrailing) {
                        if selected && isCustomized {
                            Text("*")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(fg.opacity(0.55))
                                .padding(.top, 5)
                                .padding(.trailing, 9)
                        }
                    }
                    .contentShape(shape)
                }
                .buttonStyle(NoFlashButtonStyle())
                .accessibilityLabel(preset.displayName)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
    }

    private var customizeButton: some View {
        NavigationLink(value: ReaderSettingsRoute.customize(.appearance)) {
            HStack(spacing: 8) {
                Image(systemName: "gearshape")
                    .font(.system(size: 17, weight: .semibold))
                Text("自定义")
                    .font(.system(size: 16, weight: .semibold))
            }
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(Color.primary.opacity(0.08), in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func stepFontSize(by delta: Double) {
        let stepped = ((store.settings.fontSize + delta) * 10).rounded() / 10
        let next = min(fontRange.upperBound, max(fontRange.lowerBound, stepped))
        if next != store.settings.fontSize {
            store.settings.fontSize = next
            fontSizeTick += 1
        }
    }

    private func syncBrightness() {
        let initial = storedBrightness >= 0 ? storedBrightness : Double(UIScreen.main.brightness)
        brightnessValue = min(max(initial, 0.05), 1)
    }

    private func presetBigFont(_ preset: ReaderThemePreset) -> Font {
        switch preset {
        case .bold: return .system(size: 25, weight: .bold)
        case .paper: return .custom("Songti SC", size: 25)
        case .calm: return .system(size: 25, weight: .regular, design: .serif)
        case .focus: return .system(size: 25, weight: .regular)
        case .original, .quiet: return .system(size: 25, weight: .regular)
        }
    }

    private func presetSmallFont(_ preset: ReaderThemePreset) -> Font {
        switch preset {
        case .bold: return .system(size: 15, weight: .bold)
        case .paper: return .custom("Songti SC", size: 15)
        case .calm: return .system(size: 15, weight: .regular, design: .serif)
        case .focus: return .system(size: 15, weight: .regular)
        case .original, .quiet: return .system(size: 15, weight: .regular)
        }
    }
}

private struct LegacyThemesSheetBackground: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.presentationBackground {
                ReadingSheetBackground()
            }
        }
    }
}

/// 二级「自定义」详细设置视图（保留原有完整分类设置，后续按新设计迭代）。
private struct ReaderCustomizeSettingsView: View {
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

    private var panelRow: Color? {
        ReadingSheetBackground.rowColor(reduceTransparency: reduceTransparency)
    }

    init(initialCategory: ReaderSettingsCategory? = nil) {
        _selectedTab = State(initialValue: initialCategory ?? .appearance)
    }

    var body: some View {
        settingsBody
            .toolbarBackground(.hidden, for: .navigationBar)
            .glassNavigationContainer()
            .navigationTitle("自定义")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: {
                        Label("关闭", systemImage: "xmark")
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

        Section {
            ReadingBrightnessControls()
        } footer: {
            Text("拖动滑杆即可启用独立阅读亮度，退出阅读后自动恢复系统亮度。")
        }
        .listRowBackground(panelRow)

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
                        .appSliderBoundaryHaptics(value: height, in: 1.2...2.2)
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
                        .appSliderBoundaryHaptics(value: spacing, in: 0...0.3)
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
                        .appSliderBoundaryHaptics(value: spacing, in: 0...1.5)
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
                    .appSliderBoundaryHaptics(value: store.settings.pageMargins, in: 0.5...2.5)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("上下边距 \(Int(store.settings.verticalMarginPoints.rounded())) pt").font(.subheadline)
                Slider(value: verticalMarginsBinding, in: 0...64, step: 2)
                    .appSliderBoundaryHaptics(value: store.settings.verticalMarginPoints, in: 0...64)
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
                    .appSliderBoundaryHaptics(value: store.settings.autoTurnSeconds, in: 2...30)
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
                        .appSliderBoundaryHaptics(value: edge, in: 0.15...0.4)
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
