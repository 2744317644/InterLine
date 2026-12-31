import SwiftUI
import InterLineCore

extension CloudProvider {
    public var symbolName: String {
        switch self {
        case .baidu: return "cloud.fill"
        case .aliyun: return "cloud.circle.fill"
        }
    }

    public var accentColor: Color {
        switch self {
        case .baidu: return .blue
        case .aliyun: return .cyan
        }
    }

    public var consoleURL: URL? {
        switch self {
        case .baidu: return URL(string: "https://pan.baidu.com/union/console/applist")
        case .aliyun: return URL(string: "https://www.alipan.com/developer/f")
        }
    }

    public var guideURL: URL {
        switch self {
        case .baidu: return URL(string: "https://pan.baidu.com/union/doc/")!
        case .aliyun: return URL(string: "https://www.yuque.com/aliyundrive/zpfszx/tyzl591kxmft4e81")!
        }
    }

    public var credentialTitle: String {
        self == .baidu ? "AppKey" : "AppID"
    }

    public var secretTitle: String {
        self == .baidu ? "SecretKey" : "AppSecret（可选）"
    }

    public var rootFieldPlaceholder: String {
        self == .baidu ? "起始目录（可选，默认 /）" : "根文件夹 ID（可选，默认 root）"
    }

    public var consoleLabel: String {
        self == .baidu ? "百度网盘开放平台控制台" : "阿里云盘开发者门户"
    }

    public var guideLabel: String {
        self == .baidu ? "百度网盘开放平台文档" : "阿里云盘开放平台接入指南"
    }

    public var secretFooter: String {
        switch self {
        case .baidu:
            return "在百度网盘开放平台创建「软件应用」后获取 AppKey 与 SecretKey。若安装包已内置应用，这里可以留空直接登录；填写后将优先使用你自己的凭证。行间不内置任何第三方应用的密钥。"
        case .aliyun:
            return "在阿里云盘开放平台创建应用后获取 AppID。扫码授权使用 PKCE（S256），AppSecret 可留空；若应用要求密钥，请一并填写。若安装包已内置应用，这里可以留空直接登录；填写后将优先使用你自己的凭证。行间不内置任何第三方应用的密钥。"
        }
    }

    public var setupSteps: String {
        switch self {
        case .baidu:
            return "百度网盘开放平台控制台 → 创建应用 → 获取 AppKey / SecretKey。2026 年起创建的应用默认只能访问 /apps/应用名称 目录，可把起始目录设为该路径（可在设置中修改）。未上线应用有用户数与调用频率限制。"
        case .aliyun:
            return "阿里云盘开发者门户 → 创建应用并提交使用场景 → 获取 AppID（及 AppSecret）。授权时使用阿里云盘 App 扫码确认；首次登录会列出默认空间、资源库与备份盘。只想展示某个文件夹时，可把根文件夹 ID 设为该文件夹链接里的 file_id。"
        }
    }
}

/// 开放平台凭证输入项（不含 Section，便于嵌入 DisclosureGroup）。
public struct CloudCredentialsFields: View {
    public let provider: CloudProvider
    @Binding public var draft: CloudCredentials
    @State private var showSecret = false

    public var body: some View {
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
        TextField(provider.rootFieldPlaceholder, text: $draft.rootPath)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
    }

    public init(
        provider: CloudProvider,
        draft: Binding<CloudCredentials>
    ) {
        self.provider = provider
        self._draft = draft
    }
}

/// 凭证输入表单（作为一个 Section 直接嵌入 Form）。
public struct CloudCredentialsForm: View {
    public let provider: CloudProvider
    @Binding public var draft: CloudCredentials

    public var body: some View {
        Section {
            CloudCredentialsFields(provider: provider, draft: $draft)
        } header: {
            Text("开放平台凭证")
        } footer: {
            Text(provider.secretFooter)
        }
    }

    public init(
        provider: CloudProvider,
        draft: Binding<CloudCredentials>
    ) {
        self.provider = provider
        self._draft = draft
    }
}

public struct CloudProviderHelpSection: View {
    public let provider: CloudProvider

