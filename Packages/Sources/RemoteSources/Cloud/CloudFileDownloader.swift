import Foundation
import CryptoKit

/// 流式下载到临时文件：内存占用恒定、支持进度回调、任务取消、断点续传与完整性校验。
public final class CloudFileDownloader: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct PendingRetry {
        let delay: TimeInterval
        let rangeFrom: Int64?
    }

    private struct ContentRange {
        let start: Int64
        let end: Int64?
        let total: Int64?
    }

    private let request: URLRequest
    private let destination: URL
    private let expectedSize: Int64?
    private let expectedSHA256: String?
    private let configuration: URLSessionConfiguration
    private let retryPolicy: CloudRetryPolicy
    private let progressHandler: @Sendable (Int64, Int64?) -> Void
    private let lock = NSLock()

    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var continuation: CheckedContinuation<Void, Error>?
    private var isFinished = false
    private var isCancelled = false
    private var lastProgressAt = Date.distantPast

    private var fileHandle: FileHandle?
    private var retryCount = 0
    private var pendingRetry: PendingRetry?
    private var responseStatusCode: Int?
    private var attemptRangeStart: Int64 = 0
    private var receivedInAttempt: Int64 = 0
    private var expectedTotal: Int64?

    private var partURL: URL {
        URL(fileURLWithPath: destination.path + ".part")
    }

    private init(
        request: URLRequest,
        destination: URL,
        expectedSize: Int64?,
        expectedSHA256: String?,
        configuration: URLSessionConfiguration,
        retryPolicy: CloudRetryPolicy,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) {
        self.request = request
        self.destination = destination
        self.expectedSize = expectedSize
        self.expectedSHA256 = expectedSHA256
        self.configuration = configuration
        self.retryPolicy = retryPolicy
        self.progressHandler = progress
    }

    public static func download(
        _ request: URLRequest,
        to destination: URL,
        expectedSize: Int64? = nil,
        expectedSHA256: String? = nil,
        configuration: URLSessionConfiguration? = nil,
        retryPolicy: CloudRetryPolicy = .default,
        progress: @escaping @Sendable (Int64, Int64?) -> Void = { _, _ in }
    ) async throws {
        let config: URLSessionConfiguration
        if let configuration {
            config = configuration
        } else {
            let ephemeral = URLSessionConfiguration.ephemeral
            ephemeral.timeoutIntervalForRequest = max(retryPolicy.requestTimeout, 30)
            ephemeral.timeoutIntervalForResource = 3600
            ephemeral.requestCachePolicy = .reloadIgnoringLocalCacheData
            config = ephemeral
        }
        let downloader = CloudFileDownloader(
            request: request,
            destination: destination,
            expectedSize: expectedSize,
            expectedSHA256: expectedSHA256,
            configuration: config,
            retryPolicy: retryPolicy,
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

    private func start(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        if isCancelled {
            lock.unlock()
            continuation.resume(throwing: CloudDriveError.cancelled)
            return
        }
        self.continuation = continuation
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        self.session = session
        lock.unlock()
        startAttempt(rangeFrom: nil)
    }

    private func startAttempt(rangeFrom: Int64?) {
        lock.lock()
        let cancelled = isCancelled
        let finished = isFinished
        lock.unlock()
        if cancelled {
            cleanupPart()
            finish(.failure(CloudDriveError.cancelled))
            return
        }
        guard !finished else { return }

        var attemptRequest = request
        var resumeFrom: Int64 = 0
        if let rangeFrom, rangeFrom > 0, fileSize(at: partURL) == rangeFrom {
            attemptRequest.setValue("bytes=\(rangeFrom)-", forHTTPHeaderField: "Range")
            resumeFrom = rangeFrom
        } else {
            try? FileManager.default.removeItem(at: partURL)
        }

        lock.lock()
        attemptRangeStart = resumeFrom
        receivedInAttempt = 0
        expectedTotal = nil
        responseStatusCode = nil
        lock.unlock()

        let newTask = session?.dataTask(with: attemptRequest)
        lock.lock()
        if isCancelled || isFinished {
            lock.unlock()
            newTask?.cancel()
            if isCancelled {
                cleanupPart()
                finish(.failure(CloudDriveError.cancelled))
            }
            return
        }
        task = newTask
        lock.unlock()
        newTask?.resume()
    }

    private func cancel() {
        lock.lock()
        isCancelled = true
        let task = self.task
        let hadPendingRetry = pendingRetry != nil
        pendingRetry = nil
        lock.unlock()
        task?.cancel()
        if hadPendingRetry {
            cleanupPart()
            finish(.failure(CloudDriveError.cancelled))
        }
    }

    private func finish(_ result: Result<Void, Error>) {
        lock.lock()
        if isFinished {
            lock.unlock()
            return
        }
        isFinished = true
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        self.task = nil
        let handle = fileHandle
        fileHandle = nil
        lock.unlock()
        try? handle?.close()
        continuation?.resume(with: result)
        session?.invalidateAndCancel()
    }

    private func scheduleRetry(after delay: TimeInterval, rangeFrom: Int64?) {
        lock.lock()
        guard !isFinished, !isCancelled, pendingRetry == nil else {
            lock.unlock()
            return
        }
        pendingRetry = PendingRetry(delay: delay, rangeFrom: rangeFrom)
        task = nil
        lock.unlock()
        let milliseconds = Int(max(delay, 0) * 1000)
        DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(max(1, milliseconds))) { [weak self] in
            guard let self else { return }
            self.lock.lock()
            let pending = self.pendingRetry
            self.pendingRetry = nil
            let finished = self.isFinished
            let cancelled = self.isCancelled
            self.lock.unlock()
            guard !finished, !cancelled, let pending else { return }
            self.startAttempt(rangeFrom: pending.rangeFrom)
        }
    }

    private func openPartHandle(append: Bool) throws {
        let fileManager = FileManager.default
        let part = partURL
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !append {
            if fileManager.fileExists(atPath: part.path) {
                try fileManager.removeItem(at: part)
            }
            fileManager.createFile(atPath: part.path, contents: nil)
        } else if !fileManager.fileExists(atPath: part.path) {
            fileManager.createFile(atPath: part.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: part)
        if append { try handle.seekToEnd() }
        lock.lock()
        let old = fileHandle
        fileHandle = handle
        lock.unlock()
        try? old?.close()
    }

    private func closePartHandle() {
        lock.lock()
        let handle = fileHandle
        fileHandle = nil
        lock.unlock()
        try? handle?.close()
    }

    private func cleanupPart() {
        try? FileManager.default.removeItem(at: partURL)
    }

    private func fileSize(at url: URL) -> Int64 {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attributes[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }

    // MARK: - URLSessionDataDelegate

    public func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        lock.lock()
        let cancelled = isCancelled
        let finished = isFinished
        lock.unlock()
        guard !cancelled, !finished else {
            completionHandler(.cancel)
            return
        }
        guard let http = response as? HTTPURLResponse else {
            completionHandler(.cancel)
            finish(.failure(CloudDriveError.invalidResponse))
            return
        }
        let status = http.statusCode
        lock.lock()
        responseStatusCode = status
        let resumeFrom = attemptRangeStart
        lock.unlock()

        if status == 429 {
            completionHandler(.cancel)
            let retryAfter = Self.retryAfter(from: http, policy: retryPolicy)
            lock.lock()
            let canRetry = retryCount < retryPolicy.maxRetries
            if canRetry { retryCount += 1 }
            let attempt = retryCount
            lock.unlock()
            if canRetry {
                let delay = retryAfter ?? min(retryPolicy.baseDelay * pow(2, Double(max(0, attempt - 1))), retryPolicy.maxDelay)
                scheduleRetry(after: delay, rangeFrom: resumeFrom > 0 ? resumeFrom : nil)
            } else {
                finish(.failure(CloudDriveError.rateLimited("请求过于频繁，请稍后再试。")))
            }
            return
        }
        if status == 401 || status == 403 {
            completionHandler(.cancel)
            finish(.failure(CloudDriveError.linkExpired("下载链接已失效或无权访问，请刷新后重试。")))
            return
        }
        if status == 206 {
            let contentRange = http.value(forHTTPHeaderField: "Content-Range") ?? ""
            guard let parsed = Self.parseContentRange(contentRange), parsed.start == resumeFrom else {
                completionHandler(.cancel)
                finish(.failure(CloudDriveError.invalidResponse))
                return
            }
            let total: Int64? = parsed.total
                ?? (http.expectedContentLength > 0 ? parsed.start + http.expectedContentLength : expectedSize)
            do {
                try openPartHandle(append: resumeFrom > 0)
            } catch {
                completionHandler(.cancel)
                finish(.failure(Self.mapError(error)))
                return
            }
            lock.lock()
            receivedInAttempt = 0
            expectedTotal = total
            lock.unlock()
            completionHandler(.allow)
            return
        }
        if (200..<300).contains(status) {
            let total: Int64? = http.expectedContentLength > 0 ? http.expectedContentLength : expectedSize
            do {
                try openPartHandle(append: false)
            } catch {
                completionHandler(.cancel)
                finish(.failure(Self.mapError(error)))
                return
            }
            lock.lock()
            receivedInAttempt = 0
            expectedTotal = total
            lock.unlock()
            completionHandler(.allow)
            return
        }
        // 其它错误状态：先接收响应体，便于识别业务错误码后再报告。
        try? openPartHandle(append: false)
        lock.lock()
        receivedInAttempt = 0
        lock.unlock()
        completionHandler(.allow)
    }

    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let cancelled = isCancelled
        let finished = isFinished
        let handle = fileHandle
        guard !cancelled, !finished, let handle else {
            lock.unlock()
            return
        }
        lock.unlock()
        do {
            try handle.write(contentsOf: data)
        } catch {
            dataTask.cancel()
            if let status = currentStatus(), !(200..<300).contains(status) {
                finish(.failure(Self.mapError(error)))
            } else {
                finish(.failure(Self.mapError(error)))
            }
            return
        }
        lock.lock()
        receivedInAttempt += Int64(data.count)
        let written = attemptRangeStart + receivedInAttempt
        let expected = expectedTotal ?? expectedSize
        lock.unlock()
        let now = Date()
        let complete: Bool = {
            guard let expected, expected > 0 else { return false }
            return written >= expected
        }()
        lock.lock()
        let shouldReport = complete || now.timeIntervalSince(lastProgressAt) >= 0.15
        if shouldReport { lastProgressAt = now }
        lock.unlock()
        if shouldReport {
            progressHandler(written, expected)
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        closePartHandle()
        lock.lock()
        let cancelled = isCancelled
        let status = responseStatusCode
        let attempts = retryCount
        let scheduled = pendingRetry != nil
        let expectedTotalSnapshot = expectedTotal
        lock.unlock()

        if cancelled {
            cleanupPart()
            finish(.failure(CloudDriveError.cancelled))
            return
        }
        if let error {
            let nsError = error as NSError
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
                if scheduled || hasPendingRetry() { return }
                finish(.failure(CloudDriveError.cancelled))
                return
            }
            if attempts < retryPolicy.maxRetries, Self.isRetryableNetworkError(error) {
                let partSize = fileSize(at: partURL)
                if partSize > 0 {
                    lock.lock()
                    retryCount += 1
                    lock.unlock()
                    let delay = min(retryPolicy.baseDelay, retryPolicy.maxDelay)
                    scheduleRetry(after: delay, rangeFrom: partSize)
                    return
                }
            }
            if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut {
                finish(.failure(CloudDriveError.network("下载超时，请检查网络后重试。")))
            } else {
                finish(.failure(Self.mapError(error)))
            }
            return
        }
        guard let status else {
            finish(.failure(CloudDriveError.invalidResponse))
            return
        }
        // 服务端可能不发错误帧就直接收尾：Content-Length 声明的字节数还没收齐时按中途掉线处理，
        // 已落盘的字节以 Range 续传（第 2 次拿回 206 或忽略 Range 的 200 都由响应处理分支接管）。
        if (200..<300).contains(status) {
            let received = fileSize(at: partURL)
            if let expected = expectedTotalSnapshot ?? expectedSize, expected > 0, received < expected,
               attempts < retryPolicy.maxRetries, received > 0 {
                lock.lock()
                retryCount += 1
                lock.unlock()
                let delay = min(retryPolicy.baseDelay, retryPolicy.maxDelay)
                scheduleRetry(after: delay, rangeFrom: received)
                return
            }
        }
        if !(200..<300).contains(status) {
            let body = (try? Data(contentsOf: partURL)) ?? Data()
            let prefix = body.prefix(64 * 1024)
            cleanupPart()
            if let parsed = Self.detectErrorBody(Data(prefix)) {
                finish(.failure(parsed))
            } else {
                finish(.failure(CloudDriveError.server(
                    code: String(status),
                    message: HTTPURLResponse.localizedString(forStatusCode: status)
                )))
            }
            return
        }
        do {
            try validateAndFinalize()
            finish(.success(()))
        } catch {
            cleanupPart()
            finish(.failure(Self.mapError(error)))
        }
    }

    private func currentStatus() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return responseStatusCode
    }

    private func hasPendingRetry() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pendingRetry != nil
    }

    private func validateAndFinalize() throws {
        let fileManager = FileManager.default
        let part = partURL
        let actual = fileSize(at: part)

        // 有些网盘在 HTTP 200 的响应体里返回 JSON 错误（如直链过期），需要识别出来。
        if let handle = try? FileHandle(forReadingFrom: part) {
            let prefix = (try? handle.read(upToCount: 64 * 1024)) ?? Data()
            try? handle.close()
            if let error = Self.detectErrorBody(prefix) {
                throw error
            }
        }

        if let expectedSize, expectedSize > 0, actual != expectedSize {
            throw CloudDriveError.network("下载文件大小不完整：期望 \(expectedSize) 字节，实际 \(actual) 字节。")
        }
        if let expectedSHA256, !expectedSHA256.isEmpty {
            let actualHash = try Self.sha256Hex(of: part)
            if actualHash.lowercased() != expectedSHA256.lowercased() {
                throw CloudDriveError.network("下载文件校验失败：内容与预期不一致。")
            }
        }
        try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.moveItem(at: part, to: destination)
    }

    // MARK: - Helpers

    private static func retryAfter(from response: HTTPURLResponse, policy: CloudRetryPolicy) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        guard let seconds = TimeInterval(raw.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return min(max(seconds, 0), policy.maxDelay)
    }

    static func parseContentRange(_ raw: String) -> (start: Int64, end: Int64?, total: Int64?)? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard trimmed.lowercased().hasPrefix("bytes ") else { return nil }
        let spec = trimmed.dropFirst("bytes ".count).trimmingCharacters(in: .whitespaces)
        let parts = spec.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let range = parts[0].split(separator: "-", maxSplits: 1).map(String.init)
        guard range.count == 2, let start = Int64(range[0]), let end = Int64(range[1]), end >= start else { return nil }
        var total: Int64?
        if parts[1] != "*" {
            guard let parsed = Int64(parts[1]), parsed >= end else { return nil }
            total = parsed
        }
        return (start, end, total)
    }

    static func detectErrorBody(_ data: Data) -> CloudDriveError? {
        guard !data.isEmpty,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        var code: String?
        if let value = object["code"] as? String, !value.isEmpty {
            code = value
        } else if let value = object["error"] as? String, !value.isEmpty {
            code = value
        } else if let value = object["errno"] as? Int, value != 0 {
            code = String(value)
        } else if let value = object["error_code"] as? Int {
            code = String(value)
        } else if let value = object["error_code"] as? String, !value.isEmpty {
            code = value
        } else if object["errno"] != nil || object["code"] != nil || object["error"] != nil {
            return CloudDriveError.invalidResponse
        }
        guard let code else { return nil }
        let message = (object["message"] as? String)
            ?? (object["error_description"] as? String)
            ?? (object["errmsg"] as? String)
            ?? code
        let lowered = code.lowercased()
        if ["accesstokenexpired", "accesstokeninvalid", "refreshtokeninvalid", "refreshtokenexpired", "invalid_token", "expired_token"].contains(lowered)
            || ["31066", "31045", "110", "111", "-6", "401"].contains(code) {
            return .linkExpired(message)
        }
        if lowered == "toomanyrequests" || code == "20012" || lowered == "rate_limit" || lowered == "slow_down" {
            return .rateLimited(message)
        }
        return .server(code: code, message: message)
    }

    static func isRetryableNetworkError(_ error: Error) -> Bool {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else { return false }
        return [
            NSURLErrorTimedOut,
            NSURLErrorNetworkConnectionLost,
            NSURLErrorCannotConnectToHost,
            NSURLErrorNotConnectedToInternet,
            NSURLErrorDNSLookupFailed,
            NSURLErrorCannotFindHost,
            NSURLErrorInternationalRoamingOff,
            NSURLErrorDataNotAllowed
        ].contains(nsError.code)
    }

    static func mapError(_ error: Error) -> CloudDriveError {
        if let driveError = error as? CloudDriveError { return driveError }
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteOutOfSpaceError {
            return .network("设备存储空间不足，无法保存下载文件。")
        }
        if nsError.domain == NSPOSIXErrorDomain && nsError.code == Int(ENOSPC) {
            return .network("设备存储空间不足，无法保存下载文件。")
        }
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut {
            return .network("下载超时，请检查网络后重试。")
        }
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return .cancelled
        }
        if nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileWriteNoPermissionError {
            return .network("无法保存下载文件：没有写入权限。")
        }
        return .network(error.localizedDescription)
    }

    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1 << 20) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

