import SwiftUI

extension CloudProvider {
    var symbolName: String {
        switch self {
        case .baidu: return "cloud.fill"
        case .aliyun: return "cloud.circle.fill"
        }
    }

    var accentColor: Color {
        switch self {
        case .baidu: return .blue
        case .aliyun: return .cyan
        }
    }

    var consoleURL: URL? {
        switch self {
        case .baidu: return URL(string: "https://pan.baidu.com/union/console/applist")
        case .aliyun: return nil
        }
    }

    var guideURL: URL {
        switch self {
        case .baidu: return URL(string: "https://pan.baidu.com/union/doc/")!
        case .aliyun: return URL(string: "https://www.yuque.com/aliyundrive/zpfszx/tyzl591kxmft4e81")!
        }
    }

    var credentialTitle: String {
        self == .baidu ? "AppKey" : "AppID"
    }

    var secretTitle: String {
        self == .baidu ? "SecretKey" : "AppSecret（可选）"
    }

    var consoleLabel: String {
        self == .baidu ? "百度网盘开放平台控制台" : "阿里云盘开放平台指南"
    }

    var guideLabel: String {
        self == .baidu ? "百度网盘开放平台文档" : "阿里云盘开放平台接入指南"
    }

    var secretFooter: String {
        switch self {
        case .baidu:
            return "在百度网盘开放平台创建「软件应用」后获取 AppKey 与 SecretKey。请填写你自己的应用凭证，行间不内置任何开发者凭证。"
        case .aliyun:
            return "在阿里云盘开放平台创建应用后获取 AppID。扫码授权使用 PKCE（S256），AppSecret 可留空；若应用要求密钥，请一并填写。行间不内置任何开发者凭证。"
        }
    }

    var setupSteps: String {
        switch self {
        case .baidu:
            return "百度网盘开放平台控制台 → 创建应用 → 获取 AppKey / SecretKey。2026 年起创建的应用默认只能访问 /apps/应用名称 目录，可把起始目录设为该路径（可在设置中修改）。未上线应用有用户数与调用频率限制。"
        case .aliyun:
            return "阿里云盘开放平台 → 创建应用并提交使用场景 → 获取 AppID（及 AppSecret）。授权时使用阿里云盘 App 扫码确认；首次登录会列出默认空间、资源库与备份盘。"
        }
    }
}

/// 凭证输入表单（作为一个 Section 直接嵌入 Form）。
struct CloudCredentialsForm: View {
    let provider: CloudProvider
    @Binding var draft: CloudCredentials
    @State private var showSecret = false

    var body: some View {
        Section {
            TextField(provider.credentialTitle, text: $draft.clientId)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            HStack(spacing: 8) {
                if showSecret {
                    TextField(provider.secretTitle, text: $draft.clientSecret)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } else {
                    SecureField(provider.secretTitle, text: $draft.clientSecret)
                }
                Button {
                    showSecret.toggle()
                } label: {
                    Image(systemName: showSecret ? "eye.slash" : "eye")
                        .foregroundStyle(.secondary)
                        .frame(width: 32, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showSecret ? "隐藏密钥" : "显示密钥")
            }
            if provider == .baidu {
                TextField("起始目录（可选，默认 /）", text: $draft.rootPath)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        } header: {
            Text("开放平台凭证")
        } footer: {
            Text(provider.secretFooter)
        }
    }
}

struct CloudProviderHelpSection: View {
    let provider: CloudProvider

    var body: some View {
        Section {
            if let consoleURL = provider.consoleURL {
                Link(destination: consoleURL) {
                    Label(provider.consoleLabel, systemImage: "safari")
                }
            }
            Link(destination: provider.guideURL) {
                Label(provider.guideLabel, systemImage: "book")
            }
        } header: {
            Text("申请与帮助")
        } footer: {
            Text(provider.setupSteps)
        }
    }
}

/// 未配置凭证时的引导表单，用于「从网盘导入」首次进入。
struct CloudSetupView: View {
    @EnvironmentObject private var cloud: CloudDriveStore
    let provider: CloudProvider
    let section: ShelfSection
    let onSavedAndLogin: () -> Void

    @State private var draft = CloudCredentials()
    @State private var notice: String?

    private var canSave: Bool { draft.isComplete(for: provider) }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("先配置\(provider.displayName)开放平台凭证", systemImage: provider.symbolName)
                        .font(.headline)
                        .foregroundStyle(provider.accentColor)
                    Text("行间不内置开发者凭证。请用你自己的开放平台应用凭证登录，授权后即可浏览并下载书籍到本机「\(section.rawValue)」。凭证与登录状态仅保存在本机钥匙串，直连官方接口，不经过任何第三方服务器。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
            }
            CloudCredentialsForm(provider: provider, draft: $draft)
            Section {
                Button {
                    saveAndLogin()
                } label: {
                    Text("保存并登录")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSave)
                if let notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("保存后可在「设置 → 网盘导入」中修改凭证、切换存储盘或退出登录。")
            }
            CloudProviderHelpSection(provider: provider)
        }
        .onAppear {
            if draft.clientId.isEmpty, let existing = cloud.credentials[provider] {
                draft = existing
            }
        }
    }

