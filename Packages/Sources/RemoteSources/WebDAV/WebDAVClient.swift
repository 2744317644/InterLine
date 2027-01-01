import Foundation

/// WebDAV 网络传输抽象（生产环境走 `URLSessionWebDAVTransport`，单测可注入 Mock）。
public protocol WebDAVHTTPTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
    func upload(_ request: URLRequest, fromFile fileURL: URL) async throws -> (Data, HTTPURLResponse)
    func download(
        _ request: URLRequest,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws
}

/// 生产环境 WebDAV 传输器：
/// - 支持 Basic 与 Digest 认证；
/// - 跨 Host 302 重定向（如 AList / OpenList 跳向 OSS/S3 直链）自动剥离 `Authorization` 头，防 400/403 与凭证泄露；
/// - 支持单服务器可选「信任自签名 HTTPS 证书」（默认关闭）；
/// - 大文件下载与上传全程流式落盘/读盘，内存恒定。
public final class URLSessionWebDAVTransport: NSObject, WebDAVHTTPTransport, @unchecked Sendable {
    private let username: String
    private let password: String
    private let originalHost: String?
    private let originalScheme: String?
    private let originalPort: Int?
    private let allowUntrustedCertificate: Bool

    public init(
        username: String,
        password: String,
        originalHost: String?,
        originalScheme: String? = nil,
        originalPort: Int? = nil,
        allowUntrustedCertificate: Bool = false
    ) {
        self.username = username
        self.password = password
        self.originalHost = originalHost?.lowercased()
        self.originalScheme = originalScheme?.lowercased()
        self.originalPort = originalPort
        self.allowUntrustedCertificate = allowUntrustedCertificate
    }

    private func makeSession(timeoutForResource: TimeInterval = 120) -> (URLSession, SessionDelegate) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = timeoutForResource
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        let delegate = SessionDelegate(
            username: username,
            password: password,
            originalHost: originalHost,
            originalScheme: originalScheme,
            originalPort: originalPort,
            allowUntrustedCertificate: allowUntrustedCertificate
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        return (session, delegate)
    }

