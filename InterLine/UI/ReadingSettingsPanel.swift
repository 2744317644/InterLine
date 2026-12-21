import SwiftUI

extension EnvironmentValues {
    // 仅阅读器内的面板覆盖行底色，独立的「设置」页保留系统表单样式。
    @Entry var readingPanelRow: Color? = nil
    // 面板只在阅读器内弹出，用于区分「设置」页里的同名表单。
    @Entry var readingPanel: Bool = false
}

struct ReadingSettingsPanel<Content: View>: View {
    let title: String
    var selectedDetent: Binding<PresentationDetent>? = nil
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
        .modifier(PanelDetents(selection: selectedDetent))
        .presentationDragIndicator(.visible)
        .presentationBackground {
            ReadingPanelBackground()
        }
    }
}

private struct PanelDetents: ViewModifier {
    let selection: Binding<PresentationDetent>?

    func body(content: Content) -> some View {
        if let selection {
            content.presentationDetents([.medium, .large], selection: selection)
        } else {
            content.presentationDetents([.medium, .large])
        }
    }
}

/// 直接由底栏呈现，一级和二级设置共享系统导航栈、拖动手柄和面板高度。
struct ReaderSheetStyle: ViewModifier {
    @AppStorage("reading.settings.expanded") private var expanded = false
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    func body(content: Content) -> some View {
        content
            .environment(\.readingPanel, true)
            .presentationDetents([.medium, .large], selection: Binding(
                get: { expanded || verticalSizeClass == .compact ? .large : .medium },
                set: { if verticalSizeClass != .compact { expanded = $0 == .large } }
            ))
            .presentationDragIndicator(.visible)
    }
}

struct ReaderSettingsDone: ToolbarContent {
    let close: () -> Void

    var body: some ToolbarContent {
        ToolbarItem(placement: .confirmationAction) {
            Button("完成", action: close)
        }
    }
}

private struct ReadingPanelBackground: View {
    var body: some View {
        // 中性不透明底色：避免玻璃材质采样阅读内容后出现偏色。
        Color(uiColor: .systemBackground)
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
            .frame(minHeight: 44)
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
            .listRowBackground(Color.clear)
    }
}
