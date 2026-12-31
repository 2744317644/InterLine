import SwiftUI

extension EnvironmentValues {
    // 仅阅读器内的面板覆盖行底色，独立的「设置」页保留系统表单样式。
    @Entry public var readingPanelRow: Color? = nil
}

/// 旧系统（iOS 17–25）半屏弹窗共用的材质背景；iOS 26+ 交由系统原生 `.sheet` 渲染液态玻璃以跟随系统透明度设置。
public struct ReadingSheetBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public static func rowColor(reduceTransparency: Bool) -> Color? {
        reduceTransparency ? nil : Color.primary.opacity(0.07)
    }

    public var body: some View {
        if reduceTransparency {
            Color(uiColor: .systemGroupedBackground)
        } else {
            Rectangle().fill(.thinMaterial)
        }
    }

    public init() {
    }
}
