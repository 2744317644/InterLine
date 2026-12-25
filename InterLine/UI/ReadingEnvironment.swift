import SwiftUI
import UIKit

/// 阅读期间的屏幕亮度：独立亮度生效时套用保存值并在退出、切后台或切回跟随时恢复系统原值。
struct ReadingBrightness: ViewModifier {
    @AppStorage("reading.brightness") private var stored: Double = -1
    @Environment(\.scenePhase) private var scenePhase
    @State private var previous: CGFloat?

    func body(content: Content) -> some View {
        content
            .onAppear {
                if scenePhase == .active {
                    applyForForeground()
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    applyForForeground()
                } else {
                    restoreSystemBrightness()
                }
            }
            .onChange(of: stored) { _, new in
                guard scenePhase == .active else { return }
                if new < 0 {
                    if let previous { UIScreen.main.brightness = previous }
                } else {
                    if previous == nil { previous = UIScreen.main.brightness }
                    UIScreen.main.brightness = CGFloat(min(max(new, 0.05), 1))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in
                if stored < 0, scenePhase == .active {
                    previous = UIScreen.main.brightness
                }
            }
            .onDisappear {
                restoreSystemBrightness()
            }
    }

    private func applyForForeground() {
        if previous == nil {
            previous = UIScreen.main.brightness
        }
        if stored >= 0 {
            UIScreen.main.brightness = CGFloat(min(max(stored, 0.05), 1))
        }
    }

    private func restoreSystemBrightness() {
        guard let previous else { return }
        if stored >= 0 { UIScreen.main.brightness = previous }
        self.previous = nil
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

/// 二级设置页中的屏幕亮度控制：支持「跟随系统亮度」开关与独立亮度滑杆联动。
struct ReadingBrightnessControls: View {
    var livePreview = true
    @AppStorage("reading.brightness") private var stored: Double = -1

    private var followSystemBinding: Binding<Bool> {
        Binding(
            get: { stored < 0 },
            set: { followSystem in
                if followSystem {
                    stored = -1
                } else {
                    stored = min(max(Double(UIScreen.main.brightness), 0.05), 1)
                }
            }
        )
    }

    var body: some View {
        Toggle(isOn: followSystemBinding) {
            Label("跟随系统亮度", systemImage: "sun.max")
        }
        ReadingBrightnessRow(livePreview: livePreview)
    }
}

/// 亮度滑杆：跟随系统时显示系统当前亮度，拖动后自动切换并记住独立阅读亮度。
struct ReadingBrightnessRow: View {
    var livePreview = true
    @AppStorage("reading.brightness") private var stored: Double = -1
    @State private var value: Double = 0.5
    @State private var isDragging = false

    private var hapticStep: Int { Int((value * 20).rounded()) }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sun.min.fill")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Slider(
                value: Binding(
                    get: { value },
                    set: {
                        value = $0
                        stored = $0
                        if livePreview {
                            UIScreen.main.brightness = CGFloat($0)
                        }
                    }
                ),
                in: 0.05 ... 1,
                onEditingChanged: { editing in
                    isDragging = editing
                }
            )
            .accessibilityLabel("屏幕亮度")
            .appSensoryFeedback(.selection, trigger: hapticStep) { _, _ in isDragging }
            Image(systemName: "sun.max.fill")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if !livePreview {
                Text("\(Int((value * 100).rounded()))%")
                    .font(.subheadline)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 42, alignment: .trailing)
            }
        }
        .onAppear {
            syncValue()
        }
        .onChange(of: stored) { _, new in
            if new >= 0 {
                value = min(max(new, 0.05), 1)
            } else {
                Task { @MainActor in
                    value = min(max(Double(UIScreen.main.brightness), 0.05), 1)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScreen.brightnessDidChangeNotification)) { _ in
            if stored < 0 {
                value = min(max(Double(UIScreen.main.brightness), 0.05), 1)
            }
        }
    }

    private func syncValue() {
        value = stored >= 0
            ? min(max(stored, 0.05), 1)
            : min(max(Double(UIScreen.main.brightness), 0.05), 1)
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
