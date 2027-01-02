import CryptoKit
import Foundation
import Security
import InterLineCore

public struct AliyunQRLogin: Equatable, Sendable {
    public let qrCodeURL: URL
    public let sid: String
    public let codeVerifier: String

    public init(
        qrCodeURL: URL,
        sid: String,
        codeVerifier: String
    ) {
        self.qrCodeURL = qrCodeURL
        self.sid = sid
        self.codeVerifier = codeVerifier
    }
}

public enum AliyunQRLoginStatus: Equatable, Sendable {
    case waitLogin
    case scanSuccess
    case loginSuccess(authCode: String)
    case expired
    case unknown(String)
}

public struct AliyunErrorBody: Decodable, Sendable {
    public let code: String?
    public let message: String?
    public let requestId: String?

    public enum CodingKeys: String, CodingKey {
        case code
        case message
        case requestId = "request_id"
    }

    public init(
        code: String? = nil,
        message: String? = nil,
        requestId: String? = nil
    ) {
        self.code = code
        self.message = message
        self.requestId = requestId
    }
}

public struct AliyunTokenResponse: Decodable, Sendable {
    public let tokenType: String?
    public let accessToken: String
    public let refreshToken: String?
    public let expiresIn: TimeInterval?
    public let scope: String?

    public enum CodingKeys: String, CodingKey {
        case tokenType = "token_type"
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
        case scope
    }

    public init(
        tokenType: String? = nil,
        accessToken: String,
        refreshToken: String? = nil,
        expiresIn: TimeInterval? = nil,
        scope: String? = nil
    ) {
        self.tokenType = tokenType
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresIn = expiresIn
        self.scope = scope
    }
}

public struct AliyunQRCodeResponse: Decodable, Sendable {
    public let qrCodeUrl: String
    public let sid: String

    public init(
        qrCodeUrl: String,
        sid: String
    ) {
        self.qrCodeUrl = qrCodeUrl
        self.sid = sid
    }
}

public struct AliyunQRStatusResponse: Decodable, Sendable {
    public let status: String
    public let authCode: String?

    public init(
        status: String,
        authCode: String? = nil
    ) {
        self.status = status
        self.authCode = authCode
    }
}

public struct AliyunDriveInfoResponse: Decodable, Sendable {
    public let userId: String?
    public let name: String?
    public let avatar: String?
    public let defaultDriveId: String?
    public let resourceDriveId: String?
    public let backupDriveId: String?

    public enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case name
        case avatar
        case defaultDriveId = "default_drive_id"
        case resourceDriveId = "resource_drive_id"
        case backupDriveId = "backup_drive_id"
    }

    public init(
        userId: String? = nil,
        name: String? = nil,
        avatar: String? = nil,
        defaultDriveId: String? = nil,
        resourceDriveId: String? = nil,
        backupDriveId: String? = nil
    ) {
        self.userId = userId
        self.name = name
        self.avatar = avatar
        self.defaultDriveId = defaultDriveId
        self.resourceDriveId = resourceDriveId
        self.backupDriveId = backupDriveId
    }
}

public struct AliyunFileDTO: Decodable, Equatable, Sendable {
    public let fileId: String
    public let name: String
    public let type: String?
    public let size: Int64?
    public let updatedAt: String?
    public let fileExtension: String?

    public enum CodingKeys: String, CodingKey {
        case fileId = "file_id"
        case name
        case type
        case size
        case updatedAt = "updated_at"
        case fileExtension = "file_extension"
    }

    public init(
        fileId: String,
        name: String,
        type: String? = nil,
        size: Int64? = nil,
        updatedAt: String? = nil,
        fileExtension: String? = nil
    ) {
        self.fileId = fileId
        self.name = name
        self.type = type
        self.size = size
        self.updatedAt = updatedAt
        self.fileExtension = fileExtension
    }
}

public struct AliyunListResponse: Decodable, Sendable {
    public let items: [AliyunFileDTO]?
    public let nextMarker: String?

