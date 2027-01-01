import SwiftUI
import UIKit

/// 仅覆盖工具栏区域，保留正文中央的点击、翻页和缩放手势。
public struct ReaderControls<BottomBar: View>: View {
    public let isVisible: Bool
    public let onBack: () -> Void
    public var trailingLabel: String = ""
    public var trailingIcon: String? = nil
    public var trailingEnabled = true
    public var onTrailing: () -> Void = {}
    @ViewBuilder public let bottomBar: () -> BottomBar

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    public var body: some View {
        VStack(spacing: 0) {
            if isVisible {
                GlassToolbar { topBar }
                    .transition(transition(from: .top))
            }

            Spacer(minLength: 0)

            if isVisible {
                bottomBar()
                    .transition(transition(from: .bottom))
            }
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 16)
        .padding(.vertical, verticalSizeClass == .compact ? 6 : 10)
        .animation(.easeInOut(duration: 0.2), value: isVisible)
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            control("返回", icon: "chevron.backward", action: onBack)
            Spacer(minLength: 0)
            if let trailingIcon {
                control(trailingLabel, icon: trailingIcon, action: onTrailing)
                    .disabled(!trailingEnabled)
            } else {
                Color.clear
                    .frame(width: 48, height: 48)
                    .accessibilityHidden(true)
            }
        }
    }

    private func transition(from edge: Edge) -> AnyTransition {
        reduceMotion ? .opacity : .move(edge: edge).combined(with: .opacity)
    }

    private func control(_ label: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 18, weight: .medium))
                .frame(width: 48, height: 48)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .toolbarGlass(in: Circle(), interactive: true)
        .accessibilityLabel(Text(label))
    }

    public init(
        isVisible: Bool,
        onBack: @escaping () -> Void,
        trailingLabel: String = "",
        trailingIcon: String? = nil,
        trailingEnabled: Bool = true,
        onTrailing: @escaping () -> Void = {},
        @ViewBuilder bottomBar: @escaping () -> BottomBar
    ) {
        self.isVisible = isVisible
        self.onBack = onBack
        self.trailingLabel = trailingLabel
        self.trailingIcon = trailingIcon
        self.trailingEnabled = trailingEnabled
        self.onTrailing = onTrailing
        self.bottomBar = bottomBar
    }
}

/// 阅读器底栏圆形玻璃按钮，电子书与漫画共用。
public struct ReadingCircleButton: View {
    public let label: String
    public let icon: String
    public let action: () -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var diameter: CGFloat { verticalSizeClass == .compact ? 46 : 56 }

    public var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 21, weight: .medium))
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .adaptiveGlass(in: Circle(), interactive: true)
        .accessibilityLabel(Text(label))
    }

    public init(
        label: String,
        icon: String,
        action: @escaping () -> Void
    ) {
        self.label = label
        self.icon = icon
        self.action = action
    }
}

/// 与 ReadingCircleButton 同尺寸同材质的原生 Menu 按钮：iOS 26 上由系统自动执行无箭头 Liquid Glass 原地变形展开。
public struct ReadingCircleMenu<Content: View>: View {
    public let label: String
    public let icon: String
    @ViewBuilder public let content: () -> Content

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var diameter: CGFloat { verticalSizeClass == .compact ? 46 : 56 }

    public var body: some View {
        Menu {
            content()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(.primary)
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .adaptiveGlass(in: Circle(), interactive: true)
        .accessibilityLabel(Text(label))
    }

    public init(
        label: String,
        icon: String,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.label = label
        self.icon = icon
        self.content = content
    }
}

/// 阅读进度滑轨：空闲时居中显示细轨道 + 小圆点 + 下方页码；手指放上左右滑动即立刻进入 Apple Books 样式——
/// 轨道横向拉满并明显加粗，显示章节起点刻度与原阅读位置标记，上方由系统原生 Popover 实时跟随（贴边时气泡停住、底部三角形随手指移动）。
/// CR-505：进度拖动条的纯几何判定与映射（起滑区、拖动方向拒绝、锚定映射），
/// 抽离 SwiftUI 手势状态后可在单元测试中直接验证。
public enum ReadingScrubberGeometry {
    /// 轨道两端为滑块预留的固定内缩。
    public static let inset: CGFloat = 9
    /// 起滑点距空闲轨道边界允许的容差。
    public static let startTolerance: CGFloat = 6
    /// 起滑点靠近当前滑块时直接锚定当前进度的半径。
    public static let thumbAnchorRadius: CGFloat = 28

