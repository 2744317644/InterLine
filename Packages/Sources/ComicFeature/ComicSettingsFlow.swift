import SwiftUI
import UIKit
import InterLineCore

public enum ComicSettingsCategory: String, CaseIterable, Hashable {
    case image, page

    public var displayName: String {
        switch self {
        case .image: return "画面"
        case .page: return "翻页"
        }
    }
}

/// 漫画阅读界面一级原生 Menu 按钮：与电子书一级 `...` 菜单保持一致，点击「漫画设置」立即弹出二级面板。
public struct ComicQuickMenu: View {
    @ObservedObject public var settingsStore: ComicSettingsStore
    public var compact = false
    public var icon = "ellipsis"
    @Environment(AppConfigStore.self) private var config
    public let onOpenSettings: () -> Void

    private var settings: ComicReaderSettings { settingsStore.settings }

    public var body: some View {
        if compact {
            Menu {
                menuContent
            } label: {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 44)
                    .contentShape(Rectangle())
            }
            .menuOrder(.fixed)
            .buttonStyle(.plain)
            .accessibilityLabel("阅读设置")
        } else {
            ReadingCircleMenu(label: "阅读设置", icon: icon) {
                menuContent
            }
        }
    }

    @ViewBuilder
    private var menuContent: some View {
        Section {
            Button(action: onOpenSettings) {
                Label("漫画设置", systemImage: "paintbrush")
            }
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
            Toggle(isOn: config.binding(AppConfigKeys.readingLockPortrait)) {
                Label("锁定竖屏", systemImage: "lock.rotation")
            }
            Toggle(isOn: config.binding(AppConfigKeys.readingAwake)) {
                Label("保持常亮", systemImage: "sun.max")
            }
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

    public init(
        settingsStore: ComicSettingsStore,
        compact: Bool = false,
        icon: String = "ellipsis",
        onOpenSettings: @escaping () -> Void
    ) {
        self.settingsStore = settingsStore
        self.compact = compact
        self.icon = icon
        self.onOpenSettings = onOpenSettings
    }
}

private enum ComicCustomizeRoute: Hashable {
    case hudSettings
}

/// 漫画阅读界面二级「漫画设置」面板（对齐电子书 Apple Books 样式）：
/// 顶部圆形玻璃关闭按钮 + 左对齐标题、阅读模式与快捷菜单胶囊行、
/// 亮度滑块、3 列背景主题卡片与底部「自定义」入口（以原生 `.large` 弹窗拉起「自定义设置」）。
public struct ComicSettingsFlow: View {
    @ObservedObject public var settingsStore: ComicSettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    @Environment(AppConfigStore.self) private var config
    private var storedBrightness: Double {
        get { MainActor.assumeIsolated { config[AppConfigKeys.readingBrightness] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.readingBrightness] = newValue } }
    }
    @State private var brightnessValue: Double = 0.5
    @State private var isDraggingBrightness = false
    @State private var backgroundTapTick = 0
    @State private var showingCustomize = false

    private let openedDirectly: Bool
    private static let compactHeight: PresentationDetent = .height(378)

    private var settings: ComicReaderSettings { settingsStore.settings }

    public init(settingsStore: ComicSettingsStore, initialCategory: ComicSettingsCategory? = nil) {
        self.settingsStore = settingsStore
        self.openedDirectly = initialCategory != nil
    }

    private var rootDetents: Set<PresentationDetent> {
        if openedDirectly || verticalSizeClass == .compact {
            return [.large]
        }
        return [Self.compactHeight]
    }

    private var activeColorScheme: ColorScheme? {
        settings.resolvedBackground.preferredColorScheme
    }

    public var body: some View {
        Group {
            if openedDirectly {
                ComicCustomizeSheetContainer(
                    settingsStore: settingsStore,
                    onClose: { dismiss() }
                )
            } else {
                quickSettingsBody
                    .sheet(isPresented: $showingCustomize) {
                        ComicCustomizeSheetContainer(
                            settingsStore: settingsStore,
                            onClose: { showingCustomize = false }
                        )
                        .preferredColorScheme(activeColorScheme)
                    }
            }
        }
        .environment(\.readingPanelRow, ReadingSheetBackground.rowColor(reduceTransparency: reduceTransparency))
        .presentationDetents(rootDetents)
        .presentationDragIndicator(.hidden)
        .modifier(LegacyComicSheetBackground())
        .onAppear {
            syncBrightness()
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

    // MARK: - 主面板（对齐电子书「主题与设置」布局）

    private var quickSettingsBody: some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 16) {
                headerRow
                topControlsRow
                brightnessRow
                backgroundPresetRow
                customizeButton
            }
            .padding(.horizontal, 20)
            .padding(.top, 18)
            .padding(.bottom, 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .appSensoryFeedback(.selection, trigger: settings.layout)
        .appSensoryFeedback(.selection, trigger: settings.resolvedPageTurnStyle)
        .appSensoryFeedback(.selection, trigger: settings.resolvedImageQuality)
        .appSensoryFeedback(.selection, trigger: backgroundTapTick)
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

            Text("漫画设置")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: 0)
        }
    }

    private var topControlsRow: some View {
        HStack(spacing: 12) {
            // 左胶囊：阅读模式三段快速切换（单页 / 双页 / 连续）
            HStack(spacing: 4) {
                ForEach(ComicLayoutMode.allCases) { mode in
                    let selected = settings.layout == mode
                    Button {
                        settingsStore.settings.layout = mode
                    } label: {
                        Text(shortLayoutLabel(mode))
                            .font(.system(size: 15, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .primary : .secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background {
                                if selected {
                                    Capsule()
                                        .fill(Color.primary.opacity(0.14))
                                }
                            }
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(mode.displayName)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            .padding(4)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(Color.primary.opacity(0.08), in: Capsule())

            // 右胶囊：翻页动画/页间距 Menu + 画面清晰度/裁白边 Menu（与电子书右双图标胶囊等宽等高）
            HStack(spacing: 0) {
                Menu {
                    if settings.layout == .vertical {
                        Picker("页间距", selection: verticalSpacingQuickBinding) {
                            Text("无缝（0 pt）").tag(0.0)
                            Text("紧凑（4 pt）").tag(4.0)
                            Text("适中（8 pt）").tag(8.0)
                            Text("宽松（16 pt）").tag(16.0)
                        }
                    } else {
                        Picker("翻页效果", selection: pageTurnStyleBinding) {
                            ForEach(ComicPageTurnStyle.allCases) { style in
                                Label(style.displayName, systemImage: style.symbolName).tag(style)
                            }
                        }
                    }
                } label: {
                    Image(systemName: pageMenuSymbol)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .menuOrder(.fixed)
                .buttonStyle(.plain)
                .accessibilityLabel(
                    settings.layout == .vertical
                        ? "页间距"
                        : "翻页动画，当前为\(settings.resolvedPageTurnStyle.displayName)"
                )

                Menu {
                    Picker("图片清晰度", selection: imageQualityBinding) {
                        ForEach(ComicImageQuality.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    Toggle(isOn: trimWhiteBordersBinding) {
                        Label("自动裁白边", systemImage: "crop")
                    }
                } label: {
                    Image(systemName: settings.resolvedImageQuality == .high ? "sparkles" : "photo")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .contentShape(Rectangle())
                }
                .menuOrder(.fixed)
                .buttonStyle(.plain)
                .accessibilityLabel("图片清晰度与裁白边")
            }
            .frame(width: 112, height: 48)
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

    private var backgroundPresetRow: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 4)
        let activeBackground = settings.resolvedBackground

        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(ComicBackground.allCases) { option in
                let selected = activeBackground == option
                let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
                let fg: Color = option.isDark(for: colorScheme) ? .white : .black

                Button {
                    if !selected {
                        backgroundTapTick += 1
                    }
                    settingsStore.settings.background = option
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: backgroundSymbol(option))
                            .font(.system(size: 20, weight: .medium))
                        Text(option.displayName)
                            .font(.system(size: 13, weight: .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(fg)
                    .frame(maxWidth: .infinity)
                    .frame(height: 82)
                    .background(option.color, in: shape)
                    .overlay {
                        shape.strokeBorder(
                            selected ? Color.primary : Color.primary.opacity(0.14),
                            lineWidth: selected ? 2.5 : 0.5
                        )
                    }
                    .contentShape(shape)
                }
                .buttonStyle(NoFlashButtonStyle())
                .accessibilityLabel(option.displayName)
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

    // MARK: - 辅助

    private func shortLayoutLabel(_ mode: ComicLayoutMode) -> String {
        switch mode {
        case .single: return "单页"
        case .doublePage: return "双页"
        case .vertical: return "连续"
        }
    }

    private var pageMenuSymbol: String {
        if settings.layout == .vertical {
            return "arrow.up.and.down"
        }
        return settings.resolvedPageTurnStyle.symbolName
    }

    private func backgroundSymbol(_ background: ComicBackground) -> String {
        switch background {
        case .system: return "circle.lefthalf.filled"
        case .white: return "sun.max.fill"
        case .darkGray: return "circle.fill"
        case .black: return "moon.fill"
        }
    }

    private func syncBrightness() {
        if storedBrightness >= 0 {
            brightnessValue = min(max(storedBrightness, 0.05), 1)
        } else {
            brightnessValue = min(max(Double(UIScreen.main.brightness), 0.05), 1)
        }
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

    private var pageTurnStyleBinding: Binding<ComicPageTurnStyle> {
        Binding(
            get: { settingsStore.settings.resolvedPageTurnStyle },
            set: { settingsStore.settings.resolvedPageTurnStyle = $0 }
        )
    }

    private var verticalSpacingQuickBinding: Binding<Double> {
        Binding(
            get: { Double(settingsStore.settings.verticalSpacingPoints) },
            set: { settingsStore.settings.verticalSpacing = $0 }
        )
    }
}

// MARK: - 二级「自定义设置」弹窗（原生 .large 高度，对齐电子书自定义主题）

private struct ComicCustomizeSheetContainer: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    let onClose: () -> Void
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(AppConfigStore.self) private var config

    var body: some View {
        NavigationStack {
            ComicCustomizeSettingsView(
                settingsStore: settingsStore,
                onClose: onClose
            )
            .navigationDestination(for: ComicCustomizeRoute.self) { route in
                switch route {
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
        .onAppear {
            settingsStore.beginDraft()
            config.beginDraft()
        }
        .onDisappear {
            // 下滑关闭等未走 × 的路径也统一丢弃草稿；✓ 已提交时 isDrafting 为 false，这里是空操作。
            if settingsStore.isDrafting { settingsStore.discardDraft() }
            if config.isDrafting { config.discardDraft() }
        }
    }
}

private struct LegacyComicSheetBackground: ViewModifier {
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

private struct ComicCustomizeSettingsView: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    let onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.readingPanelRow) private var panelRow
    @Environment(AppConfigStore.self) private var config
    private var globalPreferences: ComicExternalPreferences {
        ComicExternalPreferences(
            fit: MainActor.assumeIsolated { config[AppConfigKeys.comicFit] },
            doubleTapZoomEnabled: MainActor.assumeIsolated { config[AppConfigKeys.comicDoubleTapZoom] },
            doubleZoom: MainActor.assumeIsolated { config[AppConfigKeys.comicZoom] },
            autoDoublePage: MainActor.assumeIsolated { config[AppConfigKeys.comicAutoDouble] }
        )
    }
    private var autoDouble: Bool {
        get { settingsStore.resolvedAutoDoublePage(using: globalPreferences) }
        nonmutating set {
            if settingsStore.isIndependent {
                settingsStore.settings.autoDoublePage = newValue
            } else {
                MainActor.assumeIsolated { config[AppConfigKeys.comicAutoDouble] = newValue }
            }
        }
    }
    private var doubleTapZoom: Bool {
        get { settingsStore.resolvedDoubleTapZoomEnabled(using: globalPreferences) }
        nonmutating set {
            if settingsStore.isIndependent {
                settingsStore.settings.doubleTapZoomEnabled = newValue
            } else {
                MainActor.assumeIsolated { config[AppConfigKeys.comicDoubleTapZoom] = newValue }
            }
        }
    }
    private var zoom: Double {
        get { settingsStore.resolvedDoubleZoom(using: globalPreferences) }
        nonmutating set {
            if settingsStore.isIndependent {
                settingsStore.settings.doubleZoom = newValue
            } else {
                MainActor.assumeIsolated { config[AppConfigKeys.comicZoom] = newValue }
            }
        }
    }
    private var fit: String {
        get { settingsStore.resolvedFit(using: globalPreferences) }
        nonmutating set {
            if settingsStore.isIndependent {
                settingsStore.settings.fit = newValue
            } else {
                MainActor.assumeIsolated { config[AppConfigKeys.comicFit] = newValue }
            }
        }
    }

    @State private var useDefaults = false
    @State private var confirmReset = false

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        Form {
            if settingsStore.supportsOverride {
                Section {
                    Toggle(isOn: bookScopeBinding) {
                        Label("本书独立设置", systemImage: "book")
                    }
                    .tint(.green)
                } footer: {
                    Text(settingsStore.isIndependent
                         ? "阅读模式、翻页方向与画面偏好仅保存在本书，适合区分日漫与条漫。"
                         : "当前修改同步应用于所有使用全局默认设置的漫画。")
                }
                .listRowBackground(panelRow)
            }

            Section {
                Picker(selection: imageQualityBinding) {
                    ForEach(ComicImageQuality.allCases) { option in
                        Text(option.displayName).tag(option)
                    }
                } label: {
                    Label("图片清晰度", systemImage: "sparkles")
                }
                .appSensoryFeedback(.selection, trigger: settings.resolvedImageQuality)

                Toggle(isOn: trimWhiteBordersBinding) {
                    Label("自动裁白边", systemImage: "crop")
                }
                .tint(.green)

                if settings.layout == .single {
                    Picker(selection: Binding(get: { fit }, set: { fit = $0 })) {
                        ForEach(["完整显示", "适宽", "适高"], id: \.self) { Text($0) }
                    } label: {
                        Label("单页适配", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .appSensoryFeedback(.selection, trigger: fit)
                }

                if settings.layout != .doublePage {
                    Toggle(isOn: Binding(get: { doubleTapZoom }, set: { doubleTapZoom = $0 })) {
                        Label("双击放大", systemImage: "plus.magnifyingglass")
                    }
                    .tint(.green)

                    if doubleTapZoom {
                        Stepper(value: Binding(get: { zoom }, set: { zoom = $0 }), in: 1.5...4, step: 0.5) {
                            Label("放大倍数 \(zoom.formatted())×", systemImage: "magnifyingglass")
                        }
                        .appSensoryFeedback(.selection, trigger: zoom)
                    }
                }
            } header: {
                Text("画面与缩放")
            } footer: {
                Text("流畅模式按屏幕尺寸下采样以节省内存；高清模式保留原图分辨率。关闭双击放大时，点按屏幕中央呼出工具栏零延迟；双指捏合缩放始终可用。连续纵向（条漫）模式下放大倍数最高 3×。")
            }
            .listRowBackground(panelRow)

            Section {
                if settings.layout != .vertical {
                    Toggle(isOn: $settingsStore.settings.rightToLeft) {
                        Label("从右到左（日漫）", systemImage: "arrow.left.to.line")
                    }
                    .tint(.green)

                    if settings.layout == .single {
                        Toggle(isOn: Binding(get: { autoDouble }, set: { autoDouble = $0 })) {
                            Label("横屏自动双页", systemImage: "rectangle.split.2x1")
                        }
                        .tint(.green)
                    }

                    if settings.layout == .doublePage || (settings.layout == .single && autoDouble) {
                        Toggle(isOn: $settingsStore.settings.coverAlone) {
                            Label("封面单独一页", systemImage: "book.closed")
                        }
                        .tint(.green)
                    }

                    Picker(selection: pageTurnStyleBinding) {
                        ForEach(ComicPageTurnStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    } label: {
                        Label("翻页效果", systemImage: settings.resolvedPageTurnStyle.symbolName)
                    }
                    .appSensoryFeedback(.selection, trigger: settings.resolvedPageTurnStyle)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("页间距", systemImage: "arrow.up.and.down")
                            Spacer()
                            Text("\(Int(settings.verticalSpacingPoints.rounded())) pt")
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Slider(value: verticalSpacingBinding, in: 0...24, step: 2)
                            .appSliderBoundaryHaptics(value: settings.verticalSpacingPoints, in: 0...24)
                    }
                }
            } header: {
                Text(settings.layout == .vertical ? "纵向排版" : "翻页与对开")
            } footer: {
                Text(settings.layout == .vertical
                     ? "纵向阅读无需设置翻页方向，切回分页后沿用上次方向。"
                     : "单页/双页的左右翻转方向由「从右到左」决定。")
            }
            .listRowBackground(panelRow)

            Section {
                Toggle(isOn: autoTurnBinding) {
                    Label("自动翻页 · \(Int(settings.autoTurnSeconds.rounded())) 秒", systemImage: "timer")
                }
                .tint(.green)

                if settings.isAutoTurnEnabled {
                    Slider(value: autoTurnBindingValue, in: 2...30, step: 1)
                        .accessibilityLabel("自动翻页间隔")
                        .appSliderBoundaryHaptics(value: settings.autoTurnSeconds, in: 2...30)
                }

                NavigationLink(value: ComicCustomizeRoute.hudSettings) {
                    Label("HUD 与状态栏", systemImage: "rectangle.grid.1x2")
                }
            } header: {
                Text("自动翻页与显示")
            } footer: {
                Text("自动翻页在隐藏工具栏后开始，到达末尾停止。点击区域与实体按键手势请在主设置「手势与操作」中调整。")
            }
            .listRowBackground(panelRow)

            Section {
                Button(role: .destructive) {
                    confirmReset = true
                } label: {
                    Label("恢复漫画默认设置", systemImage: "arrow.counterclockwise")
                }
            }
            .listRowBackground(panelRow)
        }
        .listItemTint(.fixed(.primary))
        .scrollContentBackground(panelRow == nil ? .automatic : .hidden)
        .navigationTitle("自定义设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .glassNavigationContainer()
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(action: cancelAndClose) {
                    Image(systemName: "xmark")
                }
                .accessibilityLabel("取消")
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(action: commitAndClose) {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(colorScheme == .dark ? .black : .white)
                }
                .buttonStyle(.borderedProminent)
                .tint(.primary)
                .accessibilityLabel("完成")
            }
        }
        .confirmationDialog("清除本书的阅读模式、翻页方向和画面偏好，改用全局设置？", isPresented: $useDefaults, titleVisibility: .visible) {
            Button("使用全局设置", role: .destructive) { settingsStore.setIndependent(false) }
            Button("取消", role: .cancel) {}
        }
        .confirmationDialog("恢复漫画默认设置？", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                if settingsStore.isIndependent {
                    var reset = ComicReaderSettings()
                    reset.fit = "完整显示"
                    reset.doubleTapZoomEnabled = false
                    reset.doubleZoom = 2.0
                    reset.autoDoublePage = false
                    settingsStore.settings = reset
                } else {
                    settingsStore.settings = ComicReaderSettings()
                    autoDouble = false
                    doubleTapZoom = false
                    zoom = 2.0
                    fit = "完整显示"
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(settingsStore.isIndependent
                 ? "仅恢复本书的阅读模式、翻页方向、画面与自动翻页为默认值。"
                 : "将恢复全局漫画阅读模式、翻页方向、画面与自动翻页为默认值。")
        }
    }

    private func cancelAndClose() {
        settingsStore.discardDraft()
        config.discardDraft()
        onClose()
    }

    private func commitAndClose() {
        settingsStore.commitDraft()
        config.commitDraft()
        onClose()
    }

    // MARK: - 绑定

    private var bookScopeBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.isIndependent },
            set: { enabled in
                if enabled {
                    settingsStore.setIndependent(true, seedingFrom: globalPreferences)
                } else {
                    useDefaults = true
                }
            }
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

    private var pageTurnStyleBinding: Binding<ComicPageTurnStyle> {
        Binding(
            get: { settingsStore.settings.resolvedPageTurnStyle },
            set: { settingsStore.settings.resolvedPageTurnStyle = $0 }
        )
    }
}
