import Foundation
import SwiftUI

public enum CloudClientFactory {
    public static func make(
        provider: CloudProvider,
        credentialStore: CloudCredentialStore,
        builtIn: [CloudProvider: CloudCredentials] = CloudBuiltInApps.all,
        transport: CloudHTTPTransport = CloudRetryTransport()
    ) -> CloudDriveClient? {
        let credentials = CloudBuiltInApps.resolve(
            stored: credentialStore.credentials(for: provider),
            provider: provider,
            builtIn: builtIn
        )
        guard let credentials, credentials.isComplete(for: provider) else { return nil }
        return make(provider: provider, credentials: credentials, credentialStore: credentialStore, transport: transport)
    }

    public static func make(
        provider: CloudProvider,
        credentials: CloudCredentials,
        credentialStore: CloudCredentialStore,
        transport: CloudHTTPTransport = CloudRetryTransport()
    ) -> CloudDriveClient {
        switch provider {
        case .baidu:
            return BaiduPanClient(credentials: credentials, store: credentialStore, transport: transport)
        case .aliyun:
            return AliyunPanClient(credentials: credentials, store: credentialStore, transport: transport)
        }
    }
}

/// 全局网盘状态：凭证、登录会话与存储盘选择。凭证和令牌都在钥匙串里，这里只做内存镜像。
/// 用户没有填写自己的开放平台凭证时，若安装包内含维护者配置的内置应用，则自动使用内置应用。
@MainActor
public final class CloudDriveStore: ObservableObject {
    @Published public private(set) var credentials: [CloudProvider: CloudCredentials] = [:]
    @Published public private(set) var sessions: [CloudProvider: CloudSession] = [:]
    /// 最近一次钥匙串读写失败的可读说明；成功写入后清零。
    @Published public private(set) var storageError: String?
    /// 钥匙串清理失败、内存状态已按用户意图清理但持久化需要修复。
    @Published public private(set) var needsStorageRepair = false

    private struct CachedClient {
        let clientId: String?
        let clientSecret: String?
        let client: CloudDriveClient
    }

    private let credentialStore: CloudCredentialStore
    private let builtInCredentials: [CloudProvider: CloudCredentials]
    private var cachedClients: [CloudProvider: CachedClient] = [:]
    private var pendingSessionClears: Set<CloudProvider> = []