    /// 复用的会话：避免每次轻量请求都新建 URLSession。
    private lazy var sharedSession: (URLSession, SessionDelegate) = {
        makeSession(timeoutForResource: 3600)
    }()

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (session, _) = sharedSession
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw WebDAVError.network("服务器未返回有效的 HTTP 响应。")
            }
            return (data, http)
        } catch let error as WebDAVError {
            throw error
        } catch is CancellationError {
            throw WebDAVError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw WebDAVError.cancelled
        } catch let error as URLError where error.code == .appTransportSecurityRequiresSecureConnection {
            throw WebDAVError.network("iOS 安全策略禁止明文 HTTP 连接；公网服务器请改用 HTTPS（局域网地址可在系统设置中放行）。")
        } catch {
            throw WebDAVError.network(error.localizedDescription)
        }
    }

    public func upload(_ request: URLRequest, fromFile fileURL: URL) async throws -> (Data, HTTPURLResponse) {
        let (session, _) = sharedSession
        do {
            let (data, response) = try await session.upload(for: request, fromFile: fileURL)
            guard let http = response as? HTTPURLResponse else {
                throw WebDAVError.network("服务器未返回有效的 HTTP 响应。")
            }
            return (data, http)
        } catch let error as WebDAVError {
            throw error
        } catch is CancellationError {
            throw WebDAVError.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw WebDAVError.cancelled
        } catch let error as URLError where error.code == .appTransportSecurityRequiresSecureConnection {
            throw WebDAVError.network("iOS 安全策略禁止明文 HTTP 连接；公网服务器请改用 HTTPS（局域网地址可在系统设置中放行）。")
        } catch {
            throw WebDAVError.network(error.localizedDescription)
        }
    }

    public func download(
        _ request: URLRequest,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let downloader = StreamingDownloader(
            request: request,
            destination: destination,
            username: username,
            password: password,
            originalHost: originalHost,
            originalScheme: originalScheme,
            originalPort: originalPort,
            allowUntrustedCertificate: allowUntrustedCertificate,
            progress: progress
        )
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                downloader.start(continuation)
            }
        } onCancel: {
            downloader.cancel()
        }
    }

    /// 跨 Host 重定向剥离 `Authorization` 头（供单测直接验证安全逻辑）。
    public static func redirectedRequest(
        proposed: URLRequest,
        originalHost: String?,
        originalScheme: String? = nil,
        originalPort: Int? = nil
    ) -> URLRequest {
        guard let originalHost = originalHost?.lowercased(),
              let targetURL = proposed.url,
              let targetHost = targetURL.host?.lowercased() else {
            return proposed
        }
        let targetScheme = targetURL.scheme?.lowercased()
        let targetPort = targetURL.port ?? (targetScheme == "https" ? 443 : targetScheme == "http" ? 80 : nil)
        let expectedPort = originalPort ?? (originalScheme?.lowercased() == "https" ? 443 : originalScheme?.lowercased() == "http" ? 80 : nil)
        let sameOrigin = targetHost == originalHost
            && (originalScheme == nil || targetScheme == originalScheme?.lowercased())
            && (expectedPort == nil || targetPort == expectedPort)
            && !(originalScheme?.lowercased() == "https" && targetScheme == "http")
        guard !sameOrigin else { return proposed }
        var sanitized = proposed
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        return sanitized
    }

    private final class SessionDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        let username: String
        let password: String
        let originalHost: String?
        let originalScheme: String?
        let originalPort: Int?
        let allowUntrustedCertificate: Bool

        init(username: String, password: String, originalHost: String?, originalScheme: String?, originalPort: Int?, allowUntrustedCertificate: Bool) {
            self.username = username
            self.password = password
            self.originalHost = originalHost
            self.originalScheme = originalScheme
            self.originalPort = originalPort
            self.allowUntrustedCertificate = allowUntrustedCertificate
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            let sanitized = URLSessionWebDAVTransport.redirectedRequest(
                proposed: request,
                originalHost: originalHost,
                originalScheme: originalScheme,
                originalPort: originalPort
            )
            completionHandler(sanitized)
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let method = challenge.protectionSpace.authenticationMethod
            if method == NSURLAuthenticationMethodServerTrust,
               allowUntrustedCertificate,
               challenge.protectionSpace.host.lowercased() == originalHost?.lowercased(),
               (originalPort == nil || challenge.protectionSpace.port == originalPort),
               let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
                return
            }
            if (method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest),
               challenge.previousFailureCount == 0,
               !username.isEmpty {
                let credential = URLCredential(user: username, password: password, persistence: .none)
                completionHandler(.useCredential, credential)
                return
            }
            completionHandler(.performDefaultHandling, nil)
        }
    }

    private final class StreamingDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let request: URLRequest
        private let destination: URL
        private let username: String
        private let password: String
        private let originalHost: String?
        private let originalScheme: String?
        private let originalPort: Int?
        private let allowUntrustedCertificate: Bool
        private let progressHandler: @Sendable (Int64, Int64?) -> Void
        private let lock = NSLock()
        private var session: URLSession?
        private var task: URLSessionDownloadTask?
        private var continuation: CheckedContinuation<Void, Error>?
        private var isFinished = false
        private var isCancelled = false
        private var lastProgressAt = Date.distantPast

        init(
            request: URLRequest,
            destination: URL,
            username: String,
            password: String,
            originalHost: String?,
            originalScheme: String?,
            originalPort: Int?,
            allowUntrustedCertificate: Bool,
            progress: @escaping @Sendable (Int64, Int64?) -> Void
        ) {
            self.request = request
            self.destination = destination
            self.username = username
            self.password = password
            self.originalHost = originalHost
            self.originalScheme = originalScheme
            self.originalPort = originalPort
            self.allowUntrustedCertificate = allowUntrustedCertificate
            self.progressHandler = progress
        }

        func start(_ continuation: CheckedContinuation<Void, Error>) {
            lock.lock()
            if isCancelled {
                lock.unlock()
                continuation.resume(throwing: WebDAVError.cancelled)
                return
            }
            self.continuation = continuation
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 30
            config.timeoutIntervalForResource = 3600
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            let queue = OperationQueue()
            queue.maxConcurrentOperationCount = 1
            let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
            let task = session.downloadTask(with: request)
            self.session = session
            self.task = task
            lock.unlock()
            task.resume()
        }

        func cancel() {
            lock.lock()
            isCancelled = true
            let task = self.task
            lock.unlock()
            task?.cancel()
        }

        private func finish(_ result: Result<Void, Error>) {
            lock.lock()
            if isFinished {
                lock.unlock()
                return
            }
            isFinished = true
            let cont = continuation
            continuation = nil
            let s = session
            session = nil
            task = nil
            lock.unlock()
            s?.finishTasksAndInvalidate()
            cont?.resume(with: result)
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(URLSessionWebDAVTransport.redirectedRequest(
                proposed: request,
                originalHost: originalHost,
                originalScheme: originalScheme,
                originalPort: originalPort
            ))
        }

        func urlSession(
            _ session: URLSession,
            task: URLSessionTask,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let method = challenge.protectionSpace.authenticationMethod
            if method == NSURLAuthenticationMethodServerTrust,
               allowUntrustedCertificate,
               challenge.protectionSpace.host.lowercased() == originalHost?.lowercased(),
               (originalPort == nil || challenge.protectionSpace.port == originalPort),
               let trust = challenge.protectionSpace.serverTrust {
                completionHandler(.useCredential, URLCredential(trust: trust))
                return
            }
            if (method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest),
               challenge.previousFailureCount == 0,
               !username.isEmpty {
                completionHandler(.useCredential, URLCredential(user: username, password: password, persistence: .none))
                return
            }
            completionHandler(.performDefaultHandling, nil)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            let now = Date()
            if now.timeIntervalSince(lastProgressAt) < 0.08 && totalBytesWritten != totalBytesExpectedToWrite {
                return
            }
            lastProgressAt = now
            let expected: Int64? = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
            progressHandler(totalBytesWritten, expected)
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didFinishDownloadingTo location: URL
        ) {
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                finish(.failure(WebDAVClient.mapHTTPStatus(http.statusCode, path: destination.lastPathComponent, body: nil)))
                return
            }
            do {
                let fm = FileManager.default
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                if fm.fileExists(atPath: destination.path) {
                    try fm.removeItem(at: destination)
                }
                try fm.moveItem(at: location, to: destination)
                let size = ((try? fm.attributesOfItem(atPath: destination.path)[.size]) as? NSNumber)?.int64Value ?? 0
                progressHandler(size, size > 0 ? size : nil)
                finish(.success(()))
            } catch {
                finish(.failure(WebDAVError.network(error.localizedDescription)))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error {
                if let urlError = error as? URLError, urlError.code == .cancelled {
                    finish(.failure(WebDAVError.cancelled))
                } else if let urlError = error as? URLError, urlError.code == .appTransportSecurityRequiresSecureConnection {
                    finish(.failure(WebDAVError.network("iOS 安全策略禁止明文 HTTP 连接；公网服务器请改用 HTTPS（局域网地址可在系统设置中放行）。")))
                } else {
                    finish(.failure(WebDAVError.network(error.localizedDescription)))
                }
            } else {
                finish(.failure(WebDAVError.network("下载未生成有效文件。")))
            }
        }
    }
}

