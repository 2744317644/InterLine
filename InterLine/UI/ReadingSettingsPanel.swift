import SwiftUI

extension EnvironmentValues {
    // 仅阅读器内的面板覆盖行底色，独立的「设置」页保留系统表单样式。
    @Entry var readingPanelRow: Color? = nil
    // 面板只在阅读器内弹出，用于区分「设置」页里的同名表单。
    @Entry var readingPanel: Bool = false
}

struct ReadingSettingsPanel<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        NavigationStack {
            content()
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
        .environment(\.readingPanelRow, reduceTransparency ? nil : Color.primary.opacity(0.07))
        .environment(\.readingPanel, true)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        // 系统默认会在展开至 .large 时换成实色。两个高度共用同一层背景。
        .presentationBackground {
            if reduceTransparency {
                Color(uiColor: .systemGroupedBackground)
            } else if #available(iOS 26.0, *) {
                Color.clear.glassEffect(.regular, in: ContainerRelativeShape())
            } else {
                Rectangle().fill(.thinMaterial)
            }
        }
    }
}
