import SwiftUI
import UIKit

/// 系统设置图标底色风格：支持精致双色纵深渐变与类似系统 iCloud 的浅色底彩标风格。
public enum SettingsBadgeStyle {
    case filled(top: Color, bottom: Color)
    case lightSurface(tint: Color)
}

/// iOS 系统设置标准图标徽章：默认 29×29 连续圆角，带柔和纵深渐变与顶部高光描边；子页头卡可放大至 56×56。
public struct SettingsIconBadge: View {
    public let icon: String
    public let style: SettingsBadgeStyle
    public var size: CGFloat = 29

    public static let obsidianTop = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.31, alpha: 1)
            : UIColor(white: 0.19, alpha: 1)
    })

    public static let obsidianBottom = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.18, alpha: 1)
            : UIColor(white: 0.08, alpha: 1)
    })

    private static let lightBadgeSurface = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(white: 0.20, alpha: 1)
            : UIColor.white
    })

    public init(icon: String, style: SettingsBadgeStyle, size: CGFloat = 29) {
        self.icon = icon
        self.style = style
        self.size = size
    }

    public init(icon: String, color: Color, size: CGFloat = 29) {
        self.icon = icon
        self.style = .filled(top: color, bottom: color)
        self.size = size
    }

    private var cornerRadius: CGFloat {
        (size * 0.25).rounded()
    }

    private var symbolSize: CGFloat {
        (size * 0.49).rounded()
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            switch style {
            case .filled(let top, let bottom):
                shape
                    .fill(LinearGradient(colors: [top, bottom], startPoint: .top, endPoint: .bottom))
                    .overlay {
                        shape.strokeBorder(
                            LinearGradient(
                                colors: [.white.opacity(0.32), .white.opacity(0.06), .clear],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.6
                        )
                    }
                Image(systemName: icon)
                    .font(.system(size: symbolSize, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.14), radius: 1, y: 0.5)

            case .lightSurface(let tint):
                shape
                    .fill(Self.lightBadgeSurface)
                    .overlay {
                        shape.strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.6)
                    }
                Image(systemName: icon)
                    .font(.system(size: symbolSize, weight: .medium))
                    .foregroundStyle(tint.gradient)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
