import SwiftUI

/// 相邻控件共用一次玻璃采样，间距小于按钮之间的空隙，保持各组轮廓独立。
public struct GlassToolbar<Content: View>: View {
    @ViewBuilder public let content: () -> Content

    public var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 4) { content() }
        } else {
            content()
        }
    }

    public init(
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.content = content
    }
}

extension View {
    @ViewBuilder
    public func toolbarGlass<S: InsettableShape>(in shape: S, interactive: Bool = false) -> some View {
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
    public func adaptiveGlass<S: InsettableShape>(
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
public struct ShelfPressStyle: ButtonStyle {
    public func makeBody(configuration: Configuration) -> some View {
        ShelfPressLabel(configuration: configuration)
    }

    public init() {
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
public struct NoFlashButtonStyle: ButtonStyle {
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }

    public init() {
    }
}

extension View {
    /// 书架网格与工具栏的尺寸固定，超大字号会挤压文字，因此限制在 xxxLarge 以内。
    public func shelfDynamicType() -> some View {
        dynamicTypeSize(...DynamicTypeSize.xxxLarge)
    }

    /// 书架网格内封面统一的圆角与投影，保证系列与书籍卡片并排时观感一致。
    public func shelfCoverStyle() -> some View {
        clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
    }

    /// 滚动内容区的语义卡片底色：按 iOS 26 Liquid Glass HIG，玻璃仅用于悬浮导航与控制层，内容卡片保持清晰实底。
    public func contentCard(cornerRadius: CGFloat = 20) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return background(Color(uiColor: .secondarySystemGroupedBackground), in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
    }

    /// 受全局「触觉反馈」设置开关控制的系统触觉反馈。
    public func appSensoryFeedback<T: Equatable>(
        _ feedback: SensoryFeedback,
        trigger: T
    ) -> some View {
        modifier(ConditionalHapticModifier(feedback: feedback, trigger: trigger) { _, _ in true })
    }

    /// 受全局「触觉反馈」设置开关控制的条件触发触觉反馈。
    public func appSensoryFeedback<T: Equatable>(
        _ feedback: SensoryFeedback,
        trigger: T,
        condition: @escaping (T, T) -> Bool
    ) -> some View {
        modifier(ConditionalHapticModifier(feedback: feedback, trigger: trigger, condition: condition))
    }

    /// 滑块端点触觉反馈：仅在值从区间内部到达最左端（`lowerBound`）或最右端（`upperBound`）时轻震一下，
    /// 避免在滑块拖动过程中每一格连续抖动。
    public func appSliderBoundaryHaptics<V: BinaryFloatingPoint>(
        value: V,
        in range: ClosedRange<V>,
        isActive: Bool = true,
        tolerance: V = 0.0001
    ) -> some View {
        let edge: SliderBoundaryEdge = {
            if value <= range.lowerBound + tolerance { return .min }
            if value >= range.upperBound - tolerance { return .max }
            return .middle
        }()
        return appSensoryFeedback(.impact(weight: .light), trigger: edge) { old, new in
            isActive && old != new && new != .middle
        }
    }

    /// 在半屏液态玻璃弹窗内的 `NavigationStack`（含二级推入页）中清除导航容器默认纯白底色，
    /// 让系统原生液态玻璃完整透出；开启「降低透明度」或普通全屏设置页保持系统默认实底。
    @ViewBuilder
    public func glassNavigationContainer(enabled: Bool = true) -> some View {
        if enabled {
            modifier(GlassNavigationContainerModifier())
        } else {
            self
        }
    }

    /// 可展开半屏弹窗的统一档位：
    /// iOS 26+ 在未开启「降低透明度」且非横屏紧凑高度时，将展开上限设为 `.fraction(0.88)` 而非 `.large`，
    /// 避免在半屏液态玻璃与全屏实底之间上下拖动切换时触发材质与列表行底色瞬切闪烁。
    public func adaptiveSheetDetents(
        collapsed: PresentationDetent = .medium,
        includeCompact: PresentationDetent? = nil,
        selection: Binding<PresentationDetent>? = nil
    ) -> some View {
        modifier(
            AdaptiveSheetDetentsModifier(
                collapsed: collapsed,
                includeCompact: includeCompact,
                selection: selection
            )
        )
    }
}

private enum SliderBoundaryEdge: Equatable {
    case min
    case middle
    case max
}

private struct GlassNavigationContainerModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), !reduceTransparency {
            content.containerBackground(.clear, for: .navigation)
        } else {
            content
        }
    }
}

public enum AdaptiveSheetDetent {
    public static func expanded(
        reduceTransparency: Bool,
        verticalSizeClass: UserInterfaceSizeClass?
    ) -> PresentationDetent {
        if verticalSizeClass == .compact {
            return .large
        }
        if #available(iOS 26.0, *), !reduceTransparency {
            return .fraction(0.88)
        }
        return .large
    }
}

private struct AdaptiveSheetDetentsModifier: ViewModifier {
    let collapsed: PresentationDetent
    let includeCompact: PresentationDetent?
    let selection: Binding<PresentationDetent>?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var detents: Set<PresentationDetent> {
        if verticalSizeClass == .compact {
            return [.large]
        }
        let expanded = AdaptiveSheetDetent.expanded(
            reduceTransparency: reduceTransparency,
            verticalSizeClass: verticalSizeClass
        )
        var set: Set<PresentationDetent> = [collapsed, expanded]
        if let includeCompact {
            set.insert(includeCompact)
        }
        return set
    }

    func body(content: Content) -> some View {
        if let selection {
            content.presentationDetents(detents, selection: selection)
        } else {
            content.presentationDetents(detents)
        }
    }
}

private struct ConditionalHapticModifier<T: Equatable>: ViewModifier {
    let feedback: SensoryFeedback
    let trigger: T
    let condition: (T, T) -> Bool
    @Environment(AppConfigStore.self) private var config
    private var enabled: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.appHaptics] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.appHaptics] = newValue } }
    }

    func body(content: Content) -> some View {
        content.sensoryFeedback(feedback, trigger: trigger) { old, new in
            enabled && condition(old, new)
        }
    }
}
