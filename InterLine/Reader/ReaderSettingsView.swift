import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ReaderSettingsForm: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(\.readingPanelRow) private var panelRow
    @State private var resetKind: ReaderSettingsResetKind?
    @State private var useDefaults = false
    @State private var pickingFont = false
    @State private var fontFailed = false

    var body: some View {
        Form {
            Section {
                ReadingSample(settings: store.settings).listRowInsets(EdgeInsets())
            } header: {
                Text(store.isIndependent ? "仅本书" : "所有使用默认设置的电子书")
            }
            if store.supportsOverride { overrideSection }
            themeSection
            pageSection
            typographySection
            importedFontsSection
            colorsSection
            turnSection
            Button("恢复排版") { resetKind = .typography }
                .listRowBackground(panelRow)
            Button("恢复外观") { resetKind = .appearance }
                .listRowBackground(panelRow)
            Button("恢复全部阅读设置", role: .destructive) { resetKind = .all }
                .listRowBackground(panelRow)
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

    private var overrideSection: some View {
        Section {
            Toggle("仅对本书生效", isOn: Binding(
                get: { store.isIndependent },
                set: { if $0 { store.setIndependent(true) } else { useDefaults = true } }
            ))
        } footer: {
            Text(store.isIndependent ? "本书的外观、排版和翻页设置单独保存。" : "影响所有使用默认设置的电子书。")
        }
        .listRowBackground(panelRow)
    }

    private var themeSection: some View {
        Section {
            ReaderThemeSwatches(selection: Binding(
                get: { store.settings.theme },
                set: { store.settings.customColorsEnabled = false; store.settings.theme = $0 }
            ), overridden: store.settings.customColorsEnabled)
            HStack(spacing: 10) {
                Text("字号")
                ReaderFontSizeControl(value: $store.settings.fontSize)
            }
            .disabled(store.settings.usePublisherStyles)
            Picker("翻页方式", selection: $store.settings.scroll) {
                Text("分页").tag(false)
                Text("连续滚动").tag(true)
            }
            .pickerStyle(.segmented)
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
            Toggle("自定义行距", isOn: $store.settings.isLineHeightEnabled)
            if let height = store.settings.activeLineHeight {
                HStack {
                    Slider(value: lineHeightBinding, in: 1.2...2.2, step: 0.05)
                    Text("\(height.formatted()) 倍").monospacedDigit()
                }
            }
            ReadingOptionPicker(title: "首行缩进", selection: indentBinding)
            Toggle("自定义段落间距", isOn: $store.settings.isParagraphSpacingEnabled)
            if let spacing = store.settings.resolvedParagraphSpacing {
                HStack {
                    Slider(value: paragraphSpacingBinding, in: 0...1.5, step: 0.05)
                    Text(spacing.formatted(.number.precision(.fractionLength(2))))
                        .monospacedDigit()
                }
            }
            ReadingOptionPicker(title: "对齐方式", selection: textAlignBinding)
            ReadingOptionPicker(title: "字重", selection: fontWeightBinding)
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
            ReadingOptionPicker(title: "进度单位", selection: progressUnitBinding)
        } header: {
            Text("翻页")
        } footer: {
            Text("自动翻页在隐藏工具栏后开始，页末停止；连续滚动模式下每次前进一屏。位置编号与字号无关。本章页码按当前版式计算，横屏双栏按一屏计。滚动、重排或无法分页时显示位置或百分比。")
        }
        .listRowBackground(panelRow)
    }

    private var progressUnitBinding: Binding<ReaderProgressUnit> {
        Binding(
            get: { store.settings.resolvedProgressUnit },
            set: { store.settings.progressUnit = $0 }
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

    private var resetScopeText: String {
        if store.supportsOverride {
            return store.isIndependent ? "仅作用于本书" : "作用于全局默认设置，影响所有使用默认设置的电子书"
        }
        return "作用于全局阅读设置"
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
                        .buttonStyle(NoFlashButtonStyle())
                    }
                    .onDelete(perform: delete)
                }
                .listRowBackground(panelRow)
            }
        }
        .navigationTitle("导入字体")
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

extension Color {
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

struct ReadingSample: View {
    let settings: ReaderSettings
    /// 快捷面板使用短句，字号放大时让下面的控制项仍可触及。
    var compact = false
    var showsHeading = true
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        TimelineView(.everyMinute) { timeline in
            let dark = settings.isDarkAppearance(systemIsDark: scheme == .dark, at: timeline.date)
            let sepia = settings.resolvedTheme(systemIsDark: scheme == .dark, at: timeline.date) == .sepia
            let paper = settings.customColorsEnabled
                ? Color(readerHex: settings.customBackgroundHex ?? "#FFFFFF")
                : (dark ? Color.black : (sepia ? Color(readerHex: "#FAF2E1") : Color.white))
            let ink = settings.customColorsEnabled
                ? Color(readerHex: settings.customTextColorHex ?? "#000000")
                : (dark ? Color.white : Color(readerHex: "#292929"))
            VStack(alignment: .leading, spacing: 8) {
                if showsHeading { Text("排版预览").font(.caption).foregroundStyle(ink.opacity(0.7)) }
                SampleParagraphs(settings: settings, ink: UIColor(ink), compact: compact)
            }
            .padding(.vertical, compact ? 10 : 14)
            .padding(.horizontal, 16 * CGFloat(settings.pageMargins))
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(paper)
        }
    }
}

/// 用原生段落属性展示对齐与真实段距。原始排版受书内 CSS 影响，这里采用默认示例。
private struct SampleParagraphs: UIViewRepresentable {
    let settings: ReaderSettings
    let ink: UIColor
    let compact: Bool

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = compact ? 4 : 0
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let height = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height
        return CGSize(width: width, height: height)
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let style = settings.usePublisherStyles ? ReaderSettings(cjkEnhancement: false) : settings
        let size = CGFloat(17 * style.fontSize)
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
        paragraph.minimumLineHeight = size * CGFloat(style.activeLineHeight ?? 1.5)
        paragraph.maximumLineHeight = paragraph.minimumLineHeight
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph,
            .foregroundColor: ink,
        ]
        if let letterSpacing = style.activeLetterSpacing, letterSpacing > 0 {
            attributes[.kern] = size * CGFloat(letterSpacing)
        }
        label.attributedText = NSAttributedString(
            string: compact
                ? "风从半开的窗子吹进来。\n远处，街灯一盏盏亮起来。"
                : "风从半开的窗子吹进来，桌上的书轻轻翻过一页。\n远处传来一声车铃，街灯一盏盏亮起来。",
            attributes: attributes
        )
    }
}
