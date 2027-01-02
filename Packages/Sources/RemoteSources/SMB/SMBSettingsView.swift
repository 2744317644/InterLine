import InterLineCore
import SwiftUI

/// SMB 局域网共享设置页：管理多台 SMB 服务器配置（密码严格存入 iOS Keychain）。
public struct SMBSettingsView: View {
    @EnvironmentObject private var smb: SMBStore

    @State private var isAddingServer = false
    @State private var editingServer: SMBServer?

    public init() {}

    public var body: some View {
        List {
            Section {
                ForEach(smb.servers) { server in
                    Button {
                        editingServer = server
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "externaldrive.connected.to.line.below")
                                .font(.body.weight(.medium))
                                .foregroundStyle(.tint)
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(server.displayName)
                                    .foregroundStyle(.primary)
                                HStack(spacing: 6) {
                                    Text(server.displayEndpoint)
                                    if !server.shareName.isEmpty {
                                        Text("· \(server.shareName)")
                                    }
                                    if server.isGuest {
                                        Text("· 访客")
                                    }
                                }
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    for idx in offsets {
                        smb.deleteServer(id: smb.servers[idx].id)
                    }
                }

                Button {
                    isAddingServer = true
                } label: {
                    Label("添加 SMB 服务器", systemImage: "plus.circle.fill")
                }
            } header: {
                Text("局域网共享服务器")
            } footer: {
                Text("支持 SMB2/3（群晖、极空间、绿联 NAS、Windows 共享与 macOS 文件共享）。密码仅保存在本机钥匙串，不进入备份或同步清单。")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("SMB 共享")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isAddingServer) {
            SMBServerEditorSheet(server: nil)
        }
        .sheet(item: $editingServer) { server in
            SMBServerEditorSheet(server: server)
        }
    }
}

/// 添加 / 编辑 SMB 服务器弹窗：内置 Bonjour `_smb._tcp` 局域网自动发现与共享盘一键读取点选。
public struct SMBServerEditorSheet: View {
    @EnvironmentObject private var smb: SMBStore
    @Environment(\.dismiss) private var dismiss

    @StateObject private var scanner = SMBBonjourScanner()

    public let server: SMBServer?

    @State private var name = ""
    @State private var host = ""
    @State private var portText = "445"
    @State private var isGuest = false
    @State private var username = ""
    @State private var password = ""
    @State private var domain = ""
    @State private var shareName = ""
    @State private var rootPath = "/"

    @State private var discoveredShares: [String] = []
    @State private var isTesting = false
    @State private var testFeedback: (ok: Bool, message: String)?
    @State private var selectionTick = 0

    public init(server: SMBServer?) {
        self.server = server
    }

    private var parsedPort: Int {
        Int(portText.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 445
    }

    private var canSave: Bool {
        let candidate = currentDraft
        return (try? candidate.validatedEndpoint()) != nil
    }

    private var currentDraft: SMBServer {
        SMBServer(
            id: server?.id ?? UUID(),
            name: name,
            host: host,
            port: parsedPort,
            username: isGuest ? "" : username,
            domain: isGuest ? "" : domain,
            shareName: shareName,
            rootPath: rootPath
        ).trimmed
    }

    public var body: some View {
        NavigationStack {
            Form {
                if server == nil {
                    Section {
                        if scanner.hosts.isEmpty {
                            HStack(spacing: 10) {
                                if scanner.isScanning {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("正在扫描局域网内的 SMB 设备…")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Image(systemName: "network")
                                        .foregroundStyle(.secondary)
                                    Text(scanner.statusMessage ?? "暂未发现附近设备，可手动填写地址")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } else {
                            ForEach(scanner.hosts) { item in
                                Button {
                                    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                        name = item.name
                                    }
                                    host = item.host
                                    portText = String(item.port)
                                    selectionTick += 1
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "desktopcomputer")
                                            .foregroundStyle(.tint)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.name)
                                                .foregroundStyle(.primary)
                                            Text(item.host)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 0)
                                        if host.caseInsensitiveCompare(item.host) == .orderedSame {
                                            Image(systemName: "checkmark")
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.tint)
                                        }
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    } header: {
                        HStack {
                            Text("局域网自动发现")
                            Spacer()
                            Button(scanner.isScanning ? "刷新" : "重新扫描") {
                                scanner.start()
                            }
                            .font(.caption)
                        }
                    }
                    .appSensoryFeedback(.selection, trigger: selectionTick)
                }

                Section("服务器连接") {
                    TextField("名称（可选，如「家庭 NAS」）", text: $name)
                    TextField("主机或 IP（如 192.168.1.50）", text: $host)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    HStack {
                        Text("端口")
                        Spacer()
                        TextField("445", text: $portText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .frame(width: 90)
                    }
                }

                Section("身份验证") {
                    Toggle("访客 / 匿名访问", isOn: $isGuest)
                    if !isGuest {
                        TextField("用户名（支持 DOMAIN\\user）", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("密码", text: $password)
                        TextField("域 / 工作组（可选）", text: $domain)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }

                Section {
                    HStack {
                        TextField("共享名称（留空则浏览全部）", text: $shareName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !discoveredShares.isEmpty {
                            Menu {
                                Button("全部共享（根目录）") {
                                    shareName = ""
                                }
                                ForEach(discoveredShares, id: \.self) { item in
                                    Button(item) {
                                        shareName = item
                                    }
                                }
                            } label: {
                                Image(systemName: "list.bullet")
                            }
                        }
                    }
                    TextField("起始子目录（默认 /）", text: $rootPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    Button {
                        Task { await testConnection() }
                    } label: {
                        HStack {
                            Text("测试连接并读取共享盘")
                            Spacer()
                            if isTesting {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(isTesting || !canSave)

                    if let feedback = testFeedback {
                        Label(
                            feedback.message,
                            systemImage: feedback.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(feedback.ok ? Color.green : Color.red)
                    }
                } header: {
                    Text("共享与路径")
                } footer: {
                    Text("留空共享名称时，进入浏览页面会自动列出服务器上的全部共享文件夹。")
                }
            }
            .navigationTitle(server == nil ? "添加 SMB 服务器" : "编辑 SMB 服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        save()
                    }
                    .disabled(!canSave)
                }
            }
            .onAppear {
                if let server {
                    name = server.name
                    host = server.host
                    portText = String(server.port)
                    isGuest = server.isGuest
                    username = server.username
                    domain = server.domain
                    shareName = server.shareName
                    rootPath = server.rootPath
                    password = smb.password(for: server.id)
                } else {
                    scanner.start()
                }
            }
            .onDisappear {
                scanner.stop()
            }
        }
    }

    private func testConnection() async {
        isTesting = true
        testFeedback = nil
        defer { isTesting = false }
        let draft = currentDraft
        do {
            let shares = try await smb.testConnection(for: draft, passwordOverride: isGuest ? "" : password)
            discoveredShares = shares
            if shares.isEmpty {
                testFeedback = (true, "连接成功，未枚举到可浏览的共享文件夹")
            } else {
                testFeedback = (true, "连接成功，发现 \(shares.count) 个共享：\(shares.prefix(4).joined(separator: "、"))")
            }
        } catch {
            testFeedback = (false, error.localizedDescription)
        }
    }

    private func save() {
        let draft = currentDraft
        smb.saveServer(draft, password: isGuest ? "" : password)
        dismiss()
    }
}
