import SwiftUI
import UIKit

// MARK: - 阅读常亮修饰器

/// 阅读期间按用户偏好关闭系统自动锁屏；退出阅读或切到后台时立即恢复。
struct ReadingAwake: ViewModifier {
    @Environment(AppConfigStore.self) private var config
    private var awake: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.readingAwake] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.readingAwake] = newValue } }
    }
    @Environment(\.scenePhase) private var phase

    func body(content: Content) -> some View {
        content.onChange(of: phase, initial: true) { _, new in
            UIApplication.shared.isIdleTimerDisabled = awake && new == .active
        }
        .onChange(of: awake) { _, enabled in UIApplication.shared.isIdleTimerDisabled = enabled && phase == .active }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }
}

extension View {
    public func readingAwake() -> some View { modifier(ReadingAwake()) }
}