/// 纯 Swift WebDAV 客户端（RFC 4918）：支持目录列举、连通测试、递归建目录、流式上传/下载与 429 退避重试。
public final class WebDAVClient: Sendable {
    public let server: WebDAVServer
    private let baseURL: URL
    private let authHeader: String?
    private let transport: WebDAVHTTPTransport

    private static let propfindBody = Data("""
    <?xml version="1.0" encoding="utf-8"?>
    <d:propfind xmlns:d="DAV:">
      <d:prop>
        <d:displayname/>
        <d:getcontentlength/>
        <d:getlastmodified/>
        <d:getetag/>
        <d:resourcetype/>
      </d:prop>
    </d:propfind>
    """.utf8)

    public init(
        server: WebDAVServer,
        password: String,
        transport: WebDAVHTTPTransport? = nil
    ) throws {
        guard let url = server.normalizedBaseURL() else {
            throw WebDAVError.invalidURL
        }
        self.server = server.trimmed
        self.baseURL = url
        if !server.username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !password.isEmpty {
            let raw = "\(server.username.trimmingCharacters(in: .whitespacesAndNewlines)):\(password)"
            self.authHeader = "Basic \(Data(raw.utf8).base64EncodedString())"
        } else {
            self.authHeader = nil
        }
        self.transport = transport ?? URLSessionWebDAVTransport(
            username: server.username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password,
            originalHost: url.host,
            originalScheme: url.scheme,
            originalPort: url.port,
            allowUntrustedCertificate: server.allowUntrustedCertificate
        )
    }

    public func url(forPath path: String, trailingSlash: Bool = false) throws -> URL {
        let normalized = WebDAVServer.normalizePath(path, defaultPath: "/")
        var result = baseURL
        let segments = normalized.split(separator: "/").map(String.init)
        for segment in segments {
            result.appendPathComponent(segment, isDirectory: false)
        }
        if trailingSlash && !result.absoluteString.hasSuffix("/") {
            if let withSlash = URL(string: result.absoluteString + "/") {
                return withSlash
            }
        }
        return result
    }

