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
        .presentationBackground {
            ReadingPanelBackground()
        }
    }
}

extension View {
    /// 原生 popover：iPhone 紧凑宽度下也保持系统悬浮小窗（iOS 26 使用系统玻璃材质）。
    func readingSettingsPopover<Content: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        popover(isPresented: isPresented, attachmentAnchor: .rect(.bounds), arrowEdge: nil) {
            content()
                .presentationCompactAdaptation(.popover)
        }
    }
}

private struct ReadingPanelBackground: View {
    var body: some View {
        // 中性不透明底色：避免玻璃材质采样阅读内容后出现偏色。
        Color(uiColor: .systemBackground)
    }
}

/// 一级菜单行：图标、标题，可选详情/选中标记/右侧箭头。
struct ReadingMenuRow: View {
    let icon: String
    let title: String
    var detail: String? = nil
    var showsChevron = false
    var isSelected = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 24)
            Text(title)
                .font(.system(size: 17))
            Spacer(minLength: 8)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if isSelected {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 18)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        if let detail, !detail.isEmpty { return detail }
        return isSelected ? "已选择" : ""
    }
}

/// 二级设置内容卡片。
struct DeckCard<Content: View>: View {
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

/// 卡片内的文字按钮行。
struct ReadingCardButtonRow: View {
    let icon: String
    let title: String
    var detail: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 22)
                Text(title)
                    .font(.subheadline)
                Spacer(minLength: 8)
                if let detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// 设置区底部说明文字。
struct ReadingSettingsNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
    }
}
