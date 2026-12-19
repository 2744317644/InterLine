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
    func toolbarGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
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

    /// iOS 26+ 使用系统 Liquid Glass；旧版本回退为系统材质卡片样式。
    @ViewBuilder
    func adaptiveGlass<S: InsettableShape>(
        in shape: S,
        interactive: Bool = false
    ) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(glassEffectValue(interactive: interactive), in: shape)
        } else {
            self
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
