import Combine
import Foundation
import InterLineCore

/// SMB 局域网共享服务器全局仓库：
/// 管理多台 SMB 服务器配置（密码严格存入 iOS Keychain，绝不进 UserDefaults / 日志），并暴露统一 `RemoteBookSource` 构造器。
@MainActor
public final class SMBStore: ObservableObject {
    public static let serversKey = "smb.servers.v1"

    @Published public private(set) var servers: [SMBServer] = []

    private let defaults: UserDefaults
    private let secrets: CloudSecretStore
    private let transportFactory: (@Sendable (SMBServer, String) throws -> any SMBTransport)?

    public init(
        defaults: UserDefaults = .standard,
        secrets: CloudSecretStore = KeychainSecretStore(service: "com.interline.smb"),
        transportFactory: (@Sendable (SMBServer, String) throws -> any SMBTransport)? = nil
    ) {
        self.defaults = defaults
        self.secrets = secrets
        self.transportFactory = transportFactory
        reload()
    }

    public func reload() {
        if let data = defaults.data(forKey: Self.serversKey),
           let decoded = try? JSONDecoder().decode([SMBServer].self, from: data) {
            servers = decoded
        } else {
            servers = []
        }
    }

    private func persistServers() {
        if let data = try? JSONEncoder().encode(servers) {
            defaults.set(data, forKey: Self.serversKey)
        }
    }

    private func passwordKey(for id: UUID) -> String {
        "pwd.\(id.uuidString)"
    }

    public func password(for serverID: UUID) -> String {
        guard let data = secrets.data(forKey: passwordKey(for: serverID)),
              let value = String(data: data, encoding: .utf8) else {
            return ""
        }
        return value
    }

    public func saveServer(_ raw: SMBServer, password: String) {
        let server = raw.trimmed
        if let idx = servers.firstIndex(where: { $0.id == server.id }) {
            servers[idx] = server
        } else {
            servers.append(server)
        }
        if password.isEmpty {
            secrets.set(nil, forKey: passwordKey(for: server.id))
        } else {
            secrets.set(Data(password.utf8), forKey: passwordKey(for: server.id))
        }
        persistServers()
    }

    public func deleteServer(id: UUID) {
        servers.removeAll { $0.id == id }
        secrets.set(nil, forKey: passwordKey(for: id))
        persistServers()
    }

    public func server(for id: UUID) -> SMBServer? {
        servers.first { $0.id == id }
    }

    public func makeTransport(for server: SMBServer, passwordOverride: String? = nil) throws -> any SMBTransport {
        let clean = server.trimmed
        _ = try clean.validatedEndpoint()
        let pwd = passwordOverride ?? password(for: clean.id)
        if let custom = try transportFactory?(clean, pwd) {
            return custom
        }
        return LiveSMBTransport(server: clean, password: pwd)
    }

    public func makeRemoteSource(for server: SMBServer, passwordOverride: String? = nil) throws -> SMBRemoteBookSource {
        SMBRemoteBookSource(server: server, transport: try makeTransport(for: server, passwordOverride: passwordOverride))
    }

    public func makeRemoteSource(serverID: UUID) throws -> SMBRemoteBookSource {
        guard let server = server(for: serverID) else {
            throw SMBError.serverNotFound
        }
        return try makeRemoteSource(for: server)
    }

    /// 测试服务器连通性并返回可用磁盘共享名列表（供编辑器一键点选）。
    public func testConnection(for server: SMBServer, passwordOverride: String? = nil) async throws -> [String] {
        let transport = try makeTransport(for: server, passwordOverride: passwordOverride)
        return try await transport.listShares()
    }
}
