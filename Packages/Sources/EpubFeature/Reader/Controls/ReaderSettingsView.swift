import SwiftData
import SwiftUI
import UIKit
import InterLineCore

public struct ImportedFontsView: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(\.readingPanelRow) private var panelRow
    @Environment(\.modelContext) private var modelContext
    @State private var fonts: [ImportedFont] = []

    public var body: some View {
        Form {
            if fonts.isEmpty {
                Section {
                    Text("暂无导入字体")
                        .foregroundStyle(.secondary)
                } footer: {
                    Text("在上一页从文件导入 TTF 或 OTF 字体后会显示在这里，可点击应用或左滑删除。")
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
                                if store.settings.importedFont?.url != nil && store.settings.importedFont == font {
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
        .appSensoryFeedback(.selection, trigger: store.settings.importedFont?.file)
        .navigationTitle("导入字体")
        .onAppear { fonts = ImportedFont.installed() }
        .scrollContentBackground(panelRow == nil ? .automatic : .hidden)
        .toolbarBackground(panelRow == nil ? .automatic : .hidden, for: .navigationBar)
        .glassNavigationContainer(enabled: panelRow != nil)
    }

    private func delete(at offsets: IndexSet) {
        for index in offsets {
            let font = fonts[index]
            if store.settings.importedFont == font {
                store.settings.importedFont = nil
            }
            ImportedFont.removeReferences(to: font, in: modelContext)
            font.delete()
        }
        fonts = ImportedFont.installed()
    }

    public init() {
    }
}

extension Color {
    public init(readerHex hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        let r = Double((value >> 16) & 0xFF) / 255
        let g = Double((value >> 8) & 0xFF) / 255
        let b = Double(value & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }

    public var readerHexString: String? {
        let ui = UIColor(self)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

public struct ReadingSample: View {
    public let settings: ReaderSettings
    /// 快捷面板使用短句，字号放大时让下面的控制项仍可触及。
    public var compact = false
    public var showsHeading = true
    @Environment(\.colorScheme) private var scheme

    public var body: some View {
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

    public init(
        settings: ReaderSettings,
        compact: Bool = false,
        showsHeading: Bool = true
    ) {
        self.settings = settings
        self.compact = compact
        self.showsHeading = showsHeading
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
