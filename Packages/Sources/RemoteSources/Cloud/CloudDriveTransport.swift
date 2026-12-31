import Foundation
import Security
import InterLineCore

/// 网络请求抽象，便于在单元测试中注入假响应。
public protocol CloudHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionCloudTransport: CloudHTTPTransport {
    public let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw CloudDriveError.invalidResponse
            }
            return (data, http)
        } catch let error as CloudDriveError {
            throw error
        } catch is CancellationError {
            throw CloudDriveError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw CloudDriveError.cancelled
        } catch {
            throw CloudDriveError.network(error.localizedDescription)
        }
    }
}

/// 网盘相关的客户端能力。
public protocol CloudDriveClient: Sendable {
    nonisolated var provider: CloudProvider { get }
    nonisolated var rootFolder: CloudFolder { get }
    func list(folder: CloudFolder, marker: String?) async throws -> CloudPage
    func downloadRequest(for entry: CloudEntry) async throws -> URLRequest
}

/// 安全存储抽象：生产环境用钥匙串，测试用内存实现。
public protocol CloudSecretStore: Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
}

public struct KeychainSecretStore: CloudSecretStore {
    public let service: String

    public init(service: String = "com.interline.clouddrive") {
        self.service = service
    }

    public func data(forKey key: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else { return nil }
        return item as? Data
    }

    public func set(_ data: Data?, forKey key: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key
        ]
        guard let data else {
            SecItemDelete(base as CFDictionary)
            return
        }
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }
}

/// 按平台读写凭证与会话，JSON 编码后交给 CloudSecretStore。
public final class CloudCredentialStore: @unchecked Sendable {
    private let store: CloudSecretStore

    public init(store: CloudSecretStore = KeychainSecretStore()) {
        self.store = store
    }

    private func credentialsKey(_ provider: CloudProvider) -> String {
        "cloud.credentials.\(provider.rawValue)"
    }

    private func sessionKey(_ provider: CloudProvider) -> String {
        "cloud.session.\(provider.rawValue)"
    }

    public func credentials(for provider: CloudProvider) -> CloudCredentials? {
        decode(CloudCredentials.self, from: store.data(forKey: credentialsKey(provider)))
    }

    public func saveCredentials(_ credentials: CloudCredentials?, for provider: CloudProvider) {
        encode(credentials, key: credentialsKey(provider))
    }

    public func session(for provider: CloudProvider) -> CloudSession? {
        decode(CloudSession.self, from: store.data(forKey: sessionKey(provider)))
    }

    public func saveSession(_ session: CloudSession?, for provider: CloudProvider) {
        encode(session, key: sessionKey(provider))
    }

    public func clearSession(for provider: CloudProvider) {
        store.set(nil, forKey: sessionKey(provider))
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data?) -> T? {
        guard let data else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    private func encode<T: Encodable>(_ value: T?, key: String) {
        guard let value else {
            store.set(nil, forKey: key)
            return
        }
        store.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
