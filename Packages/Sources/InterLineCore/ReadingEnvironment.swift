import SwiftUI
import UIKit

/// 阅读期间的屏幕亮度：独立亮度生效时套用保存值并在退出、切后台或切回跟随时恢复系统原值。
public struct ReadingBrightness: ViewModifier {
    @Environment(AppConfigStore.self) private var config
    private var stored: Double {
        get { MainActor.assumeIsolated { config[AppConfigKeys.readingBrightness] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.readingBrightness] = newValue } }
    }
    @Environment(\.scenePhase) private var scenePhase
    @State private var previous: CGFloat?

    public func body(content: Content) -> some View {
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

    public init() {}
}

/// 阅读期间锁定竖屏；退出阅读后恢复系统方向。
public struct ReadingOrientationLock: ViewModifier {
    @Environment(AppConfigStore.self) private var config
    @State private var token = UUID()
    @State private var scene: UIWindowScene?
    private var lockPortrait: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.readingLockPortrait] }
    }

    public func body(content: Content) -> some View {
        content
            .background(WindowSceneReader { newScene in
                if scene !== newScene {
                    Task { @MainActor in
                        scene = newScene
                        apply(lockPortrait)
                    }
                }
            })
            .onAppear { apply(lockPortrait) }
            .onChange(of: lockPortrait) { _, locked in apply(locked) }
            .onDisappear { apply(false) }
    }

    private func apply(_ locked: Bool) {
        let mask: UIInterfaceOrientationMask = locked ? .portrait : .allButUpsideDown
        AppOrientation.lock = mask
        let targetScene = scene ?? UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }
        if locked {
            AppOrientation.setPortraitLock(token: token, on: targetScene)
        } else {
            AppOrientation.removePortraitLock(token: token)
        }
        guard let targetScene else { return }
        for window in targetScene.windows {
            window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        }
        let effective = AppOrientation.effectiveMask(for: targetScene)
        if effective == .portrait {
            targetScene.requestGeometryUpdate(.iOS(interfaceOrientations: .portrait))
        }
    }

    public init() {
    }
}

/// 找到 SwiftUI 视图所在的窗口场景，供方向锁按窗口互不影响地生效。
private struct WindowSceneReader: UIViewRepresentable {
    let onScene: (UIWindowScene?) -> Void

    func makeUIView(context: Context) -> WindowSceneObservingView {
        let view = WindowSceneObservingView()
        view.onScene = onScene
        return view
    }

    func updateUIView(_ uiView: WindowSceneObservingView, context: Context) {
        uiView.onScene = onScene
    }
}

private final class WindowSceneObservingView: UIView {
    var onScene: ((UIWindowScene?) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let scene = window?.windowScene
        DispatchQueue.main.async { [weak self] in
            self?.onScene?(scene)
        }
    }
}

extension View {
    public func readingBrightness() -> some View { modifier(ReadingBrightness()) }
    public func readingOrientationLock() -> some View { modifier(ReadingOrientationLock()) }
}

/// 二级设置页中的屏幕亮度控制：支持「跟随系统亮度」开关与独立亮度滑杆联动。
public struct ReadingBrightnessControls: View {
    public var livePreview = true
    @Environment(AppConfigStore.self) private var config
    private var stored: Double {
        get { MainActor.assumeIsolated { config[AppConfigKeys.readingBrightness] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.readingBrightness] = newValue } }
    }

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

    public var body: some View {
        Toggle(isOn: followSystemBinding) {
            Label("跟随系统亮度", systemImage: "sun.max")
        }
        ReadingBrightnessRow(livePreview: livePreview)
    }

    public init(
        livePreview: Bool = true
    ) {
        self.livePreview = livePreview
    }
}

/// 亮度滑杆：跟随系统时显示系统当前亮度，拖动后自动切换并记住独立阅读亮度。
public struct ReadingBrightnessRow: View {
    public var livePreview = true
    @Environment(AppConfigStore.self) private var config
    private var stored: Double {
        get { MainActor.assumeIsolated { config[AppConfigKeys.readingBrightness] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.readingBrightness] = newValue } }
    }
    @State private var value: Double = 0.5
    @State private var isDragging = false

    public var body: some View {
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
            .appSliderBoundaryHaptics(value: value, in: 0.05 ... 1, isActive: isDragging)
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

    public init(
        livePreview: Bool = true
    ) {
        self.livePreview = livePreview
    }
}

public struct ReadingPortraitLockToggle: View {
    @Environment(AppConfigStore.self) private var config
    private var lockPortrait: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.readingLockPortrait] }
    }

    public var body: some View {
        Toggle("阅读时锁定竖屏", isOn: config.binding(AppConfigKeys.readingLockPortrait))
    }

    public init() {
    }
}

public final class AppOrientation: NSObject, UIApplicationDelegate {
    /// 未关联窗口场景时的兜底方向；真实窗口按所在场景的令牌集合裁决。
    public static var lock: UIInterfaceOrientationMask = .allButUpsideDown
    private static var sceneLocks: [ObjectIdentifier: Set<UUID>] = [:]
    private static var globalTokens: Set<UUID> = []

    public static func setPortraitLock(token: UUID, on scene: UIWindowScene?) {
        if let scene {
            var tokens = sceneLocks[ObjectIdentifier(scene)] ?? []
            tokens.insert(token)
            sceneLocks[ObjectIdentifier(scene)] = tokens
        } else {
            globalTokens.insert(token)
        }
    }

    public static func removePortraitLock(token: UUID) {
        for (key, var tokens) in sceneLocks {
            tokens.remove(token)
            if tokens.isEmpty {
                sceneLocks.removeValue(forKey: key)
            } else {
                sceneLocks[key] = tokens
            }
        }
        globalTokens.remove(token)
    }

    public static func effectiveMask(for scene: UIWindowScene?) -> UIInterfaceOrientationMask {
        if let scene {
            return (sceneLocks[ObjectIdentifier(scene)]?.isEmpty ?? true) ? .allButUpsideDown : .portrait
        }
        return globalTokens.isEmpty ? .allButUpsideDown : .portrait
    }

    public override init() {
        super.init()
    }

    public func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        if let scene = window?.windowScene {
            return AppOrientation.effectiveMask(for: scene)
        }
        return AppOrientation.lock
    }
}