    public static func clampedIdleInset(_ idleSideInset: CGFloat, fullWidth: CGFloat) -> CGFloat {
        min(idleSideInset, fullWidth * 0.35)
    }

    public static func allowsStart(startX: CGFloat, fullWidth: CGFloat, idleSideInset: CGFloat) -> Bool {
        let inset = clampedIdleInset(idleSideInset, fullWidth: fullWidth)
        return startX >= inset - startTolerance && startX <= fullWidth - inset + startTolerance
    }

    /// 纵向分量过大时拒绝起拖，避免纵向滚动误触进度条。
    public static func isHorizontalDrag(translationWidth: CGFloat, translationHeight: CGFloat) -> Bool {
        abs(translationWidth) >= abs(translationHeight) * 0.7
    }

    /// 触碰起滑位置映射：若落点靠近当前滑块（28pt 内）直接锚定当前进度避免展开瞬间跳动；否则按空闲轨道比例定位。
    public static func initialProgress(
        forStartX startX: CGFloat,
        fullWidth: CGFloat,
        idleInset: CGFloat,
        currentProgress: Double
    ) -> Double {
        let clamped = min(1, max(0, currentProgress))
        let clampedIdle = clampedIdleInset(idleInset, fullWidth: fullWidth)
        let idleLeft = clampedIdle + inset
        let idleRight = max(idleLeft + 1, fullWidth - clampedIdle - inset)
        let idleTravel = idleRight - idleLeft
        let thumbX = idleLeft + CGFloat(clamped) * idleTravel
        if abs(startX - thumbX) <= thumbAnchorRadius {
            return clamped
        }
        return Double(min(1, max(0, (startX - idleLeft) / idleTravel)))
    }

    /// 分段线性映射：起滑点 `startX` 精确对应 `startProgress`，轨道由窄变宽时零跳变，
    /// 同时向左滑到轨道左端精确到达 0、向右滑到轨道右端精确到达 1。
    public static func anchoredSeek(
        x: CGFloat,
        startX: CGFloat,
        startProgress: Double,
        fullWidth: CGFloat
    ) -> Double {
        let left = inset
        let right = max(left + 1, fullWidth - inset)
        let clampedX = min(right, max(left, x))
        let anchorX = min(right, max(left, startX))
        if clampedX >= anchorX {
            let span = right - anchorX
            guard span > 0.5 else { return 1 }
            return min(1, max(0, startProgress + (1 - startProgress) * Double((clampedX - anchorX) / span)))
        } else {
            let span = anchorX - left
            guard span > 0.5 else { return 0 }
            return min(1, max(0, startProgress * Double((clampedX - left) / span)))
        }
    }
}

public struct ReadingScrubber: View {
    private enum ScrubSession: Equatable {
        case inactive
        case rejected
        case active(startX: CGFloat, startProgress: Double, preview: Double)

        var isActive: Bool {
            if case .active = self { return true }
            return false
        }

        var preview: Double? {
            if case .active(_, _, let value) = self { return value }
            return nil
        }
    }

    /// 轨道两端为滑块预留的固定内缩：拖动映射与视觉位置在空闲、拖动两种状态下保持一致。
    private static let inset: CGFloat = ReadingScrubberGeometry.inset

