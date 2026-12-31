import Foundation
import SwiftUI
import InterLineCore

public enum CloudClientFactory {
    public static func make(
        provider: CloudProvider,
        credentialStore: CloudCredentialStore,
        builtIn: [CloudProvider: CloudCredentials] = CloudBuiltInApps.all,
        transport: CloudHTTPTransport = URLSessionCloudTransport()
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
        transport: CloudHTTPTransport = URLSessionCloudTransport()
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

    private let credentialStore: CloudCredentialStore
    private let builtInCredentials: [CloudProvider: CloudCredentials]

    public init(
        credentialStore: CloudCredentialStore = CloudCredentialStore(),
        builtIn: [CloudProvider: CloudCredentials] = CloudBuiltInApps.all
    ) {
        self.credentialStore = credentialStore
        self.builtInCredentials = builtIn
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

    /// 从钥匙串重新读取，登录、退出或令牌刷新后调用。绑定到旧应用的会话会被清除。
    public func reload() {
        var loadedCredentials: [CloudProvider: CloudCredentials] = [:]
        var loadedSessions: [CloudProvider: CloudSession] = [:]
        for provider in CloudProvider.allCases {
            if let value = credentialStore.credentials(for: provider) {
                loadedCredentials[provider] = value
            }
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
    }

    public func isConfigured(_ provider: CloudProvider) -> Bool {
        configuredCredentials(for: provider)?.isComplete(for: provider) ?? false
    }

    public func isSignedIn(_ provider: CloudProvider) -> Bool {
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
        if identityChanged {
            credentialStore.clearSession(for: provider)
            sessions[provider] = nil
        }
    }

    public func removeCredentials(for provider: CloudProvider) {
        credentialStore.saveCredentials(nil, for: provider)
        credentialStore.clearSession(for: provider)
        credentials[provider] = nil
        sessions[provider] = nil
    }

    public func saveSession(_ session: CloudSession, for provider: CloudProvider) {
        var stored = session
        let boundClientId = stored.clientId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if boundClientId.isEmpty, let effective = configuredCredentials(for: provider) {
            stored.clientId = effective.clientId
        }
        credentialStore.saveSession(stored, for: provider)
        sessions[provider] = stored
    }

    public func signOut(_ provider: CloudProvider) {
        credentialStore.clearSession(for: provider)
        sessions[provider] = nil
    }

    public func selectDrive(_ option: CloudDriveOption, for provider: CloudProvider) {
        guard var session = sessions[provider] else { return }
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

    public func makeClient(for provider: CloudProvider, transport: CloudHTTPTransport = URLSessionCloudTransport()) -> CloudDriveClient? {
        CloudClientFactory.make(
            provider: provider,
            credentialStore: credentialStore,
            builtIn: builtInCredentials,
            transport: transport
        )
    }
}
