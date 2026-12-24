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
    @State private var calloutWidth: CGFloat = 0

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
            .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.8), value: isScrubbing)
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
            let trackHeight: CGFloat = isScrubbing ? 10 : 6
            let pointerX = Self.inset + CGFloat(displayProgress) * travel
            let allowance = max(0, proxy.frame(in: .global).minX)

            ZStack {
                Capsule()
                    .fill(.primary.opacity(0.16))
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(.primary.opacity(isScrubbing ? 0.72 : 0.50))
                            .frame(width: min(width, max(Self.inset, pointerX)))
                    }
                    .clipShape(Capsule())
                    .frame(height: trackHeight)

                if isScrubbing {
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
                    .opacity(isScrubbing ? 0 : 1)
                    .offset(x: pointerX - width / 2)

                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.72))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .offset(y: labelOffsetY)

                if isScrubbing {
                    callout(pointerX: pointerX, width: width, allowance: allowance)
                        .offset(y: isCompact ? -40 : -46)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(scrubGesture(width: width))
        }
    }

    /// 拖动气泡：第一行章节名，第二行目标位置；气泡贴边时整体内收，尖角仍指向拖动位置。
    private func callout(pointerX: CGFloat, width: CGFloat, allowance: CGFloat) -> some View {
        let half = calloutWidth / 2
        let minCenter = half - allowance
        let maxCenter = width + allowance - half
        let center = min(max(pointerX, minCenter), max(minCenter, maxCenter))
        let limit = max(0, half - 20)
        let pointerOffset = min(max(pointerX - center, -limit), limit)
        let title = previewTitle(displayProgress) ?? ""
        return VStack(spacing: 2) {
            if !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Text(previewPosition(displayProgress))
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.top, 9)
        .padding(.bottom, 9 + CalloutBubble.pointerHeight)
        .frame(maxWidth: 240)
        .adaptiveGlass(in: CalloutBubble(pointerOffset: pointerOffset), interactive: false)
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear { calloutWidth = proxy.size.width }
                    .onChange(of: proxy.size.width) { _, newValue in calloutWidth = newValue }
            }
        }
        .offset(x: center - width / 2)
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

/// 气泡外形：圆角矩形 + 底部尖角，整块作为一块液态玻璃（与工具栏按钮同一材质）。
private struct CalloutBubble: InsettableShape {
    static let pointerHeight: CGFloat = 9

    /// 尖角相对气泡中心的水平偏移。
    var pointerOffset: CGFloat
    var pointerWidth: CGFloat = 16
    var cornerRadius: CGFloat = 16
    var insetAmount: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let body = rect.insetBy(dx: insetAmount, dy: insetAmount)
        let bodyRect = CGRect(x: body.minX, y: body.minY, width: body.width,
                              height: max(0, body.height - Self.pointerHeight))
        let radius = max(0, min(cornerRadius, min(bodyRect.width / 2, bodyRect.height / 2)))
        let minTip = bodyRect.minX + radius + pointerWidth / 2
        let maxTip = bodyRect.maxX - radius - pointerWidth / 2
        let tipX = min(max(bodyRect.midX + pointerOffset, minTip), max(minTip, maxTip))
        // 单一闭合轮廓：圆角矩形与尖角连成一条路径，避免两个子路径重叠处在玻璃渲染下出现内部边缘。
        var path = Path()
        path.move(to: CGPoint(x: bodyRect.minX + radius, y: bodyRect.minY))
        path.addLine(to: CGPoint(x: bodyRect.maxX - radius, y: bodyRect.minY))
        path.addQuadCurve(to: CGPoint(x: bodyRect.maxX, y: bodyRect.minY + radius),
                          control: CGPoint(x: bodyRect.maxX, y: bodyRect.minY))
        path.addLine(to: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY - radius))
        path.addQuadCurve(to: CGPoint(x: bodyRect.maxX - radius, y: bodyRect.maxY),
                          control: CGPoint(x: bodyRect.maxX, y: bodyRect.maxY))
        path.addLine(to: CGPoint(x: tipX + pointerWidth / 2, y: bodyRect.maxY))
        path.addLine(to: CGPoint(x: tipX, y: body.maxY))
        path.addLine(to: CGPoint(x: tipX - pointerWidth / 2, y: bodyRect.maxY))
        path.addLine(to: CGPoint(x: bodyRect.minX + radius, y: bodyRect.maxY))
        path.addQuadCurve(to: CGPoint(x: bodyRect.minX, y: bodyRect.maxY - radius),
                          control: CGPoint(x: bodyRect.minX, y: bodyRect.maxY))
        path.addLine(to: CGPoint(x: bodyRect.minX, y: bodyRect.minY + radius))
        path.addQuadCurve(to: CGPoint(x: bodyRect.minX + radius, y: bodyRect.minY),
                          control: CGPoint(x: bodyRect.minX, y: bodyRect.minY))
        path.closeSubpath()
        return path
    }

    func inset(by amount: CGFloat) -> CalloutBubble {
        var copy = self
        copy.insetAmount += amount
        return copy
    }
}
