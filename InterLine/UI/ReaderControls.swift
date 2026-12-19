import SwiftUI

/// 仅覆盖工具栏区域，保留正文中央的点击、翻页和缩放手势。
struct ReaderControls<Track: View>: View {
    let isVisible: Bool
    let title: String
    var subtitle: String? = nil
    let progress: String
    let maximumProgress: String
    let settingsIcon: String
    let onBack: () -> Void
    let onSettings: () -> Void
    var onContents: (() -> Void)? = nil
    @ViewBuilder let track: () -> Track

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(spacing: 0) {
            if isVisible {
                HStack(spacing: 10) {
                    control("返回", icon: "chevron.backward", action: onBack)
                    VStack(spacing: 2) {
                        if let subtitle, verticalSizeClass != .compact, !typeSize.isAccessibilitySize {
                            Text(subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                    }
                    .lineLimit(1)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .adaptiveGlass(in: Capsule())
                    .accessibilityElement(children: .combine)
                    control("阅读设置", icon: settingsIcon, action: onSettings)
                }
                .transition(transition(from: .top))
            }

            Spacer(minLength: 0)

            if isVisible {
                HStack(spacing: 10) {
                    if let onContents {
                        control("目录", icon: "list.bullet", action: onContents)
                    }
                    HStack(spacing: 12) {
                        track()
                            .tint(.primary)
                            .frame(minHeight: 44)
                            .accessibilityLabel("阅读进度")
                            .accessibilityValue(progress)
                        // 固定数字区域宽度，跨过 9% 或 99 页时滑轨不会跳动。
                        Text(maximumProgress)
                            .hidden()
                            .overlay(alignment: .trailing) { Text(progress) }
                            .font(.footnote.weight(.medium))
                            .monospacedDigit()
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .layoutPriority(1)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 2)
                    .adaptiveGlass(in: Capsule())
                }
                .transition(transition(from: .bottom))
            }
        }
        .frame(maxWidth: 620)
        .padding(.horizontal, 16)
        .padding(.vertical, verticalSizeClass == .compact ? 6 : 10)
        .animation(.easeInOut(duration: 0.2), value: isVisible)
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
        .adaptiveGlass(in: Circle(), interactive: true)
        .accessibilityLabel(Text(label))
    }
}
