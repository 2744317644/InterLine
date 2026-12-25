import SwiftUI
import UIKit

/// 仅覆盖工具栏区域，保留正文中央的点击、翻页和缩放手势。
struct ReaderControls<BottomBar: View>: View {
    let isVisible: Bool
    let onBack: () -> Void
    var trailingLabel: String = ""
    var trailingIcon: String? = nil
    var trailingEnabled = true
    var onTrailing: () -> Void = {}
    @ViewBuilder let bottomBar: () -> BottomBar

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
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
}

/// 阅读器底栏圆形玻璃按钮，电子书与漫画共用。
struct ReadingCircleButton: View {
    let label: String
    let icon: String
    let action: () -> Void

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var diameter: CGFloat { verticalSizeClass == .compact ? 46 : 56 }

    var body: some View {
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
}

/// 与 ReadingCircleButton 同尺寸同材质的原生 Menu 按钮：iOS 26 上由系统自动执行无箭头 Liquid Glass 原地变形展开。
struct ReadingCircleMenu<Content: View>: View {
    let label: String
    let icon: String
    @ViewBuilder let content: () -> Content

    @Environment(\.verticalSizeClass) private var verticalSizeClass

    private var diameter: CGFloat { verticalSizeClass == .compact ? 46 : 56 }

    var body: some View {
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
}

/// 阅读进度滑轨：空闲时是细轨道 + 小圆点 + 下方页码；按住拖动时切成「图书」样式——
/// 轨道加粗、显示章节起点刻度与当前阅读位置标记，并在拖动位置上方弹出「章节名 + 目标位置」气泡。
struct ReadingScrubber: View {
    private enum ScrubState: Equatable {
        case inactive
        case pressing
        case scrubbing(Double?)

        var isScrubbing: Bool {
            if case .scrubbing = self { return true }
            return false
        }

        var preview: Double? {
            if case .scrubbing(let value) = self { return value }
            return nil
        }
    }

    /// 轨道两端为滑块预留的固定内缩：拖动映射与视觉位置在空闲、拖动两种状态下保持一致。
    private static let inset: CGFloat = 9

    let progress: Double
    let label: String
    let chapterStarts: [Double]
    let accessibilityStep: Double
    let previewTitle: (Double) -> String?
    let previewPosition: (Double) -> String
    let onSeek: (Double) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @GestureState private var scrubState: ScrubState = .inactive
    /// 拖动态的视觉展开：与手势状态同步，但用独立状态驱动，保证轨道加粗、刻度出现与滑块淡出都有明确动画。
    @State private var isExpanded = false

    init(
        progress: Double,
        label: String,
        chapterStarts: [Double] = [],
        accessibilityStep: Double = 0.01,
        previewTitle: @escaping (Double) -> String?,
        previewPosition: @escaping (Double) -> String,
        onSeek: @escaping (Double) -> Void
    ) {
        self.progress = progress
        self.label = label
        self.chapterStarts = chapterStarts
        self.accessibilityStep = accessibilityStep
        self.previewTitle = previewTitle
        self.previewPosition = previewPosition
        self.onSeek = onSeek
    }

    private var clamped: Double { min(1, max(0, progress)) }
    private var isScrubbing: Bool { scrubState.isScrubbing }
    private var displayProgress: Double { min(1, max(0, scrubState.preview ?? clamped)) }

    var body: some View {
        let isCompact = verticalSizeClass == .compact
        scrubberTrack(isCompact: isCompact)
            .frame(height: isCompact ? 46 : 52)
            .onChange(of: isScrubbing) { _, active in
                withAnimation(reduceMotion ? nil : .spring(response: 0.32, dampingFraction: 0.82)) {
                    isExpanded = active
                }
            }
            .appSensoryFeedback(.impact(weight: .light), trigger: isScrubbing) { _, active in active }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("阅读进度")
            .accessibilityValue(label)
            .accessibilityHint("按住后左右拖动可预览并跳转")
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
        let labelOffsetY: CGFloat = isCompact ? 15 : 17

        return GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let travel = max(1, width - Self.inset * 2)
            let trackHeight: CGFloat = isExpanded ? 10 : 6
            let pointerX = Self.inset + CGFloat(displayProgress) * travel

            ZStack {
                Capsule()
                    .fill(.primary.opacity(0.16))
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(.primary.opacity(isExpanded ? 0.72 : 0.50))
                            .frame(width: min(width, max(Self.inset, pointerX)))
                    }
                    .clipShape(Capsule())
                    .frame(height: trackHeight)

                if isExpanded {
                    ForEach(Array(chapterStarts.enumerated()), id: \.offset) { item in
                        Rectangle()
                            .fill(.white.opacity(0.85))
                            .frame(width: 1.5, height: trackHeight)
                            .offset(x: Self.inset + CGFloat(item.element) * travel - width / 2)
                    }
                    Rectangle()
                        .fill(.white)
                        .frame(width: 2, height: trackHeight)
                        .offset(x: Self.inset + CGFloat(clamped) * travel - width / 2)
                }

                Circle()
                    .fill(Color.primary.opacity(0.60))
                    .frame(width: 10, height: 10)
                    .opacity(isExpanded ? 0 : 1)
                    .offset(x: pointerX - width / 2)

                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.72))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .offset(y: labelOffsetY)