    public let progress: Double
    public let label: String
    public let chapterStarts: [Double]
    public let accessibilityStep: Double
    public let idleSideInset: CGFloat
    public let keepExpanded: Bool
    @Binding public var isScrubbing: Bool
    public let previewTitle: (Double) -> String?
    public let previewPosition: (Double) -> String
    public let onSeek: (Double) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @GestureState private var scrubSession: ScrubSession = .inactive
    /// 拖动态的视觉展开：与手势状态同步，用独立状态驱动，保证横向展开、轨道加粗、刻度出现与滑块淡出都有明确弹簧动画。
    @State private var isExpanded = false
    /// 记录当前有效拖动的最新进度，确保在 `.onEnded` 时（`@GestureState` 已重置）准确提交跳转。
    @State private var activeDragOrigin: (startX: CGFloat, startProgress: Double)?
    @State private var latestPreview: Double?
    @State private var isGestureRejected = false

    public init(
        progress: Double,
        label: String,
        chapterStarts: [Double] = [],
        accessibilityStep: Double = 0.01,
        idleSideInset: CGFloat = 0,
        keepExpanded: Bool = false,
        isScrubbing: Binding<Bool> = .constant(false),
        previewTitle: @escaping (Double) -> String?,
        previewPosition: @escaping (Double) -> String,
        onSeek: @escaping (Double) -> Void
    ) {
        self.progress = progress
        self.label = label
        self.chapterStarts = chapterStarts
        self.accessibilityStep = accessibilityStep
        self.idleSideInset = idleSideInset
        self.keepExpanded = keepExpanded
        self._isScrubbing = isScrubbing
        self.previewTitle = previewTitle
        self.previewPosition = previewPosition
        self.onSeek = onSeek
    }

    private var clamped: Double { min(1, max(0, progress)) }
    private var isDragging: Bool { scrubSession.isActive }
    private var effectiveExpanded: Bool { isExpanded || keepExpanded }
    private var displayProgress: Double { min(1, max(0, scrubSession.preview ?? latestPreview ?? clamped)) }

    public var body: some View {
        let isCompact = verticalSizeClass == .compact
        scrubberTrack(isCompact: isCompact)
            .frame(height: isCompact ? 46 : 56)
            .onChange(of: isDragging) { _, active in
                withAnimation(reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.84)) {
                    isScrubbing = active
                    isExpanded = active
                }
                if !active {
                    activeDragOrigin = nil
                    latestPreview = nil
                }
            }
            .onChange(of: scrubSession) { _, session in
                if session == .inactive {
                    isGestureRejected = false
                }
            }
            .appSensoryFeedback(.impact(weight: .light), trigger: isDragging) { _, active in active }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("阅读进度")
            .accessibilityValue(label)
            .accessibilityHint("左右滑动可预览并跳转章节与页码")
            .accessibilityAdjustableAction { direction in
                let step = max(0.0001, accessibilityStep)
                switch direction {
                case .increment: onSeek(min(1, clamped + step))
                case .decrement: onSeek(max(0, clamped - step))
                @unknown default: break
                }
            }
    }

