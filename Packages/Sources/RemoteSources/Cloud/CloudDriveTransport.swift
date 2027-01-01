import Foundation
import Security

/// 网络请求抽象，便于在单元测试中注入假响应。
public protocol CloudHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

public struct URLSessionCloudTransport: CloudHTTPTransport {
    public let session: URLSession

    public init(session: URLSession? = nil, timeout: TimeInterval = 20) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = timeout
            configuration.timeoutIntervalForResource = max(timeout * 4, 120)
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.httpCookieStorage = nil
            configuration.urlCache = nil
            self.session = URLSession(configuration: configuration)
        }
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

/// 限流退避策略：Retry-After 优先，否则带上限的指数退避。
public struct CloudRetryPolicy: Sendable {
    public var maxRetries: Int
    public var baseDelay: TimeInterval
    public var maxDelay: TimeInterval
    public var requestTimeout: TimeInterval

    public init(
        maxRetries: Int = 2,
        baseDelay: TimeInterval = 0.8,
        maxDelay: TimeInterval = 8,
        requestTimeout: TimeInterval = 20
    ) {
        self.maxRetries = maxRetries
        self.baseDelay = baseDelay
        self.maxDelay = maxDelay
        self.requestTimeout = requestTimeout
    }

    public static let `default` = CloudRetryPolicy()
}

/// 统一识别 HTTP 429 与业务限流码，并按策略重试。
public struct CloudRetryTransport: CloudHTTPTransport {
    private let inner: CloudHTTPTransport
    public let policy: CloudRetryPolicy
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    public init(
        inner: CloudHTTPTransport? = nil,
        policy: CloudRetryPolicy = .default,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { seconds in
            if seconds > 0 { try await Task.sleep(for: .seconds(seconds)) }
        }
    ) {
        self.policy = policy
        self.sleep = sleep
        self.inner = inner ?? URLSessionCloudTransport(timeout: policy.requestTimeout)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            let (data, response) = try await inner.send(request)
            guard Self.isRateLimited(data: data, response: response) else {
                return (data, response)
            }
            guard attempt < policy.maxRetries, !Task.isCancelled else {
                throw CloudDriveError.rateLimited(Self.rateLimitMessage(from: data, response: response))
            }
            let delay = Self.retryDelay(data: data, response: response, attempt: attempt, policy: policy)
            attempt += 1
            try await sleep(delay)
        }
    }

    public static func isRateLimited(data: Data, response: HTTPURLResponse) -> Bool {
        if response.statusCode == 429 { return true }
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let errno = object["errno"] as? Int, errno == 20012 { return true }
        if let code = object["code"] as? String, code == "TooManyRequests" { return true }
        if let code = object["error"] as? String, code == "rate_limit" || code == "slow_down" { return true }
        return false
    }

    public static func retryDelay(
        data: Data,
        response: HTTPURLResponse,
        attempt: Int,
        policy: CloudRetryPolicy
    ) -> TimeInterval {
        if let raw = response.value(forHTTPHeaderField: "Retry-After"),
           let seconds = TimeInterval(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return min(max(seconds, 0), policy.maxDelay)
        }
        let exponential = policy.baseDelay * pow(2, Double(max(0, attempt)))
        return min(max(exponential, 0), policy.maxDelay)
    }

    private static func rateLimitMessage(from data: Data, response: HTTPURLResponse) -> String {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let message = object["message"] as? String, !message.isEmpty { return message }
            if let message = object["errmsg"] as? String, !message.isEmpty { return message }
            if let message = object["error_description"] as? String, !message.isEmpty { return message }
        }
        return HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
    }
}

/// 跨客户端共享的刷新协调器：同一个 (provider, clientId) 的并发刷新只真正执行一次。
public actor CloudTokenRefreshHub {
    public static let shared = CloudTokenRefreshHub()

    private struct Pending {
        let id: UUID
        let task: Task<String, Error>
    }

    private var pending: [String: Pending] = [:]

    public init() {}

    public func refresh(
        key: String,
        operation: @escaping @Sendable () async throws -> String
    ) async throws -> String {
        if let existing = pending[key] {
            return try await existing.task.value
        }
        let id = UUID()
        let task = Task<String, Error> { try await operation() }
        pending[key] = Pending(id: id, task: task)
        defer {
            if pending[key]?.id == id { pending[key] = nil }
        }
        return try await task.value
    }
}

