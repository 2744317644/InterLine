import SwiftUI
import UIKit

/// 仅覆盖工具栏区域，保留正文中央的点击、翻页和缩放手势。
struct ReaderControls<BottomBar: View>: View {
    let isVisible: Bool
    var centerText: String? = nil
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
            if let centerText {
                Spacer(minLength: 0)
                Text(centerText)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 36)
                    .toolbarGlass(in: Capsule())
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
            }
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

/// 阅读进度滑轨，电子书与漫画共用：单点可弹出页码输入，长按后左右拖动可实时预览并跳转。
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

    let progress: Double
    let label: String
    let reversed: Bool
    let accessibilityStep: Double
    let onAdjust: ((Bool) -> Void)?
    let previewLabel: (Double) -> String
    let onSeek: (Double) -> Void
    let onTap: (() -> Void)?
    let showsIdleLabel: Bool
    let prominent: Bool
    let inlineLabel: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @GestureState private var scrubState: ScrubState = .inactive
    @State private var didActivateScrub = false

    init(
        progress: Double,
        label: String,
        reversed: Bool = false,
        accessibilityStep: Double = 0.01,
        onAdjust: ((Bool) -> Void)? = nil,
        previewLabel: @escaping (Double) -> String,
        onSeek: @escaping (Double) -> Void,
        onTap: (() -> Void)? = nil,
        showsIdleLabel: Bool = true,
        prominent: Bool = false,
        inlineLabel: Bool = false
    ) {
        self.progress = progress
        self.label = label
        self.reversed = reversed
        self.accessibilityStep = accessibilityStep
        self.onAdjust = onAdjust
        self.previewLabel = previewLabel
        self.onSeek = onSeek
        self.onTap = onTap
        self.showsIdleLabel = showsIdleLabel
        self.prominent = prominent
        self.inlineLabel = inlineLabel
    }

    private var clamped: Double { min(1, max(0, progress)) }
    private var isScrubbing: Bool { scrubState.isScrubbing }
    private var displayProgress: Double { min(1, max(0, scrubState.preview ?? clamped)) }

    var body: some View {
        let isCompact = verticalSizeClass == .compact
        let height: CGFloat = inlineLabel ? (isCompact ? 40 : 48) : (isCompact ? 46 : 52)
        Group {
            if inlineLabel {
                HStack(spacing: 8) {
                    scrubberTrack(isCompact: isCompact)
                    if showsIdleLabel {
                        Text(label)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary.opacity(0.90))
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .contentShape(Rectangle())
                            .onTapGesture { onTap?() }
                    }
                }
            } else {
                scrubberTrack(isCompact: isCompact)
            }
        }
        .frame(height: height)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.8), value: isScrubbing)
        .onChange(of: isScrubbing) { _, active in
            if active {
                didActivateScrub = true
            } else if didActivateScrub {
                DispatchQueue.main.async { didActivateScrub = false }
            }
        }
        .appSensoryFeedback(.impact(weight: .light), trigger: isScrubbing) { _, active in active }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("阅读进度")
        .accessibilityValue(label)
        .accessibilityHint(onTap != nil ? "轻点输入目标页码，上下轻扫调整进度" : "上下轻扫调整进度")
        .accessibilityAction {
            onTap?()
        }
        .accessibilityAdjustableAction { direction in
            if let onAdjust { onAdjust(direction == .increment); return }
            let step = max(0.0001, accessibilityStep)
            switch direction {
            case .increment: onSeek(min(1, clamped + step))
            case .decrement: onSeek(max(0, clamped - step))
            @unknown default: break
            }
        }
    }

    private func scrubberTrack(isCompact: Bool) -> some View {
        let showsBelowLabel = showsIdleLabel && !inlineLabel
        let trackOffsetY: CGFloat = showsBelowLabel && !isScrubbing ? (isCompact ? -5 : -6) : 0
        let labelOffsetY: CGFloat = isCompact ? 10 : 11
        let trackBgOpacity: Double = prominent ? 0.28 : 0.16
        let trackFillOpacity: Double = prominent
            ? (isScrubbing ? 0.96 : 0.86)
            : (isScrubbing ? 0.72 : 0.50)

        return GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            let thumbSize: CGFloat = isScrubbing ? 18 : 10
            let trackHeight: CGFloat = isScrubbing ? 10 : 6
            let travel = max(0, width - thumbSize)
            let visualFraction = CGFloat(reversed ? 1 - displayProgress : displayProgress)
            let thumbOffset = (visualFraction - 0.5) * travel
            let fillWidth = thumbSize / 2 + CGFloat(displayProgress) * travel

            ZStack {
                Capsule()
                    .fill(.primary.opacity(trackBgOpacity))
                    .overlay(alignment: reversed ? .trailing : .leading) {
                        Rectangle()
                            .fill(.primary.opacity(trackFillOpacity))
                            .frame(width: min(width, max(thumbSize / 2, fillWidth)))
                    }
                    .clipShape(Capsule())
                    .frame(height: trackHeight)
                    .offset(y: trackOffsetY)

                ZStack {
                    Circle()
                        .fill(prominent ? Color.primary : Color.primary.opacity(0.60))
                    Circle()
                        .fill(Color.accentColor)
                        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
                        .opacity(isScrubbing ? 1 : 0)
                }
                .frame(width: 18, height: 18)
                .scaleEffect(isScrubbing ? 1 : 10.0 / 18.0)
                .offset(x: thumbOffset, y: trackOffsetY)

                if showsBelowLabel {
                    Text(label)
                        .font(.caption.weight(prominent ? .semibold : .medium))
                        .foregroundStyle(.primary.opacity(prominent ? 0.92 : 0.72))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .offset(y: labelOffsetY)
                        .opacity(isScrubbing ? 0 : 1)
                }

                if isScrubbing {
                    Text(previewLabel(displayProgress))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .fixedSize(horizontal: true, vertical: false)
                        .frame(maxWidth: 260)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background {
                            Capsule()
                                .fill(.regularMaterial)
                                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                        }
                        .offset(y: -44)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .scale(scale: 0.92)))
                }
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(scrubGesture(width: width))
            .simultaneousGesture(
                TapGesture().onEnded {
                    guard let onTap, !didActivateScrub, !isScrubbing else { return }
                    onTap()
                }
            )
        }
    }

    private func scrubGesture(width: CGFloat) -> some Gesture {
        LongPressGesture(minimumDuration: onTap == nil ? 0 : 0.2, maximumDistance: 14)
            .sequenced(before: DragGesture(minimumDistance: 0))
            .updating($scrubState) { value, state, _ in
                switch value {
                case .first(true):
                    state = .pressing
                case .second(true, let drag):
                    let target = drag.map { seekValue(x: $0.location.x, width: width) }
                    state = .scrubbing(target)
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
        let raw = Double(min(1, max(0, x / width)))
        return reversed ? 1 - raw : raw
    }
}