    public func makeRequest(method: String, path: String, trailingSlash: Bool = false) throws -> URLRequest {
        var request = URLRequest(url: try url(forPath: path, trailingSlash: trailingSlash))
        request.httpMethod = method
        if let authHeader {
            request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        }
        return request
    }

    /// 测试服务器连通性与鉴权（对起始目录发 `PROPFIND Depth: 0`）。
    public func testConnection() async throws {
        let root = server.normalizedRootPath
        var request = try makeRequest(method: "PROPFIND", path: root, trailingSlash: true)
        request.setValue("0", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody
        let (data, http) = try await sendWithRateLimitRetry(request)
        guard (200...299).contains(http.statusCode) else {
            throw Self.mapHTTPStatus(http.statusCode, path: root, body: data)
        }
    }

    /// 列举指定目录下的子文件与子文件夹（`PROPFIND Depth: 1`）。
    public func listDirectory(at path: String) async throws -> [WebDAVEntry] {
        let normalized = WebDAVServer.normalizePath(path, defaultPath: "/")
        var request = try makeRequest(method: "PROPFIND", path: normalized, trailingSlash: true)
        request.setValue("1", forHTTPHeaderField: "Depth")
        request.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.propfindBody
        let (data, http) = try await sendWithRateLimitRetry(request)
        guard (200...299).contains(http.statusCode) else {
            throw Self.mapHTTPStatus(http.statusCode, path: normalized, body: data)
        }
        return try WebDAVXMLParser.parseEntries(
            from: data,
            baseURL: baseURL,
            requestedDirectoryPath: normalized
        )
    }

    /// 逐级确保远端目录存在（405 Method Not Allowed / 201 / 200 / 204 均视为已就绪）。
    public func ensureDirectory(at path: String) async throws {
        let normalized = WebDAVServer.normalizePath(path, defaultPath: "/")
        guard normalized != "/" else { return }
        let segments = normalized.split(separator: "/").map(String.init)
        var current = ""
        for segment in segments {
            current += "/\(segment)"
            let request = try makeRequest(method: "MKCOL", path: current, trailingSlash: true)
            let (data, http) = try await sendWithRateLimitRetry(request)
            // 201 创建成功，405/301/200/204 目录已存在，其余错误上报。
            if (200...299).contains(http.statusCode) || http.statusCode == 405 || http.statusCode == 301 {
                continue
            }
            throw Self.mapHTTPStatus(http.statusCode, path: current, body: data)
        }
    }

    /// 下载轻量数据文件（如 JSON 同步清单）；远端不存在（404）返回 nil。
    public func downloadDataIfPresent(at path: String) async throws -> Data? {
        try await downloadDataWithETagIfPresent(at: path)?.data
    }

    /// 下载轻量数据文件并返回 ETag（用于条件写）；远端不存在（404）返回 nil。
    public func downloadDataWithETagIfPresent(at path: String) async throws -> (data: Data, etag: String?)? {
        let request = try makeRequest(method: "GET", path: path)
        let (data, http) = try await sendWithRateLimitRetry(request)
        if http.statusCode == 404 { return nil }
        guard (200...299).contains(http.statusCode) else {
            throw Self.mapHTTPStatus(http.statusCode, path: path, body: data)
        }
        let etag = http.value(forHTTPHeaderField: "ETag")?.trimmingCharacters(in: .whitespacesAndNewlines)
        return (data, etag?.isEmpty == false ? etag : nil)
    }

    /// 上传轻量数据（如 JSON 同步清单）。
    public func uploadData(
        _ data: Data,
        to path: String,
        contentType: String = "application/json; charset=utf-8",
        ifMatch etag: String? = nil,
        createOnly: Bool = false
    ) async throws {
        var request = try makeRequest(method: "PUT", path: path)
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        if let etag, !etag.isEmpty {
            request.setValue(etag, forHTTPHeaderField: "If-Match")
        } else if createOnly {
            request.setValue("*", forHTTPHeaderField: "If-None-Match")
        }
        request.httpBody = data
        let (respData, http) = try await sendWithRateLimitRetry(request)
        guard (200...299).contains(http.statusCode) else {
            throw Self.mapHTTPStatus(http.statusCode, path: path, body: respData)
        }
    }

    /// 流式上传本地大文件（原书/封面/字体），内存占用恒定。
    public func uploadFile(from fileURL: URL, to path: String, contentType: String = "application/octet-stream") async throws {
        var request = try makeRequest(method: "PUT", path: path)
        request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        let (respData, http) = try await uploadWithRateLimitRetry(request, fromFile: fileURL)
        guard (200...299).contains(http.statusCode) else {
            throw Self.mapHTTPStatus(http.statusCode, path: path, body: respData)
        }
    }

    /// 先上传到 `.part` 再 MOVE 覆盖目标路径，避免远端留下半个文件。
    public func uploadFileAtomically(
        from fileURL: URL,
        to path: String,
        contentType: String = "application/octet-stream"
    ) async throws {
        let partPath = path + ".part"
        try await uploadFile(from: fileURL, to: partPath, contentType: contentType)
        try await move(from: partPath, to: path, overwrite: true)
    }

    /// WebDAV MOVE（用于原子替换与损坏文件改名备份）。
    public func move(from source: String, to destination: String, overwrite: Bool = true) async throws {
        var request = try makeRequest(method: "MOVE", path: source)
        request.setValue(try url(forPath: destination).absoluteString, forHTTPHeaderField: "Destination")
        request.setValue(overwrite ? "T" : "F", forHTTPHeaderField: "Overwrite")
        let (respData, http) = try await sendWithRateLimitRetry(request)
        guard (200...299).contains(http.statusCode) else {
            throw Self.mapHTTPStatus(http.statusCode, path: destination, body: respData)
        }
    }

    /// 流式下载文件到本地目标路径并回报进度。
    public func downloadFile(
        at path: String,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void = { _, _ in }
    ) async throws {
        let request = try makeRequest(method: "GET", path: path)
        let delaysMs = [600, 1500]
        var attempt = 0
        while true {
            do {
                try await transport.download(request, to: destination, progress: progress)
                return
            } catch WebDAVError.rateLimited where attempt < delaysMs.count {
                try await Task.sleep(for: .milliseconds(delaysMs[attempt]))
                attempt += 1
            }
        }
    }

    /// 针对坚果云等严格限流服务的 429 自动退避重试（最多重试 2 次）。
    private func sendWithRateLimitRetry(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let delaysMs = [600, 1500]
        var attempt = 0
        while true {
            let (data, http) = try await transport.send(request)
            if http.statusCode == 429, attempt < delaysMs.count {
                let waitMs = Self.retryAfterDelay(http.value(forHTTPHeaderField: "Retry-After"))
                    .map { Int($0 * 1000) } ?? delaysMs[attempt]
                attempt += 1
                try await Task.sleep(for: .milliseconds(waitMs))
                continue
            }
            return (data, http)
        }
    }

    private func uploadWithRateLimitRetry(
        _ request: URLRequest,
        fromFile fileURL: URL
    ) async throws -> (Data, HTTPURLResponse) {
        let delaysMs = [600, 1500]
        var attempt = 0
        while true {
            let (data, http) = try await transport.upload(request, fromFile: fileURL)
            if http.statusCode == 429, attempt < delaysMs.count {
                let waitMs = Self.retryAfterDelay(http.value(forHTTPHeaderField: "Retry-After"))
                    .map { Int($0 * 1000) } ?? delaysMs[attempt]
                attempt += 1
                try await Task.sleep(for: .milliseconds(waitMs))
                continue
            }
            return (data, http)
        }
    }

    /// 解析 `Retry-After`（秒数或 HTTP 日期），夹取到 0...60 秒，避免超大值溢出。
    public static func retryAfterDelay(_ header: String?, now: Date = Date()) -> TimeInterval? {
        guard let raw = header?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let seconds = Double(raw), seconds.isFinite {
            return min(max(seconds, 0), 60)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE',' dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: raw) {
            return min(max(date.timeIntervalSince(now), 0), 60)
        }
        return nil
    }

    public static func mapHTTPStatus(_ code: Int, path: String, body: Data?) -> WebDAVError {
        let snippet = body
            .flatMap { String(data: $0.prefix(200), encoding: .utf8) }?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        switch code {
        case 401:
            return .authenticationFailed
        case 403:
            return .forbidden(snippet)
        case 404:
            return .notFound(path)
        case 409:
            return .conflict(snippet)
        case 412:
            return .preconditionFailed
        case 429:
            return .rateLimited
        default:
            return .server(statusCode: code, message: snippet)
        }
    }
}
