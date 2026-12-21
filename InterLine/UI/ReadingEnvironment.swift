import SwiftUI
import UIKit

/// 阅读期间的屏幕亮度：进入阅读时套用上次保存的值，退出后恢复系统原值。
struct ReadingBrightness: ViewModifier {
    @AppStorage("reading.brightness") private var stored: Double = -1
    @State private var previous: CGFloat?

    func body(content: Content) -> some View {
        content
            .onAppear {
                guard previous == nil else { return }
                previous = UIScreen.main.brightness
                if stored >= 0 { UIScreen.main.brightness = CGFloat(min(max(stored, 0.05), 1)) }
            }
            .onDisappear {
                guard let previous else { return }
                if stored >= 0 { UIScreen.main.brightness = previous }
                self.previous = nil
            }
    }
}

/// 阅读期间锁定竖屏；退出阅读后恢复系统方向。
struct ReadingOrientationLock: ViewModifier {
    @AppStorage("reading.lockPortrait") private var lockPortrait = false

    func body(content: Content) -> some View {
        content
            .onAppear { apply(lockPortrait) }
            .onChange(of: lockPortrait) { _, locked in apply(locked) }
            .onDisappear { apply(false) }
    }

    private func apply(_ locked: Bool) {
        let mask: UIInterfaceOrientationMask = locked ? .portrait : .allButUpsideDown
        AppOrientation.lock = mask
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene }).first else { return }
        scene.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
    }
}

extension View {
    func readingBrightness() -> some View { modifier(ReadingBrightness()) }
    func readingOrientationLock() -> some View { modifier(ReadingOrientationLock()) }
}

/// 亮度滑杆：未保存过亮度时显示系统当前亮度，拖动后开始记住阅读亮度。
struct ReadingBrightnessRow: View {
    @AppStorage("reading.brightness") private var stored: Double = -1
    @State private var value: Double = 0.5

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sun.min.fill")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(value: Binding(
                get: { value },
                set: {
                    value = $0
                    stored = $0
                    UIScreen.main.brightness = CGFloat($0)
                }
            ), in: 0.05 ... 1)
            .accessibilityLabel("屏幕亮度")
            Image(systemName: "sun.max.fill")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .onAppear {
            value = stored >= 0 ? min(max(stored, 0.05), 1) : Double(UIScreen.main.brightness)
        }
    }
}

struct ReadingPortraitLockToggle: View {
    @AppStorage("reading.lockPortrait") private var lockPortrait = false

    var body: some View {
        Toggle("阅读时锁定竖屏", isOn: $lockPortrait)
    }
}

final class AppOrientation: NSObject, UIApplicationDelegate {
    static var lock: UIInterfaceOrientationMask = .allButUpsideDown

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        AppOrientation.lock
    }
}