    public init(
        credentialStore: CloudCredentialStore = CloudCredentialStore(),
        builtIn: [CloudProvider: CloudCredentials] = CloudBuiltInApps.all
    ) {
        self.credentialStore = credentialStore
        self.builtInCredentials = builtIn
        credentialStore.onSessionChange = { [weak self] provider, session in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let session {
                    if self.sessions[provider] != session {
                        self.sessions[provider] = session
                    }
                } else if self.sessions[provider] != nil {
                    self.sessions[provider] = nil
                }
            }
        }
        reload()
    }

    /// 实际生效的凭证：优先用户自己保存的完整凭证，其次内置应用。
    public func configuredCredentials(for provider: CloudProvider) -> CloudCredentials? {
        CloudBuiltInApps.resolve(
            stored: credentials[provider],
            provider: provider,
            builtIn: builtInCredentials
        )
    }

    /// 当前是否正在使用安装包内置的应用（用户未填写自己的凭证）。
    public func usesBuiltInApp(_ provider: CloudProvider) -> Bool {
        let stored = credentials[provider]
        let hasStored = stored?.isComplete(for: provider) ?? false
        return !hasStored && builtInCredentials[provider] != nil
    }

    public func hasBuiltInApp(_ provider: CloudProvider) -> Bool {
        builtInCredentials[provider] != nil
    }

    /// 当前账号/存储盘作用域，用于隔离网盘勾选与列表缓存。
    public func selectionScope(for provider: CloudProvider) -> String {
        let credentials = configuredCredentials(for: provider)
        let session = sessions[provider]
        return [
            credentials?.trimmed.clientId ?? "",
            session?.driveId ?? "",
            credentials?.trimmed.rootPath ?? ""
        ].joined(separator: "|")
    }

    /// 从钥匙串重新读取，登录、退出或令牌刷新后调用。绑定到旧应用的会话会被清除。
    public func reload() {
        // 先重试之前失败的清理，避免把用户已退出/已作废的旧会话重新读回内存。
        for provider in Array(pendingSessionClears) {
            do {
                try credentialStore.clearSessionChecked(for: provider)
                pendingSessionClears.remove(provider)
            } catch {
                storageError = "清理钥匙串会话失败：\(error.localizedDescription)"
            }
        }
        var loadedCredentials: [CloudProvider: CloudCredentials] = [:]
        var loadedSessions: [CloudProvider: CloudSession] = [:]
        for provider in CloudProvider.allCases {
            if let value = credentialStore.credentials(for: provider) {
                loadedCredentials[provider] = value
            }
            guard !pendingSessionClears.contains(provider) else { continue }
            guard var session = credentialStore.session(for: provider) else { continue }
            let effective = CloudBuiltInApps.resolve(
                stored: loadedCredentials[provider],
                provider: provider,
                builtIn: builtInCredentials
            )
            let boundClientId = session.clientId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if let effective {
                if boundClientId.isEmpty {
                    // 旧版本会话没有记录应用标识，迁移为当前生效的应用。
                    session.clientId = effective.clientId
                    credentialStore.saveSession(session, for: provider)
                } else if boundClientId != effective.clientId {
                    credentialStore.clearSession(for: provider)
                    continue
                }
            } else if !boundClientId.isEmpty {
                credentialStore.clearSession(for: provider)
                continue
            }
            loadedSessions[provider] = session
        }
        credentials = loadedCredentials
        sessions = loadedSessions
        needsStorageRepair = !pendingSessionClears.isEmpty
        if !needsStorageRepair {
            storageError = nil
        }
    }

    public func isConfigured(_ provider: CloudProvider) -> Bool {
        configuredCredentials(for: provider)?.isComplete(for: provider) ?? false
    }

    public func isSignedIn(_ provider: CloudProvider) -> Bool {
        guard !pendingSessionClears.contains(provider) else { return false }
        guard let session = sessions[provider] else { return false }
        guard !session.accessToken.isEmpty else { return false }
        let boundClientId = session.clientId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !boundClientId.isEmpty, let effective = configuredCredentials(for: provider), boundClientId != effective.clientId {
            return false
        }
        return true
    }

    /// 保存用户自己填写的凭证。AppKey/SecretKey 等身份信息变化（含从内置应用切换过来）时清除旧会话；只改起始目录则保留登录。
    public func saveCredentials(_ newValue: CloudCredentials, for provider: CloudProvider) {
        let trimmed = newValue.trimmed
        let oldEffective = configuredCredentials(for: provider)
        let newStored: CloudCredentials? = (trimmed.clientId.isEmpty && trimmed.clientSecret.isEmpty && trimmed.rootPath.isEmpty)
            ? nil
            : trimmed
        let newEffective = CloudBuiltInApps.resolve(stored: newStored, provider: provider, builtIn: builtInCredentials)
        let identityChanged = oldEffective?.clientId != newEffective?.clientId
            || oldEffective?.clientSecret != newEffective?.clientSecret
        credentialStore.saveCredentials(newStored, for: provider)
        credentials[provider] = newStored
        invalidateCachedClient(for: provider)
        if identityChanged {
            clearPersistedSession(for: provider)
            sessions[provider] = nil
        }
    }

    public func removeCredentials(for provider: CloudProvider) {
        credentialStore.saveCredentials(nil, for: provider)
        clearPersistedSession(for: provider)
        credentials[provider] = nil
        sessions[provider] = nil
        invalidateCachedClient(for: provider)
    }

    /// 保存会话并同步内存镜像；返回是否成功写入钥匙串。失败原因见 `storageError`。
    @discardableResult
    public func saveSession(_ session: CloudSession, for provider: CloudProvider) -> Bool {
        var stored = session
        let boundClientId = stored.clientId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if boundClientId.isEmpty, let effective = configuredCredentials(for: provider) {
            stored.clientId = effective.clientId
        }
        do {
            try credentialStore.saveSessionChecked(stored, for: provider)
            sessions[provider] = stored
            storageError = nil
            return true
        } catch {
            storageError = "保存登录状态失败：\(error.localizedDescription)"
            return false
        }
    }

    /// 退出登录：即使钥匙串删除失败，内存中也立即视为已退出，并保留待修复标记，下次 reload 自动重试清理。
    @discardableResult
    public func signOut(_ provider: CloudProvider) -> Bool {
        sessions[provider] = nil
        do {
            try credentialStore.clearSessionChecked(for: provider)
            pendingSessionClears.remove(provider)
            needsStorageRepair = !pendingSessionClears.isEmpty
            storageError = nil
            return true
        } catch {
            pendingSessionClears.insert(provider)
            needsStorageRepair = true
            storageError = "退出登录时清理钥匙串失败：\(error.localizedDescription)"
            return false
        }
    }

    public func selectDrive(_ option: CloudDriveOption, for provider: CloudProvider) {
        // 重新读取钥匙串最新会话，只合并存储盘选择，避免覆盖并发刷新写回的令牌。
        guard var session = credentialStore.session(for: provider) ?? sessions[provider] else { return }
        session.driveId = option.driveId
        session.driveKey = option.key
        saveSession(session, for: provider)
    }

    public func rootFolder(for provider: CloudProvider) -> CloudFolder {
        let effective = configuredCredentials(for: provider)
        switch provider {
        case .baidu:
            let rootPath = (effective ?? CloudCredentials()).normalizedRootPath()
            let name = rootPath == "/" ? "百度网盘" : (rootPath as NSString).lastPathComponent
            return CloudFolder(id: rootPath, name: name.isEmpty ? "百度网盘" : name, path: rootPath)
        case .aliyun:
            let session = sessions[provider]
            let option = session?.driveOptions.first { $0.driveId == session?.driveId } ?? session?.driveOptions.first
            let name = option?.name ?? "阿里云盘"
            let configuredRoot = effective?.trimmed.rootPath ?? ""
            let rootId = configuredRoot.isEmpty ? "root" : configuredRoot
            return CloudFolder(id: rootId, name: name, path: nil)
        }
    }

    /// 默认传输下按 (provider, credentials) 复用同一客户端实例，确保刷新任务在账号页/浏览器/导入间共享。
    public func makeClient(for provider: CloudProvider, transport: CloudHTTPTransport? = nil) -> CloudDriveClient? {
        if let transport {
            return CloudClientFactory.make(
                provider: provider,
                credentialStore: credentialStore,
                builtIn: builtInCredentials,
                transport: transport
            )
        }
        let effective = configuredCredentials(for: provider)
        if let cached = cachedClients[provider],
           cached.clientId == effective?.trimmed.clientId,
           cached.clientSecret == effective?.trimmed.clientSecret {
            return cached.client
        }
        guard let client = CloudClientFactory.make(
            provider: provider,
            credentialStore: credentialStore,
            builtIn: builtInCredentials
        ) else {
            cachedClients[provider] = nil
            return nil
        }
        cachedClients[provider] = CachedClient(
            clientId: effective?.trimmed.clientId,
            clientSecret: effective?.trimmed.clientSecret,
            client: client
        )
        return client
    }

    private func invalidateCachedClient(for provider: CloudProvider) {
        cachedClients[provider] = nil
    }

    private func clearPersistedSession(for provider: CloudProvider) {
        do {
            try credentialStore.clearSessionChecked(for: provider)
            pendingSessionClears.remove(provider)
            needsStorageRepair = !pendingSessionClears.isEmpty
        } catch {
            pendingSessionClears.insert(provider)
            needsStorageRepair = true
            storageError = "清理钥匙串会话失败：\(error.localizedDescription)"
        }
    }
}