                ScrubPopover(
                    isPresented: isScrubbing,
                    anchor: CGPoint(x: pointerX, y: proxy.size.height / 2),
                    title: previewTitle(displayProgress) ?? "",
                    subtitle: previewPosition(displayProgress)
                )
                .frame(width: width, height: proxy.size.height)
                .allowsHitTesting(false)
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(scrubGesture(width: width))
        }
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        LongPressGesture(minimumDuration: 0.2, maximumDistance: 14)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($scrubState) { value, state, _ in
                switch value {
                case .first(true):
                    state = .pressing
                case .second(true, let drag):
                    state = .scrubbing(drag.map { seekValue(x: $0.location.x, width: width) })
                default:
                    state = .inactive
                }
            }
            .onEnded { value in
                if case .second(true, let drag?) = value {
                    onSeek(seekValue(x: drag.location.x, width: width))
                }
            }
    }

    private func seekValue(x: CGFloat, width: CGFloat) -> Double {
        let travel = max(1, width - Self.inset * 2)
        return Double(min(1, max(0, (x - Self.inset) / travel)))
    }
}

/// 拖动气泡：交给系统 popover 绘制（箭头、圆角、材质与阴影都由系统负责），
/// 通过更新独立 1×1 锚点视图的 frame（配合 `sourceRect = .null`）让 UIKit 原生实时跟随拖动位置。
struct ScrubPopover: UIViewControllerRepresentable {
    let isPresented: Bool
    /// 箭头尖端指向的位置（本视图坐标系，原点在左上）。
    let anchor: CGPoint
    let title: String
    let subtitle: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        let anchorView = UIView(frame: CGRect(x: anchor.x, y: anchor.y, width: 1, height: 1))
        anchorView.backgroundColor = .clear
        anchorView.isUserInteractionEnabled = false
        controller.view.addSubview(anchorView)
        context.coordinator.anchorView = anchorView
        return controller
    }

    func updateUIViewController(_ controller: UIViewController, context: Context) {
        let coordinator = context.coordinator
        let anchorRect = CGRect(x: anchor.x, y: anchor.y, width: 1, height: 1)
        UIView.performWithoutAnimation {
            coordinator.anchorView?.frame = anchorRect
        }

        guard isPresented else {
            if let presented = coordinator.presented {
                coordinator.presented = nil
                presented.dismiss(animated: true)
            }
            return
        }

        let content = ScrubPopoverContent(title: title, subtitle: subtitle)
        if let hosting = coordinator.presented {
            hosting.rootView = content
            Self.reposition(hosting)
            return
        }

        // 若上一次收起动画尚未结束，先无动画清理旧弹窗，避免 UIKit 静默丢弃本次 present。
        if let stale = controller.presentedViewController {
            stale.dismiss(animated: false)
        }

        let hosting = UIHostingController(rootView: content)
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
            popover.delegate = coordinator
        }
        coordinator.presented = hosting
        controller.present(hosting, animated: true) {
            if coordinator.presented === hosting {
                Self.reposition(hosting)
            }
        }
    }

    static func dismantleUIViewController(_ controller: UIViewController, coordinator: Coordinator) {
        coordinator.presented?.dismiss(animated: false)
        coordinator.presented = nil
    }

    private static func reposition(_ hosting: UIHostingController<ScrubPopoverContent>) {
        guard let popover = hosting.popoverPresentationController else { return }
        UIView.performWithoutAnimation {
            popover.containerView?.setNeedsLayout()
            popover.containerView?.layoutIfNeeded()
        }
    }

    final class Coordinator: NSObject, UIPopoverPresentationControllerDelegate {
        var presented: UIHostingController<ScrubPopoverContent>?
        weak var anchorView: UIView?

        /// iPhone 上也保持 popover 形态，不自适应成 sheet。
        func adaptivePresentationStyle(for controller: UIPresentationController) -> UIModalPresentationStyle { .none }

        /// 拖动期间不允许点击外部关闭，避免误触打断拖动。
        func popoverPresentationControllerShouldDismissPopover(_ popoverPresentationController: UIPopoverPresentationController) -> Bool {
            false
        }
    }
}

struct ScrubPopoverContent: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(spacing: 2) {
            if !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Text(subtitle)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: 240)
    }
}