    public var body: some View {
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

    public init(
        provider: CloudProvider
    ) {
        self.provider = provider
    }
}

/// 未配置凭证时的引导表单，用于「从网盘导入」首次进入。
public struct CloudSetupView: View {
    @EnvironmentObject private var cloud: CloudDriveStore
    public let provider: CloudProvider
    public let section: ShelfSection
    public let onSavedAndLogin: () -> Void

    @State private var draft = CloudCredentials()
    @State private var notice: String?

    private var canSave: Bool { draft.isComplete(for: provider) }

    public var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label("先配置\(provider.displayName)开放平台凭证", systemImage: provider.symbolName)
                        .font(.headline)
                        .foregroundStyle(provider.accentColor)
                    Text("行间不内置任何第三方应用的凭证。请用你自己在开放平台申请的应用凭证登录，授权后即可浏览并下载书籍到本机「\(section.rawValue)」。凭证与登录状态仅保存在本机钥匙串，直连官方接口，不经过任何第三方服务器。")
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

    public init(
        provider: CloudProvider,
        section: ShelfSection,
        onSavedAndLogin: @escaping () -> Void
    ) {
        self.provider = provider
        self.section = section
        self.onSavedAndLogin = onSavedAndLogin
    }
}

/// 设置 → 网盘导入：两平台入口与状态。
public struct CloudAccountsView: View {
    @EnvironmentObject private var cloud: CloudDriveStore

