import SwiftUI

public enum HUDProgressStyle: String, CaseIterable, Identifiable, Sendable {
    case combined, page, percent, chapter
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .combined: return "位置或页码 + 百分比"
        case .page: return "位置或页码"
        case .percent: return "仅百分比"
        case .chapter: return "剩余位置或页数"
        }
    }
}

public enum HUDBatteryStyle: String, CaseIterable, Identifiable, Sendable {
    case percent, icon
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .percent: return "百分比"
        case .icon: return "仅图标"
        }
    }
}

public enum ReaderStatusBarMode: String, CaseIterable, Identifiable, Sendable {
    case immersive, always, hidden
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .immersive: return "沉浸时隐藏"
        case .always: return "始终显示"
        case .hidden: return "始终隐藏"
        }
    }

    public func isHidden(chromeVisible: Bool) -> Bool {
        switch self {
        case .immersive: return !chromeVisible
        case .always: return false
        case .hidden: return true
        }
    }
}

/// 阅读界面 HUD 与状态栏设置（全局生效，不随按书排版覆盖）。
public struct ReadingHUDSettings: View {
    @Environment(\.readingPanelRow) private var panelRow
    @Environment(AppConfigStore.self) private var config
    private var showProgress: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.hudShowProgress] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.hudShowProgress] = newValue } }
    }
    private var showBattery: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.hudShowBattery] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.hudShowBattery] = newValue } }
    }
    private var showTime: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.hudShowTime] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.hudShowTime] = newValue } }
    }
    private var batteryStyle: HUDBatteryStyle {
        get { MainActor.assumeIsolated { config[AppConfigKeys.hudBatteryStyle] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.hudBatteryStyle] = newValue } }
    }
    private var progressStyle: HUDProgressStyle {
        get { MainActor.assumeIsolated { config[AppConfigKeys.hudProgressStyle] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.hudProgressStyle] = newValue } }
    }
    private var statusBarMode: ReaderStatusBarMode {
        get { MainActor.assumeIsolated { config[AppConfigKeys.readerStatusBarMode] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.readerStatusBarMode] = newValue } }
    }

    public var body: some View {
        Form {
            Section {
                Toggle("显示进度", isOn: config.binding(AppConfigKeys.hudShowProgress))
                Toggle("显示电量", isOn: config.binding(AppConfigKeys.hudShowBattery))
                Toggle("显示时间", isOn: config.binding(AppConfigKeys.hudShowTime))
            } header: {
                Text("沉浸式 HUD")
            } footer: {
                Text("隐藏工具栏后叠加在正文底部的信息；关闭全部项目后不再显示底部状态行。")
            }
            .listRowBackground(panelRow)

            Section("状态行") {
                Picker("进度显示", selection: config.binding(AppConfigKeys.hudProgressStyle)) {
                    ForEach(HUDProgressStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .disabled(!showProgress)
                .appSensoryFeedback(.selection, trigger: progressStyle)
                Picker("电量显示", selection: config.binding(AppConfigKeys.hudBatteryStyle)) {
                    ForEach(HUDBatteryStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(!showBattery)
                .appSensoryFeedback(.selection, trigger: batteryStyle)
            }
            .listRowBackground(panelRow)

            Section {
                Picker("状态栏", selection: config.binding(AppConfigKeys.readerStatusBarMode)) {
                    ForEach(ReaderStatusBarMode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .appSensoryFeedback(.selection, trigger: statusBarMode)
            } header: {
                Text("系统状态栏")
            } footer: {
                Text("电子书与漫画阅读时统一生效。")
            }
            .listRowBackground(panelRow)
        }
        .scrollContentBackground(panelRow == nil ? .automatic : .hidden)
        .toolbarBackground(panelRow == nil ? .automatic : .hidden, for: .navigationBar)
        .glassNavigationContainer(enabled: panelRow != nil)
    }

    public init() {
    }
}