    private func scrubberTrack(isCompact: Bool) -> some View {
        let trackCenterY: CGFloat = isCompact ? 16 : 21
        let labelCenterY: CGFloat = isCompact ? 37 : 44

        return GeometryReader { proxy in
            let fullWidth = max(1, proxy.size.width)
            let sidePadding: CGFloat = effectiveExpanded ? 0 : min(idleSideInset, fullWidth * 0.35)
            let trackWidth = max(1, fullWidth - sidePadding * 2)
            let trackTravel = max(1, trackWidth - Self.inset * 2)
            let trackHeight: CGFloat = effectiveExpanded ? 16 : 6
            let pointerInTrack = Self.inset + CGFloat(displayProgress) * trackTravel

            // Popover 锚点始终对齐展开后的全宽轨道，避免展开动画首帧偏移；靠边时由 UIPopoverPresentationController 自动钳制气泡并移动三角形。
            let fullTravel = max(1, fullWidth - Self.inset * 2)
            let popoverAnchorX = Self.inset + CGFloat(displayProgress) * fullTravel
            let popoverAnchorY = max(2, trackCenterY - 12)

            ZStack {
                ZStack {
                    Capsule()
                        .fill(.primary.opacity(effectiveExpanded ? 0.14 : 0.16))
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(.primary.opacity(effectiveExpanded ? 0.78 : 0.52))
                                .frame(width: min(trackWidth, max(effectiveExpanded ? 0 : Self.inset, pointerInTrack)))
                        }
                        .clipShape(Capsule())
                        .frame(width: trackWidth, height: trackHeight)

                    if effectiveExpanded {
                        ForEach(Array(chapterStarts.enumerated()), id: \.offset) { item in
                            Rectangle()
                                .fill(Color(uiColor: .systemBackground).opacity(0.85))
                                .frame(width: 1.5, height: trackHeight)
                                .offset(x: Self.inset + CGFloat(item.element) * trackTravel - trackWidth / 2)
                        }
                        Rectangle()
                            .fill(Color(uiColor: .systemBackground))
                            .frame(width: 2.5, height: trackHeight)
                            .offset(x: Self.inset + CGFloat(clamped) * trackTravel - trackWidth / 2)
                    }

                    Circle()
                        .fill(Color.primary.opacity(0.62))
                        .frame(width: 10, height: 10)
                        .opacity(effectiveExpanded ? 0 : 1)
                        .offset(x: pointerInTrack - trackWidth / 2)
                }
                .position(x: fullWidth / 2, y: trackCenterY)

                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.72))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .position(x: fullWidth / 2, y: labelCenterY)

                ScrubPopover(
                    isPresented: isDragging,
                    anchor: CGPoint(x: popoverAnchorX, y: popoverAnchorY),
                    title: previewTitle(displayProgress) ?? "",
                    subtitle: previewPosition(displayProgress)
                )
                .frame(width: fullWidth, height: proxy.size.height)
                .allowsHitTesting(false)
            }
            .frame(width: fullWidth, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(scrubGesture(fullWidth: fullWidth))
        }
    }

    private func scrubGesture(fullWidth: CGFloat) -> some Gesture {
        let clampedIdleInset = ReadingScrubberGeometry.clampedIdleInset(idleSideInset, fullWidth: fullWidth)

        return DragGesture(minimumDistance: 4, coordinateSpace: .local)
            .updating($scrubSession) { value, state, _ in
                switch state {
                case .rejected:
                    return
                case .inactive:
                    let startX = value.startLocation.x
                    guard ReadingScrubberGeometry.allowsStart(startX: startX, fullWidth: fullWidth, idleSideInset: idleSideInset) else {
                        state = .rejected
                        return
                    }
                    guard ReadingScrubberGeometry.isHorizontalDrag(translationWidth: value.translation.width, translationHeight: value.translation.height) else {
                        state = .rejected
                        return
                    }
                    let startProgress = initialProgress(
                        forStartX: startX,
                        fullWidth: fullWidth,
                        idleInset: clampedIdleInset
                    )
                    let preview = anchoredSeek(
                        x: value.location.x,
                        startX: startX,
                        startProgress: startProgress,
                        fullWidth: fullWidth
                    )
                    state = .active(startX: startX, startProgress: startProgress, preview: preview)
                case .active(let startX, let startProgress, _):
                    let preview = anchoredSeek(
                        x: value.location.x,
                        startX: startX,
                        startProgress: startProgress,
                        fullWidth: fullWidth
                    )
                    state = .active(startX: startX, startProgress: startProgress, preview: preview)
                }
            }
            .onChanged { value in
                guard !isGestureRejected else { return }
                let startX = value.startLocation.x
                if let origin = activeDragOrigin {
                    latestPreview = anchoredSeek(
                        x: value.location.x,
                        startX: origin.startX,
                        startProgress: origin.startProgress,
                        fullWidth: fullWidth
                    )
                } else {
                    guard ReadingScrubberGeometry.allowsStart(startX: startX, fullWidth: fullWidth, idleSideInset: idleSideInset) else {
                        isGestureRejected = true
                        return
                    }
                    guard ReadingScrubberGeometry.isHorizontalDrag(translationWidth: value.translation.width, translationHeight: value.translation.height) else {
                        isGestureRejected = true
                        return
                    }
                    let startProgress = initialProgress(
                        forStartX: startX,
                        fullWidth: fullWidth,
                        idleInset: clampedIdleInset
                    )
                    activeDragOrigin = (startX, startProgress)
                    latestPreview = anchoredSeek(
                        x: value.location.x,
                        startX: startX,
                        startProgress: startProgress,
                        fullWidth: fullWidth
                    )
                }
            }
            .onEnded { value in
                isGestureRejected = false
                if let origin = activeDragOrigin {
                    let finalValue = anchoredSeek(
                        x: value.location.x,
                        startX: origin.startX,
                        startProgress: origin.startProgress,
                        fullWidth: fullWidth
                    )
                    activeDragOrigin = nil
                    latestPreview = nil
                    onSeek(finalValue)
                }
            }
    }

    /// 触碰起滑位置映射：若落点靠近当前滑块（28pt 内），直接锚定当前进度避免展开瞬间跳动；否则按空闲轨道比例定位。
    private func initialProgress(forStartX startX: CGFloat, fullWidth: CGFloat, idleInset: CGFloat) -> Double {
        ReadingScrubberGeometry.initialProgress(
            forStartX: startX,
            fullWidth: fullWidth,
            idleInset: idleInset,
            currentProgress: clamped
        )
    }

    /// 分段线性映射：起滑点 `startX` 精确对应 `startProgress`（轨道由窄变宽时零跳变），
    /// 同时向左滑到轨道左端精确到达 `0%`，向右滑到轨道右端精确到达 `100%`。
    private func anchoredSeek(
        x: CGFloat,
        startX: CGFloat,
        startProgress: Double,
        fullWidth: CGFloat
    ) -> Double {
        ReadingScrubberGeometry.anchoredSeek(
            x: x,
            startX: startX,
            startProgress: startProgress,
            fullWidth: fullWidth
        )
    }
}

