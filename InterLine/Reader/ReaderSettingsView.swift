import SwiftUI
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
            if store.supportsOverride {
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
            if quick {
                NavigationLink("更多排版设置") { ReaderSettingsForm().navigationTitle("排版") }
                    .listRowBackground(panelRow)
            } else {
                Section {
                    Toggle("原始排版", isOn: $store.settings.usePublisherStyles)
                    VStack(alignment: .leading) {
                        Text("页边距 \(store.settings.pageMargins.formatted()) 倍")
                        Slider(value: $store.settings.pageMargins, in: 0.5...2.5, step: 0.1)
                    }
                    VStack(alignment: .leading) {
                        Text("上下边距 \(Int(store.settings.verticalMarginPoints.rounded())) pt")
                        Slider(value: Binding(
                            get: { store.settings.verticalMarginPoints },
                            set: { store.settings.verticalMargins = $0 }
                        ), in: 0...64, step: 2)
                    }
                } footer: {
                    Text("原始排版使用书内样式，停用自定义字体、字号、行距和东亚排版。")
                }
                .listRowBackground(panelRow)
                Section("字体与段落") {
                    if let custom = store.settings.importedFont {
                        LabeledContent("导入字体", value: custom.url == nil ? "请重新导入" : custom.name)
                        Button("切换到内置字体") { store.settings.importedFont = nil }
                    } else {
                        Picker("字体", selection: $store.settings.font) {
                            ForEach(ReaderFont.allCases) { font in Text(font.displayName).tag(font) }
                        }
                    }
                    Button("从文件导入字体（TTF / OTF）") { pickingFont = true }
                    Toggle("自定义行距", isOn: Binding(
                        get: { store.settings.lineHeight != nil },
                        set: { store.settings.lineHeight = $0 ? 1.6 : nil }
                    ))
                    if let height = store.settings.lineHeight {
                        HStack {
                            Slider(value: Binding(
                                get: { store.settings.lineHeight ?? 1.6 },
                                set: { store.settings.lineHeight = $0 }
                            ), in: 1.2...2.2, step: 0.05)
                            Text("\(height.formatted()) 倍").monospacedDigit()
                        }
                    }
                    Toggle("东亚排版优化", isOn: $store.settings.cjkEnhancement)
                }.disabled(store.settings.usePublisherStyles)
                .listRowBackground(panelRow)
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

    var body: some View {
        let dark = settings.theme == .dark || (settings.theme == .auto && scheme == .dark)
        let paper = settings.theme == .sepia ? Color(red: 0.98, green: 0.95, blue: 0.88) : (dark ? Color.black : Color.white)
        let height = settings.usePublisherStyles ? 1.5 : settings.lineHeight ?? 1.5
        VStack(alignment: .leading, spacing: 10) {
            Text("排版预览").font(.caption).opacity(0.6)
            Text((settings.isCJKStyleEnabled ? "　　" : "") + "风从半开的窗子吹进来，书页轻轻翻过一页。远处传来一声清脆的车铃。")
                .font(font).lineSpacing(CGFloat(height - 1.2) * 17)
                .lineLimit(4)
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 20 * CGFloat(settings.pageMargins))
        .frame(maxWidth: .infinity, alignment: .leading)
        .foregroundStyle(dark ? Color.white : Color.black)
        .background(paper)
        .onAppear { settings.importedFont?.registerPreview() }
    }
}