/// 网盘相关的客户端能力。
public protocol CloudDriveClient: Sendable {
    nonisolated var provider: CloudProvider { get }
    nonisolated var rootFolder: CloudFolder { get }
    func list(folder: CloudFolder, marker: String?) async throws -> CloudPage
    func downloadRequest(for entry: CloudEntry) async throws -> URLRequest
}

/// 钥匙串读写失败的错误。
public enum CloudKeychainError: LocalizedError, Equatable, Sendable {
    case storageFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .storageFailed(let status):
            return "钥匙串访问失败（错误码 \(status)），请重试或检查系统钥匙串权限。"
        }
    }
}

/// 安全存储抽象：生产环境用钥匙串，测试用内存实现。
public protocol CloudSecretStore: Sendable {
    func data(forKey key: String) -> Data?
    func set(_ data: Data?, forKey key: String)
    func error(forKey key: String) -> Error?
}

public extension CloudSecretStore {
    func error(forKey key: String) -> Error? { nil }
}

public final class KeychainSecretStore: CloudSecretStore, @unchecked Sendable {
    public let service: String
    private let lock = NSLock()
    private var statuses: [String: Int32] = [:]

    public init(service: String = "com.interline.clouddrive") {
        self.service = service
    }

    public func error(forKey key: String) -> Error? {
        lock.lock()
        defer { lock.unlock() }
        return statuses[key].map { CloudKeychainError.storageFailed($0) }
    }

    private func record(_ status: OSStatus, forKey key: String) {
        lock.lock()
        defer { lock.unlock() }
        if status == errSecSuccess || status == errSecItemNotFound {
            statuses[key] = nil
        } else {
            statuses[key] = status
        }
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
        record(status, forKey: key)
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
            let status = SecItemDelete(base as CFDictionary)
            record(status, forKey: key)
            return
        }
        let attributes: [String: Any] = [kSecValueData as String: data]
        var status = SecItemUpdate(base as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound || status == errSecDuplicateItem {
            if status == errSecDuplicateItem {
                SecItemDelete(base as CFDictionary)
            }
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(add as CFDictionary, nil)
        }
        record(status, forKey: key)
    }
}

/// 按平台读写凭证与会话，JSON 编码后交给 CloudSecretStore。
public final class CloudCredentialStore: @unchecked Sendable {
    private let store: CloudSecretStore

    /// 会话写入或清除成功后回调（跨客户端同步 CloudDriveStore 的内存镜像）。
    public var onSessionChange: (@Sendable (CloudProvider, CloudSession?) -> Void)?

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
        if store.error(forKey: sessionKey(provider)) == nil {
            onSessionChange?(provider, session)
        }
    }

    public func saveSessionChecked(_ session: CloudSession?, for provider: CloudProvider) throws {
        encode(session, key: sessionKey(provider))
        if let error = store.error(forKey: sessionKey(provider)) {
            throw error
        }
        onSessionChange?(provider, session)
    }

    public func clearSession(for provider: CloudProvider) {
        store.set(nil, forKey: sessionKey(provider))
        if store.error(forKey: sessionKey(provider)) == nil {
            onSessionChange?(provider, nil)
        }
    }

    public func clearSessionChecked(for provider: CloudProvider) throws {
        store.set(nil, forKey: sessionKey(provider))
        if let error = store.error(forKey: sessionKey(provider)) {
            throw error
        }
        onSessionChange?(provider, nil)
    }

    public func sessionError(for provider: CloudProvider) -> Error? {
        store.error(forKey: sessionKey(provider))
    }

    /// 仅当钥匙串里仍是这份 accessToken 时才清除，避免误删其它客户端刚刷新出的新会话。
    @discardableResult
    public func clearSession(for provider: CloudProvider, ifMatchingAccessToken token: String) -> Bool {
        guard let current = session(for: provider), current.accessToken == token else { return false }
        clearSession(for: provider)
        return true
    }

    /// 仅当钥匙串里仍是这份 refreshToken 时才清除。
    @discardableResult
    public func clearSession(for provider: CloudProvider, ifMatchingRefreshToken token: String?) -> Bool {
        guard let token, let current = session(for: provider), current.refreshToken == token else { return false }
        clearSession(for: provider)
        return true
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
        guard let data = try? JSONEncoder().encode(value) else { return }
        store.set(data, forKey: key)
    }
}
