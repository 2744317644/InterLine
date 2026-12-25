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
    let onOpenSettings: () -> Void

    var body: some View {
        ReadingCircleMenu(label: "阅读设置", icon: "ellipsis") {
            Section {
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

private enum ReaderCustomizeRoute: Hashable {
    case fontPicker
    case hudSettings
}

/// 阅读界面二级「主题与设置」面板：1:1 复刻 Apple Books 样式——
/// 顶部圆形关闭按钮 + 左对齐标题、字号「小 | 大」胶囊、翻页动画与颜色模式双图标胶囊菜单、
/// 亮度滑块、3×2 六大阅读主题预设卡片与底部「自定义」入口（以原生 .large 弹窗拉起「自定义主题」）。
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
    @State private var showsFontSizeDots = false
    @State private var fontDotsHideTask: Task<Void, Never>?
    @State private var themeTapTick = 0
    @State private var showingCustomize = false
    @State private var previewText: String?

    private let openedDirectly: Bool
    private let previewTextProvider: (() async -> String?)?
    private static let compactHeight: PresentationDetent = .height(478)
    private let fontRange: ClosedRange<Double> = 0.6...2.4

    init(
        initialCategory: ReaderSettingsCategory? = nil,
        previewTextProvider: (() async -> String?)? = nil
    ) {
        self.previewTextProvider = previewTextProvider
        self.openedDirectly = initialCategory != nil
    }

    private var rootDetents: Set<PresentationDetent> {
        if openedDirectly || verticalSizeClass == .compact {
            return [.large]
        }
        return [Self.compactHeight]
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
        Group {
            if openedDirectly {
                ReaderCustomizeSheetContainer(
                    previewText: previewText,
                    brightnessValue: brightnessValue,
                    onClose: { dismiss() }
                )
            } else {
                themesAndSettingsBody
                    .sheet(isPresented: $showingCustomize) {
                        ReaderCustomizeSheetContainer(
                            previewText: previewText,
                            brightnessValue: brightnessValue,
                            onClose: { showingCustomize = false }
                        )
                        .environmentObject(store)
                        .preferredColorScheme(colorScheme)
                    }
            }
        }
        .environment(\.readingPanelRow, ReadingSheetBackground.rowColor(reduceTransparency: reduceTransparency))
        .presentationDetents(rootDetents)
        .presentationDragIndicator(.hidden)
        .modifier(LegacyThemesSheetBackground())
        .task {
            if previewText == nil, let provider = previewTextProvider {
                previewText = await provider()
            }
        }
        .onAppear {
            syncBrightness()
        }
        .onDisappear {
            fontDotsHideTask?.cancel()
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
            .overlay(alignment: .bottom) {
                fontSizeDotsIndicator
                    .offset(y: 12)
                    .allowsHitTesting(false)
            }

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
        Button {
            showingCustomize = true
        } label: {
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

    private var fontSizeDotsIndicator: some View {
        let dotCount = 15
        let ratio = (store.settings.fontSize - fontRange.lowerBound)
            / (fontRange.upperBound - fontRange.lowerBound)
        let activeIndex = Int((min(1, max(0, ratio)) * Double(dotCount - 1)).rounded())

        return HStack(spacing: 6) {
            ForEach(0..<dotCount, id: \.self) { index in
                Circle()
                    .fill(index <= activeIndex ? Color.primary : Color.primary.opacity(0.24))
                    .frame(width: 4, height: 4)
            }
        }
        .opacity(showsFontSizeDots ? 1 : 0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: showsFontSizeDots)
        .accessibilityHidden(true)
    }

    private func stepFontSize(by delta: Double) {
        let stepped = ((store.settings.fontSize + delta) * 10).rounded() / 10
        let next = min(fontRange.upperBound, max(fontRange.lowerBound, stepped))
        if next != store.settings.fontSize {
            store.settings.fontSize = next
            fontSizeTick += 1
        }
        revealFontSizeDots()
    }

    private func revealFontSizeDots() {
        showsFontSizeDots = true
        fontDotsHideTask?.cancel()
        fontDotsHideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1600))
            guard !Task.isCancelled else { return }
            showsFontSizeDots = false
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

/// 独立全高「自定义主题」弹窗容器（原生 .large 高度，对齐 Apple Books，无横推后再拉伸导致的下半部闪现）。
private struct ReaderCustomizeSheetContainer: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var path: [ReaderCustomizeRoute] = []

    let previewText: String?
    let brightnessValue: Double
    let onClose: () -> Void

    var body: some View {
        NavigationStack(path: $path) {
            ReaderCustomizeSettingsView(
                previewText: previewText,
                brightnessValue: brightnessValue,
                onClose: onClose
            )
            .navigationDestination(for: ReaderCustomizeRoute.self) { route in
                switch route {
                case .fontPicker:
                    ReaderFontPickerView()
                case .hudSettings:
                    ReadingHUDSettings()
                        .navigationTitle("HUD 与状态栏")
                        .navigationBarTitleDisplayMode(.inline)
                }
            }
        }
        .environment(\.readingPanelRow, ReadingSheetBackground.rowColor(reduceTransparency: reduceTransparency))
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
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

/// 二级「自定义主题」视图：1:1 复刻 Apple Books 样式——
/// 原生透明导航栏（× / 自定义主题 / ✓，与推入的字体/HUD 二级页无缝衔接不跳动）+ 顶部固定实时预览区，
/// 下方合并原「外观」「排版」「页面」中与上一级不重复的设置项，手势移至全局「设置 → 手势与操作」。
private struct ReaderCustomizeSettingsView: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let previewText: String?
    let brightnessValue: Double
    let onClose: () -> Void

    @State private var initialSettings: ReaderSettings?
    @State private var initialIndependent: Bool?
    @State private var customLayoutExpanded = false
    @State private var resetKind: ReaderSettingsResetKind?
    @State private var showResetChooser = false
    @State private var useDefaults = false

    private static let fallbackPreviewText =
        "风从半开的窗子吹进来，桌上的书轻轻翻过一页。远处传来一声清脆的车铃，街灯顺着长街一盏盏亮起来。\n" +
        "夜色慢慢落进檐角，纸页间留着微温的余光。他合上手里的笔记，望向窗外静静流动的灯火，仿佛刚才那一页里藏着的细微声响仍在耳畔回荡。"

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            let palette = resolvedPreviewPalette(at: timeline.date)
            VStack(spacing: 0) {
                previewHeader(palette: palette)
                Rectangle()
                    .fill(Color.primary.opacity(0.08))
                    .frame(height: 0.5)
                settingsScrollView
            }
            .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(action: cancelAndClose) {
                        Image(systemName: "xmark")
                            .foregroundStyle(palette.ink)
                    }
                    .accessibilityLabel("取消")
                }
                ToolbarItem(placement: .principal) {
                    Text("自定义主题")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(palette.ink)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: onClose) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.paper)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(palette.ink)
                    .accessibilityLabel("完成")
                }
            }
        }
        .onAppear {
            if initialSettings == nil {
                initialSettings = store.settings
                initialIndependent = store.isIndependent
                customLayoutExpanded = hasCustomSpacing
            }
        }
        .confirmationDialog("恢复默认设置", isPresented: $showResetChooser, titleVisibility: .visible) {
            Button("恢复排版", role: .destructive) { resetKind = .typography }
            Button("恢复外观", role: .destructive) { resetKind = .appearance }
            Button("恢复全部阅读设置", role: .destructive) { resetKind = .all }
            Button("取消", role: .cancel) {}
        } message: {
            Text("\(resetScopeText)。请选择需要重置的范围。")
        }
        .confirmationDialog(
            "确认恢复默认",
            isPresented: Binding(get: { resetKind != nil }, set: { if !$0 { resetKind = nil } }),
            titleVisibility: .visible,
            presenting: resetKind
        ) { kind in
            Button(kind.actionTitle, role: .destructive) {
                switch kind {
                case .typography:
                    store.settings.resetTypography()
                    customLayoutExpanded = false
                case .appearance:
                    store.settings.resetAppearance()
                case .all:
                    store.settings = ReaderSettings()
                    customLayoutExpanded = false
                }
            }
            Button("取消", role: .cancel) {}
        } message: { kind in
            Text("\(resetScopeText)。\(kind.affectedItems)")
        }
        .confirmationDialog("清除本书的外观、排版和翻页偏好，改用全局设置？", isPresented: $useDefaults, titleVisibility: .visible) {
            Button("使用全局设置", role: .destructive) { store.setIndependent(false) }
            Button("取消", role: .cancel) {}
        }
    }

    // MARK: - 顶部固定实时预览区（1:1 Apple Books 比例）

    private var previewTextHeight: CGFloat {
        verticalSizeClass == .compact ? 110 : 152
    }

    private func previewHeader(palette: (paper: Color, ink: Color, isDark: Bool)) -> some View {
        let marginProgress = (store.settings.clampedPageMargins - ReaderSettings.pageMarginRange.lowerBound)
            / (ReaderSettings.pageMarginRange.upperBound - ReaderSettings.pageMarginRange.lowerBound)
        let sideInset = CGFloat(20 + marginProgress * 36)

        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text("大").font(specimenSwiftUIFont(size: 32))
                Text("小").font(specimenSwiftUIFont(size: 16))
            }
            .foregroundStyle(palette.ink)

            CustomizePreviewParagraph(
                text: resolvedPreviewString,
                settings: store.settings,
                ink: UIColor(palette.ink)
            )
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .frame(height: previewTextHeight, alignment: .top)
            .clipped()
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .black, location: 0.0),
                        .init(color: .black, location: 0.58),
                        .init(color: .clear, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .padding(.horizontal, sideInset)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.paper.ignoresSafeArea(edges: .top))
        .accessibilityIdentifier("reading.preview")
    }

    // MARK: - 可滚动分组设置区（Apple Books 卡片样式）

    private var settingsScrollView: some View {
        ScrollView(.vertical, showsIndicators: true) {
            VStack(alignment: .leading, spacing: 24) {
                textSection
                accessibilityAndLayoutSection
                pageAndDisplaySection
                resetCard
            }
            .padding(.top, 20)
            .padding(.bottom, 32)
        }
        .scrollContentBackground(.hidden)
    }

    /// 1:1 复刻 Apple Books「文本」卡片：仅「字体 >」与「粗体文本」两行。
    private var textSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("文本")

            groupedCard {
                NavigationLink(value: ReaderCustomizeRoute.fontPicker) {
                    HStack(spacing: 12) {
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text("大").font(.system(size: 18, weight: .medium))
                            Text("小").font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(.primary)
                        .frame(width: 30, alignment: .center)

                        Text("字体")
                            .font(.system(size: 17))
                            .foregroundStyle(.primary)

                        Spacer(minLength: 8)

                        Text(currentFontLabel)
                            .font(.system(size: 17))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 20)
                    .frame(minHeight: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                cardDivider(leading: 62)

                HStack(spacing: 12) {
                    Text("B")
                        .font(.system(size: 19, weight: .bold))
                        .foregroundStyle(.primary)
                        .frame(width: 30, alignment: .center)

                    Text("粗体文本")
                        .font(.system(size: 17))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 8)

                    Toggle("", isOn: boldTextBinding)
                        .labelsHidden()
                        .tint(.green)
                        .accessibilityLabel("粗体文本")
                }
                .padding(.horizontal, 20)
                .frame(minHeight: 56)
            }
            .disabled(store.settings.usePublisherStyles)
            .opacity(store.settings.usePublisherStyles ? 0.45 : 1)
        }
    }

    /// 1:1 复刻 Apple Books「无障碍与布局选项」卡片。
    private var accessibilityAndLayoutSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("无障碍与布局选项")

            groupedCard {
                // 总开关「自定义」
                HStack {
                    Text("自定义")
                        .font(.system(size: 17))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 8)
                    Toggle("", isOn: customLayoutBinding)
                        .labelsHidden()
                        .tint(.green)
                        .accessibilityLabel("自定义布局选项")
                }
                .padding(.horizontal, 20)
                .frame(minHeight: 56)
                .disabled(store.settings.usePublisherStyles)
                .opacity(store.settings.usePublisherStyles ? 0.45 : 1)

                if customLayoutExpanded {
                    Group {
                        cardDivider()
                        appleBooksSliderRow(
                            title: "行间距",
                            valueText: lineHeightValue.formatted(.number.precision(.fractionLength(2))),
                            value: lineHeightBinding,
                            range: 1.2...2.2,
                            step: 0.05
                        ) {
                            LineSpacingGlyph()
                        }

                        cardDivider()
                        appleBooksSliderRow(
                            title: "字符间距",
                            valueText: "\(Int((letterSpacingValue * 100).rounded()))%",
                            value: letterSpacingBinding,
                            range: 0...0.3,
                            step: 0.02
                        ) {
                            CharacterSpacingGlyph()
                        }

                        cardDivider()
                        appleBooksSliderRow(
                            title: "段落间距",
                            valueText: paragraphSpacingValue.formatted(.number.precision(.fractionLength(2))),
                            value: paragraphSpacingBinding,
                            range: 0...1.5,
                            step: 0.05
                        ) {
                            ParagraphSpacingGlyph()
                        }

                        cardDivider()
                        appleBooksSliderRow(
                            title: "页边空白",
                            valueText: store.settings.pageMarginPercentText,
                            value: pageMarginsBinding,
                            range: ReaderSettings.pageMarginRange,
                            step: 0.05
                        ) {
                            HorizontalMarginGlyph()
                        }

                        cardDivider()
                        appleBooksSliderRow(
                            title: "上下边距",
                            valueText: "\(Int(store.settings.verticalMarginPoints.rounded())) pt",
                            value: verticalMarginsBinding,
                            range: 0...64,
                            step: 2
                        ) {
                            VerticalMarginGlyph()
                        }
                    }
                    .disabled(store.settings.usePublisherStyles)
                    .opacity(store.settings.usePublisherStyles ? 0.45 : 1)
                }

                cardDivider()
                menuPickerRow(
                    title: "对齐方式",
                    selection: textAlignBinding,
                    options: ReaderTextAlign.allCases,
                    label: { $0.displayName }
                )
                .disabled(store.settings.usePublisherStyles)
                .opacity(store.settings.usePublisherStyles ? 0.45 : 1)

                cardDivider()
                menuPickerRow(
                    title: "首行缩进",
                    selection: indentBinding,
                    options: ReaderParagraphIndent.allCases,
                    label: { $0.displayName }
                )
                .disabled(store.settings.usePublisherStyles)
                .opacity(store.settings.usePublisherStyles ? 0.45 : 1)

                cardDivider()
                toggleRow("横屏双栏", isOn: landscapeBinding)
                    .disabled(store.settings.scroll)
                    .opacity(store.settings.scroll ? 0.45 : 1)

                cardDivider()
                toggleRow("东亚排版优化", isOn: $store.settings.cjkEnhancement)
                    .disabled(store.settings.usePublisherStyles)
                    .opacity(store.settings.usePublisherStyles ? 0.45 : 1)

                cardDivider()
                toggleRow("原始排版", isOn: $store.settings.usePublisherStyles)
            }

            if store.settings.usePublisherStyles {
                Text("已启用出版商原始样式，自定义字体、字重与间距调整已暂停。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
            }
        }
    }

    /// 合并原「外观」与「页面」中未重复的高级显示选项。
    private var pageAndDisplaySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            sectionTitle("页面与显示")

            groupedCard {
                if store.supportsOverride {
                    toggleRow("本书独立样式", isOn: bookScopeBinding)
                    cardDivider()
                }

                menuPickerRow(
                    title: "进度单位",
                    selection: progressUnitBinding,
                    options: ReaderProgressUnit.allCases,
                    label: { $0.label }
                )

                cardDivider()
                toggleRow("自定义配色", isOn: $store.settings.customColorsEnabled)

                if store.settings.customColorsEnabled {
                    cardDivider()
                    ColorPicker(selection: hexBinding(\.customBackgroundHex, fallback: "#FBF6EA")) {
                        Text("背景颜色")
                            .font(.system(size: 17))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 20)
                    .frame(minHeight: 54)

                    cardDivider()
                    ColorPicker(selection: hexBinding(\.customTextColorHex, fallback: "#2B2B2B")) {
                        Text("文字颜色")
                            .font(.system(size: 17))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 20)
                    .frame(minHeight: 54)
                }

                cardDivider()
                toggleRow("自动夜间", isOn: autoNightBinding)

                if store.settings.isAutoNightEnabled {
                    cardDivider()
                    DatePicker(selection: minuteBinding(\.nightStartMinutes, fallback: 22 * 60), displayedComponents: .hourAndMinute) {
                        Text("开始时间")
                            .font(.system(size: 17))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 20)
                    .frame(minHeight: 54)

                    cardDivider()
                    DatePicker(selection: minuteBinding(\.nightEndMinutes, fallback: 7 * 60), displayedComponents: .hourAndMinute) {
                        Text("结束时间")
                            .font(.system(size: 17))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 20)
                    .frame(minHeight: 54)
                }

                if store.settings.isAutoTurnEnabled {
                    cardDivider()
                    appleBooksSliderRow(
                        title: "自动翻页间隔",
                        valueText: "\(Int(store.settings.autoTurnSeconds.rounded())) 秒",
                        value: autoTurnBindingValue,
                        range: 2...30,
                        step: 1
                    ) {
                        Image(systemName: "timer")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.primary)
                    }
                }

                cardDivider()
                NavigationLink(value: ReaderCustomizeRoute.hudSettings) {
                    HStack {
                        Text("HUD 与状态栏")
                            .font(.system(size: 17))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 20)
                    .frame(minHeight: 56)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if store.supportsOverride {
                Text(store.isIndependent
                     ? "当前修改仅保存在本书，不影响其他电子书。"
                     : "当前修改将同步应用到所有使用默认设置的电子书。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 32)
            }
        }
    }

    private var resetCard: some View {
        groupedCard {
            Button(role: .destructive) {
                showResetChooser = true
            } label: {
                Text("还原主题与设置")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity)
                    .frame(minHeight: 54)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Apple Books 卡片与行组件

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 18, weight: .bold))
            .foregroundStyle(.primary)
            .padding(.leading, 32)
    }

    private func groupedCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(
            Color(uiColor: .secondarySystemGroupedBackground),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .padding(.horizontal, 16)
    }

    private func cardDivider(leading: CGFloat = 20) -> some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
            .padding(.leading, leading)
            .padding(.trailing, 20)
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 17))
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Toggle("", isOn: isOn)
                .labelsHidden()
                .tint(.green)
                .accessibilityLabel(title)
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 56)
    }

    private func menuPickerRow<Option: Identifiable & Hashable>(
        title: String,
        selection: Binding<Option>,
        options: [Option],
        label: @escaping (Option) -> String
    ) -> some View {
        HStack {
            Text(title)
                .font(.system(size: 17))
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Menu {
                Picker(title, selection: selection) {
                    ForEach(options) { option in
                        Text(label(option)).tag(option)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(label(selection.wrappedValue))
                        .font(.system(size: 17))
                        .foregroundStyle(.secondary)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .appSensoryFeedback(.selection, trigger: selection.wrappedValue)
        }
        .padding(.horizontal, 20)
        .frame(minHeight: 56)
    }

    private func appleBooksSliderRow<Icon: View>(
        title: String,
        valueText: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        @ViewBuilder icon: () -> Icon
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 15))
                .foregroundStyle(.secondary)

            HStack(spacing: 14) {
                icon()
                    .frame(width: 28, height: 24, alignment: .center)
                    .accessibilityHidden(true)

                Slider(value: value, in: range, step: step)
                    .tint(.primary)
                    .accessibilityLabel(title)
                    .appSliderBoundaryHaptics(value: value.wrappedValue, in: range)

                Text(valueText)
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .frame(minWidth: 52, alignment: .trailing)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    // MARK: - 状态与绑定

    private var resolvedPreviewString: String {
        if let previewText, !previewText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return previewText
        }
        return Self.fallbackPreviewText
    }

    private var currentFontLabel: String {
        if store.settings.usePublisherStyles { return "原始" }
        if let imported = store.settings.importedFont { return imported.name }
        return store.settings.font.displayName
    }

    private var hasCustomSpacing: Bool {
        store.settings.isLineHeightEnabled
            || store.settings.isLetterSpacingEnabled
            || store.settings.isParagraphSpacingEnabled
            || abs(store.settings.pageMargins - 1.0) > 0.01
            || abs(store.settings.verticalMarginPoints - 24) > 0.5
    }

    private var lineHeightValue: Double {
        store.settings.activeLineHeight ?? store.settings.lineHeight ?? 1.5
    }

    private var letterSpacingValue: Double {
        store.settings.activeLetterSpacing ?? store.settings.letterSpacing ?? 0
    }

    private var paragraphSpacingValue: Double {
        store.settings.resolvedParagraphSpacing ?? store.settings.paragraphSpacing ?? 0.35
    }

    private func resolvedPreviewPalette(at date: Date) -> (paper: Color, ink: Color, isDark: Bool) {
        if store.settings.customColorsEnabled,
           let bgHex = store.settings.customBackgroundHex,
           let fgHex = store.settings.customTextColorHex {
            let dark = store.settings.isDarkAppearance(
                systemIsDark: scheme == .dark,
                screenBrightness: brightnessValue,
                at: date
            )
            return (Color(readerHex: bgHex), Color(readerHex: fgHex), dark)
        }
        let dark = store.settings.effectiveColorModeIsDark(
            systemIsDark: scheme == .dark,
            screenBrightness: brightnessValue,
            at: date
        )
        let preset = store.settings.resolvedThemePreset
        let palette = preset.palette(isDark: dark)
        // 深色模式下 Apple Books 的「自定义主题」预览区采用抬升炭黑而非 OLED 纯黑，与底部分组层形成自然层级。
        let previewBackgroundHex: String
        if dark && (preset == .original || preset == .bold) {
            previewBackgroundHex = "#141414"
        } else {
            previewBackgroundHex = palette.backgroundHex
        }
        return (
            Color(readerHex: previewBackgroundHex),
            Color(readerHex: palette.textHex),
            preset.isDarkPalette(isDark: dark)
        )
    }

    private func specimenSwiftUIFont(size: CGFloat) -> Font {
        let style = store.settings.usePublisherStyles ? ReaderSettings() : store.settings
        let weight: Font.Weight
        switch style.fontWeight ?? .regular {
        case .light: weight = .light
        case .regular: weight = .regular
        case .medium: weight = .medium
        case .bold: weight = .bold
        }
        if let local = style.importedFont, local.url != nil {
            local.registerPreview()
            return .custom(local.name, size: size).weight(weight)
        }
        switch style.font {
        case .serif: return .system(size: size, weight: weight, design: .serif)
        case .sansSerif: return .system(size: size, weight: weight)
        case .pingFang: return .custom("PingFang SC", size: size).weight(weight)
        case .songti: return .custom("Songti SC", size: size).weight(weight)
        }
    }

    private func cancelAndClose() {
        if let initialIndependent, store.isIndependent != initialIndependent {
            store.setIndependent(initialIndependent)
        }
        if let initialSettings, store.settings != initialSettings {
            store.settings = initialSettings
        }
        onClose()
    }

    private var resetScopeText: String {
        if store.supportsOverride {
            return store.isIndependent ? "仅作用于本书" : "作用于全局默认设置，影响所有使用默认设置的电子书"
        }
        return "作用于全局阅读设置"
    }

    private var boldTextBinding: Binding<Bool> {
        Binding(
            get: { store.settings.fontWeight == .bold || store.settings.fontWeight == .medium },
            set: { enabled in
                store.settings.fontWeight = enabled ? .bold : .regular
            }
        )
    }

    private var customLayoutBinding: Binding<Bool> {
        Binding(
            get: { customLayoutExpanded },
            set: { enabled in
                withAnimation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.86)) {
                    customLayoutExpanded = enabled
                    var next = store.settings
                    if enabled {
                        next.usePublisherStyles = false
                        next.isLineHeightEnabled = true
                        if next.lineHeight == nil { next.lineHeight = 1.5 }
                        next.isLetterSpacingEnabled = true
                        if next.letterSpacing == nil { next.letterSpacing = 0 }
                        next.isParagraphSpacingEnabled = true
                        if next.paragraphSpacing == nil { next.paragraphSpacing = 0.35 }
                    } else {
                        next.isLineHeightEnabled = false
                        next.isLetterSpacingEnabled = false
                        next.isParagraphSpacingEnabled = false
                        next.pageMargins = 1.0
                        next.verticalMargins = nil
                    }
                    store.settings = next
                }
            }
        )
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

    private var pageMarginsBinding: Binding<Double> {
        Binding(
            get: { store.settings.clampedPageMargins },
            set: { store.settings.pageMargins = $0 }
        )
    }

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
            get: { lineHeightValue },
            set: {
                var next = store.settings
                next.isLineHeightEnabled = true
                next.lineHeight = $0
                store.settings = next
            }
        )
    }

    private var letterSpacingBinding: Binding<Double> {
        Binding(
            get: { letterSpacingValue },
            set: {
                var next = store.settings
                next.isLetterSpacingEnabled = true
                next.letterSpacing = $0
                store.settings = next
            }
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
            get: { paragraphSpacingValue },
            set: {
                var next = store.settings
                next.isParagraphSpacingEnabled = true
                next.paragraphSpacing = $0
                store.settings = next
            }
        )
    }

    private var textAlignBinding: Binding<ReaderTextAlign> {
        Binding(
            get: { store.settings.textAlign ?? .justify },
            set: { store.settings.textAlign = $0 }
        )
    }

    private var autoNightBinding: Binding<Bool> {
        Binding(
            get: { store.settings.isAutoNightEnabled },
            set: { store.settings.autoNight = $0 }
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

// MARK: - 顶部当前页正文实时渲染（原生 UILabel + NSParagraphStyle）

private struct CustomizePreviewParagraph: UIViewRepresentable {
    let text: String
    let settings: ReaderSettings
    let ink: UIColor

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: fitted.height)
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let style = settings.usePublisherStyles ? ReaderSettings(cjkEnhancement: false) : settings
        let size = CGFloat(17 * min(1.35, max(0.8, style.fontSize)))
        let weight: UIFont.Weight
        switch style.fontWeight ?? .regular {
        case .light: weight = .light
        case .regular: weight = .regular
        case .medium: weight = .medium
        case .bold: weight = .bold
        }
        let base = UIFont.systemFont(ofSize: size, weight: weight)
        var font = base
        if let local = style.importedFont, local.url != nil {
            local.registerPreview()
            font = UIFont(name: local.name, size: size) ?? base
        } else {
            switch style.font {
            case .serif:
                if let descriptor = base.fontDescriptor.withDesign(.serif) {
                    font = UIFont(descriptor: descriptor, size: size)
                }
            case .sansSerif: break
            case .pingFang, .songti:
                let family = style.font == .pingFang ? "PingFang SC" : "Songti SC"
                font = UIFont(descriptor: base.fontDescriptor.withFamily(family), size: size)
            }
        }
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = style.textAlign == .left ? .left : .justified
        paragraph.firstLineHeadIndent = size * CGFloat(style.paragraphIndent?.rem ?? (style.isCJKStyleEnabled ? 2 : 0))
        paragraph.paragraphSpacing = size * CGFloat(style.resolvedParagraphSpacing ?? (style.isCJKStyleEnabled ? 0.35 : 0))
        paragraph.minimumLineHeight = size * CGFloat(style.activeLineHeight ?? 1.45)
        paragraph.maximumLineHeight = paragraph.minimumLineHeight
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph,
            .foregroundColor: ink,
        ]
        if let letterSpacing = style.activeLetterSpacing, letterSpacing > 0 {
            attributes[.kern] = size * CGFloat(letterSpacing)
        }
        label.attributedText = NSAttributedString(string: text, attributes: attributes)
    }
}

