import SwiftUI
import UniformTypeIdentifiers
import InterLineCore
import ComicFeature
import EpubFeature

/// 全局「设置 → 电子书」：纯 iOS 系统设置风格多级 Form，与阅读器内半屏弹窗分离。
struct GlobalEbookSettingsView: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var resetKind: EbookResetKind?
    @State private var pickingFont = false
    @State private var fontFailed = false
    @State private var installedFontCount = ImportedFont.installed().count

    private enum EbookResetKind: String, Identifiable {
        case typography, appearance, all
        var id: String { rawValue }

        var actionTitle: String {
            switch self {
            case .typography: return "恢复排版默认"
            case .appearance: return "恢复外观默认"
            case .all: return "恢复全部电子书设置"
            }
        }

        var detail: String {
            switch self {
            case .typography: return "字体、字号、行距、字间距、边距、段落和原始排版将回到默认，不影响主题与翻页。"
            case .appearance: return "主题、自定义配色和自动夜间将回到默认，不影响排版与翻页。"
            case .all: return "外观、排版、页面与自动翻页将全部回到默认。"
            }
        }
    }

    var body: some View {
        Form {
            // MARK: 外观
            Section {
                VStack(alignment: .leading, spacing: 12) {
                    Text("阅读主题")
                        .font(.subheadline)
                    ReaderThemeSwatches(
                        selection: themeBinding,
                        overridden: store.settings.customColorsEnabled,
                        includesAuto: false
                    )
                }
                .padding(.vertical, 4)

                Toggle("主题跟随系统", isOn: followSystemBinding)
                Toggle("自动夜间", isOn: autoNightBinding)
                if store.settings.isAutoNightEnabled {
                    DatePicker("开始时间", selection: minuteBinding(\.nightStartMinutes, fallback: 22 * 60), displayedComponents: .hourAndMinute)
                    DatePicker("结束时间", selection: minuteBinding(\.nightEndMinutes, fallback: 7 * 60), displayedComponents: .hourAndMinute)
                }
                Toggle("自定义配色", isOn: $store.settings.customColorsEnabled)
                if store.settings.customColorsEnabled {
                    ColorPicker("背景颜色", selection: hexBinding(\.customBackgroundHex, fallback: "#FBF6EA"))
                    ColorPicker("文字颜色", selection: hexBinding(\.customTextColorHex, fallback: "#2B2B2B"))
                }
            } header: {
                Text("外观")
            } footer: {
                Text("自动夜间在设定时间段内切换为深色主题；自定义配色优先于预设主题。")
            }

            // MARK: 排版预览与基础字体
            Section {
                ReadingSample(settings: store.settings, compact: true, showsHeading: false)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
                Toggle("原始排版", isOn: $store.settings.usePublisherStyles)
            } header: {
                Text("排版")
            } footer: {
                Text("开启原始排版后将使用书内出版商样式，停用下方的字号、字体与段落自定义。")
            }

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
                NavigationLink {
                    EbookAdvancedTypographyView()
                } label: {
                    LabeledContent("行距、字间距与段落", value: advancedTypographySummary)
                }
            }
            .disabled(store.settings.usePublisherStyles)

            Section("导入字体") {
                if let custom = store.settings.importedFont {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("当前使用")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(custom.url == nil ? "请重新导入" : custom.name)
                        }
                        Spacer()
                        Button("切回内置字体") {
                            store.settings.importedFont = nil
                        }
                        .font(.footnote)
                    }
                }
                Button("从文件导入字体（TTF / OTF）") {
                    pickingFont = true
                }
                NavigationLink {
                    ImportedFontsView()
                } label: {
                    LabeledContent("管理导入字体", value: "\(installedFontCount) 个")
                }
            }

            // MARK: 页面与翻页
            Section {
                Picker("翻页方式", selection: $store.settings.scroll) {
                    Text("分页").tag(false)
                    Text("连续滚动").tag(true)
                }
                .appSensoryFeedback(.selection, trigger: store.settings.scroll)
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("页边空白", value: store.settings.pageMarginPercentText)
                    Slider(
                        value: Binding(
                            get: { store.settings.clampedPageMargins },
                            set: { store.settings.pageMargins = $0 }
                        ),
                        in: ReaderSettings.pageMarginRange,
                        step: 0.05
                    )
                    .appSliderBoundaryHaptics(value: store.settings.clampedPageMargins, in: ReaderSettings.pageMarginRange)
                }
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("上下边距", value: "\(Int(store.settings.verticalMarginPoints.rounded())) pt")
                    Slider(value: verticalMarginsBinding, in: 0...64, step: 2)
                        .appSliderBoundaryHaptics(value: store.settings.verticalMarginPoints, in: 0...64)
                }
                Toggle("横屏双栏", isOn: landscapeBinding)
                    .disabled(store.settings.scroll)
                Toggle("翻页动画", isOn: animateBinding)
                ReadingOptionPicker(title: "进度单位", selection: progressUnitBinding)
                Toggle("自动翻页", isOn: autoTurnBinding)
                if store.settings.isAutoTurnEnabled {
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("翻页间隔", value: "\(Int(store.settings.autoTurnSeconds.rounded())) 秒")
                        Slider(value: autoTurnValueBinding, in: 2...30, step: 1)
                            .appSliderBoundaryHaptics(value: store.settings.autoTurnSeconds, in: 2...30)
                    }
                }
            } header: {
                Text("页面与翻页")
            } footer: {
                Text("横屏双栏仅在分页模式生效；自动翻页在隐藏工具栏后开始，页末自动停止。")
            }

            // MARK: 重置
            Section("重置") {
                Button("恢复排版默认") { resetKind = .typography }
                Button("恢复外观默认") { resetKind = .appearance }
                Button("恢复全部电子书设置", role: .destructive) { resetKind = .all }
            }
        }
        .navigationTitle("电子书")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            installedFontCount = ImportedFont.installed().count
        }
        .fileImporter(isPresented: $pickingFont, allowedContentTypes: [.font]) { result in
            Task { @MainActor in
                do {
                    let font = try await ImportedFont.install(result.get())
                    font.registerPreview()
                    store.settings.importedFont = font
                    installedFontCount = ImportedFont.installed().count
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
            Text("作用于全局默认电子书设置。\(kind.detail)")
        }
    }

    private var advancedTypographySummary: String {
        var active = 0
        if store.settings.isLineHeightEnabled { active += 1 }
        if store.settings.isLetterSpacingEnabled { active += 1 }
        if store.settings.isParagraphSpacingEnabled { active += 1 }
        if store.settings.paragraphIndent != nil && store.settings.paragraphIndent != .automatic { active += 1 }
        if store.settings.fontWeight != nil && store.settings.fontWeight != .regular { active += 1 }
        return active == 0 ? "默认" : "已自定义 \(active) 项"
    }

    // MARK: 绑定

    private var themeBinding: Binding<ReaderTheme> {
        Binding(
            get: { store.settings.theme },
            set: { theme in
                var next = store.settings
                next.customColorsEnabled = false
                next.theme = theme
                store.settings = next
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

    private var autoNightBinding: Binding<Bool> {
        Binding(
            get: { store.settings.isAutoNightEnabled },
            set: { store.settings.autoNight = $0 }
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

    private var animateBinding: Binding<Bool> {
        Binding(
            get: { store.settings.isPageTurnAnimated },
            set: { store.settings.animatePageTurn = $0 }
        )
    }

    private var progressUnitBinding: Binding<ReaderProgressUnit> {
        Binding(
            get: { store.settings.resolvedProgressUnit },
            set: { store.settings.progressUnit = $0 }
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

    private var autoTurnValueBinding: Binding<Double> {
        Binding(
            get: { store.settings.autoTurnSeconds },
            set: { store.settings.autoTurnInterval = ComicReaderSettings.clampedAutoTurnSeconds($0) }
        )
    }

    private func minuteBinding(_ path: WritableKeyPath<ReaderSettings, Int?>, fallback: Int) -> Binding<Date> {
        Binding(
            get: {
                let total = store.settings[keyPath: path] ?? fallback
                return Calendar.current.date(bySettingHour: total / 60, minute: total % 60, second: 0, of: .now) ?? .now
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                store.settings[keyPath: path] = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
            }
        )
    }

    private func hexBinding(_ path: WritableKeyPath<ReaderSettings, String?>, fallback: String) -> Binding<Color> {
        Binding(
            get: { Color(readerHex: store.settings[keyPath: path] ?? fallback) },
            set: { color in
                if let hex = color.readerHexString {
                    store.settings[keyPath: path] = hex
                }
            }
        )
    }
}

/// 电子书高级排版二级子页：行距、字间距、首行缩进、段距、对齐、字重与东亚排版优化。
private struct EbookAdvancedTypographyView: View {
    @EnvironmentObject private var store: ReaderSettingsStore

    var body: some View {
        Form {
            Section {
                ReadingSample(settings: store.settings, compact: true, showsHeading: false)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            }

            Section("间距") {
                Toggle("自定义行距", isOn: $store.settings.isLineHeightEnabled)
                if let height = store.settings.activeLineHeight {
                    HStack {
                        Slider(value: lineHeightBinding, in: 1.2...2.2, step: 0.05)
                            .appSliderBoundaryHaptics(value: height, in: 1.2...2.2)
                        Text("\(height.formatted()) 倍")
                            .monospacedDigit()
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("自定义字间距", isOn: $store.settings.isLetterSpacingEnabled)
                if let spacing = store.settings.activeLetterSpacing {
                    HStack {
                        Slider(value: letterSpacingBinding, in: 0...0.3, step: 0.02)
                            .appSliderBoundaryHaptics(value: spacing, in: 0...0.3)
                        Text("\(spacing.formatted(.number.precision(.fractionLength(2)))) em")
                            .monospacedDigit()
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                Toggle("自定义段落间距", isOn: $store.settings.isParagraphSpacingEnabled)
                if let spacing = store.settings.resolvedParagraphSpacing {
                    HStack {
                        Slider(value: paragraphSpacingBinding, in: 0...1.5, step: 0.05)
                            .appSliderBoundaryHaptics(value: spacing, in: 0...1.5)
                        Text(spacing.formatted(.number.precision(.fractionLength(2))))
                            .monospacedDigit()
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Section("段落与字体样式") {
                ReadingOptionPicker(title: "首行缩进", selection: indentBinding)
                ReadingOptionPicker(title: "对齐方式", selection: textAlignBinding)
                ReadingOptionPicker(title: "字重", selection: fontWeightBinding)
                Toggle("东亚排版优化", isOn: $store.settings.cjkEnhancement)
            }
        }
        .navigationTitle("行距与段落")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var lineHeightBinding: Binding<Double> {
        Binding(get: { store.settings.activeLineHeight ?? 1.6 }, set: { store.settings.lineHeight = $0 })
    }

    private var letterSpacingBinding: Binding<Double> {
        Binding(get: { store.settings.activeLetterSpacing ?? 0.05 }, set: { store.settings.letterSpacing = $0 })
    }

    private var paragraphSpacingBinding: Binding<Double> {
        Binding(get: { store.settings.resolvedParagraphSpacing ?? 0.35 }, set: { store.settings.paragraphSpacing = $0 })
    }

    private var indentBinding: Binding<ReaderParagraphIndent> {
        Binding(get: { store.settings.paragraphIndent ?? .automatic }, set: { store.settings.paragraphIndent = $0 })
    }

    private var textAlignBinding: Binding<ReaderTextAlign> {
        Binding(get: { store.settings.textAlign ?? .justify }, set: { store.settings.textAlign = $0 })
    }

    private var fontWeightBinding: Binding<ReaderFontWeight> {
        Binding(get: { store.settings.fontWeight ?? .regular }, set: { store.settings.fontWeight = $0 })
    }
}

/// 全局「设置 → 漫画」：纯 iOS 系统设置风格分组 Form，与阅读器内半屏弹窗分离。
struct GlobalComicSettingsView: View {
    @ObservedObject var settingsStore: ComicSettingsStore
    @Environment(AppConfigStore.self) private var config
    private var autoDouble: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.comicAutoDouble] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.comicAutoDouble] = newValue } }
    }
    private var doubleTapZoom: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.comicDoubleTapZoom] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.comicDoubleTapZoom] = newValue } }
    }
    private var zoom: Double {
        get { MainActor.assumeIsolated { config[AppConfigKeys.comicZoom] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.comicZoom] = newValue } }
    }
    private var fit: String {
        get { MainActor.assumeIsolated { config[AppConfigKeys.comicFit] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.comicFit] = newValue } }
    }
    @State private var confirmReset = false

    private var settings: ComicReaderSettings { settingsStore.settings }

    var body: some View {
        Form {
            Section {
                Picker("阅读模式", selection: $settingsStore.settings.layout) {
                    ForEach(ComicLayoutMode.allCases) { Text($0.displayName).tag($0) }
                }
                .appSensoryFeedback(.selection, trigger: settings.layout)
                if settings.layout != .vertical {
                    Toggle("从右到左（日漫）", isOn: $settingsStore.settings.rightToLeft)
                }
                if settings.layout == .single {
                    Toggle("横屏自动双页", isOn: config.binding(AppConfigKeys.comicAutoDouble))
                }
                if settings.layout == .doublePage || (settings.layout == .single && autoDouble) {
                    Toggle("封面单独一页", isOn: $settingsStore.settings.coverAlone)
                }
                if settings.layout == .vertical {
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("页间距", value: "\(Int(settings.verticalSpacingPoints.rounded())) pt")
                        Slider(value: verticalSpacingBinding, in: 0...24, step: 2)
                            .appSliderBoundaryHaptics(value: settings.verticalSpacingPoints, in: 0...24)
                    }
                }
            } header: {
                Text("阅读模式")
            } footer: {
                Text(settings.layout == .vertical
                     ? "连续纵向模式无需设置左右翻页方向，切回单页或双页后沿用原方向。"
                     : "单页/双页的左右翻页方向由「从右到左」控制。")
            }

            Section {
                Picker("背景颜色", selection: backgroundBinding) {
                    ForEach(ComicBackground.allCases) { Text($0.displayName).tag($0) }
                }
                .appSensoryFeedback(.selection, trigger: settings.background)
                Picker("图片清晰度", selection: imageQualityBinding) {
                    ForEach(ComicImageQuality.allCases) { Text($0.displayName).tag($0) }
                }
                .appSensoryFeedback(.selection, trigger: settings.resolvedImageQuality)
                Toggle("自动裁白边", isOn: trimWhiteBordersBinding)
            } header: {
                Text("画面")
            } footer: {
                Text("流畅模式按屏幕尺寸下采样以节省内存；高清模式保留原图分辨率。自动裁白边会裁掉页面四周接近纯白的边缘。")
            }

            if settings.layout != .doublePage {
                Section {
                    if settings.layout == .single {
                        Picker("单页适配", selection: config.binding(AppConfigKeys.comicFit)) {
                            ForEach(["完整显示", "适宽", "适高"], id: \.self) { Text($0) }
                        }
                        .appSensoryFeedback(.selection, trigger: fit)
                    }
                    Toggle("双击放大", isOn: config.binding(AppConfigKeys.comicDoubleTapZoom))
                    if doubleTapZoom {
                        Stepper(value: config.binding(AppConfigKeys.comicZoom), in: 1.5...4, step: 0.5) {
                            LabeledContent("放大倍数", value: "\(zoom.formatted())×")
                        }
                        .appSensoryFeedback(.selection, trigger: zoom)
                    }
                } header: {
                    Text("适配与缩放")
                } footer: {
                    Text("关闭双击放大时，点按屏幕中央呼出工具栏零延迟；双指捏合缩放始终可用。")
                }
            }

            Section {
                if settings.layout != .vertical {
                    Picker("翻页效果", selection: pageTurnStyleBinding) {
                        ForEach(ComicPageTurnStyle.allCases) { style in
                            Text(style.displayName).tag(style)
                        }
                    }
                    .appSensoryFeedback(.selection, trigger: settings.resolvedPageTurnStyle)
                }
                Toggle("自动翻页", isOn: autoTurnBinding)
                if settings.isAutoTurnEnabled {
                    VStack(alignment: .leading, spacing: 4) {
                        LabeledContent("翻页间隔", value: "\(Int(settings.autoTurnSeconds.rounded())) 秒")
                        Slider(value: autoTurnValueBinding, in: 2...30, step: 1)
                            .appSliderBoundaryHaptics(value: settings.autoTurnSeconds, in: 2...30)
                    }
                }
            } header: {
                Text("翻页")
            } footer: {
                Text("自动翻页在隐藏工具栏后开始，到达末尾自动停止。")
            }

            Section {
                Button("恢复漫画默认设置", role: .destructive) {
                    confirmReset = true
                }
            }
        }
        .navigationTitle("漫画")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("恢复漫画默认设置？", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("恢复默认", role: .destructive) {
                settingsStore.settings = ComicReaderSettings()
                autoDouble = false
                doubleTapZoom = false
                zoom = 2.0
                fit = "完整显示"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将恢复全局漫画阅读模式、翻页方向、画面与缩放设置为默认值。")
        }
    }

    // MARK: 绑定

    private var backgroundBinding: Binding<ComicBackground> {
        Binding(get: { settingsStore.settings.resolvedBackground }, set: { settingsStore.settings.background = $0 })
    }

    private var imageQualityBinding: Binding<ComicImageQuality> {
        Binding(get: { settingsStore.settings.resolvedImageQuality }, set: { settingsStore.settings.imageQuality = $0 })
    }

    private var trimWhiteBordersBinding: Binding<Bool> {
        Binding(get: { settingsStore.settings.trimsWhiteBorders }, set: { settingsStore.settings.trimWhiteBorders = $0 })
    }

    private var verticalSpacingBinding: Binding<Double> {
        Binding(get: { Double(settingsStore.settings.verticalSpacingPoints) }, set: { settingsStore.settings.verticalSpacing = $0 })
    }

    private var pageTurnStyleBinding: Binding<ComicPageTurnStyle> {
        Binding(get: { settingsStore.settings.resolvedPageTurnStyle }, set: { settingsStore.settings.resolvedPageTurnStyle = $0 })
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

    private var autoTurnValueBinding: Binding<Double> {
        Binding(
            get: { settingsStore.settings.autoTurnSeconds },
            set: { settingsStore.settings.autoTurnInterval = ComicReaderSettings.clampedAutoTurnSeconds($0) }
        )
    }
}
