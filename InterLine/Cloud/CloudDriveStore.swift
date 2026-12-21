import Foundation
import SwiftUI

enum CloudClientFactory {
    static func make(
        provider: CloudProvider,
        credentialStore: CloudCredentialStore,
        transport: CloudHTTPTransport = URLSessionCloudTransport()
    ) -> CloudDriveClient? {
        guard let credentials = credentialStore.credentials(for: provider),
              credentials.isComplete(for: provider) else { return nil }
        return make(provider: provider, credentials: credentials, credentialStore: credentialStore, transport: transport)
    }

    static func make(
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
@MainActor
final class CloudDriveStore: ObservableObject {
    @Published private(set) var credentials: [CloudProvider: CloudCredentials] = [:]
    @Published private(set) var sessions: [CloudProvider: CloudSession] = [:]

    private let credentialStore: CloudCredentialStore

    init(credentialStore: CloudCredentialStore = CloudCredentialStore()) {
        self.credentialStore = credentialStore
        reload()
    }

    /// 从钥匙串重新读取，登录、退出或令牌刷新后调用。
    func reload() {
        var loadedCredentials: [CloudProvider: CloudCredentials] = [:]
        var loadedSessions: [CloudProvider: CloudSession] = [:]
        for provider in CloudProvider.allCases {
            if let value = credentialStore.credentials(for: provider) {
                loadedCredentials[provider] = value
            }
            if let session = credentialStore.session(for: provider) {
                loadedSessions[provider] = session
            }
        }
        credentials = loadedCredentials
        sessions = loadedSessions
    }

    func isConfigured(_ provider: CloudProvider) -> Bool {
        credentials[provider]?.isComplete(for: provider) ?? false
    }

    func isSignedIn(_ provider: CloudProvider) -> Bool {
        guard let session = sessions[provider] else { return false }
        return !session.accessToken.isEmpty
    }

    /// 保存凭证。AppKey/SecretKey 等身份信息变化时清除旧会话；只改起始目录则保留登录。
    func saveCredentials(_ newValue: CloudCredentials, for provider: CloudProvider) {
        let trimmed = newValue.trimmed
        let old = credentials[provider]?.trimmed
        let identityChanged = old?.clientId != trimmed.clientId || old?.clientSecret != trimmed.clientSecret
        credentialStore.saveCredentials(trimmed, for: provider)
        if identityChanged {
            credentialStore.clearSession(for: provider)
            sessions[provider] = nil
        }
        credentials[provider] = trimmed
    }

    func removeCredentials(for provider: CloudProvider) {
        credentialStore.saveCredentials(nil, for: provider)
        credentialStore.clearSession(for: provider)
        credentials[provider] = nil
        sessions[provider] = nil
    }

    func saveSession(_ session: CloudSession, for provider: CloudProvider) {
        credentialStore.saveSession(session, for: provider)
        sessions[provider] = session
    }

    func signOut(_ provider: CloudProvider) {
        credentialStore.clearSession(for: provider)
        sessions[provider] = nil
    }

    func selectDrive(_ option: CloudDriveOption, for provider: CloudProvider) {
        guard var session = sessions[provider] else { return }
        session.driveId = option.driveId
        session.driveKey = option.key
        saveSession(session, for: provider)
    }

    func rootFolder(for provider: CloudProvider) -> CloudFolder {
        switch provider {
        case .baidu:
            let rootPath = (credentials[provider] ?? CloudCredentials()).normalizedRootPath()
            let name = rootPath == "/" ? "百度网盘" : (rootPath as NSString).lastPathComponent
            return CloudFolder(id: rootPath, name: name.isEmpty ? "百度网盘" : name, path: rootPath)
        case .aliyun:
            let session = sessions[provider]
            let option = session?.driveOptions.first { $0.driveId == session?.driveId } ?? session?.driveOptions.first
            let name = option?.name ?? "阿里云盘"
            return CloudFolder(id: "root", name: name, path: nil)
        }
    }

    func makeClient(for provider: CloudProvider, transport: CloudHTTPTransport = URLSessionCloudTransport()) -> CloudDriveClient? {
        CloudClientFactory.make(provider: provider, credentialStore: credentialStore, transport: transport)
    }
}
