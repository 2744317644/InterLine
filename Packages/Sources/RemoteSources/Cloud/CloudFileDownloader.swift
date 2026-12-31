import Foundation
import InterLineCore

/// 流式下载到临时文件：内存占用恒定、支持进度回调与任务取消。
public final class CloudFileDownloader: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let request: URLRequest
    private let destination: URL
    private let progressHandler: @Sendable (Int64, Int64?) -> Void
    private let lock = NSLock()
    private var session: URLSession?
    private var task: URLSessionDownloadTask?
    private var continuation: CheckedContinuation<Void, Error>?
    private var isFinished = false
    private var isCancelled = false
    private var lastProgressAt = Date.distantPast

    private init(
        request: URLRequest,
        destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) {
        self.request = request
        self.destination = destination
        self.progressHandler = progress
    }

    public static func download(
        _ request: URLRequest,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let downloader = CloudFileDownloader(request: request, destination: destination, progress: progress)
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
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 3600
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
        let task = session.downloadTask(with: request)
        self.session = session
        self.task = task
        lock.unlock()
        task.resume()
    }

    private func cancel() {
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
        let continuation = self.continuation
        self.continuation = nil
        let session = self.session
        self.session = nil
        self.task = nil
        lock.unlock()
        continuation?.resume(with: result)
        session?.finishTasksAndInvalidate()
    }

    public func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        let expected: Int64? = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
        let now = Date()
        lock.lock()
        let complete = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
        let shouldReport = complete || now.timeIntervalSince(lastProgressAt) >= 0.15
        if shouldReport { lastProgressAt = now }
        lock.unlock()
        if shouldReport {
            progressHandler(totalBytesWritten, expected)
        }
    }

    public func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let response = downloadTask.response as? HTTPURLResponse else {
            finish(.failure(CloudDriveError.invalidResponse))
            return
        }
        guard (200..<300).contains(response.statusCode) else {
            finish(.failure(CloudDriveError.server(
                code: String(response.statusCode),
                message: HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            )))
            return
        }
        do {
            let fileManager = FileManager.default
            try fileManager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: location, to: destination)
            finish(.success(()))
        } catch {
            finish(.failure(CloudDriveError.network("保存下载文件失败：\(error.localizedDescription)")))
        }
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else {
            finish(.failure(CloudDriveError.invalidResponse))
            return
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            finish(.failure(CloudDriveError.cancelled))
        } else if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorTimedOut {
            finish(.failure(CloudDriveError.network("下载超时，请检查网络后重试。")))
        } else {
            finish(.failure(CloudDriveError.network(error.localizedDescription)))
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
