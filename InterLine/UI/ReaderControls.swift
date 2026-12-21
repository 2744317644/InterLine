import SwiftUI
import UIKit

/// 仅覆盖工具栏区域，保留正文中央的点击、翻页和缩放手势。
struct ReaderControls<BottomBar: View>: View {
    let isVisible: Bool
    let centerText: String
    let onBack: () -> Void
    var onCenterTap: (() -> Void)? = nil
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
            if let onCenterTap {
                Button(action: onCenterTap) {
                    Text(centerText)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: .infinity, minHeight: 40)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .modifier(ReaderCapsuleBackground())
                .accessibilityLabel("章节：\(centerText)")
                .accessibilityHint("打开目录与书签")
            } else {
                Text(centerText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: 48)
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

/// 章节名胶囊背景：降低透明度时使用稳定实色底，避免在浅色封面与复杂插画上对比度不足。
private struct ReaderCapsuleBackground: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(Color(uiColor: .secondarySystemBackground), in: Capsule())
        } else {
            content.adaptiveGlass(in: Capsule())
        }
    }
}

/// 阅读器底栏渐变遮罩，电子书与漫画共用。
struct ReadingBarBackground: View {
    var body: some View {
        Rectangle()
            .fill(.regularMaterial)
            .mask(LinearGradient(colors: [.clear, .black, .black], startPoint: .top, endPoint: .bottom))
            .padding(.horizontal, -600)
            .padding(.top, -42)
            .padding(.bottom, -54)
            .allowsHitTesting(false)
    }
}

/// 阅读进度滑轨，电子书与漫画共用。
struct ReadingScrubber: View {
    let progress: Double
    let label: String
    let reversed: Bool
    let accessibilityStep: Double
    let onAdjust: ((Bool) -> Void)?
    let previewLabel: (Double) -> String
    let onSeek: (Double) -> Void
    /// 未拖动时是否常显进度文字；电子书底栏已有位置按钮，只需拖动时预览。
    let showsIdleLabel: Bool

    @GestureState private var preview: Double?

    init(
        progress: Double,
        label: String,
        reversed: Bool = false,
        accessibilityStep: Double = 0.01,
        onAdjust: ((Bool) -> Void)? = nil,
        previewLabel: @escaping (Double) -> String,
        onSeek: @escaping (Double) -> Void,
        showsIdleLabel: Bool = true
    ) {
        self.progress = progress
        self.label = label
        self.reversed = reversed
        self.accessibilityStep = accessibilityStep
        self.onAdjust = onAdjust
        self.previewLabel = previewLabel
        self.onSeek = onSeek
        self.showsIdleLabel = showsIdleLabel
    }

    private var clamped: Double { min(1, max(0, progress)) }
    private var displayProgress: Double { min(1, max(0, preview ?? clamped)) }
    private var displayLabel: String { preview.map(previewLabel) ?? label }

    var body: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width)
            ZStack {
                Capsule()
                    .fill(.primary.opacity(0.13))
                    .overlay(alignment: reversed ? .trailing : .leading) {
                        Rectangle()
                            .fill(.primary.opacity(0.55))
                            .frame(width: width * CGFloat(displayProgress))
                    }
                    .clipShape(Capsule())
                    .frame(height: preview == nil ? 8 : 12)
                if preview != nil {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 18, height: 18)
                        .offset(x: (CGFloat(reversed ? 1 - displayProgress : displayProgress) - 0.5) * (width - 18))
                }
                if preview != nil || showsIdleLabel {
                    Text(displayLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary.opacity(0.7))
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background {
                            if preview != nil { Capsule().fill(.regularMaterial) }
                        }
                        .offset(y: preview == nil ? -16 : -38)
                }
            }
            .frame(width: width, height: proxy.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .updating($preview) { gesture, value, _ in
                        value = seekValue(x: gesture.location.x, width: width)
                    }
                    .onEnded { gesture in
                        onSeek(seekValue(x: gesture.location.x, width: width))
                    }
            )
        }
        .frame(height: 52)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("阅读进度")
        .accessibilityValue(label)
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

    private func seekValue(x: CGFloat, width: CGFloat) -> Double {
        let raw = Double(min(1, max(0, x / width)))
        return reversed ? 1 - raw : raw
    }
}
