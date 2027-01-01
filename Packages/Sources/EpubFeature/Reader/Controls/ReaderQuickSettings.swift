import SwiftUI
import UIKit
import InterLineCore

/// 主题色卡：用纸色与墨色直接呈现效果，系统主题用明暗对半表示跟随外观。
public struct ReaderThemeSwatches: View {
    @Binding public var selection: ReaderTheme
    public var overridden = false
    public var includesAuto = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tapTick = 0

    private var themes: [ReaderTheme] {
        includesAuto ? ReaderTheme.allCases : [.light, .sepia, .dark]
    }

    public var body: some View {
        HStack(spacing: 10) {
            ForEach(themes) { theme in
                let isSelected = !overridden && selection == theme
                Button {
                    if !isSelected { tapTick += 1 }
                    selection = theme
                } label: {
                    VStack(spacing: 6) {
                        tile(theme, isSelected: isSelected)
                        Text(theme.displayName)
                            .font(.caption)
                            .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isSelected)
                    }
                }
                .buttonStyle(NoFlashButtonStyle())
                .accessibilityLabel(theme.displayName)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .appSensoryFeedback(.selection, trigger: tapTick)
    }

    private func tile(_ theme: ReaderTheme, isSelected: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return ZStack {
            if theme == .auto {
                HStack(spacing: 0) {
                    paper(.light)
                    paper(.dark)
                }
            } else {
                paper(theme)
            }
            Text("Aa")
                .font(.system(.headline, design: .serif, weight: .medium))
                .foregroundStyle(LinearGradient(
                    stops: [
                        .init(color: theme == .auto ? ink(.light) : ink(theme), location: 0.5),
                        .init(color: ink(theme), location: 0.5)
                    ],
                    startPoint: .leading, endPoint: .trailing
                ))
        }
        .frame(maxWidth: .infinity)
        .frame(height: 46)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
        }
        .overlay {
            shape
                .strokeBorder(Color.accentColor, lineWidth: 2.5)
                .opacity(isSelected ? 1 : 0)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isSelected)
        }
    }

    private func paper(_ theme: ReaderTheme) -> Color {
        switch theme {
        case .auto, .light: return .white
        case .sepia: return Color(red: 0.96, green: 0.91, blue: 0.80)
        case .dark: return Color(red: 0.16, green: 0.16, blue: 0.18)
        }
    }

    private func ink(_ theme: ReaderTheme) -> Color {
        switch theme {
        case .auto, .dark: return .white
        case .light, .sepia: return Color(red: 0.14, green: 0.14, blue: 0.14)
        }
    }

    public init(
        selection: Binding<ReaderTheme>,
        overridden: Bool = false,
        includesAuto: Bool = true
    ) {
        self._selection = selection
        self.overridden = overridden
        self.includesAuto = includesAuto
    }
}

/// 字号：步进按钮负责微调，滑杆负责大幅调整，右侧百分比固定宽度避免抖动。
public struct ReaderFontSizeControl: View {
    @Binding public var value: Double
    private let range: ClosedRange<Double> = 0.6...2.4
    @State private var stepTapTick = 0

    public var body: some View {
        HStack(spacing: 8) {
            stepButton("减小字号", size: 15, delta: -0.1)
            Slider(value: $value, in: range, step: 0.1)
                .accessibilityLabel("字号")
                .appSliderBoundaryHaptics(value: value, in: range)
            stepButton("增大字号", size: 21, delta: 0.1)
            Text(value.formatted(.percent.precision(.fractionLength(0))))
                .font(.subheadline)
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
                .frame(minWidth: 46, alignment: .trailing)
        }
        .appSensoryFeedback(.selection, trigger: stepTapTick)
    }

    private func stepButton(_ label: String, size: CGFloat, delta: Double) -> some View {
        Button {
            let stepped = ((value + delta) * 10).rounded() / 10
            let next = min(range.upperBound, max(range.lowerBound, stepped))
            if next != value {
                value = next
                stepTapTick += 1
            }
        } label: {
            Text("A")
                .font(.system(size: size, weight: .medium))
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(0.09), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(delta < 0 ? value <= range.lowerBound : value >= range.upperBound)
        .accessibilityLabel(label)
    }

    public init(
        value: Binding<Double>
    ) {
        self._value = value
    }
}

/// 字体胶囊：每个胶囊用对应字体渲染名称，导入字体排在最前并保持选中。
public struct ReaderFontChips: View {
    @Binding public var settings: ReaderSettings
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tapTick = 0

    public var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if let imported = settings.importedFont, imported.url != nil {
                    chip(imported.name, font: .custom(imported.name, size: 15), isSelected: true) {
                        imported.registerPreview()
                    }
                }
                ForEach(ReaderFont.allCases) { font in
                    let selected = settings.importedFont?.url == nil && settings.font == font
                    chip(font.displayName, font: previewFont(font), isSelected: selected) {
                        if !selected { tapTick += 1 }
                        var updated = settings
                        updated.importedFont = nil
                        updated.font = font
                        settings = updated
                    }
                }
            }
            .padding(.vertical, 1)
        }
        .appSensoryFeedback(.selection, trigger: tapTick)
    }

    private func chip(_ title: String, font: Font, isSelected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(font)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minHeight: 34)
                .background {
                    ZStack {
                        Capsule().fill(Color.primary.opacity(0.08))
                        Capsule()
                            .fill(Color.accentColor.opacity(0.14))
                            .overlay { Capsule().strokeBorder(Color.accentColor, lineWidth: 1.5) }
                            .compositingGroup()
                            .opacity(isSelected ? 1 : 0)
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isSelected)
                    }
                }
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(NoFlashButtonStyle())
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

    public init(
        settings: Binding<ReaderSettings>
    ) {
        self._settings = settings
    }
}
