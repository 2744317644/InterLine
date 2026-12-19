import SwiftUI

/// 阅读页内的设置弹窗。
struct ReaderSettingsView: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ReaderSettingsForm()
                .navigationTitle("阅读设置")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("完成") { dismiss() }
                    }
                }
        }
        .presentationDetents([.medium, .large])
    }
}

/// 阅读设置表单，供阅读页弹窗与「设置」标签页复用。
struct ReaderSettingsForm: View {
    @EnvironmentObject private var settingsStore: ReaderSettingsStore
    var showsAbout = false

    var body: some View {
        Form {
            Section("主题") {
                Picker("主题", selection: $settingsStore.settings.theme) {
                    ForEach(ReaderTheme.allCases) { theme in
                        Text(theme.displayName).tag(theme)
                    }
                }
                .pickerStyle(.segmented)
                if settingsStore.settings.theme == .auto {
                    Text("跟随系统浅色 / 深色外观。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section("排版") {
                Toggle("原始排版", isOn: $settingsStore.settings.usePublisherStyles)
                Text("开启后使用出版商的原始 CSS，字体、字号、行距与东亚排版优化将被忽略。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Toggle("连续滚动", isOn: $settingsStore.settings.scroll)
                Text("关闭时为横向滑动分页。")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading) {
                    Text("页边距 \(settingsStore.settings.pageMargins.formatted(.number.precision(.fractionLength(1))))×")
                    Slider(
                        value: $settingsStore.settings.pageMargins,
                        in: 0.5 ... 2.5,
                        step: 0.1
                    )
                }
            }

            Section("字体") {
                VStack(alignment: .leading) {
                    Text("字号 \(Int(settingsStore.settings.fontSize * 100))%")
                    Slider(
                        value: $settingsStore.settings.fontSize,
                        in: 0.6 ... 2.4,
                        step: 0.1
                    )
                }
                .disabled(settingsStore.settings.usePublisherStyles)

                Picker("字体", selection: $settingsStore.settings.font) {
                    ForEach(ReaderFont.allCases) { font in
                        Text(font.displayName).tag(font)
                    }
                }
                .disabled(settingsStore.settings.usePublisherStyles)

                Toggle("自定义行距", isOn: customLineHeightEnabled)
                    .disabled(settingsStore.settings.usePublisherStyles)
                if settingsStore.settings.lineHeight != nil {
                    VStack(alignment: .leading) {
                        Text("行距 \(lineHeightValue.wrappedValue.formatted(.number.precision(.fractionLength(2))))×")
                        Slider(value: lineHeightValue, in: 1.2 ... 2.2, step: 0.05)
                    }
                    .disabled(settingsStore.settings.usePublisherStyles)
                }
            }

            Section("东亚排版") {
                Toggle("排版优化", isOn: $settingsStore.settings.cjkEnhancement)
                    .disabled(settingsStore.settings.usePublisherStyles)
                Text("为中文 / 日文内容注入 CJK 样式：避头尾断行、两端对齐、首行缩进两字符、着重号代替斜体、图片防溢出。英文书不受影响。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if showsAbout {
                AboutSection()
            }
        }
    }

    private var customLineHeightEnabled: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.lineHeight != nil },
            set: { settingsStore.settings.lineHeight = $0 ? 1.6 : nil }
        )
    }

    private var lineHeightValue: Binding<Double> {
        Binding(
            get: { settingsStore.settings.lineHeight ?? 1.6 },
            set: { settingsStore.settings.lineHeight = $0 }
        )
    }
}