// MARK: - Apple Books 风格滑块前置图标（1:1 对齐 Apple Books）

private struct LineSpacingGlyph: View {
    var body: some View {
        Image(systemName: "arrow.up.and.down.text.horizontal")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.primary)
    }
}

private struct CharacterSpacingGlyph: View {
    var body: some View {
        VStack(spacing: 2) {
            Text("甲乙丙")
                .font(.system(size: 9.5, weight: .medium))
                .tracking(0.4)
                .fixedSize()
            Canvas { context, size in
                let midY = size.height / 2
                let tip: CGFloat = 2.6
                var line = Path()
                line.move(to: CGPoint(x: 1.5, y: midY))
                line.addLine(to: CGPoint(x: size.width - 1.5, y: midY))
                context.stroke(line, with: .foreground, style: StrokeStyle(lineWidth: 1.2, lineCap: .round))

                var left = Path()
                left.move(to: CGPoint(x: 0.5, y: midY))
                left.addLine(to: CGPoint(x: 0.5 + tip, y: midY - tip))
                left.addLine(to: CGPoint(x: 0.5 + tip, y: midY + tip))
                left.closeSubpath()
                context.fill(left, with: .foreground)

                var right = Path()
                right.move(to: CGPoint(x: size.width - 0.5, y: midY))
                right.addLine(to: CGPoint(x: size.width - 0.5 - tip, y: midY - tip))
                right.addLine(to: CGPoint(x: size.width - 0.5 - tip, y: midY + tip))
                right.closeSubpath()
                context.fill(right, with: .foreground)
            }
            .frame(width: 28, height: 6)
        }
        .foregroundStyle(.primary)
    }
}