/// 下载流程入口：先向客户端取直链，链接失效时刷新一次再重下。
public enum CloudDownloadService {
    public static func download(
        _ client: any CloudDriveClient,
        entry: CloudEntry,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void = { _, _ in }
    ) async throws {
        let expectedSize: Int64? = entry.size > 0 ? entry.size : nil
        let request = try await client.downloadRequest(for: entry)
        do {
            try await CloudFileDownloader.download(request, to: destination, expectedSize: expectedSize, progress: progress)
        } catch let error as CloudDriveError where error.isDownloadLinkFailure {
            let refreshed = try await client.downloadRequest(for: entry)
            try await CloudFileDownloader.download(refreshed, to: destination, expectedSize: expectedSize, progress: progress)
        }
    }
}

/// 网盘下载速率平滑估算器：按时间窗采样并用指数滑动平均抑制瞬时抖动。
public struct DownloadSpeedTracker {
    private var lastTime: TimeInterval?
    private var lastBytes: Int64 = 0
    public private(set) var bytesPerSecond: Double?

    public mutating func sample(totalBytes: Int64, at timestamp: TimeInterval) -> Double? {
        guard totalBytes >= 0 else { return bytesPerSecond }
        guard let previousTime = lastTime else {
            lastTime = timestamp
            lastBytes = totalBytes
            return nil
        }
        let elapsed = timestamp - previousTime
        guard elapsed >= 0.25 else { return bytesPerSecond }
        let delta = max(0, totalBytes - lastBytes)
        let instant = Double(delta) / elapsed
        if let current = bytesPerSecond {
            bytesPerSecond = current * 0.65 + instant * 0.35
        } else {
            bytesPerSecond = instant
        }
        lastTime = timestamp
        lastBytes = totalBytes
        return bytesPerSecond
    }

    public static func format(_ bytesPerSecond: Double) -> String {
        let rate = max(0, bytesPerSecond)
        if rate < 1024 {
            return "\(Int(rate.rounded())) B/s"
        }
        let kb = rate / 1024
        if kb < 1024 {
            return "\(Int(kb.rounded())) KB/s"
        }
        let mb = kb / 1024
        if mb < 1024 {
            return String(format: "%.1f MB/s", mb)
        }
        let gb = mb / 1024
        return String(format: "%.2f GB/s", gb)
    }

    public init() {
    }
}
