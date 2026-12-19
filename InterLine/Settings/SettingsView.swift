import SwiftUI

/// 设置标签页：直接内嵌阅读设置表单 + 关于信息。
struct SettingsView: View {
    var body: some View {
        NavigationStack {
            ReaderSettingsForm(showsAbout: true)
                .navigationTitle("设置")
        }
    }
}

struct AboutSection: View {
    private var version: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "\(short) (\(build))"
    }

    var body: some View {
        Section("关于") {
            LabeledContent("应用", value: "行间 · InterLine")
            LabeledContent("版本", value: version)
            LabeledContent("阅读引擎", value: "Readium Swift Toolkit")
        }
        Section {
            Text("纯本地阅读器：书籍、阅读进度与统计只保存在本机，不联网、不同步。")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}
