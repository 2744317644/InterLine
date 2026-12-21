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

/// 阅读器设置悬浮小窗：固定尺寸、圆角卡片、底部居中，点击外部关闭。
struct ReadingFloatingWindow<Content: View>: View {
    let height: CGFloat
    let onDismiss: () -> Void
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        GeometryReader { proxy in
            let cardHeight = min(height, max(280, proxy.size.height - 24))
            let shape = RoundedRectangle(cornerRadius: 28, style: .continuous)
            ZStack(alignment: .bottom) {
                Color.black.opacity(0.22)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onDismiss)
                    .accessibilityLabel("关闭设置")
                    .accessibilityAddTraits(.isButton)
                content()
                    .environment(\.readingPanelRow, reduceTransparency ? nil : Color.primary.opacity(0.07))
                    .environment(\.readingPanel, true)
                    .frame(height: cardHeight)
                    .frame(maxWidth: 520)
                    .background(Color(uiColor: .systemBackground).opacity(reduceTransparency ? 1 : 0.97), in: shape)
                    .clipShape(shape)
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.22), radius: 28, y: 10)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 10)
            }
        }
        .accessibilityAddTraits(.isModal)
    }
}

private struct ReadingPanelBackground: View {
    var body: some View {
        // 中性不透明底色：避免玻璃材质采样阅读内容后出现偏色。
        Color(uiColor: .systemBackground)
    }
}

/// 二级设置顶栏：返回、标题、完成。
struct ReadingSecondaryHeader: View {
    let title: String
    let onBack: () -> Void
    let onDone: () -> Void

    var body: some View {
        ZStack {
            Text(title)
                .font(.headline)
            HStack {
                Button(action: onBack) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回")
                Spacer()
                Button("完成", action: onDone)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 8)
    }
}

/// 顶部胶囊分段标签（外观 / 排版 / 页面 / 手势）。
struct ReadingSegmentedTabs<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.self) { item in
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        selection = item
                    }
                } label: {
                    Text(title(item))
                        .font(.subheadline.weight(selection == item ? .semibold : .regular))
                        .foregroundStyle(selection == item ? Color.primary : Color.secondary)
                        .frame(maxWidth: .infinity)
                        .frame(height: 36)
                        .background {
                            if selection == item {
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.primary.opacity(0.12))
                                    .shadow(color: .black.opacity(0.08), radius: 3, y: 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == item ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// 一级菜单的分组圆角卡片。
struct ReadingMenuGroup<Content: View>: View {
    @Environment(\.readingPanelRow) private var panelRow
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            content()
        }
        .background(
            panelRow ?? Color.primary.opacity(0.06),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
    }
}

/// 一级菜单行：图标、标题，可选详情/勾选/右侧箭头。
struct ReadingMenuRow: View {
    let icon: String
    let title: String
    var detail: String? = nil
    var showsChevron = false
    var isMarked: Bool? = nil

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 24)
            Text(title)
                .font(.body)
            Spacer(minLength: 8)
            if let detail, !detail.isEmpty {
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let isMarked {
                Image(systemName: isMarked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(isMarked ? Color.accentColor : Color.secondary.opacity(0.55))
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 52)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityValue)
    }

    private var accessibilityValue: String {
        if let isMarked { return isMarked ? "已开启" : "未开启" }
        return detail ?? ""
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