/// 拖动气泡：交给系统 popover 绘制（箭头、圆角、材质、边缘停靠与三角形滑动全部由 UIKit 原生负责），
/// 通过更新独立 1×1 锚点视图的 frame（配合 `sourceRect = .null`）让气泡与箭头实时跟随拖动位置。
public struct ScrubPopover: UIViewControllerRepresentable {
    public let isPresented: Bool
    /// 箭头尖端指向的位置（本视图坐标系，原点在左上）。
    public let anchor: CGPoint
    public let title: String
    public let subtitle: String

    public func makeCoordinator() -> Coordinator { Coordinator() }

    public func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        let anchorView = UIView(frame: CGRect(x: anchor.x, y: anchor.y, width: 1, height: 1))
        anchorView.backgroundColor = .clear
        anchorView.isUserInteractionEnabled = false
        controller.view.addSubview(anchorView)
        context.coordinator.anchorView = anchorView
        return controller
    }

    public func updateUIViewController(_ controller: UIViewController, context: Context) {
        let coordinator = context.coordinator
        coordinator.host = controller
        let anchorRect = CGRect(x: anchor.x, y: anchor.y, width: 1, height: 1)
        UIView.performWithoutAnimation {
            coordinator.anchorView?.frame = anchorRect
        }

        guard isPresented else {
            coordinator.cancelPendingPresent()
            if let presented = coordinator.presented {
                coordinator.presented = nil
                if controller.presentedViewController === presented {
                    presented.dismiss(animated: true)
                }
            }
            return
        }

        let content = ScrubPopoverContent(title: title, subtitle: subtitle)
        let hosting: UIHostingController<ScrubPopoverContent>
        if let existing = coordinator.hosting {
            hosting = existing
            hosting.rootView = content
        } else {
            hosting = UIHostingController(rootView: content)
            // 清空 UIHostingController 默认不透明底色，让系统 UIPopoverPresentationController 原生液态玻璃与系统透明度设置完整透出。
            hosting.view.backgroundColor = .clear
            hosting.sizingOptions = .preferredContentSize
            hosting.modalPresentationStyle = .popover
            if let popover = hosting.popoverPresentationController {
                // 按 Apple 官方文档（iOS 13.2+）：sourceRect 设为 .null 时，UIKit 会持续监听 sourceView.frame 变化并同步移动气泡与箭头。
                popover.sourceView = coordinator.anchorView ?? controller.view
                popover.sourceRect = .null
                popover.backgroundColor = nil
                popover.permittedArrowDirections = [.down]
                // 与进度条左右 16pt 屏幕边距对齐：靠近边缘时气泡主体停在边距处，仅底部三角形继续随锚点左右移动。
                popover.popoverLayoutMargins = UIEdgeInsets(top: 12, left: 16, bottom: 12, right: 16)
                popover.delegate = coordinator
            }
            coordinator.hosting = hosting
        }
        if coordinator.presented === hosting, controller.presentedViewController === hosting {
            Self.reposition(hosting)
            return
        }

        // 复用同一个气泡控制器；如果上一次收起动画尚未结束，等 UIKit 空闲后再 present（被拒绝时静默重试），
        // 避免同一 runloop 里 dismiss 后立刻 present 导致整段拖动都没有气泡。
        coordinator.presented = hosting
        coordinator.schedulePresent()
    }

    public static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        coordinator.cancelPendingPresent()
        coordinator.presented?.dismiss(animated: false)
        coordinator.presented = nil
        coordinator.hosting = nil
    }

    private static func reposition(_ hosting: UIHostingController<ScrubPopoverContent>) {
        guard let popover = hosting.popoverPresentationController else { return }
        UIView.performWithoutAnimation {
            hosting.view.invalidateIntrinsicContentSize()
            popover.containerView?.setNeedsLayout()
            popover.containerView?.layoutIfNeeded()
        }
    }

    public final class Coordinator: NSObject, UIPopoverPresentationControllerDelegate {
        public var presented: UIHostingController<ScrubPopoverContent>?
        var hosting: UIHostingController<ScrubPopoverContent>?
        public weak var anchorView: UIView?
        weak var host: UIViewController?
        private var presentToken = 0

        func cancelPendingPresent() {
            presentToken += 1
        }

        func schedulePresent() {
            presentToken += 1
            let token = presentToken
            attemptPresent(token, retriesLeft: 40)
        }

        private func attemptPresent(_ token: Int, retriesLeft: Int) {
            guard token == presentToken, let host, let hosting, presented === hosting else { return }
            if host.presentedViewController === hosting {
                ScrubPopover.reposition(hosting)
                return
            }
            guard host.presentedViewController == nil else {
                // 上一段收起动画尚未完成：稍后再试，期间 token 变化（取消或重新呈现）会让旧任务自动作废。
                guard retriesLeft > 0 else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { [weak self] in
                    self?.attemptPresent(token, retriesLeft: retriesLeft - 1)
                }
                return
            }
            host.present(hosting, animated: true) { [weak self, weak hosting] in
                guard let hosting, self?.presented === hosting else { return }
                ScrubPopover.reposition(hosting)
            }
        }

        /// iPhone 上也保持 popover 形态，不自适应成 sheet。
        public func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle { .none }

        /// 拖动期间不允许点击外部关闭，避免误触打断拖动。
        public func popoverPresentationControllerShouldDismissPopover(_ popoverPresentationController: UIPopoverPresentationController) -> Bool {
            false
        }
    }

    public init(
        isPresented: Bool,
        anchor: CGPoint,
        title: String,
        subtitle: String
    ) {
        self.isPresented = isPresented
        self.anchor = anchor
        self.title = title
        self.subtitle = subtitle
    }
}

public struct ScrubPopoverContent: View {
    public let title: String
    public let subtitle: String

    public var body: some View {
        VStack(spacing: 4) {
            if !title.isEmpty {
                Text(title)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Text(subtitle)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 13)
        .frame(minWidth: 140, maxWidth: 260)
    }

    public init(
        title: String,
        subtitle: String
    ) {
        self.title = title
        self.subtitle = subtitle
    }
}
