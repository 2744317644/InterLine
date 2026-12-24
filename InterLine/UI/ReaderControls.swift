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