    public var body: some View {
        Form {
            Section {
                ForEach(CloudProvider.allCases) { provider in
                    NavigationLink {
                        CloudProviderAccountView(provider: provider)
                    } label: {
                        HStack(spacing: 12) {
                            SettingsIconBadge(icon: provider.symbolName, color: provider.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(provider.displayName)
                                Text(statusText(for: provider))
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .alignmentGuide(.listRowSeparatorLeading) { d in d[.leading] }
                        }
                    }
                }
            } header: {
                Text("网盘账号")
            } footer: {
                Text("从网盘导入只读取目录并下载所选书籍到本机，不会修改或删除网盘里的文件。凭证与登录状态仅保存在本机钥匙串；显示「内置应用」的平台无需填写凭证，直接扫码授权即可，也可改用你自己的开放平台凭证。")
            }
        }
        .navigationTitle("网盘导入")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func statusText(for provider: CloudProvider) -> String {
        if cloud.isSignedIn(provider) {
            if let name = cloud.sessions[provider]?.accountName, !name.isEmpty {
                return "\(name) · 已登录"
            }
            return "已登录"
        }
        if cloud.usesBuiltInApp(provider) { return "内置应用 · 未登录" }
        if cloud.isConfigured(provider) { return "已配置凭证 · 未登录" }
        return "未配置"
    }

    public init() {
    }
}

/// 单个平台的账号、凭证与存储盘设置。
public struct CloudProviderAccountView: View {
    @EnvironmentObject private var cloud: CloudDriveStore
    public let provider: CloudProvider

    @State private var draft = CloudCredentials()
    @State private var notice: String?
    @State private var showAuth = false
    @State private var confirmRemove = false
    @State private var loaded = false
    @State private var showCustom = false

    private var session: CloudSession? { cloud.sessions[provider] }
    private var signedIn: Bool { cloud.isSignedIn(provider) }
    private var hasBuiltIn: Bool { cloud.hasBuiltInApp(provider) }
    private var usesBuiltIn: Bool { cloud.usesBuiltInApp(provider) }
    private var hasStoredCredentials: Bool { cloud.credentials[provider]?.isComplete(for: provider) ?? false }
    private var hasStoredEntry: Bool {
        guard let stored = cloud.credentials[provider]?.trimmed else { return false }
        return !stored.clientId.isEmpty || !stored.clientSecret.isEmpty || !stored.rootPath.isEmpty
    }

    private var canSaveDraft: Bool {
        if draft.isComplete(for: provider) { return true }
        return hasBuiltIn && !draft.trimmed.rootPath.isEmpty
    }

    private var statusText: String {
        if signedIn { return "已登录" }
        if usesBuiltIn { return "内置应用 · 未登录" }
        if cloud.isConfigured(provider) { return "已配置凭证 · 未登录" }
        return "未配置"
    }

    private var appText: String {
        if usesBuiltIn { return "内置应用（免配置）" }
        if hasStoredCredentials { return "自定义凭证" }
        return "未配置"
    }

    private var canAuthenticate: Bool {
        draft.isComplete(for: provider) || cloud.isConfigured(provider)
    }

    public var body: some View {
        Form {
            Section {
                LabeledContent("状态", value: statusText)
                LabeledContent("应用", value: appText)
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
                    startAuth()
                }
                .disabled(!canAuthenticate)
                if signedIn {
                    Button("退出登录", role: .destructive) {
                        cloud.signOut(provider)
                        notice = "已退出登录，本机保存的令牌已清除。"
                    }
                }
            } header: {
                Text("账号")
            } footer: {
                if usesBuiltIn {
                    Text("当前使用安装包内置的应用，无需填写开放平台凭证。点击「登录并授权」后按提示扫码或输入用户码即可。")
                } else if provider == .aliyun && signedIn {
                    Text("阿里云盘会同时返回默认空间、资源库与备份盘，可在这里切换要浏览的存储盘。")
                }
            }

            if hasBuiltIn {
                Section {
                    DisclosureGroup(isExpanded: $showCustom) {
                        CloudCredentialsFields(provider: provider, draft: $draft)
                        Button("保存凭证") {
                            saveCredentials()
                        }
                        .disabled(!canSaveDraft)
                        if hasStoredEntry {
                            Button("清除自定义凭证", role: .destructive) {
                                confirmRemove = true
                            }
                        }
                        if let notice {
                            Text(notice)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } label: {
                        Label("使用自己的应用凭证", systemImage: "key.fill")
                    }
                } header: {
                    Text("应用凭证")
                } footer: {
                    Text(hasStoredCredentials
                         ? "当前优先使用你填写并保存的凭证；修改 AppID / AppKey 等身份信息会退出当前登录。只改起始目录不会退出。清除后恢复使用内置应用。"
                         : (hasStoredEntry
                            ? "当前使用内置应用，并沿用你设置的起始目录 / 根文件夹 ID。展开填写完整凭证后将优先使用你自己的应用。"
                            : "通常无需填写。若你在开放平台申请了自己的应用，可展开填写，填写后将优先于内置应用使用；也可以只填写起始目录 / 根文件夹 ID 来限定浏览范围。"))
                }
            } else {
                CloudCredentialsForm(provider: provider, draft: $draft)

                Section {
                    Button("保存凭证") {
                        saveCredentials()
                    }
                    .disabled(!canSaveDraft)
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
            if hasStoredEntry { showCustom = true }
        }
        .confirmationDialog(confirmTitle, isPresented: $confirmRemove, titleVisibility: .visible) {
            Button(hasBuiltIn ? "清除自定义凭证并退出登录" : "清除凭证与登录状态", role: .destructive) {
                cloud.removeCredentials(for: provider)
                draft = CloudCredentials()
                showCustom = false
                notice = hasBuiltIn ? "已清除自定义凭证，恢复使用内置应用。" : "已清除凭证与登录状态。"
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(confirmMessage)
        }
        .sheet(isPresented: $showAuth) {
            CloudAuthSheet(provider: provider)
        }
    }

    private var confirmTitle: String {
        hasBuiltIn ? "清除自定义凭证？" : "清除\(provider.displayName)凭证？"
    }

    private var confirmMessage: String {
        if hasBuiltIn {
            return "清除后将恢复使用内置应用（免配置），当前登录状态也会退出。"
        }
        return "清除后需要重新填写开放平台凭证并再次授权。"
    }

    private func startAuth() {
        if draft.isComplete(for: provider) {
            cloud.saveCredentials(draft, for: provider)
        }
        notice = nil
        showAuth = true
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
        let old = cloud.configuredCredentials(for: provider)
        let trimmed = draft.trimmed
        draft = trimmed
        cloud.saveCredentials(trimmed, for: provider)
        let new = cloud.configuredCredentials(for: provider)
        let identityChanged = old?.clientId != new?.clientId || old?.clientSecret != new?.clientSecret
        notice = identityChanged ? "凭证已保存，请重新登录授权。" : "凭证已保存。"
    }

    public init(
        provider: CloudProvider
    ) {
        self.provider = provider
    }
}
