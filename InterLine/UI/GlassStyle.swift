import SwiftUI

extension View {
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
