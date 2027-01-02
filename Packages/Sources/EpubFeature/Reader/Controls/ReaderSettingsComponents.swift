import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import InterLineCore

// MARK: - 顶部当前页正文实时渲染（原生 UILabel + NSParagraphStyle）

public struct CustomizePreviewParagraph: UIViewRepresentable {
    public let text: String
    public let settings: ReaderSettings
    public let ink: UIColor

    public func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakMode = .byTruncatingTail
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    public func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: fitted.height)
    }

    public func updateUIView(_ label: UILabel, context: Context) {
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

    public init(
        text: String,
        settings: ReaderSettings,
        ink: UIColor
    ) {
        self.text = text
        self.settings = settings
        self.ink = ink
    }
}

// MARK: - Apple Books 风格滑块前置图标（1:1 对齐 Apple Books）

public struct LineSpacingGlyph: View {
    public var body: some View {
        Image(systemName: "arrow.up.and.down.text.horizontal")
            .font(.system(size: 17, weight: .medium))
            .foregroundStyle(.primary)
    }

    public init() {
    }
}

public struct CharacterSpacingGlyph: View {
    public var body: some View {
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

    public init() {
    }
}

public struct ParagraphSpacingGlyph: View {
    public var body: some View {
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

    public init() {
    }
}

public struct HorizontalMarginGlyph: View {
    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .stroke(Color.primary, lineWidth: 1.5)
                .frame(width: 15, height: 19)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Color.primary.opacity(0.28))
                .frame(width: 7, height: 14)
        }
    }

    public init() {
    }
}

public struct VerticalMarginGlyph: View {
    public var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .stroke(Color.primary, lineWidth: 1.5)
                .frame(width: 15, height: 19)
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Color.primary.opacity(0.28))
                .frame(width: 11, height: 9)
        }
    }

    public init() {
    }
}

// MARK: - 统一「字体」二级选择页（内置字体 + 导入字体）

public struct ReaderFontPickerView: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @Environment(\.readingPanelRow) private var panelRow
    @Environment(\.modelContext) private var modelContext
    @State private var installedFonts: [ImportedFont] = []
    @State private var pickingFont = false
    @State private var fontFailed = false

    public var body: some View {
        Form {
            Section("内置字体") {
                ForEach(ReaderFont.allCases) { font in
                    let selected = store.settings.importedFont?.url == nil && store.settings.font == font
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
                    let selected = store.settings.importedFont?.url != nil && store.settings.importedFont == font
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
            ImportedFont.removeReferences(to: font, in: modelContext)
            font.delete()
        }
        installedFonts = ImportedFont.installed()
    }

    public init() {
    }
}
