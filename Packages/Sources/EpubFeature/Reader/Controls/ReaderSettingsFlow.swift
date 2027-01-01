import SwiftUI
import UIKit
import UniformTypeIdentifiers
import InterLineCore

public enum ReaderSettingsCategory: String, CaseIterable, Hashable {
    case appearance, typography, page, gesture

    public var displayName: String {
        switch self {
        case .appearance: return "外观"
        case .typography: return "排版"
        case .page: return "页面"
        case .gesture: return "手势"
        }
    }
}

/// 恢复默认的三个范围：排版 / 外观 / 全部。
public enum ReaderSettingsResetKind {
    case typography, appearance, all

    public var actionTitle: String {
        switch self {
        case .typography: return "恢复排版"
        case .appearance: return "恢复外观"
        case .all: return "恢复全部阅读设置"
        }
    }

    public var affectedItems: String {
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
public struct ReaderQuickMenu: View {
    @ObservedObject public var store: ReaderSettingsStore
    @Environment(AppConfigStore.self) private var config
    private var lockPortrait: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.readingLockPortrait] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.readingLockPortrait] = newValue } }
    }
    private var awake: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.readingAwake] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.readingAwake] = newValue } }
    }
    public let onOpenSettings: () -> Void

    public var body: some View {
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
                Toggle(isOn: config.binding(AppConfigKeys.readingLockPortrait)) {
                    Label("锁定竖屏", systemImage: "lock.rotation")
                }
                Toggle(isOn: config.binding(AppConfigKeys.readingAwake)) {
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

    public init(
        store: ReaderSettingsStore,
        onOpenSettings: @escaping () -> Void
    ) {
        self.store = store
        self.onOpenSettings = onOpenSettings
    }
}


/// 阅读界面二级「主题与设置」面板：1:1 复刻 Apple Books 样式——
/// 顶部圆形关闭按钮 + 左对齐标题、字号「小 | 大」胶囊、翻页动画与颜色模式双图标胶囊菜单、
/// 亮度滑块、3×2 六大阅读主题预设卡片与底部「自定义」入口（以原生 .large 弹窗拉起「自定义主题」）。
public struct ReaderSettingsFlow: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @Environment(AppConfigStore.self) private var config
    private var storedBrightness: Double {
        get { MainActor.assumeIsolated { config[AppConfigKeys.readingBrightness] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.readingBrightness] = newValue } }
    }
    @State private var brightnessValue: Double = 0.5
    @State private var isDraggingBrightness = false
    @State private var fontSizeTick = 0
    @State private var showFontSizeDots = false
    @State private var fontDotsHideTask: Task<Void, Never>?
    @State private var themeTapTick = 0
    @State private var showingCustomize = false
    @State private var previewText: String?

    private let openedDirectly: Bool
    private let previewTextProvider: (() async -> String?)?
    private static let compactHeight: PresentationDetent = .height(478)
    private let fontRange: ClosedRange<Double> = 0.6...2.4

    public init(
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

    public var body: some View {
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
            fontDotsHideTask = nil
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
        let activeFill: Color = colorScheme == .dark ? .white : .black

        return HStack(spacing: 6) {
            ForEach(0..<dotCount, id: \.self) { index in
                Circle()
                    .fill(index == activeIndex ? activeFill : Color.primary.opacity(0.24))
                    .frame(width: index == activeIndex ? 7.5 : 4, height: index == activeIndex ? 7.5 : 4)
            }
        }
        .frame(height: 8)
        .opacity(showFontSizeDots ? 1 : 0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: activeIndex)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: showFontSizeDots)
        .accessibilityHidden(true)
    }

    private func stepFontSize(by delta: Double) {
        let stepped = ((store.settings.fontSize + delta) * 10).rounded() / 10
        let next = min(fontRange.upperBound, max(fontRange.lowerBound, stepped))
        if next != store.settings.fontSize {
            store.settings.fontSize = next
            fontSizeTick += 1
        }
        revealFontSizeDotsTemporarily()
    }

    private func revealFontSizeDotsTemporarily() {
        fontDotsHideTask?.cancel()
        if !showFontSizeDots {
            showFontSizeDots = true
        }
        fontDotsHideTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(1400))
            guard !Task.isCancelled else { return }
            showFontSizeDots = false
            fontDotsHideTask = nil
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