private struct ParagraphSpacingGlyph: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            VStack(alignment: .leading, spacing: 2.5) {
                Capsule().frame(width: 17, height: 1.7)
                Capsule().frame(width: 12, height: 1.7)
            }
            VStack(alignment: .leading, spacing: 2.5) {
                Capsule().frame(width: 17, height: 1.7)
                Capsule().frame(width: 14, height: 1.7)
            }
        }
        .foregroundStyle(.primary)
    }
}

private struct HorizontalMarginGlyph: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .stroke(Color.primary, lineWidth: 1.5)
                .frame(width: 15, height: 19)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Color.primary.opacity(0.28))
                .frame(width: 7, height: 14)
        }
    }
}

private struct VerticalMarginGlyph: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .stroke(Color.primary, lineWidth: 1.5)
                .frame(width: 15, height: 19)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Color.primary.opacity(0.28))
                .frame(width: 11, height: 9)
        }
    }
}

// MARK: - 统一「字体」二级选择页（内置字体 + 导入字体）

private struct ReaderFontPickerView: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(\.readingPanelRow) private var panelRow
    @State private var installedFonts: [ImportedFont] = []
    @State private var pickingFont = false
    @State private var fontFailed = false

    var body: some View {
        Form {
            Section("内置字体") {
                ForEach(ReaderFont.allCases) { font in
                    let selected = store.settings.importedFont == nil && store.settings.font == font
                    Button {
                        var next = store.settings
                        next.importedFont = nil
                        next.font = font
                        store.settings = next
                    } label: {
                        HStack {
                            Text(font.displayName)
                                .font(previewFont(for: font))
                                .foregroundStyle(.primary)
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                    .buttonStyle(NoFlashButtonStyle())
                }
            }
            .listRowBackground(panelRow)

            Section {
                ForEach(installedFonts, id: \.file) { font in
                    let selected = store.settings.importedFont == font
                    Button {
                        font.registerPreview()
                        store.settings.importedFont = font
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(font.name)
                                    .foregroundStyle(.primary)
                                Text(font.file)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if selected {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(.primary)
                            }
                        }
                    }
                    .buttonStyle(NoFlashButtonStyle())
                }
                .onDelete(perform: deleteImportedFonts)

                Button {
                    pickingFont = true
                } label: {
                    Label("从文件导入字体（TTF / OTF）", systemImage: "plus.circle")
                }
            } header: {
                Text("导入字体")
            } footer: {
                if !installedFonts.isEmpty {
                    Text("左滑已导入字体可删除。")
                }
            }
            .listRowBackground(panelRow)
        }
        .navigationTitle("字体")
        .navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(panelRow == nil ? .automatic : .hidden)
        .toolbarBackground(panelRow == nil ? .automatic : .hidden, for: .navigationBar)
        .glassNavigationContainer(enabled: panelRow != nil)
        .appSensoryFeedback(.selection, trigger: store.settings.importedFont?.file ?? store.settings.font.rawValue)
        .onAppear { installedFonts = ImportedFont.installed() }
        .fileImporter(isPresented: $pickingFont, allowedContentTypes: [.font]) { result in
            Task { @MainActor in
                do {
                    let font = try await ImportedFont.install(result.get())
                    font.registerPreview()
                    store.settings.importedFont = font
                    installedFonts = ImportedFont.installed()
                } catch {
                    fontFailed = true
                }
            }
        }
        .alert("无法读取字体，请选择有效的 TTF 或 OTF 文件。", isPresented: $fontFailed) {
            Button("好", role: .cancel) {}
        }
    }

    private func previewFont(for font: ReaderFont) -> Font {
        switch font {
        case .serif: return .system(size: 17, design: .serif)
        case .sansSerif: return .system(size: 17)
        case .pingFang: return .custom("PingFang SC", size: 17)
        case .songti: return .custom("Songti SC", size: 17)
        }
    }

    private func deleteImportedFonts(at offsets: IndexSet) {
        for index in offsets {
            let font = installedFonts[index]
            if store.settings.importedFont == font {
                store.settings.importedFont = nil
            }
            font.delete()
        }
        installedFonts = ImportedFont.installed()
    }
}

