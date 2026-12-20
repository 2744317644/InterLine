import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ReaderSettingsForm: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(\.readingPanelRow) private var panelRow
    @State private var reset = false
    @State private var useDefaults = false
    @State private var pickingFont = false
    @State private var fontFailed = false
    var quick = false

    var body: some View {
        Form {
            if !quick { ReadingSample(settings: store.settings).listRowInsets(EdgeInsets()) }
            if store.supportsOverride { overrideSection }
            themeSection
            if quick {
                NavigationLink("更多排版设置") { ReaderSettingsForm().navigationTitle("排版") }
                    .listRowBackground(panelRow)
            } else {
                pageSection
                typographySection
                importedFontsSection
                colorsSection
                turnSection
                hudSection
                Button("恢复默认排版") { reset = true }
                    .listRowBackground(panelRow)
            }
        }
        .scrollContentBackground(panelRow == nil ? .automatic : .hidden)
        .toolbarBackground(panelRow == nil ? .automatic : .hidden, for: .navigationBar)
        .fileImporter(isPresented: $pickingFont, allowedContentTypes: [.font]) { result in
            Task { @MainActor in
                do {
                    let font = try await ImportedFont.install(result.get())
                    font.registerPreview()
                    store.settings.importedFont = font
                } catch { fontFailed = true }
            }
        }
        .alert("无法读取字体，请选择有效的 TTF 或 OTF 文件。", isPresented: $fontFailed) { Button("好", role: .cancel) {} }
        .confirmationDialog("恢复初始排版？", isPresented: $reset, titleVisibility: .visible) {
            Button("恢复默认排版", role: .destructive) { store.settings = ReaderSettings() }
        }
        .confirmationDialog("清除本书的独立排版并使用全局设置？", isPresented: $useDefaults, titleVisibility: .visible) {
            Button("使用全局设置", role: .destructive) { store.setIndependent(false) }
        }
    }

    private var overrideSection: some View {
        Section {
            Toggle("仅对本书生效", isOn: Binding(
                get: { store.isIndependent },
                set: { if $0 { store.setIndependent(true) } else { useDefaults = true } }
            ))
        } footer: {
            Text(store.isIndependent ? "本书的排版单独保存。" : "当前修改会影响使用默认排版的书籍。")
        }
        .listRowBackground(panelRow)
    }

    private var themeSection: some View {
        Section {
            Picker("主题", selection: $store.settings.theme) {
                ForEach(ReaderTheme.allCases) { theme in Text(theme.displayName).tag(theme) }
            }.pickerStyle(.segmented)
            HStack {
                Text("字号")
                Slider(value: $store.settings.fontSize, in: 0.6...2.4, step: 0.1)
                Text(store.settings.fontSize.formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit().font(.subheadline)
            }.disabled(store.settings.usePublisherStyles)
            Toggle("连续滚动", isOn: $store.settings.scroll)
        }
        .listRowBackground(panelRow)
    }

    private var pageSection: some View {
        Section {
            Toggle("原始排版", isOn: $store.settings.usePublisherStyles)
            VStack(alignment: .leading) {
                Text("页边距 \(store.settings.pageMargins.formatted()) 倍")
                Slider(value: $store.settings.pageMargins, in: 0.5...2.5, step: 0.1)
            }
            VStack(alignment: .leading) {
                Text("上下边距 \(Int(store.settings.verticalMarginPoints.rounded())) pt")
                Slider(value: verticalMarginsBinding, in: 0...64, step: 2)
            }
            Toggle("横屏双栏", isOn: landscapeBinding)
                .disabled(store.settings.scroll)
        } footer: {
            Text("原始排版使用书内样式，停用自定义字体、字号、行距、段落与东亚排版。横屏双栏仅在分页阅读时生效。")
        }
        .listRowBackground(panelRow)
    }

    private var typographySection: some View {
        Section {
            if let custom = store.settings.importedFont {
                LabeledContent("导入字体", value: custom.url == nil ? "请重新导入" : custom.name)
                Button("切换到内置字体") { store.settings.importedFont = nil }
            } else {
                Picker("字体", selection: $store.settings.font) {
                    ForEach(ReaderFont.allCases) { font in Text(font.displayName).tag(font) }
                }
            }
            Button("从文件导入字体（TTF / OTF）") { pickingFont = true }
            Toggle("自定义行距", isOn: lineHeightEnabledBinding)
            if let height = store.settings.lineHeight {
                HStack {
                    Slider(value: lineHeightBinding, in: 1.2...2.2, step: 0.05)
                    Text("\(height.formatted()) 倍").monospacedDigit()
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
        } header: {
            Text("字体与段落")
        }
        .disabled(store.settings.usePublisherStyles)
        .listRowBackground(panelRow)
    }

    private var importedFontsSection: some View {
        Section {
            NavigationLink {
                ImportedFontsView()
            } label: {
                LabeledContent("管理导入字体", value: "\(ImportedFont.installed().count) 个")
            }
        }
        .listRowBackground(panelRow)
    }

    private var colorsSection: some View {
        Section {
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
        } header: {
            Text("主题与配色")
        } footer: {
            Text("自动夜间在设定时间段内切换到深色主题；自定义配色开启时以自定义背景与文字颜色为准。")
        }
        .listRowBackground(panelRow)
    }

    private var turnSection: some View {
        Section {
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
        } header: {
            Text("翻页")
        } footer: {
            Text("自动翻页在隐藏工具栏后开始，页末停止；连续滚动模式下每次前进一屏。")
        }
        .listRowBackground(panelRow)
    }

    private var hudSection: some View {
        Section {
            NavigationLink {
                ReadingHUDSettings()
                    .navigationTitle("HUD 与状态栏")
            } label: {
                Text("HUD 与状态栏")
            }
        }
        .listRowBackground(panelRow)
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
            set: { store.settings.autoTurnInterval = $0 ? 8 : nil }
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

struct ImportedFontsView: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(\.readingPanelRow) private var panelRow
    @State private var fonts: [ImportedFont] = []

    var body: some View {
        Form {
            if fonts.isEmpty {
                Section {
                    Text("暂无导入字体")
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("在「字体与段落」中从文件导入 TTF 或 OTF 字体后会显示在这里，可点击应用或左滑删除。")
                }
                .listRowBackground(panelRow)
            } else {
                Section("已导入字体") {
                    ForEach(fonts, id: \.file) { font in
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
                                if store.settings.importedFont == font {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete(perform: delete)
                }
                .listRowBackground(panelRow)
            }
        }
        .onAppear { fonts = ImportedFont.installed() }
        .scrollContentBackground(panelRow == nil ? .automatic : .hidden)
        .toolbarBackground(panelRow == nil ? .automatic : .hidden, for: .navigationBar)
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            let font = fonts[index]
            if store.settings.importedFont == font {
                store.settings.importedFont = nil
            }
            font.delete()
        }
        fonts = ImportedFont.installed()
    }
}

private extension Color {
    init(readerHex hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }

    var readerHexString: String? {
        let ui = UIColor(self)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

private struct ReadingSample: View {
    let settings: ReaderSettings
    @Environment(\.colorScheme) private var scheme

    private var font: Font {
        let size: CGFloat = settings.usePublisherStyles ? 17 : 17 * CGFloat(settings.fontSize)
        if !settings.usePublisherStyles, let custom = settings.importedFont, custom.url != nil {
            return .custom(custom.name, size: size)
        }
        switch settings.usePublisherStyles ? ReaderFont.serif : settings.font {
        case .serif: return .system(size: size, design: .serif)
        case .sansSerif: return .system(size: size)
        case .pingFang: return .custom("PingFangSC-Regular", size: size)
        case .songti: return .custom("Songti SC", size: size)
        }
    }

    private var weight: Font.Weight {
        guard !settings.usePublisherStyles else { return .regular }
        switch settings.fontWeight ?? .regular {
        case .light: return .light
        case .regular: return .regular
        case .medium: return .medium
        case .bold: return .bold
        }
    }

    private var indentPrefix: String {
        guard settings.isCJKStyleEnabled else { return "" }
        switch settings.paragraphIndent ?? .automatic {
        case .automatic, .two: return "　　"
        case .one: return "　"
        case .none: return ""
        }
    }

    var body: some View {
        let dark = settings.theme == .dark || (settings.theme == .auto && scheme == .dark)
        let paper = settings.customColorsEnabled
            ? Color(readerHex: settings.customBackgroundHex ?? "#FFFFFF")
            : (settings.theme == .sepia ? Color(red: 0.98, green: 0.95, blue: 0.88) : (dark ? Color.black : Color.white))
        let ink = settings.customColorsEnabled
            ? Color(readerHex: settings.customTextColorHex ?? "#000000")
            : (dark ? Color.white : Color.black)
        let height = settings.usePublisherStyles ? 1.5 : settings.lineHeight ?? 1.5
        let spacing = settings.usePublisherStyles ? 0 : (settings.paragraphSpacing ?? 0)
        VStack(alignment: .leading, spacing: 10) {
            Text("排版预览").font(.caption).opacity(0.6)
            Text(indentPrefix + "风从半开的窗子吹进来，书页轻轻翻过一页。远处传来一声清脆的车铃。")
                .font(font)
                .fontWeight(weight)
                .lineSpacing(CGFloat(height - 1.2) * 17)
                .multilineTextAlignment(.leading)
                .lineLimit(4)
                .padding(.top, spacing * 10)
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 20 * CGFloat(settings.pageMargins))
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(ink)
        .background(paper)
        .onAppear { settings.importedFont?.registerPreview() }
    }
}
