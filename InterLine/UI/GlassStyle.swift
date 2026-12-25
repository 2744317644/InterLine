import SwiftUI

/// 相邻控件共用一次玻璃采样，间距小于按钮之间的空隙，保持各组轮廓独立。
struct GlassToolbar<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 4) { content() }
        } else {
            content()
        }
    }
}

extension View {
    @ViewBuilder
    func toolbarGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(glassEffectValue(interactive: interactive), in: shape)
        } else {
            adaptiveGlass(in: shape, interactive: interactive)
                .overlay {
                    shape.strokeBorder(
                        LinearGradient(colors: [.white.opacity(0.55), .clear, .white.opacity(0.14)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
                }
        }
    }

    /// iOS 26+ 使用系统 Liquid Glass（自动跟随系统透明度与降低透明度设置）；旧版本回退为系统材质或实底。
    @ViewBuilder
    func adaptiveGlass<S: InsettableShape>(
        in shape: S,
        interactive: Bool = false
    ) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(glassEffectValue(interactive: interactive), in: shape)
        } else {
            self.modifier(LegacyGlassModifier(shape: shape))
        }
    }
}

private struct LegacyGlassModifier<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.75))
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
                .shadow(color: .black.opacity(0.06), radius: 12, y: 4)
        }
    }
}

@available(iOS 26.0, *)
private func glassEffectValue(interactive: Bool) -> Glass {
    let base = Glass.regular
    return interactive ? base.interactive() : base
}

/// 书架卡片的按压反馈：仅保留轻缩放，避免长按触发 contextMenu 抬起预览时产生半透明闪变。
struct ShelfPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ShelfPressLabel(configuration: configuration)
    }
}

private struct ShelfPressLabel: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

/// 不附加按压半透明闪烁的按钮样式：用于带 `.contextMenu` 与多选态的书架卡片，避免点击多选时系统默认按压降透明与选中蒙版叠加闪烁。
struct NoFlashButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

extension View {
    /// 书架网格与工具栏的尺寸固定，超大字号会挤压文字，因此限制在 xxxLarge 以内。
    func shelfDynamicType() -> some View {
        dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// 书架网格内封面统一的圆角与投影，保证系列与书籍卡片并排时观感一致。
    func shelfCoverStyle() -> some View {
        clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
    }

    /// 滚动内容区的语义卡片底色：按 iOS 26 Liquid Glass HIG，玻璃仅用于悬浮导航与控制层，内容卡片保持清晰实底。
    func contentCard(cornerRadius: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
    }

    /// 受全局「触觉反馈」设置开关控制的系统触觉反馈。
    func appSensoryFeedback<T: Equatable>(
        _ feedback: SensoryFeedback,
        trigger: T
    ) -> some View {
        modifier(ConditionalHapticModifier(feedback: feedback, trigger: trigger) { _, _ in true })
    }

    /// 受全局「触觉反馈」设置开关控制的条件触发触觉反馈。
    func appSensoryFeedback<T: Equatable>(
        _ feedback: SensoryFeedback,
        trigger: T,
        condition: @escaping (T, T) -> Bool
    ) -> some View {
        modifier(ConditionalHapticModifier(feedback: feedback, trigger: trigger, condition: condition))
    }
}

private struct ConditionalHapticModifier<T: Equatable>: ViewModifier {
    let feedback: SensoryFeedback
    let trigger: T
    let condition: (T, T) -> Bool
    @AppStorage("app.haptics") private var enabled = true

    func body(content: Content) -> some View {
        content.sensoryFeedback(feedback, trigger: trigger) { old, new in
            enabled && condition(old, new)
        }
    }
}