    private func saveAndLogin() {
        guard canSave else { return }
        cloud.saveCredentials(draft, for: provider)
        notice = nil
        onSavedAndLogin()
    }
}

/// 设置 → 网盘导入：两平台入口与状态。
struct CloudAccountsView: View {
    @EnvironmentObject private var cloud: CloudDriveStore

    var body: some View {
        List {
            Section {
                ForEach(CloudProvider.allCases) { provider in
                    NavigationLink {
                        CloudProviderAccountView(provider: provider)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: provider.symbolName)
                                .font(.system(size: 16, weight: .medium))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(provider.accentColor.gradient, in: RoundedRectangle(cornerRadius: 9))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(provider.displayName)
                                Text(statusText(for: provider))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            } header: {
                Text("网盘导入")
            } footer: {
                Text("从网盘导入会通过各平台官方开放接口读取目录，并下载所选书籍到本机导入，不会修改或删除网盘里的文件。凭证与登录状态仅保存在本机钥匙串。")
            }
        }
        .navigationTitle("网盘导入")
    }

    private func statusText(for provider: CloudProvider) -> String {
        if cloud.isSignedIn(provider) {
            if let name = cloud.sessions[provider]?.accountName, !name.isEmpty {
                return "\(name) · 已登录"
            }
            return "已登录"
        }
        if cloud.isConfigured(provider) { return "已配置凭证 · 未登录" }
        return "未配置"
    }
}

/// 单个平台的账号、凭证与存储盘设置。
struct CloudProviderAccountView: View {
    @EnvironmentObject private var cloud: CloudDriveStore
    let provider: CloudProvider

    @State private var draft = CloudCredentials()
    @State private var notice: String?
    @State private var showAuth = false
    @State private var confirmRemove = false
    @State private var loaded = false

    private var session: CloudSession? { cloud.sessions[provider] }
    private var signedIn: Bool { cloud.isSignedIn(provider) }

    private var statusText: String {
        if signedIn { return "已登录" }
        if cloud.isConfigured(provider) { return "已配置凭证 · 未登录" }
        return "未配置"
    }

    var body: some View {
        Form {
            Section {
                LabeledContent("状态", value: statusText)
                if let name = session?.accountName, !name.isEmpty {
                    LabeledContent("账号", value: name)
                }
                if provider == .aliyun, let options = session?.driveOptions, options.count > 1 {
                    Picker("存储盘", selection: driveBinding(options)) {
                        ForEach(options) { option in
                            Text(option.name).tag(option.driveId)
                        }
                    }
                }
                Button(signedIn ? "重新授权" : "登录并授权") {
                    cloud.saveCredentials(draft, for: provider)
                    showAuth = true
                }
                .disabled(!draft.isComplete(for: provider))
                if signedIn {
                    Button("退出登录", role: .destructive) {
                        cloud.signOut(provider)
                        notice = "已退出登录，本机保存的令牌已清除。"
                    }
                }
            } header: {
                Text("账号")
            } footer: {
                if provider == .aliyun && signedIn {
                    Text("阿里云盘会同时返回默认空间、资源库与备份盘，可在这里切换要浏览的存储盘。")
                }
            }

            CloudCredentialsForm(provider: provider, draft: $draft)

            Section {
                Button("保存凭证") {
                    saveCredentials()
                }
                .disabled(!draft.isComplete(for: provider))
                if let notice {
                    Text(notice)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("清除凭证", role: .destructive) {
                    confirmRemove = true
                }
            } footer: {
                Text("修改 AppID / AppKey 等身份信息会自动退出当前登录；只改起始目录不会退出。")
            }

            CloudProviderHelpSection(provider: provider)
        }
        .navigationTitle(provider.displayName)
        .onAppear {
            guard !loaded else { return }
            loaded = true
            if let existing = cloud.credentials[provider] {
                draft = existing
            }
        }
        .confirmationDialog("清除\(provider.displayName)凭证？", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("清除凭证与登录状态", role: .destructive) {
                cloud.removeCredentials(for: provider)
                draft = CloudCredentials()
                notice = "已清除凭证与登录状态。"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("清除后需要重新填写开放平台凭证并再次授权。")
        }
        .sheet(isPresented: $showAuth) {
            CloudAuthSheet(provider: provider)
        }
    }

    private func driveBinding(_ options: [CloudDriveOption]) -> Binding<String> {
        Binding {
            session?.driveId ?? options.first?.driveId ?? ""
        } set: { newValue in
            if let option = options.first(where: { $0.driveId == newValue }) {
                cloud.selectDrive(option, for: provider)
            }
        }
    }

    private func saveCredentials() {
        let old = cloud.credentials[provider]?.trimmed
        let trimmed = draft.trimmed
        draft = trimmed
        cloud.saveCredentials(trimmed, for: provider)
        let identityChanged = old?.clientId != trimmed.clientId || old?.clientSecret != trimmed.clientSecret
        notice = identityChanged ? "凭证已保存，请重新登录授权。" : "凭证已保存。"
    }
}
