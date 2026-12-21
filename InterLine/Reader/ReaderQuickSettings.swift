import SwiftUI
import UIKit

/// 阅读器内的快捷设置：实时预览、主题色卡、字号与字体、翻页方式，以及完整排版设置的入口。
struct ReaderQuickSettings: View {
    @EnvironmentObject private var store: ReaderSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @Environment(\.readingPanelRow) private var panelRow
    @State private var useDefaults = false

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 12) {
                    preview
                    themeCard
                    textCard
                    if store.settings.usePublisherStyles {
                        note("书内原始排版已开启，字号与字体不会生效。")
                    }
                    modeCard
                    tapZoneCard
                    screenCard
                    moreLink
                    if store.supportsOverride {
                        note(store.isIndependent ? "当前只修改本书的排版。" : "当前修改会影响所有使用默认排版的书籍。")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 24)
                .frame(minHeight: proxy.size.height)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .toolbarBackground(panelRow == nil ? .automatic : .hidden, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                if store.supportsOverride { scopeMenu }
            }
        }
        .confirmationDialog("清除本书的独立排版并使用全局设置？", isPresented: $useDefaults, titleVisibility: .visible) {
            Button("使用全局设置", role: .destructive) { store.setIndependent(false) }
        }
    }

    /// 预览卡在面板变高时吸收多余空间，面板不会留出大片空白。
    private var preview: some View {
        ReadingSample(settings: store.settings, compact: true)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
    }

    private var themeCard: some View {
        DeckCard {
            ReaderThemeSwatches(selection: $store.settings.theme)
        }
    }

    private var textCard: some View {
        DeckCard {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Text("字号").font(.subheadline)
                    ReaderFontSizeControl(value: $store.settings.fontSize)
                }
                HStack(spacing: 10) {
                    Text("字体").font(.subheadline)
                    ReaderFontChips(settings: $store.settings)
                }
            }
            .disabled(store.settings.usePublisherStyles)
        }
    }

    private var modeCard: some View {
        DeckCard {
            HStack(spacing: 12) {
                Text("翻页方式").font(.subheadline)
                Picker("翻页方式", selection: $store.settings.scroll) {
                    Text("分页").tag(false)
                    Text("连续滚动").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
        }
    }

    private var tapZoneCard: some View {
        DeckCard {
            VStack(alignment: .leading, spacing: 12) {
                ReaderTapZonePickerRow(preset: $interaction.layout.preset)
                if interaction.layout.preset == .custom {
                    ReaderTapZoneGridEditor(layout: $interaction.layout)
                    Text(store.settings.scroll ? "当前为连续滚动，点击仍只切换工具栏。" : "点击对应区域执行所选操作，分页阅读时生效。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    Text("默认：左右边缘翻页，中间切换工具栏。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var screenCard: some View {
        DeckCard {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    Text("亮度").font(.subheadline)
                    ReadingBrightnessRow()
                }
                ReadingPortraitLockToggle()
                    .font(.subheadline)
            }
        }
    }

    private var moreLink: some View {
        NavigationLink {
            ReaderSettingsForm().navigationTitle("排版")
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "slider.horizontal.3")
                Text("更多排版设置")
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .background(cardColor, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private var scopeMenu: some View {
        Menu {
            Button {
                store.setIndependent(true)
            } label: {
                Label("仅对本书生效", systemImage: store.isIndependent ? "checkmark" : "book.closed")
            }
            Button {
                if store.isIndependent { useDefaults = true }
            } label: {
                Label("使用全局设置", systemImage: store.isIndependent ? "books.vertical" : "checkmark")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: store.isIndependent ? "book.closed.fill" : "books.vertical.fill")
                Text(store.isIndependent ? "仅本书" : "全局")
                Image(systemName: "chevron.down").font(.caption2.weight(.semibold))
            }
            .font(.subheadline)
        }
        .accessibilityLabel("排版作用范围")
    }

    private var cardColor: Color {
        panelRow ?? Color(uiColor: .secondarySystemGroupedBackground)
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}

private struct DeckCard<Content: View>: View {
    @Environment(\.readingPanelRow) private var panelRow
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                panelRow ?? Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 18, style: .continuous)
            )
    }
}

/// 主题色卡：用纸色与墨色直接呈现效果，系统主题用明暗对半表示跟随外观。
struct ReaderThemeSwatches: View {
    @Binding var selection: ReaderTheme

    var body: some View {
        HStack(spacing: 10) {
            ForEach(ReaderTheme.allCases) { theme in
                Button {
                    selection = theme
                } label: {
                    VStack(spacing: 6) {
                        tile(theme)
                        Text(theme.displayName)
                            .font(.caption)
                            .foregroundStyle(selection == theme ? Color.primary : Color.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(theme.displayName)
                .accessibilityAddTraits(selection == theme ? .isSelected : [])
            }
        }
    }

    private func tile(_ theme: ReaderTheme) -> some View {
        ZStack {
            if theme == .auto {
                HStack(spacing: 0) {
                    paper(.light)
                    paper(.dark)
                }
            } else {
                paper(theme)
            }
            Text("文")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(theme == .auto ? Color.white : ink(theme))
                .shadow(color: theme == .auto ? .black.opacity(0.6) : .clear, radius: 1.5)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    selection == theme ? Color.accentColor : Color.primary.opacity(0.14),
                    lineWidth: selection == theme ? 2.5 : 1
                )
        }
    }

    private func paper(_ theme: ReaderTheme) -> Color {
        switch theme {
        case .auto, .light: return .white
        case .sepia: return Color(red: 0.98, green: 0.95, blue: 0.88)
        case .dark: return Color(red: 0.11, green: 0.11, blue: 0.12)
        }
    }

    private func ink(_ theme: ReaderTheme) -> Color {
        switch theme {
        case .auto, .dark: return .white
        case .light, .sepia: return Color(red: 0.17, green: 0.17, blue: 0.17)
        }
    }
}

/// 字号：步进按钮负责微调，滑杆负责大幅调整，右侧百分比固定宽度避免抖动。
struct ReaderFontSizeControl: View {
    @Binding var value: Double
    private let range: ClosedRange<Double> = 0.6...2.4

    var body: some View {
        HStack(spacing: 8) {
            stepButton("减小字号", size: 15, delta: -0.1)
            Slider(value: $value, in: range, step: 0.1)
                .accessibilityLabel("字号")
            stepButton("增大字号", size: 21, delta: 0.1)
            Text(value.formatted(.percent.precision(.fractionLength(0))))
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 46, alignment: .trailing)
        }
    }

    private func stepButton(_ label: String, size: CGFloat, delta: Double) -> some View {
        Button {
            let stepped = ((value + delta) * 10).rounded() / 10
            value = min(range.upperBound, max(range.lowerBound, stepped))
        } label: {
            Text("A")
                .font(.system(size: size, weight: .medium))
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(0.1), in: Circle())
        }
        .buttonStyle(.plain)
        .disabled(delta < 0 ? value <= range.lowerBound : value >= range.upperBound)
        .accessibilityLabel(label)
    }
}

/// 字体胶囊：每个胶囊用对应字体渲染名称，导入字体排在最前并保持选中。
struct ReaderFontChips: View {
    @Binding var settings: ReaderSettings

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let imported = settings.importedFont {
                    chip(imported.name, font: .custom(imported.name, size: 15), isSelected: true) {}
                }
                ForEach(ReaderFont.allCases) { font in
                    chip(font.displayName, font: previewFont(font), isSelected: settings.importedFont == nil && settings.font == font) {
                        var updated = settings
                        updated.importedFont = nil
                        updated.font = font
                        settings = updated
                    }
                }
            }
            .padding(.vertical, 1)
        }
    }

    private func chip(_ title: String, font: Font, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(font)
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(
                    isSelected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.1),
                    in: Capsule()
                )
                .overlay {
                    Capsule().strokeBorder(isSelected ? Color.accentColor.opacity(0.55) : .clear, lineWidth: 1)
                }
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func previewFont(_ font: ReaderFont) -> Font {
        switch font {
        case .serif: return .system(size: 15, design: .serif)
        case .sansSerif: return .system(size: 15)
        case .pingFang: return .custom("PingFangSC-Regular", size: 15)
        case .songti: return .custom("Songti SC", size: 15)
        }
    }
}
