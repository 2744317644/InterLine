import Foundation
import InterLineCore

public struct BaiduDeviceCode: Equatable, Sendable {
    public let deviceCode: String
    public let userCode: String
    public let verificationURL: URL
    public let expiresIn: TimeInterval
    public let interval: TimeInterval

    public init(
        deviceCode: String,
        userCode: String,
        verificationURL: URL,
        expiresIn: TimeInterval,
        interval: TimeInterval
    ) {
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURL = verificationURL
        self.expiresIn = expiresIn
        self.interval = interval
    }
}

public enum BaiduTokenPoll: Equatable, Sendable {
    case pending
    case slowDown
    case authorized(CloudSession)
}

public struct BaiduFileDTO: Decodable, Equatable, Sendable {
    public let fsId: Int64?
    public let path: String?
    public let serverFilename: String?
    public let size: Int64?
    public let isDir: Int?
    public let serverMtime: Int64?
    public let dlink: String?

    public enum CodingKeys: String, CodingKey {
        case fsId = "fs_id"
        case path
        case serverFilename = "server_filename"
        case size
        case isDir = "isdir"
        case serverMtime = "server_mtime"
        case dlink
    }

    public init(
        fsId: Int64? = nil,
        path: String? = nil,
        serverFilename: String? = nil,
        size: Int64? = nil,
        isDir: Int? = nil,
        serverMtime: Int64? = nil,
        dlink: String? = nil
    ) {
        self.fsId = fsId
        self.path = path
        self.serverFilename = serverFilename
        self.size = size
        self.isDir = isDir
        self.serverMtime = serverMtime
        self.dlink = dlink
    }
}

/// 百度网盘各接口的错误/成功字段都摊平在顶层，用一个宽松的结构统一解析。
public struct BaiduRaw: Decodable, Sendable {
    public let error: String?
    public let errorDescription: String?
    public let errno: Int?
    public let errmsg: String?
    public let deviceCode: String?
    public let userCode: String?
    public let verificationURL: String?
    public let expiresIn: Int?
    public let interval: Int?
    public let accessToken: String?
    public let refreshToken: String?
    public let scope: String?
    public let list: [BaiduFileDTO]?
    public let baiduName: String?
    public let netdiskName: String?

    public enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
        case errno
        case errmsg
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURL = "verification_url"
        case expiresIn = "expires_in"
        case interval
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case scope
        case list
        case baiduName = "baidu_name"
        case netdiskName = "netdisk_name"
    }

    public init(
        error: String? = nil,
        errorDescription: String? = nil,
        errno: Int? = nil,
        errmsg: String? = nil,
        deviceCode: String? = nil,
        userCode: String? = nil,
        verificationURL: String? = nil,
        expiresIn: Int? = nil,
        interval: Int? = nil,
        accessToken: String? = nil,
        refreshToken: String? = nil,
        scope: String? = nil,
        list: [BaiduFileDTO]? = nil,
        baiduName: String? = nil,
        netdiskName: String? = nil
    ) {
        self.error = error
        self.errorDescription = errorDescription
        self.errno = errno
        self.errmsg = errmsg
        self.deviceCode = deviceCode
        self.userCode = userCode
        self.verificationURL = verificationURL
        self.expiresIn = expiresIn
        self.interval = interval
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.scope = scope
        self.list = list
        self.baiduName = baiduName
        self.netdiskName = netdiskName
    }
}

