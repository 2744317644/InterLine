import SwiftUI

enum HUDProgressStyle: String, CaseIterable, Identifiable {
    case combined, page, percent, chapter
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .combined: return "位置或页码 + 百分比"
        case .page: return "位置或页码"
        case .percent: return "仅百分比"
        case .chapter: return "剩余位置或页数"
        }
    }
}

enum HUDBatteryStyle: String, CaseIterable, Identifiable {
    case percent, icon
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .percent: return "百分比"
        case .icon: return "仅图标"
        }
    }
}

enum ReaderStatusBarMode: String, CaseIterable, Identifiable {
    case immersive, always, hidden
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .immersive: return "沉浸时隐藏"
        case .always: return "始终显示"
        case .hidden: return "始终隐藏"
        }
    }

    func isHidden(chromeVisible: Bool) -> Bool {
        switch self {
        case .immersive: return !chromeVisible
        case .always: return false
        case .hidden: return true
        }
    }
}

/// 阅读界面 HUD 与状态栏设置（全局生效，不随按书排版覆盖）。
struct ReadingHUDSettings: View {
    var showsHeader = false
    @Environment(\.readingPanelRow) private var panelRow
    @AppStorage("hud.showProgress") private var showProgress = true
    @AppStorage("hud.showBattery") private var showBattery = true
    @AppStorage("hud.showTime") private var showTime = true
    @AppStorage("hud.batteryStyle") private var batteryStyle: HUDBatteryStyle = .percent
    @AppStorage("hud.progressStyle") private var progressStyle: HUDProgressStyle = .combined
    @AppStorage("reader.statusBarMode") private var statusBarMode: ReaderStatusBarMode = .immersive

    var body: some View {
        Form {
            if showsHeader {
                SettingsHeaderCard(
                    icon: "rectangle.grid.1x2.fill",
                    color: .purple,
                    title: "HUD 与状态栏",
                    description: "自定义沉浸阅读时底部显示的进度、电量与时间信息，以及系统状态栏的显示策略。"
                )
            }

            Section {
                Toggle("显示进度", isOn: $showProgress)
                Toggle("显示电量", isOn: $showBattery)
                Toggle("显示时间", isOn: $showTime)
            } header: {
                Text("沉浸式 HUD")
            } footer: {
                Text("隐藏工具栏后叠加在正文底部的信息；关闭全部项目后不再显示底部状态行。")
            }
            .listRowBackground(panelRow)

            Section("状态行") {
                Picker("进度显示", selection: $progressStyle) {
                    ForEach(HUDProgressStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .disabled(!showProgress)
                .appSensoryFeedback(.selection, trigger: progressStyle)
                Picker("电量显示", selection: $batteryStyle) {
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
                Picker("状态栏", selection: $statusBarMode) {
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
    }
}
