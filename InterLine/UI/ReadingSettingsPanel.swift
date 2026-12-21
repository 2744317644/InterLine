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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    // 给快捷设置多留一行亮度滑杆的空间。展开时仍露出一部分书页，
    // 避免 iOS 26 在 .large 切成贴边实色面板，失去玻璃背后的采样内容。
    private var quickHeight: PresentationDetent { .fraction(0.60) }
    private var expandedHeight: PresentationDetent {
        if #available(iOS 26.0, *), !reduceTransparency {
            return .fraction(0.87)
        }
        return .large
    }

    func body(content: Content) -> some View {
        content
            .environment(\.readingPanel, true)
            .environment(\.readingPanelRow, reduceTransparency ? nil : Color.primary.opacity(0.07))
            .presentationBackground {
                if reduceTransparency {
                    Color(uiColor: .systemGroupedBackground)
                } else if #available(iOS 26.0, *) {
                    Color.clear.glassEffect(.regular, in: ContainerRelativeShape())
                } else {
                    Rectangle().fill(.thinMaterial)
                }
            }
            .presentationDetents(verticalSizeClass == .compact ? [.large] : [quickHeight, expandedHeight], selection: Binding(
                get: { verticalSizeClass == .compact ? .large : (expanded ? expandedHeight : quickHeight) },
                set: { if verticalSizeClass != .compact { expanded = $0 == expandedHeight } }
            ))
            .presentationDragIndicator(.visible)
    }
}

/// 卡片只叠一层低对比底色，玻璃由整个面板绘制，避免多层材质互相遮挡。
struct ReadingSettingsCard<Content: View>: View {
    @Environment(\.readingPanelRow) private var panelRow
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            content()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(panelRow ?? Color(uiColor: .secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

struct ReadingSettingsPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        ScrollView {
            VStack(spacing: 12) { content() }
                .frame(maxWidth: 600)
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
        }
        .toolbarBackground(.hidden, for: .navigationBar)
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
