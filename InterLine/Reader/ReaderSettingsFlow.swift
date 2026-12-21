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

struct ReaderSettingsFlow: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @AppStorage("reading.edge") private var edge = 0.3
    @Environment(\.dismiss) private var dismiss
    @AppStorage("reading.volumeKeys") private var volumeKeys = false
    @AppStorage("reading.lockPortrait") private var lockPortrait = false
    @AppStorage("reading.awake") private var awake = false
    @Environment(\.colorScheme) private var scheme
    @State private var resetKind: ReaderSettingsResetKind?
    @State private var useDefaults = false
    @State private var pickingFont = false
    @State private var fontFailed = false
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var path: [ReaderSettingsCategory]

    init(initialCategory: ReaderSettingsCategory? = nil) {
        _path = State(initialValue: initialCategory.map { [$0] } ?? [])
    }

    var body: some View {
        NavigationStack(path: $path) {
            ReadingSettingsPage {
                previewCard(compact: true)
                ReadingSettingsCard {
                    ReaderThemeSwatches(selection: themeBinding, overridden: store.settings.customColorsEnabled)
                    if store.settings.customColorsEnabled || store.settings.isNight(at: .now) {
                        Text("当前使用\(store.settings.themeDescription(systemIsDark: scheme == .dark))")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                fontCard
                ReadingSettingsCard {
                    modePicker
                    Divider()
                    ReadingBrightnessRow()
                }
                ReadingSettingsCard {
                    settingsLink(.typography, "更多排版设置", "textformat")
                    Divider()
                    settingsLink(.appearance, "配色与自动夜间", "paintpalette")
                    Divider()
                    settingsLink(.page, "页面与进度", "book")
                    Divider()
                    settingsLink(.gesture, "手势与屏幕", "hand.tap")
                }
                ReadingSettingsCard {
                    Toggle("自动翻页 · \(Int(store.settings.autoTurnSeconds.rounded())) 秒", isOn: autoTurnBinding)
                    if store.settings.isAutoTurnEnabled {
                        Slider(value: autoTurnBindingValue, in: 2...30, step: 1)
                            .accessibilityLabel("自动翻页间隔")
                    }
                }
            }
            .navigationTitle("阅读设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if store.supportsOverride { scopeMenu }
                }
                ReaderSettingsDone { dismiss() }
            }
            .navigationDestination(for: ReaderSettingsCategory.self) { category in
                ReadingSettingsPage {
                    switch category {
                    case .appearance: appearanceTab
                    case .typography: typographyTab
                    case .page: pageTab
                    case .gesture: gestureTab
                    }
                }
                .navigationTitle(category.displayName)
                .toolbar { ReaderSettingsDone { dismiss() } }
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .modifier(ReaderSheetStyle())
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

    private var scopeMenu: some View {
        Menu {
            Button {
                if !store.isIndependent { store.setIndependent(true) }
            } label: {
                Label("仅本书", systemImage: store.isIndependent ? "checkmark" : "book.closed")
            }
            Button {
                if store.isIndependent { useDefaults = true }
            } label: {
                Label("使用全局设置", systemImage: store.isIndependent ? "books.vertical" : "checkmark")
            }
        } label: {
            HStack(spacing: 4) {
                Text(store.isIndependent ? "仅本书" : "全局")
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .font(.subheadline)
        }
        .accessibilityLabel("外观、排版和翻页设置范围")
        .accessibilityValue(store.isIndependent ? "仅本书" : "全局")
    }

    private func settingsLink(_ category: ReaderSettingsCategory, _ title: String, _ icon: String) -> some View {
        NavigationLink(value: category) {
            HStack(spacing: 12) {
                Image(systemName: icon).frame(width: 22).foregroundStyle(Color.accentColor)
                Text(title)
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var modePicker: some View {
        let layout = typeSize > .xLarge
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Text("翻页方式").font(.subheadline)
            Picker("翻页方式", selection: $store.settings.scroll) {
                Text("分页").tag(false)
                Text("连续滚动").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .accessibilityLabel("翻页方式")
        }
    }

    private var fontCard: some View {
        ReadingSettingsCard {
            if store.settings.usePublisherStyles {
                Toggle("原始排版", isOn: $store.settings.usePublisherStyles)
                Text("关闭后可以调整字号与字体。").font(.footnote).foregroundStyle(.secondary)
            } else {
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

    private func previewCard(compact: Bool = false) -> some View {
        ReadingSample(settings: store.settings, compact: compact, showsHeading: false)
            .accessibilityIdentifier("reading.preview")
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
    }

    @ViewBuilder
    private var appearanceTab: some View {
        previewCard()
        ReadingSettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("自定义配色", isOn: $store.settings.customColorsEnabled)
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
        previewCard()
        fontCard
        ReadingSettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("自定义行距", isOn: $store.settings.isLineHeightEnabled)
                if let height = store.settings.activeLineHeight {
                    HStack {
                        Slider(value: lineHeightBinding, in: 1.2...2.2, step: 0.05)
                        Text("\(height.formatted()) 倍")
                            .monospacedDigit()
                            .font(.subheadline)
                    }
                }
                ReadingOptionPicker(title: "首行缩进", selection: indentBinding)
                Toggle("自定义段落间距", isOn: $store.settings.isParagraphSpacingEnabled)
                if let spacing = store.settings.resolvedParagraphSpacing {
                    HStack {
                        Slider(value: paragraphSpacingBinding, in: 0...1.5, step: 0.05)
                        Text(spacing.formatted(.number.precision(.fractionLength(2))))
                            .monospacedDigit()
                            .font(.subheadline)
                    }
                }
                ReadingOptionPicker(title: "对齐方式", selection: textAlignBinding)
                ReadingOptionPicker(title: "字重", selection: fontWeightBinding)
                Toggle("东亚排版优化", isOn: $store.settings.cjkEnhancement)
            }
            .disabled(store.settings.usePublisherStyles)
        }
        ReadingSettingsCard {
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
                NavigationLink {
                    ImportedFontsView().navigationTitle("导入字体")
                } label: {
                    HStack {
                        Label("管理导入字体", systemImage: "textformat")
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                    }
                    .font(.subheadline).frame(minHeight: 44)
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var pageTab: some View {
        ReadingSettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                modePicker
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
        ReadingSettingsCard {
            VStack(alignment: .leading, spacing: 12) {
                Toggle("翻页动画", isOn: animateBinding)
                ReadingOptionPicker(title: "进度单位", selection: progressUnitBinding)
            }
        }
        ReadingSettingsNote("位置编号与字号无关。本章页码按当前版式计算，横屏双栏按一屏计。滚动、重排或无法分页时显示位置或百分比。")
        ReadingSettingsNote("原始排版使用书内样式，停用自定义字体、字号、行距、段落与东亚排版。横屏双栏仅在分页阅读时生效。自动翻页在隐藏工具栏后开始，页末停止；连续滚动模式下每次前进一屏。")
        ReadingSettingsCard {
            ReadingCardButtonRow(icon: "textformat", title: "恢复排版") {
                resetKind = .typography
            }
            ReadingCardButtonRow(icon: "paintbrush", title: "恢复外观") {
                resetKind = .appearance
            }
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
        ReadingSettingsNote(interaction.hasComicOverride ? "点击区域仅用于电子书。边缘宽度、音量键和屏幕设置与漫画共用。" : "电子书与漫画共用点击区域、音量键和屏幕设置。")
        ReadingSettingsCard {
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
        ReadingSettingsCard {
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
