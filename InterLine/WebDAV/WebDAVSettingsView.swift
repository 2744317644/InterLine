import SwiftData
import SwiftUI
import InterLineCore
import CurlEngine

/// 「设置 → WebDAV」管理页：多服务器增删改查、连通测试、退出阅读自动同步与增量整库备份/恢复。
struct WebDAVSettingsView: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var webdav: WebDAVStore
    @EnvironmentObject private var reader: ReaderSettingsStore
    @EnvironmentObject private var comics: ComicSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @EnvironmentObject private var highRefresh: HighRefreshManager

    @State private var editingServer: WebDAVServer?
    @State private var isAddingServer = false
    @State private var workingMessage: String?
    @State private var alertMessage: String?
    @State private var confirmRestore = false

    private var selectedServerBinding: Binding<UUID?> {
        Binding(
            get: { webdav.syncConfig.serverID },
            set: { webdav.syncConfig.serverID = $0 }
        )
    }

    var body: some View {
        Form {
            Section {
                if webdav.servers.isEmpty {
                    Text("尚未添加 WebDAV 服务器")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(webdav.servers) { server in
                        Button {
                            editingServer = server
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "server.rack")
                                    .foregroundStyle(.tint)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(server.displayName)
                                        .foregroundStyle(.primary)
                                    Text("\(server.displayHost) · \(server.normalizedRootPath)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if webdav.syncConfig.serverID == server.id {
                                    Text("同步默认")
                                        .font(.caption2.weight(.medium))
                                        .foregroundStyle(.secondary)
                                }
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onDelete { offsets in
                        for index in offsets where webdav.servers.indices.contains(index) {
                            webdav.deleteServer(id: webdav.servers[index].id)
                        }
                    }
                }
                Button {
                    isAddingServer = true
                } label: {
                    Label("添加 WebDAV 服务器", systemImage: "plus.circle")
                }
            } header: {
                Text("服务器")
            } footer: {
                Text("支持坚果云、群晖/飞牛/极空间 NAS、AList / OpenList、Nextcloud 等标准 WebDAV 服务。密码仅保存在本机钥匙串，不写入备份或日志。")
            }

            if !webdav.servers.isEmpty {
                Section {
                    Picker("同步服务器", selection: selectedServerBinding) {
                        ForEach(webdav.servers) { server in
                            Text(server.displayName).tag(Optional(server.id))
                        }
                    }
                    .appSensoryFeedback(.selection, trigger: webdav.syncConfig.serverID)

                    Toggle("自动同步阅读进度", isOn: $webdav.syncConfig.autoSyncOnExit)
                    Toggle("同时同步全局阅读设置", isOn: $webdav.syncConfig.syncPreferences)

                    Button {
                        runTask("正在同步阅读进度…") {
                            try await webdav.syncProgressNow(
                                container: context.container,
                                readerStore: reader,
                                comicStore: comics,
                                interactionStore: interaction,
                                highRefreshManager: highRefresh
                            )
                        }
                    } label: {
                        Label("立即同步进度与书签", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(webdav.selectedSyncServer == nil)

                    if let lastAt = webdav.syncConfig.lastSyncedAt {
                        LabeledContent("上次同步") {
                            Text(lastAt, style: .relative)
                        }
                    }
                    if let summary = webdav.syncConfig.lastSyncSummary, !summary.isEmpty {
                        Text(summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    if let err = webdav.lastSyncError, !err.isEmpty {
                        Text("最近同步失败：\(err)")
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                } header: {
                    Text("跨设备进度同步")
                } footer: {
                    Text("轻量同步仅上传/合并阅读进度、书签、单书偏好与每日阅读时长（约数 KB），多设备按最新阅读时间合并且同日时长取较大值。开启自动同步后，退出阅读、切到后台及下次打开应用时都会静默同步，即使在后台直接划掉卡片也不易漏传。")
                }

                Section {
                    Button {
                        runTask("正在准备增量备份…") {
                            try await webdav.backupLibraryToWebDAV(container: context.container) { status in
                                workingMessage = status
                            }
                        }
                    } label: {
                        Label("增量备份整库到 WebDAV", systemImage: "icloud.and.arrow.up")
                    }
                    .disabled(webdav.selectedSyncServer == nil)

                    Button("从 WebDAV 恢复整库") {
                        confirmRestore = true
                    }
                    .disabled(webdav.selectedSyncServer == nil)
                } header: {
                    Text("云端整库备份")
                } footer: {
                    Text("按书籍 SHA-256 增量上传，云端已存在的原书、封面与字体自动跳过；恢复时本机已有的原书与进度也会保留。")
                }
            }
        }
        .disabled(workingMessage != nil || webdav.isSyncing)
        .navigationTitle("WebDAV")
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if let workingMessage {
                ProgressView(workingMessage)
                    .padding(24)
                    .adaptiveGlass(in: RoundedRectangle(cornerRadius: 22))
            }
        }
        .sheet(isPresented: $isAddingServer) {
            WebDAVServerEditorSheet(server: nil)
        }
        .sheet(item: $editingServer) { server in
            WebDAVServerEditorSheet(server: server)
        }
        .confirmationDialog(
            "从 WebDAV 恢复整库？本机已存在的书籍与较新进度会保留，缺失原书将从云端下载。",
            isPresented: $confirmRestore,
            titleVisibility: .visible
        ) {
            Button("开始恢复") {
                runTask("正在连接 WebDAV…") {
                    try await webdav.restoreLibraryFromWebDAV(
                        container: context.container,
                        readerStore: reader,
                        comicStore: comics,
                        interactionStore: interaction,
                        highRefreshManager: highRefresh
                    ) { status in
                        workingMessage = status
                    }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("WebDAV", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func runTask(_ initialStatus: String, work: @escaping () async throws -> String) {
        workingMessage = initialStatus
        Task {
            defer { workingMessage = nil }
            do {
                alertMessage = try await work()
            } catch {
                if case WebDAVError.cancelled = error { return }
                alertMessage = error.localizedDescription
            }
        }
    }
}

/// 添加 / 编辑单台 WebDAV 服务器配置弹窗（带实时连接测试）。
struct WebDAVServerEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var webdav: WebDAVStore

    let existing: WebDAVServer?

    @State private var name: String
    @State private var baseURL: String
    @State private var username: String
    @State private var password: String
    @State private var rootPath: String
    @State private var syncPath: String
    @State private var allowUntrustedCertificate: Bool
    @State private var testing = false
    @State private var testFeedback: (ok: Bool, message: String)?
    @State private var confirmDelete = false

    init(server: WebDAVServer?) {
        self.existing = server
        _name = State(initialValue: server?.name ?? "")
        _baseURL = State(initialValue: server?.baseURL ?? "")
        _username = State(initialValue: server?.username ?? "")
        _password = State(initialValue: "")
        _rootPath = State(initialValue: server?.rootPath ?? "/")
        _syncPath = State(initialValue: server?.syncPath ?? "/InterLine")
        _allowUntrustedCertificate = State(initialValue: server?.allowUntrustedCertificate ?? false)
    }

    private var draftServer: WebDAVServer {
        WebDAVServer(
            id: existing?.id ?? UUID(),
            name: name,
            baseURL: baseURL,
            username: username,
            rootPath: rootPath,
            syncPath: syncPath,
            allowUntrustedCertificate: allowUntrustedCertificate
        ).trimmed
    }

    private var canSave: Bool {
        draftServer.normalizedBaseURL() != nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("名称（如：家庭 NAS / 坚果云）", text: $name)
                    TextField("服务器地址（https://... 或 http://192.168...）", text: $baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("用户名（匿名可留空）", text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("密码 / 应用专用密码", text: $password)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("连接信息")
                } footer: {
                    Text("常见示例：坚果云 https://dav.jianguoyun.com/dav（需填应用密码）；AList / OpenList http://局域网IP:5244/dav；群晖 https://域名:5006。")
                }

                Section {
                    TextField("浏览起始目录（默认 /）", text: $rootPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("同步与备份目录（默认 /InterLine）", text: $syncPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Toggle("信任自签名 HTTPS 证书", isOn: $allowUntrustedCertificate)
                } header: {
                    Text("目录与安全")
                } footer: {
                    Text("局域网明文 HTTP 已原生放行；仅当自建 NAS 使用自签名 HTTPS 证书时才建议开启证书信任。")
                }

                Section {
                    Button {
                        testConnection()
                    } label: {
                        HStack {
                            Label("测试连接", systemImage: "network")
                            Spacer()
                            if testing {
                                ProgressView()
                            }
                        }
                    }
                    .disabled(!canSave || testing)

                    if let testFeedback {
                        Label(
                            testFeedback.message,
                            systemImage: testFeedback.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.footnote)
                        .foregroundStyle(testFeedback.ok ? .green : .red)
                    }
                }

                if existing != nil {
                    Section {
                        Button("删除此服务器", role: .destructive) {
                            confirmDelete = true
                        }
                    }
                }
            }
            .navigationTitle(existing == nil ? "添加 WebDAV 服务器" : "编辑服务器")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        webdav.saveServer(draftServer, password: password)
                        dismiss()
                    }
                    .disabled(!canSave)
                }
            }
            .onAppear {
                if let existing {
                    password = webdav.password(for: existing.id)
                }
            }
            .confirmationDialog("删除此 WebDAV 服务器及其本机钥匙串密码？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    if let existing {
                        webdav.deleteServer(id: existing.id)
                    }
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    private func testConnection() {
        testing = true
        testFeedback = nil
        let target = draftServer
        let pwd = password
        Task {
            defer { testing = false }
            do {
                let client = try webdav.makeClient(for: target, passwordOverride: pwd)
                try await client.testConnection()
                testFeedback = (true, "连接成功，目录可读。")
            } catch {
                testFeedback = (false, error.localizedDescription)
            }
        }
    }
}