    public enum CodingKeys: String, CodingKey {
        case items
        case nextMarker = "next_marker"
    }

    public init(
        items: [AliyunFileDTO]? = nil,
        nextMarker: String? = nil
    ) {
        self.items = items
        self.nextMarker = nextMarker
    }
}

public struct AliyunDownloadURLResponse: Decodable, Sendable {
    public let url: URL
    public let expiration: String?
    public let method: String?

    public init(
        url: URL,
        expiration: String? = nil,
        method: String? = nil
    ) {
        self.url = url
        self.expiration = expiration
        self.method = method
    }
}

public struct AliyunTokenExpired: Error {}

/// 阿里云盘开放平台客户端（扫码 PKCE 授权 + openFile 目录/下载接口）。
/// 官方 iOS SDK 没有令牌刷新逻辑且把令牌存在 UserDefaults，因此这里直接实现 REST 层。
public actor AliyunPanClient: CloudDriveClient {
    public nonisolated let provider: CloudProvider = .aliyun
    public nonisolated let rootFolder: CloudFolder

    public static let baseURL = "https://openapi.alipan.com"
    public static let scopes = ["user:base", "file:all:read"]
    public static let pageSize = 100

    private static let fractionFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let plainFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private let credentials: CloudCredentials
    private let store: CloudCredentialStore
    private let transport: CloudHTTPTransport
    private let now: @Sendable () -> Date
    private var refreshTask: Task<String, Error>?

    public init(
        credentials: CloudCredentials,
        store: CloudCredentialStore,
        transport: CloudHTTPTransport = CloudRetryTransport(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.credentials = credentials
        self.store = store
        self.transport = transport
        self.now = now
        // 可选「根文件夹 ID」：对应开放平台文档里的 root 或某个文件夹的 file_id。
        let configuredRoot = credentials.trimmed.rootPath
        self.rootFolder = CloudFolder(
            id: configuredRoot.isEmpty ? "root" : configuredRoot,
            name: "阿里云盘",
            path: nil
        )
    }

    // MARK: - PKCE（纯函数，便于测试）

    public static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// RFC 7636：32 字节随机数做 base64url，得到 43 字符 verifier。
    public static func makeCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            bytes = (0..<32).map { _ in UInt8.random(in: 0...255) }
        }
        return base64URL(Data(bytes))
    }

    public static func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URL(Data(digest))
    }

    // MARK: - 请求构造（纯函数，便于测试）

    public static func url(path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var components = URLComponents(string: baseURL + path) else {
            throw CloudDriveError.invalidResponse
        }
        if !query.isEmpty {
            components.queryItems = query
        }
        if let encoded = components.percentEncodedQuery {
            components.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else {
            throw CloudDriveError.invalidResponse
        }
        return url
    }

    /// 把任意字符串编码为单个 URL 路径段（"/"、"%"+、"?"、"#" 等全部转义）。
    public static func pathSegment(_ value: String) -> String? {
        guard !value.isEmpty else { return nil }
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%+&=;")
        return value.addingPercentEncoding(withAllowedCharacters: allowed)
    }

    public static func request(path: String, method: String = "POST", query: [URLQueryItem] = [], token: String? = nil, json: [String: Any]? = nil) throws -> URLRequest {
        var request = URLRequest(url: try url(path: path, query: query))
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        if let json {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            do {
                request.httpBody = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])
            } catch {
                throw CloudDriveError.invalidResponse
            }
        }
        return request
    }

    public static func qrCodeRequest(clientId: String, codeChallenge: String) throws -> URLRequest {
        try request(path: "/oauth/authorize/qrcode", json: [
            "client_id": clientId,
            "scopes": scopes,
            "code_challenge": codeChallenge,
            "code_challenge_method": "S256"
        ])
    }

    public static func tokenExchangeBody(clientId: String, clientSecret: String, authCode: String, codeVerifier: String) -> [String: Any] {
        var body: [String: Any] = [
            "client_id": clientId,
            "grant_type": "authorization_code",
            "code": authCode,
            "code_verifier": codeVerifier
        ]
        if !clientSecret.isEmpty {
            body["client_secret"] = clientSecret
        }
        return body
    }

    public static func refreshBody(clientId: String, clientSecret: String, refreshToken: String) -> [String: Any] {
        var body: [String: Any] = [
            "client_id": clientId,
            "grant_type": "refresh_token",
            "refresh_token": refreshToken
        ]
        if !clientSecret.isEmpty {
            body["client_secret"] = clientSecret
        }
        return body
    }

    // MARK: - 解析与错误映射（纯函数，便于测试）

    public static func parseDate(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let date = fractionFormatter.date(from: raw) { return date }
        return plainFormatter.date(from: raw)
    }

    public static func mapError(code: String, message: String) -> CloudDriveError {
        switch code {
        case "RefreshTokenExpired", "RefreshTokenInvalid", "InvalidParameter.RefreshToken":
            return .authorizationExpired("登录已过期，请重新授权阿里云盘。")
        case "InvalidCode", "InvalidGrantType", "InvalidParameter.Code":
            return .authorizationDenied("授权码无效或已过期，请重新授权。")
        case "AppNotExists", "InvalidClientId", "InvalidClientSecret", "InvalidParameter.ClientId", "InvalidParameter.ClientSecret":
            return .invalidCredentials("AppID 或 AppSecret 不正确，请检查开放平台凭证。")
        case "PermissionDenied", "ForbiddenDriveLocked":
            return .permissionDenied("阿里云盘没有访问权限：\(message)")
        case "ForbiddenDriveNotValid":
            return .permissionDenied("当前存储盘不可用，请在「网盘导入」设置中切换存储盘。")
        case "ForbiddenFileInTheRecycleBin", "NotFound.FileId":
            return .notFound("文件不存在或已被删除。")
        case "TooManyRequests":
            return .rateLimited(message)
        case "QRCodeExpired":
            return .authorizationExpired("二维码已过期，请重新获取。")
        default:
            return .server(code: code, message: message)
        }
    }

    public static func error(forBody data: Data) -> CloudDriveError? {
        guard let body = try? JSONDecoder().decode(AliyunErrorBody.self, from: data),
              let code = body.code, !code.isEmpty else { return nil }
        return mapError(code: code, message: body.message ?? code)
    }

    public static func parseQRCode(_ data: Data, codeVerifier: String) throws -> AliyunQRLogin {
        guard let decoded = try? JSONDecoder().decode(AliyunQRCodeResponse.self, from: data),
              let url = URL(string: decoded.qrCodeUrl) else {
            throw CloudDriveError.invalidResponse
        }
        return AliyunQRLogin(qrCodeURL: url, sid: decoded.sid, codeVerifier: codeVerifier)
    }

    public static func parseQRStatus(_ data: Data) throws -> AliyunQRLoginStatus {
        guard let response = try? JSONDecoder().decode(AliyunQRStatusResponse.self, from: data) else {
            throw CloudDriveError.invalidResponse
        }
        switch response.status {
        case "WaitLogin":
            return .waitLogin
        case "ScanSuccess":
            return .scanSuccess
        case "LoginSuccess":
            guard let code = response.authCode, !code.isEmpty else {
                throw CloudDriveError.invalidResponse
            }
            return .loginSuccess(authCode: code)
        case "QRCodeExpired":
            return .expired
        default:
            return .unknown(response.status)
        }
    }

    public static func driveOptions(from info: AliyunDriveInfoResponse) -> [CloudDriveOption] {
        var options: [CloudDriveOption] = []
        if let id = info.defaultDriveId, !id.isEmpty {
            options.append(CloudDriveOption(key: "default", name: "默认空间", driveId: id))
        }
        if let id = info.resourceDriveId, !id.isEmpty {
            options.append(CloudDriveOption(key: "resource", name: "资源库", driveId: id))
        }
        if let id = info.backupDriveId, !id.isEmpty {
            options.append(CloudDriveOption(key: "backup", name: "备份盘", driveId: id))
        }
        return options
    }

    public static func parseList(_ data: Data) throws -> CloudPage {
        guard let response = try? JSONDecoder().decode(AliyunListResponse.self, from: data) else {
            throw CloudDriveError.invalidResponse
        }
        let entries: [CloudEntry] = (response.items ?? []).map { item in
            CloudEntry(
                id: item.fileId,
                name: item.name,
                isDirectory: item.type == "folder",
                size: item.size ?? 0,
                modifiedAt: parseDate(item.updatedAt),
                path: nil
            )
        }
        let next: String? = {
            guard let marker = response.nextMarker, !marker.isEmpty else { return nil }
            return marker
        }()
        return CloudPage(entries: entries, nextMarker: next)
    }

    // MARK: - 授权

    public func requestQRLogin() async throws -> AliyunQRLogin {
        let trimmed = credentials.trimmed
        guard !trimmed.clientId.isEmpty else { throw CloudDriveError.notConfigured }
        let verifier = Self.makeCodeVerifier()
        let challenge = Self.codeChallenge(for: verifier)
        let request = try Self.qrCodeRequest(clientId: trimmed.clientId, codeChallenge: challenge)
        let (data, response) = try await transport.send(request)
        if let error = Self.error(forBody: data) { throw error }
        guard (200..<300).contains(response.statusCode) else {
            throw CloudDriveError.server(
                code: String(response.statusCode),
                message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )
        }
        return try Self.parseQRCode(data, codeVerifier: verifier)
    }

    public func pollQRCodeStatus(sid: String) async throws -> AliyunQRLoginStatus {
        guard let encodedSid = Self.pathSegment(sid), !encodedSid.isEmpty else {
            throw CloudDriveError.invalidResponse
        }
        let request = try Self.request(path: "/oauth/qrcode/\(encodedSid)/status", method: "GET")
        let (data, response) = try await transport.send(request)
        if let body = try? JSONDecoder().decode(AliyunErrorBody.self, from: data),
           let code = body.code, !code.isEmpty {
            if code == "QRCodeExpired" { return .expired }
            throw Self.mapError(code: code, message: body.message ?? code)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw CloudDriveError.server(
                code: String(response.statusCode),
                message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )
        }
        return try Self.parseQRStatus(data)
    }

    /// 用授权码换取令牌，保存会话后再读取账号与可用存储盘。
    public func completeLogin(authCode: String, codeVerifier: String) async throws {
        let trimmed = credentials.trimmed
        guard !trimmed.clientId.isEmpty else { throw CloudDriveError.notConfigured }
        do {
            let token = try await sendTokenRequest(body: Self.tokenExchangeBody(
                clientId: trimmed.clientId,
                clientSecret: trimmed.clientSecret,
                authCode: authCode,
                codeVerifier: codeVerifier
            ))
            let expiresIn = token.expiresIn ?? 7200
            let session = CloudSession(
                accessToken: token.accessToken,
                refreshToken: token.refreshToken,
                expiresAt: now().addingTimeInterval(expiresIn),
                accountName: nil,
                scope: token.scope,
                clientId: trimmed.clientId
            )
            store.saveSession(session, for: .aliyun)
        } catch let error as CloudDriveError {
            switch error {
            case .authorizationExpired, .authorizationDenied:
                store.clearSession(for: .aliyun)
            default:
                break
            }
            throw error
        }
        await refreshAccountInfo()
    }

    public func refreshAccountInfo() async {
        _ = try? await loadDriveInfo()
    }

    @discardableResult
    private func loadDriveInfo() async throws -> CloudSession {
        let data = try await authorizedRequest(path: "/adrive/v1.0/user/getDriveInfo", json: [:])
        guard let info = try? JSONDecoder().decode(AliyunDriveInfoResponse.self, from: data),
              var session = store.session(for: .aliyun) else {
            throw CloudDriveError.invalidResponse
        }
        let options = Self.driveOptions(from: info)
        if let name = info.name, !name.isEmpty {
            session.accountName = name
        }
        session.driveOptions = options
        if let current = session.driveId,
           let match = options.first(where: { $0.driveId == current }) {
            session.driveKey = match.key
        } else if let first = options.first {
            session.driveId = first.driveId
            session.driveKey = first.key
        }
        store.saveSession(session, for: .aliyun)
        return session
    }

    private func currentDriveId() async throws -> String {
        if let driveId = store.session(for: .aliyun)?.driveId, !driveId.isEmpty {
            return driveId
        }
        let session = try await loadDriveInfo()
        guard let driveId = session.driveId, !driveId.isEmpty else {
            throw CloudDriveError.invalidResponse
        }
        return driveId
    }

    // MARK: - 目录与下载

    public func list(folder: CloudFolder, marker: String?) async throws -> CloudPage {
        let driveId = try await currentDriveId()
        let parent = (folder.id.isEmpty || folder.id == "root") ? "root" : folder.id
        var body: [String: Any] = [
            "drive_id": driveId,
            "parent_file_id": parent,
            "limit": Self.pageSize,
            "order_by": "name",
            "order_direction": "ASC",
            "fields": "*"
        ]
        if let marker, !marker.isEmpty {
            body["marker"] = marker
        }
        let data = try await authorizedRequest(path: "/adrive/v1.0/openFile/list", json: body)
        let page = try Self.parseList(data)
        if let marker, !marker.isEmpty, page.nextMarker == marker {
            return CloudPage(entries: page.entries, nextMarker: nil)
        }
        return page
    }

    public func downloadRequest(for entry: CloudEntry) async throws -> URLRequest {
        let driveId = try await currentDriveId()
        let data = try await authorizedRequest(path: "/adrive/v1.0/openFile/getDownloadUrl", json: [
            "drive_id": driveId,
            "file_id": entry.id,
            "expire_sec": 900
        ])
        guard let response = try? JSONDecoder().decode(AliyunDownloadURLResponse.self, from: data) else {
            throw CloudDriveError.invalidResponse
        }
        // 下载直链强制使用 https，避免明文传输文件内容。
        var url = response.url
        if url.scheme?.lowercased() == "http",
           var components = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            components.scheme = "https"
            if let https = components.url { url = https }
        }
        return URLRequest(url: url)
    }

    // MARK: - 令牌管理

    private func validAccessToken() async throws -> String {
        guard let session = store.session(for: .aliyun), !session.accessToken.isEmpty else {
            throw CloudDriveError.authorizationRequired
        }
        if session.isExpired(at: now()) {
            return try await accessToken(forceRefresh: true, failedToken: nil)
        }
        return session.accessToken
    }

    /// 与百度一致：刷新前先比较钥匙串里的令牌；并发刷新经 CloudTokenRefreshHub 合并，避免误删刚写入的新会话。
    private func accessToken(forceRefresh: Bool, failedToken: String?) async throws -> String {
        if let current = store.session(for: .aliyun), !current.accessToken.isEmpty, !current.isExpired(at: now()) {
            if !forceRefresh || failedToken == nil || current.accessToken != failedToken {
                return current.accessToken
            }
        }
        if let refreshTask {
            return try await refreshTask.value
        }
        guard let refreshToken = store.session(for: .aliyun)?.refreshToken, !refreshToken.isEmpty else {
            if let current = store.session(for: .aliyun) {
                store.clearSession(for: .aliyun, ifMatchingAccessToken: current.accessToken)
            }
            throw CloudDriveError.authorizationRequired
        }
        let key = "aliyun|\(credentials.trimmed.clientId)"
        let task = Task<String, Error> { [weak self] in
            try await CloudTokenRefreshHub.shared.refresh(key: key) { [weak self] in
                guard let self else { throw CloudDriveError.authorizationRequired }
                return try await self.performRefresh(forceRefresh: forceRefresh, failedToken: failedToken)
            }
        }
        refreshTask = task
        defer { refreshTask = nil }
        return try await task.value
    }

    private func performRefresh(forceRefresh: Bool, failedToken: String?) async throws -> String {
        if let current = store.session(for: .aliyun), !current.accessToken.isEmpty, !current.isExpired(at: now()) {
            if !forceRefresh || failedToken == nil || current.accessToken != failedToken {
                return current.accessToken
            }
        }
        guard let refreshToken = store.session(for: .aliyun)?.refreshToken, !refreshToken.isEmpty else {
            if let current = store.session(for: .aliyun) {
                store.clearSession(for: .aliyun, ifMatchingAccessToken: current.accessToken)
            }
            throw CloudDriveError.authorizationRequired
        }
        let trimmed = credentials.trimmed
        guard !trimmed.clientId.isEmpty else { throw CloudDriveError.notConfigured }
        do {
            let token = try await sendTokenRequest(body: Self.refreshBody(
                clientId: trimmed.clientId,
                clientSecret: trimmed.clientSecret,
                refreshToken: refreshToken
            ))
            let expiresIn = token.expiresIn ?? 7200
            // 保存前重读最新会话，只合并刷新得到的令牌字段；会话已退出登录则不写回。
            guard var updated = store.session(for: .aliyun) else {
                throw CloudDriveError.authorizationRequired
            }
            updated.accessToken = token.accessToken
            if let rotated = token.refreshToken, !rotated.isEmpty {
                updated.refreshToken = rotated
            }
            updated.expiresAt = now().addingTimeInterval(expiresIn)
            if let scope = token.scope {
                updated.scope = scope
            }
            if updated.clientId?.isEmpty != false {
                updated.clientId = trimmed.clientId
            }
            store.saveSession(updated, for: .aliyun)
            return token.accessToken
        } catch let error as CloudDriveError {
            switch error {
            case .authorizationExpired, .authorizationDenied:
                store.clearSession(for: .aliyun, ifMatchingRefreshToken: refreshToken)
            default:
                break
            }
            throw error
        }
    }

    private func sendTokenRequest(body: [String: Any]) async throws -> AliyunTokenResponse {
        let request = try Self.request(path: "/oauth/access_token", method: "POST", json: body)
        let (data, response) = try await transport.send(request)
        if let error = Self.error(forBody: data) { throw error }
        guard (200..<300).contains(response.statusCode) else {
            throw CloudDriveError.server(
                code: String(response.statusCode),
                message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )
        }
        do {
            return try JSONDecoder().decode(AliyunTokenResponse.self, from: data)
        } catch {
            throw CloudDriveError.invalidResponse
        }
    }

    /// 带 Bearer 令牌的调用；遇到 AccessToken 失效时强制刷新并重试一次。
    private func authorizedRequest(path: String, json: [String: Any]) async throws -> Data {
        let token = try await validAccessToken()
        do {
            return try await sendAuthorized(path: path, json: json, token: token)
        } catch is AliyunTokenExpired {
            let refreshed = try await accessToken(forceRefresh: true, failedToken: token)
            do {
                return try await sendAuthorized(path: path, json: json, token: refreshed)
            } catch is AliyunTokenExpired {
                store.clearSession(for: .aliyun, ifMatchingAccessToken: refreshed)
                throw CloudDriveError.authorizationExpired("登录已过期，请重新授权阿里云盘。")
            }
        }
    }

    private func sendAuthorized(path: String, json: [String: Any], token: String) async throws -> Data {
        let request = try Self.request(path: path, method: "POST", token: token, json: json)
        let (data, response) = try await transport.send(request)
        if let body = try? JSONDecoder().decode(AliyunErrorBody.self, from: data),
           let code = body.code, !code.isEmpty {
            if code == "AccessTokenExpired" || code == "AccessTokenInvalid" {
                throw AliyunTokenExpired()
            }
            throw Self.mapError(code: code, message: body.message ?? code)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw CloudDriveError.server(
                code: String(response.statusCode),
                message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )
        }
        return data
    }
}
