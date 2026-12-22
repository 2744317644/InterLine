import SwiftUI

extension EnvironmentValues {
    // 仅阅读器内的面板覆盖行底色，独立的「设置」页保留系统表单样式。
    @Entry var readingPanelRow: Color? = nil
    // 面板只在阅读器内弹出，用于区分「设置」页里的同名表单。
    @Entry var readingPanel: Bool = false
}

/// 阅读器所有半屏/大屏弹窗共用的材质背景：iOS 26 使用系统玻璃，低版本使用细磨砂，降低透明度时回退实色。
struct ReadingSheetBackground: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    static func rowColor(reduceTransparency: Bool) -> Color? {
        reduceTransparency ? nil : Color.primary.opacity(0.07)
    }

    var body: some View {
        if reduceTransparency {
            Color(uiColor: .systemGroupedBackground)
        } else if #available(iOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: ContainerRelativeShape())
        } else {
            Rectangle().fill(.thinMaterial)
        }
    }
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
        .environment(\.readingPanelRow, ReadingSheetBackground.rowColor(reduceTransparency: reduceTransparency))
        .environment(\.readingPanel, true)
        .modifier(PanelDetents(selection: selectedDetent))
        .presentationDragIndicator(.visible)
        .presentationBackground {
            ReadingSheetBackground()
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
            .environment(\.readingPanelRow, ReadingSheetBackground.rowColor(reduceTransparency: reduceTransparency))
            .presentationBackground {
                ReadingSheetBackground()
            }
            .presentationDetents(verticalSizeClass == .compact ? [.large] : [quickHeight, expandedHeight], selection: Binding(
                get: { verticalSizeClass == .compact ? .large : (expanded ? expandedHeight : quickHeight) },
                set: { if verticalSizeClass != .compact { expanded = $0 == expandedHeight } }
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
