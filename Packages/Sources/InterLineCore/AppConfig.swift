import SwiftUI

/// 视图层偏好读写包装器：替代 `@AppStorage`，统一走类型安全的 `AppConfigStore.shared`。
/// 读取发生在 SwiftUI 求值期间，`@Observable` 记录依赖；写入、重置或 `reloadFromDefaults()` 后自动刷新。
/// `$name` 仍然产出 `Binding<Value>`，可直接用于 `Toggle` / `Picker` 等控件。
@propertyWrapper
public struct AppConfig<Value: AppConfigStorable> {
    private let key: AppConfigKey<Value>

    public init(_ key: AppConfigKey<Value>) {
        self.key = key
    }

    public var wrappedValue: Value {
        get { MainActor.assumeIsolated { AppConfigStore.shared[key] } }
        nonmutating set { MainActor.assumeIsolated { AppConfigStore.shared[key] = newValue } }
    }

    public var projectedValue: Binding<Value> {
        Binding(
            get: { MainActor.assumeIsolated { AppConfigStore.shared[key] } },
            set: { newValue in MainActor.assumeIsolated { AppConfigStore.shared[key] = newValue } }
        )
    }
}