/// 百度网盘开放平台客户端（设备码授权 + xpan 目录/下载接口）。
public actor BaiduPanClient: CloudDriveClient {
    public nonisolated let provider: CloudProvider = .baidu
    public nonisolated let rootFolder: CloudFolder

    public static let userAgent = "pan.baidu.com"
    public static let scope = "basic,netdisk"
    public static let pageSize = 100
    public static let invalidTokenErrnos: Set<Int> = [110, 111, -6, 31045, 31066]

    private static let deviceCodeEndpoint = "https://openapi.baidu.com/oauth/2.0/device/code"
    private static let tokenEndpoint = "https://openapi.baidu.com/oauth/2.0/token"
    private static let listEndpoint = "https://pan.baidu.com/rest/2.0/xpan/file"
    private static let mediaEndpoint = "https://pan.baidu.com/rest/2.0/xpan/multimedia"
    private static let nasEndpoint = "https://pan.baidu.com/rest/2.0/xpan/nas"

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
        let rootPath = credentials.normalizedRootPath()
        let name = rootPath == "/" ? "百度网盘" : (rootPath as NSString).lastPathComponent
        self.rootFolder = CloudFolder(id: rootPath, name: name.isEmpty ? "百度网盘" : name, path: rootPath)
    }

    // MARK: - 请求构造（纯函数，便于测试）

    private static func makeRequest(url: URL, method: String = "GET") -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private static func endpoint(_ base: String, queryItems: [URLQueryItem]) throws -> URL {
        guard var components = URLComponents(string: base) else { throw CloudDriveError.invalidResponse }
        components.queryItems = queryItems
        // URLComponents 不会把查询值里的 "+" 转义为 "%2B"，服务端会把它当空格解码；
        // 这里按 RFC 3986 把字面 "+" 显式编码，避免含 "+" 的目录/令牌被篡改。
        if let encoded = components.percentEncodedQuery {
            components.percentEncodedQuery = encoded.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = components.url else { throw CloudDriveError.invalidResponse }
        return url
    }

    public static func deviceCodeRequest(credentials: CloudCredentials) throws -> URLRequest {
        let trimmed = credentials.trimmed
        guard !trimmed.clientId.isEmpty else { throw CloudDriveError.notConfigured }
        let url = try endpoint(deviceCodeEndpoint, queryItems: [
            URLQueryItem(name: "response_type", value: "device_code"),
            URLQueryItem(name: "client_id", value: trimmed.clientId),
            URLQueryItem(name: "scope", value: scope)
        ])
        return makeRequest(url: url)
    }

    public static func deviceTokenRequest(credentials: CloudCredentials, deviceCode: String) throws -> URLRequest {
        let trimmed = credentials.trimmed
        guard trimmed.isComplete(for: .baidu) else { throw CloudDriveError.notConfigured }
        let url = try endpoint(tokenEndpoint, queryItems: [
            URLQueryItem(name: "grant_type", value: "device_token"),
            URLQueryItem(name: "code", value: deviceCode),
            URLQueryItem(name: "client_id", value: trimmed.clientId),
            URLQueryItem(name: "client_secret", value: trimmed.clientSecret)
        ])
        return makeRequest(url: url)
    }

    public static func refreshRequest(credentials: CloudCredentials, refreshToken: String) throws -> URLRequest {
        let trimmed = credentials.trimmed
        guard trimmed.isComplete(for: .baidu) else { throw CloudDriveError.notConfigured }
        let url = try endpoint(tokenEndpoint, queryItems: [
            URLQueryItem(name: "grant_type", value: "refresh_token"),
            URLQueryItem(name: "refresh_token", value: refreshToken),
            URLQueryItem(name: "client_id", value: trimmed.clientId),
            URLQueryItem(name: "client_secret", value: trimmed.clientSecret)
        ])
        return makeRequest(url: url)
    }

    public static func listRequest(accessToken: String, dir: String, start: Int, limit: Int = pageSize) throws -> URLRequest {
        let url = try endpoint(listEndpoint, queryItems: [
            URLQueryItem(name: "method", value: "list"),
            URLQueryItem(name: "access_token", value: accessToken),
            URLQueryItem(name: "dir", value: dir),
            URLQueryItem(name: "start", value: String(start)),
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "order", value: "name"),
            URLQueryItem(name: "desc", value: "0"),
            URLQueryItem(name: "web", value: "0")
        ])
        return makeRequest(url: url)
    }

    public static func fileMetaRequest(accessToken: String, fsId: String) throws -> URLRequest {
        guard let numericId = Int64(fsId) else { throw CloudDriveError.invalidResponse }
        let fsids = "[\(numericId)]"
        let url = try endpoint(mediaEndpoint, queryItems: [
            URLQueryItem(name: "method", value: "filemetas"),
            URLQueryItem(name: "access_token", value: accessToken),
            URLQueryItem(name: "fsids", value: fsids),
            URLQueryItem(name: "dlink", value: "1")
        ])
        return makeRequest(url: url)
    }

    /// 把 dlink 追加（并替换旧的）access_token，统一升级为 https。
    public static func authorizedDownloadURL(dlink: String, accessToken: String) throws -> URL {
        var link = dlink
        if link.hasPrefix("http://") {
            link = "https://" + link.dropFirst("http://".count)
        }
        guard var components = URLComponents(string: link) else { throw CloudDriveError.invalidResponse }
        var items = (components.queryItems ?? []).filter { $0.name != "access_token" }
        items.append(URLQueryItem(name: "access_token", value: accessToken))
        components.queryItems = items
        guard let url = components.url else { throw CloudDriveError.invalidResponse }
        return url
    }

    // MARK: - 解析与错误映射（纯函数，便于测试）

    public static func decodeRaw(_ data: Data) throws -> BaiduRaw {
        do {
            return try JSONDecoder().decode(BaiduRaw.self, from: data)
        } catch {
            throw CloudDriveError.invalidResponse
        }
    }

    public static func mapOAuthError(_ code: String, description: String?) -> CloudDriveError {
        switch code {
        case "access_denied":
            return .authorizationDenied(description ?? "用户拒绝授权。")
        case "expired_token":
            return .authorizationExpired("授权已过期，请重新获取。")
        case "invalid_grant":
            return .authorizationExpired("授权已失效，请重新登录百度网盘。")
        case "invalid_client", "unauthorized_client":
            return .invalidCredentials(description ?? "AppKey 或 SecretKey 不正确。")
        default:
            return .server(code: code, message: description ?? code)
        }
    }

    public static func apiError(errno: Int, errmsg: String?) -> CloudDriveError {
        let message = (errmsg?.isEmpty == false) ? (errmsg ?? "") : "错误码 \(errno)"
        switch errno {
        case -7:
            return .permissionDenied("百度网盘未授权访问该目录（\(message)）。2026 年起创建的应用默认只能访问 /apps/应用名称 目录，请把书籍放到该目录，并在「网盘导入」设置中把起始目录设为 /apps/应用名称。")
        case -9:
            return .notFound("目录或文件不存在（\(message)）。请检查起始目录是否正确。")
        case 20012:
            return .rateLimited(message)
        default:
            return .server(code: String(errno), message: message)
        }
    }

    public static func parseDeviceCode(_ data: Data) throws -> BaiduDeviceCode {
        let raw = try decodeRaw(data)
        if let error = raw.error, !error.isEmpty {
            throw mapOAuthError(error, description: raw.errorDescription)
        }
        guard let deviceCode = raw.deviceCode, !deviceCode.isEmpty,
              let userCode = raw.userCode, !userCode.isEmpty,
              let verification = raw.verificationURL,
              let verifyURL = URL(string: verification) else {
            throw CloudDriveError.invalidResponse
        }
        return BaiduDeviceCode(
            deviceCode: deviceCode,
            userCode: userCode,
            verificationURL: verifyURL,
            expiresIn: TimeInterval(raw.expiresIn ?? 300),
            interval: TimeInterval(raw.interval ?? 5)
        )
    }

    public static func parseTokenPoll(_ data: Data, now: Date = Date()) throws -> BaiduTokenPoll {
        let raw = try decodeRaw(data)
        if let error = raw.error, !error.isEmpty {
            switch error {
            case "authorization_pending":
                return .pending
            case "slow_down":
                return .slowDown
            default:
                throw mapOAuthError(error, description: raw.errorDescription)
            }
        }
        guard let token = raw.accessToken, !token.isEmpty else {
            throw CloudDriveError.invalidResponse
        }
        let expiresIn = TimeInterval(raw.expiresIn ?? 2592000)
        let session = CloudSession(
            accessToken: token,
            refreshToken: raw.refreshToken,
            expiresAt: now.addingTimeInterval(expiresIn),
            accountName: raw.netdiskName ?? raw.baiduName,
            scope: raw.scope
        )
        return .authorized(session)
    }

    public static func parseList(_ data: Data, start: Int, limit: Int = pageSize) throws -> CloudPage {
        let raw = try decodeRaw(data)
        if let error = raw.error, !error.isEmpty {
            throw mapOAuthError(error, description: raw.errorDescription)
        }
        if let errno = raw.errno, errno != 0 {
            throw apiError(errno: errno, errmsg: raw.errmsg)
        }
        let items = raw.list ?? []
        let entries: [CloudEntry] = items.compactMap { item in
            // 缺少 fs_id 的条目无法构造文件元信息/下载请求，跳过而不是退化成名称 ID。
            guard let fsId = item.fsId else { return nil }
            let fallbackName = item.path.map { ($0 as NSString).lastPathComponent }
            guard let name = item.serverFilename ?? fallbackName, !name.isEmpty else { return nil }
            let modified = item.serverMtime.map { Date(timeIntervalSince1970: TimeInterval($0)) }
            return CloudEntry(
                id: String(fsId),
                name: name,
                isDirectory: (item.isDir ?? 0) == 1,
                size: item.size ?? 0,
                modifiedAt: modified,
                path: item.path
            )
        }
        let next = (items.count >= limit && !items.isEmpty) ? String(start + items.count) : nil
        return CloudPage(entries: entries, nextMarker: next)
    }

    public static func parseDlink(_ data: Data, fsId: String) throws -> String {
        let raw = try decodeRaw(data)
        if let error = raw.error, !error.isEmpty {
            throw mapOAuthError(error, description: raw.errorDescription)
        }
        if let errno = raw.errno, errno != 0 {
            throw apiError(errno: errno, errmsg: raw.errmsg)
        }
        let item = raw.list?.first(where: { $0.fsId.map(String.init) == fsId }) ?? raw.list?.first
        guard let dlink = item?.dlink, !dlink.isEmpty else {
            throw CloudDriveError.invalidResponse
        }
        return dlink
    }

    // MARK: - 授权

    public func requestDeviceCode() async throws -> BaiduDeviceCode {
        let request = try Self.deviceCodeRequest(credentials: credentials)
        let (data, response) = try await transport.send(request)
        if let error = Self.httpFailure(data: data, response: response) {
            throw error
        }
        return try Self.parseDeviceCode(data)
    }

    public func pollDeviceToken(_ deviceCode: String) async throws -> BaiduTokenPoll {
        let request = try Self.deviceTokenRequest(credentials: credentials, deviceCode: deviceCode)
        let (data, response) = try await transport.send(request)
        // 先看响应体里的 OAuth 错误码（如 expired_token / access_denied），再看 HTTP 状态码，最后才解析令牌。
        let raw = try? Self.decodeRaw(data)
        if let raw, let error = raw.error, !error.isEmpty {
            throw Self.mapOAuthError(error, description: raw.errorDescription ?? raw.errmsg)
        }
        if !(200..<300).contains(response.statusCode) {
            if let raw, let errno = raw.errno, errno != 0 {
                throw Self.apiError(errno: errno, errmsg: raw.errmsg)
            }
            if response.statusCode == 429 {
                throw CloudDriveError.rateLimited(HTTPURLResponse.localizedString(forStatusCode: response.statusCode))
            }
            throw CloudDriveError.server(
                code: String(response.statusCode),
                message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )
        }
        let poll = try Self.parseTokenPoll(data, now: now())
        if case .authorized(var session) = poll {
            session.clientId = credentials.trimmed.clientId
            if session.accountName == nil {
                session.accountName = store.session(for: .baidu)?.accountName
            }
            store.saveSession(session, for: .baidu)
            return .authorized(session)
        }
        return poll
    }

    /// 获取当前账号昵称，失败不影响主流程。
    public func refreshAccountName() async -> String? {
        guard let token = try? await validAccessToken() else { return nil }
        guard let url = try? Self.endpoint(Self.nasEndpoint, queryItems: [
            URLQueryItem(name: "method", value: "uinfo"),
            URLQueryItem(name: "access_token", value: token),
            URLQueryItem(name: "vip_version", value: "2")
        ]) else { return nil }
        let request = Self.makeRequest(url: url)
        guard let (data, response) = try? await transport.send(request),
              (200..<300).contains(response.statusCode),
              let raw = try? Self.decodeRaw(data),
              (raw.errno ?? 0) == 0 else { return nil }
        let name = [raw.netdiskName, raw.baiduName]
            .compactMap { $0 }
            .first { !$0.isEmpty }
        if let name, var session = store.session(for: .baidu) {
            session.accountName = name
            store.saveSession(session, for: .baidu)
        }
        return name
    }

    // MARK: - 目录与下载

    public func list(folder: CloudFolder, marker: String?) async throws -> CloudPage {
        let start = Int(marker ?? "0") ?? 0
        let dir = folder.path ?? folder.id
        let token = try await validAccessToken()
        do {
            let page = try await fetchList(dir: dir, start: start, token: token)
            return normalizeMarker(page, marker: marker)
        } catch is BaiduTokenExpired {
            let refreshed = try await accessToken(forceRefresh: true, failedToken: token)
            do {
                let page = try await fetchList(dir: dir, start: start, token: refreshed)
                return normalizeMarker(page, marker: marker)
            } catch is BaiduTokenExpired {
                store.clearSession(for: .baidu, ifMatchingAccessToken: refreshed)
                throw CloudDriveError.authorizationExpired("登录已过期，请重新授权百度网盘。")
            }
        }
    }

    private func normalizeMarker(_ page: CloudPage, marker: String?) -> CloudPage {
        if let marker, page.nextMarker == marker {
            return CloudPage(entries: page.entries, nextMarker: nil)
        }
        return page
    }

    private func fetchList(dir: String, start: Int, token: String) async throws -> CloudPage {
        let request = try Self.listRequest(accessToken: token, dir: dir, start: start)
        let (data, response) = try await transport.send(request)
        if let raw = try? Self.decodeRaw(data) {
            try Self.throwIfTokenExpired(raw)
        }
        if let error = Self.httpFailure(data: data, response: response) {
            throw error
        }
        return try Self.parseList(data, start: start)
    }

    public func downloadRequest(for entry: CloudEntry) async throws -> URLRequest {
        let token = try await validAccessToken()
        do {
            return try await buildDownloadRequest(for: entry, token: token)
        } catch is BaiduTokenExpired {
            let refreshed = try await accessToken(forceRefresh: true, failedToken: token)
            do {
                return try await buildDownloadRequest(for: entry, token: refreshed)
            } catch is BaiduTokenExpired {
                store.clearSession(for: .baidu, ifMatchingAccessToken: refreshed)
                throw CloudDriveError.authorizationExpired("登录已过期，请重新授权百度网盘。")
            }
        }
    }

    private func buildDownloadRequest(for entry: CloudEntry, token: String) async throws -> URLRequest {
        let metaRequest = try Self.fileMetaRequest(accessToken: token, fsId: entry.id)
        let (data, response) = try await transport.send(metaRequest)
        if let raw = try? Self.decodeRaw(data) {
            try Self.throwIfTokenExpired(raw)
        }
        if let error = Self.httpFailure(data: data, response: response) {
            throw error
        }
        let dlink = try Self.parseDlink(data, fsId: entry.id)
        let fileURL = try Self.authorizedDownloadURL(dlink: dlink, accessToken: token)
        var request = URLRequest(url: fileURL)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func throwIfTokenExpired(_ raw: BaiduRaw) throws {
        if let errno = raw.errno, invalidTokenErrnos.contains(errno) {
            throw BaiduTokenExpired()
        }
        if let error = raw.error, error == "invalid_token" || error == "expired_token" {
            throw BaiduTokenExpired()
        }
    }

    // MARK: - 令牌管理

    private func validAccessToken() async throws -> String {
        guard let session = store.session(for: .baidu), !session.accessToken.isEmpty else {
            throw CloudDriveError.authorizationRequired
        }
        if session.isExpired(at: now()) {
            return try await accessToken(forceRefresh: true, failedToken: nil)
        }
        return session.accessToken
    }

    /// 取可用访问令牌。forceRefresh 且传入 failedToken 时，若钥匙串里已是另一客户端刷新出的新令牌（与失败请求使用的不同且未过期），直接使用新值，避免重复刷新与误删新会话。
    private func accessToken(forceRefresh: Bool, failedToken: String?) async throws -> String {
        if let current = store.session(for: .baidu), !current.accessToken.isEmpty, !current.isExpired(at: now()) {
            if !forceRefresh || failedToken == nil || current.accessToken != failedToken {
                return current.accessToken
            }
        }
        if let refreshTask {
            return try await refreshTask.value
        }
        guard let session = store.session(for: .baidu), session.canRefresh else {
            if let current = store.session(for: .baidu) {
                store.clearSession(for: .baidu, ifMatchingAccessToken: current.accessToken)
            }
            throw CloudDriveError.authorizationRequired
        }
        let key = "baidu|\(credentials.trimmed.clientId)"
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
        if let current = store.session(for: .baidu), !current.accessToken.isEmpty, !current.isExpired(at: now()) {
            if !forceRefresh || failedToken == nil || current.accessToken != failedToken {
                return current.accessToken
            }
        }
        guard let session = store.session(for: .baidu),
              let refreshToken = session.refreshToken, !refreshToken.isEmpty else {
            if let current = store.session(for: .baidu) {
                store.clearSession(for: .baidu, ifMatchingAccessToken: current.accessToken)
            }
            throw CloudDriveError.authorizationRequired
        }
        let request = try Self.refreshRequest(credentials: credentials, refreshToken: refreshToken)
        let (data, response) = try await transport.send(request)
        if let raw = try? Self.decodeRaw(data), let error = raw.error, !error.isEmpty {
            let mapped = Self.mapOAuthError(error, description: raw.errorDescription)
            switch mapped {
            case .authorizationExpired, .authorizationDenied:
                store.clearSession(for: .baidu, ifMatchingRefreshToken: refreshToken)
            default:
                break
            }
            throw mapped
        }
        if let error = Self.httpFailure(data: data, response: response) {
            throw error
        }
        let raw = try Self.decodeRaw(data)
        guard let token = raw.accessToken, !token.isEmpty else {
            throw CloudDriveError.invalidResponse
        }
        let expiresIn = TimeInterval(raw.expiresIn ?? 2592000)
        // 保存前重读钥匙串里的最新会话，只合并本次刷新的令牌字段，避免覆盖并发写入的账号名/存储盘选择；
        // 若会话已被退出登录清除，则不重新写回。
        guard var updated = store.session(for: .baidu) else {
            throw CloudDriveError.authorizationRequired
        }
        updated.accessToken = token
        if let newRefresh = raw.refreshToken, !newRefresh.isEmpty {
            updated.refreshToken = newRefresh
        }
        updated.expiresAt = now().addingTimeInterval(expiresIn)
        if updated.clientId?.isEmpty != false {
            updated.clientId = credentials.trimmed.clientId
        }
        if let scope = raw.scope {
            updated.scope = scope
        }
        store.saveSession(updated, for: .baidu)
        return token
    }

    // MARK: - HTTP 错误

    private static func httpFailure(data: Data, response: HTTPURLResponse) -> CloudDriveError? {
        if let raw = try? decodeRaw(data), let error = raw.error, !error.isEmpty {
            return mapOAuthError(error, description: raw.errorDescription)
        }
        if !(200..<300).contains(response.statusCode) {
            return .server(
                code: String(response.statusCode),
                message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )
        }
        return nil
    }
}

public struct BaiduTokenExpired: Error {}
