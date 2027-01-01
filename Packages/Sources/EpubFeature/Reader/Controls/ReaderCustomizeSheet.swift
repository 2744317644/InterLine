import SwiftUI
import UIKit
import InterLineCore

public enum ReaderCustomizeRoute: Hashable {
    case fontPicker
    case hudSettings
}

/// 独立全高「自定义主题」弹窗容器（原生 .large 高度，对齐 Apple Books，无横推后再拉伸导致的下半部闪现）。
public struct ReaderCustomizeSheetContainer: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(AppConfigStore.self) private var config
    @State private var path: [ReaderCustomizeRoute] = []

    public let previewText: String?
    public let brightnessValue: Double
    public let onClose: () -> Void

    public var body: some View {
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
        .onAppear {
            store.beginDraft()
            config.beginDraft()
        }
        .onDisappear {
            // 下滑关闭等未走 × 的路径也统一丢弃草稿；✓ 已提交时 isDrafting 为 false，这里是空操作。
            if store.isDrafting { store.discardDraft() }
            if config.isDrafting { config.discardDraft() }
        }
    }

    public init(
        previewText: String? = nil,
        brightnessValue: Double,
        onClose: @escaping () -> Void
    ) {
        self.previewText = previewText
        self.brightnessValue = brightnessValue
        self.onClose = onClose
    }
}

/// 二级「自定义主题」视图：1:1 复刻 Apple Books 样式——
/// 原生透明导航栏（× / 自定义主题 / ✓，与推入的字体/HUD 二级页无缝衔接不跳动）+ 顶部固定实时预览区，
/// 下方合并原「外观」「排版」「页面」中与上一级不重复的设置项，手势移至全局「设置 → 手势与操作」。
private struct ReaderCustomizeSettingsView: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(AppConfigStore.self) private var config
    @Environment(\.colorScheme) private var scheme
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let previewText: String?
    let brightnessValue: Double
    let onClose: () -> Void

    @State private var didAppear = false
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
                    Button(action: commitAndClose) {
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
            if !didAppear {
                didAppear = true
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
        if let imported = store.settings.importedFont, imported.url != nil { return imported.name }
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
        store.discardDraft()
        config.discardDraft()
        onClose()
    }

    private func commitAndClose() {
        store.commitDraft()
        config.commitDraft()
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
