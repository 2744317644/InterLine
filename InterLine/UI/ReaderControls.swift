import SwiftUI

/// 仅覆盖工具栏区域，保留正文中央的点击、翻页和缩放手势。
struct ReaderControls<BottomBar: View>: View {
    let isVisible: Bool
    let centerText: String
    let onBack: () -> Void
    let trailingLabel: String
    let trailingIcon: String
    var trailingEnabled = true
    let onTrailing: () -> Void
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
            Text(centerText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, minHeight: 48)
            control(trailingLabel, icon: trailingIcon, action: onTrailing)
                .disabled(!trailingEnabled)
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

/// 漫画保留逐页滑块，支持从右向左阅读。
struct ComicProgressBar<Track: View>: View {
    let progress: String
    let maximumProgress: String
    @ViewBuilder let track: () -> Track

    var body: some View {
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
}
