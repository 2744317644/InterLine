import SwiftUI

enum ComicSettingsCategory: String, CaseIterable, Hashable {
    case image, page, gesture

    var displayName: String {
        switch self {
        case .image: return "画面"
        case .page: return "翻页"
        case .gesture: return "手势"
        }
    }
}

/// 漫画阅读界面一级原生 Menu 按钮：依托系统原生 Menu（iOS 26 无箭头 Liquid Glass 原地变形展开），点击「漫画设置」立即弹出二级面板。
struct ComicQuickMenu: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    var compact = false
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    let onOpenSettings: () -> Void

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        if compact {
            Menu {
                menuContent
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 48)
                    .contentShape(Rectangle())
            }
            .menuOrder(.fixed)
            .buttonStyle(.plain)
            .accessibilityLabel("阅读设置")
        } else {
            ReadingCircleMenu(label: "阅读设置", icon: "ellipsis") {
                menuContent
            }
        }
    }

    @ViewBuilder
    private var menuContent: some View {
        Section {
            Menu {
                ForEach(ComicBackground.allCases) { option in
                    let active = settings.resolvedBackground == option
                    Toggle(isOn: Binding(
                        get: { active },
                        set: { _ in settingsStore.settings.background = option }
                    )) {
                        Label(option.displayName, systemImage: backgroundIcon(option))
                    }
                }
            } label: {
                Label {
                    Text("背景颜色")
                    Text(settings.resolvedBackground.displayName)
                } icon: {
                    Image(systemName: "circle.lefthalf.filled")
                }
            }
            Menu {
                ForEach(ComicLayoutMode.allCases) { mode in
                    let active = settings.layout == mode
                    Toggle(isOn: Binding(
                        get: { active },
                        set: { _ in settingsStore.settings.layout = mode }
                    )) {
                        Label(mode.displayName, systemImage: layoutIcon(mode))
                    }
                }
            } label: {
                Label {
                    Text("阅读模式")
                    Text(settings.layout.displayName)
                } icon: {
                    Image(systemName: "book.pages")
                }
            }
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
            Toggle(isOn: $lockPortrait) {
                Label("锁定竖屏", systemImage: "lock.rotation")
            }
            Toggle(isOn: $awake) {
                Label("保持常亮", systemImage: "sun.max")
            }
        }
    }

    private func backgroundIcon(_ background: ComicBackground) -> String {
        switch background {
        case .black: return "moon.fill"
        case .darkGray: return "circle.lefthalf.filled"
        case .white: return "sun.max"
        }
    }

    private func layoutIcon(_ mode: ComicLayoutMode) -> String {
        switch mode {
        case .single: return "doc"
        case .doublePage: return "book"
        case .vertical: return "scroll"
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
}

/// 漫画阅读界面二级分类设置面板（同时复用于全局「设置 → 漫画阅读」）：顶部分段切换「画面 / 翻页 / 手势」，内部复用原生分组 Form。
struct ComicSettingsFlow: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @AppStorage("comic.autoDouble") private var autoDouble = false
    @AppStorage("comic.doubleTapZoom") private var doubleTapZoom = false
    @AppStorage("comic.zoom") private var zoom = 2.0
    @AppStorage("comic.fit") private var fit = "完整显示"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @AppStorage("reading.volumeKeys") private var volumeKeys = false
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    @State private var selectedTab: ComicSettingsCategory
    @State private var useDefaults = false
    @State private var confirmReset = false
    private let embedded: Bool

    private var settings: ComicReaderSettings { settingsStore.settings }

    private var panelRow: Color? {
        embedded ? nil : ReadingSheetBackground.rowColor(reduceTransparency: reduceTransparency)
    }

    init(settingsStore: ComicSettingsStore, initialCategory: ComicSettingsCategory? = nil, embedded: Bool = false) {
        self.settingsStore = settingsStore
        _selectedTab = State(initialValue: initialCategory ?? .image)
        self.embedded = embedded
    }

    var body: some View {
        Group {
            if embedded {
                settingsBody
                    .navigationTitle("漫画阅读")
                    .navigationBarTitleDisplayMode(.inline)
            } else {
                NavigationStack {
                    settingsBody
                        .toolbarBackground(.hidden, for: .navigationBar)
                        .navigationTitle("漫画设置")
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
        .confirmationDialog("清除本书的阅读模式、翻页方向和画面偏好，改用全局设置？", isPresented: $useDefaults, titleVisibility: .visible) {
            Button("使用全局设置", role: .destructive) { settingsStore.setIndependent(false) }
        }
        .confirmationDialog("恢复漫画默认设置？", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                settingsStore.settings = ComicReaderSettings()
                if !settingsStore.isIndependent {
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

    private var settingsBody: some View {
        VStack(spacing: 0) {
            Picker("设置分类", selection: $selectedTab) {
                ForEach(ComicSettingsCategory.allCases, id: \.self) { category in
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
                    case .image: imageTab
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
            get: { settingsStore.isIndependent },
            set: { enabled in
                if enabled {
                    settingsStore.setIndependent(true)
                } else {
                    useDefaults = true
                }
            }
        )
    }

    @ViewBuilder
    private var imageTab: some View {
        if settingsStore.supportsOverride {
            Section {
                Toggle(isOn: bookScopeBinding) {
                    Label("本书独立设置", systemImage: "book")
                }
            } footer: {
                Text(settingsStore.isIndependent
                     ? "阅读模式、翻页方向与画面偏好仅保存在本书，适合区分日漫与条漫。"
                     : "当前修改同步应用于所有使用全局默认设置的漫画。")
            }
            .listRowBackground(panelRow)
        }

        Section {
            Picker(selection: backgroundBinding) {
                ForEach(ComicBackground.allCases) { Text($0.displayName).tag($0) }
            } label: {
                Label("背景颜色", systemImage: "circle.lefthalf.filled")
            }
            .appSensoryFeedback(.selection, trigger: settings.background)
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
        } footer: {
            Text("流畅模式按屏幕展示尺寸下采样以节省内存；高清模式保留原图分辨率，加载更慢、占用更高。自动裁白边会裁掉页面四周接近纯白的边缘。")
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

        if settings.layout != .doublePage {
            Section {
                if settings.layout == .single {
                    Picker(selection: $fit) {
                        ForEach(["完整显示", "适宽", "适高"], id: \.self) { Text($0) }
                    } label: {
                        Label("单页适配", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .appSensoryFeedback(.selection, trigger: fit)
                }
                Toggle(isOn: $doubleTapZoom) {
                    Label("双击放大", systemImage: "plus.magnifyingglass")
                }
                if doubleTapZoom {
                    Stepper(value: $zoom, in: 1.5...4, step: 0.5) {
                        Label("放大倍数 \(zoom.formatted())×", systemImage: "magnifyingglass")
                    }
                    .appSensoryFeedback(.selection, trigger: zoom)
                }
            } footer: {
                Text("关闭双击放大时，点按屏幕中央呼出工具栏零延迟；双指捏合缩放始终可用。")
            }
            .listRowBackground(panelRow)
        }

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
    private var pageTab: some View {
        Section {
            Picker(selection: $settingsStore.settings.layout) {
                ForEach(ComicLayoutMode.allCases) { Text($0.displayName).tag($0) }
            } label: {
                Label("阅读模式", systemImage: "book.pages")
            }
            .appSensoryFeedback(.selection, trigger: settings.layout)
            if settings.layout != .vertical {
                Toggle(isOn: $settingsStore.settings.rightToLeft) {
                    Label("从右到左（日漫）", systemImage: "arrow.left.to.line")
                }
            }
            if settings.layout == .single {
                Toggle(isOn: $autoDouble) {
                    Label("横屏自动双页", systemImage: "rectangle.split.2x1")
                }
            }
            if settings.layout == .doublePage || (settings.layout == .single && autoDouble) {
                Toggle(isOn: $settingsStore.settings.coverAlone) {
                    Label("封面单独一页", systemImage: "book.closed")
                }
            }
            if settings.layout == .vertical {
                VStack(alignment: .leading, spacing: 4) {
                    Label("页间距 \(Int(settings.verticalSpacingPoints.rounded())) pt", systemImage: "arrow.up.and.down")
                        .font(.subheadline)
                    Slider(value: verticalSpacingBinding, in: 0...24, step: 2)
                        .appSensoryFeedback(.selection, trigger: settings.verticalSpacingPoints)
                }
            }
        } footer: {
            Text(settings.layout == .vertical
                 ? "\(settingsStore.isIndependent ? "当前仅作用于本书。" : "阅读模式和画面设置适用于所有默认漫画。")纵向阅读无需设置翻页方向，切回分页后沿用上次方向。"
                 : "\(settingsStore.isIndependent ? "当前仅作用于本书。" : "阅读模式和画面设置适用于所有默认漫画。")单页/双页的左右翻转方向由「从右到左」决定。")
        }
        .listRowBackground(panelRow)

        Section {
            if settings.layout != .vertical {
                Toggle(isOn: animatePageTurnBinding) {
                    Label("翻页动画", systemImage: "rectangle.on.rectangle")
                }
            }
            Toggle(isOn: autoTurnBinding) {
                Label("自动翻页 · \(Int(settings.autoTurnSeconds.rounded())) 秒", systemImage: "timer")
            }
            if settings.isAutoTurnEnabled {
                Slider(value: autoTurnBindingValue, in: 2...30, step: 1)
                    .accessibilityLabel("自动翻页间隔")
                    .appSensoryFeedback(.selection, trigger: settings.autoTurnSeconds)
            }
        } footer: {
            Text("自动翻页在隐藏工具栏后开始，到达末尾停止。")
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

    @ViewBuilder
    private var gestureTab: some View {
        Section {
            if settings.layout == .vertical {
                Text("连续纵向模式点击只切换工具栏。切回单页或双页后可编辑原有配置。")
                    .foregroundStyle(.secondary)
            } else {
                ComicTapZoneSettings()
            }
        } header: {
            Text("点击区域")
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
            Text("音量键、锁定竖屏与屏幕常亮与电子书共用，仅在阅读时生效。")
        }
        .listRowBackground(panelRow)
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

    private var animatePageTurnBinding: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.isPageTurnAnimated },
            set: { settingsStore.settings.animatePageTurn = $0 }
        )
    }
}
