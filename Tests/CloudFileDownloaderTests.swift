import Foundation
import XCTest
@testable import RemoteSources

/// URLProtocol 拦截桩：按请求返回指定状态/响应头/响应体，或模拟中途断网与挂起。
final class DownloadMockURLProtocol: URLProtocol {
    struct Response {
        var status: Int
        var headers: [String: String] = [:]
        var body: Data = Data()
        var failure: Error?
        var hang: Bool = false
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: ((URLRequest) -> Response)?

    static func setHandler(_ new: ((URLRequest) -> Response)?) {
        lock.lock()
        handler = new
        lock.unlock()
    }

    private static func currentHandler() -> ((URLRequest) -> Response)? {
        lock.lock()
        defer { lock.unlock() }
        return handler
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.currentHandler() else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        let plan = handler(request)
        if plan.hang { return }
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: plan.status, httpVersion: "HTTP/1.1", headerFields: plan.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !plan.body.isEmpty {
            client?.urlProtocol(self, didLoad: plan.body)
        }
        if let failure = plan.failure {
            // 模拟真实的中途断网：先交付响应体数据，再让连接在 Content-Length 未满足时结束。
            // URLSession 会丢弃「didFailWithError 前已 didLoad 的响应体」，但会先把「已 didLoad 后
            // 连接提前结束（Content-Length 不足）」的字节交给代理，随后以 -1005 回调
            // didCompleteWithError —— 这样下载器才能观察到已落盘的 3 字节并走 Range 续传分支。
            _ = failure
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self else { return }
                self.client?.urlProtocolDidFinishLoading(self)
            }
        } else {
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {}
}

private final class ProgressRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [(Int64, Int64?)] = []
    func record(_ written: Int64, _ total: Int64?) {
        lock.lock()
        values.append((written, total))
        lock.unlock()
    }
    var last: (Int64, Int64?)? {
        lock.lock()
        defer { lock.unlock() }
        return values.last
    }
}

/// CR-504：CloudFileDownloader 下载边界（对应 CR-207/CR-208）。
final class CloudFileDownloaderTests: XCTestCase {
    private var tempDir: URL!
    private let retryPolicy = CloudRetryPolicy(maxRetries: 1, baseDelay: 0.05, maxDelay: 0.1, requestTimeout: 5)

    override func setUpWithError() throws {
        tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("clouddl-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        DownloadMockURLProtocol.setHandler(nil)
    }

    override func tearDownWithError() throws {
        DownloadMockURLProtocol.setHandler(nil)
        try? FileManager.default.removeItem(at: tempDir)
    }

    private func configuration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DownloadMockURLProtocol.self]
        return config
    }

    private func makeRequest() -> URLRequest {
        URLRequest(url: URL(string: "https://download.example.invalid/file.epub")!)
    }

    private func makeDestination() -> URL {
        tempDir.appendingPathComponent("book-\(UUID().uuidString).epub")
    }

    func testHTTP200JSONErrorBodyFailsAndCleansTemporaryFile() async {
        let body = Data("{\"code\":\"31066\",\"message\":\"link expired\"}".utf8)
        DownloadMockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Length": "\(body.count)"], body: body)
        }
        let destination = makeDestination()
        do {
            try await CloudFileDownloader.download(makeRequest(), to: destination, configuration: configuration(), retryPolicy: retryPolicy)
            XCTFail("HTTP 200 中的 JSON 错误体不应被当作文件内容落盘")
        } catch let error as CloudDriveError {
            XCTAssertEqual(error, .linkExpired("link expired"))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path + ".part"))
    }

    func testExpectedSizeMismatchFailsAndCleansUp() async {
        let body = Data("abc".utf8)
        DownloadMockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Length": "\(body.count)"], body: body)
        }
        let destination = makeDestination()
        do {
            try await CloudFileDownloader.download(makeRequest(), to: destination, expectedSize: 5, configuration: configuration(), retryPolicy: retryPolicy)
            XCTFail("实际字节数与期望不符应失败")
        } catch let error as CloudDriveError {
            guard case .network(let message) = error else { return XCTFail("wrong error: \(error)") }
            XCTAssertTrue(message.contains("大小不完整"))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path + ".part"))
    }

    func testExpectedSHA256MismatchFails() async {
        let body = Data("hello".utf8)
        DownloadMockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Length": "\(body.count)"], body: body)
        }
        let destination = makeDestination()
        do {
            try await CloudFileDownloader.download(
                makeRequest(), to: destination, expectedSize: 5,
                expectedSHA256: String(repeating: "0", count: 64),
                configuration: configuration(), retryPolicy: retryPolicy
            )
            XCTFail("哈希不符应失败")
        } catch let error as CloudDriveError {
            guard case .network(let message) = error else { return XCTFail("wrong error: \(error)") }
            XCTAssertTrue(message.contains("校验失败"))
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testSuccessfulDownloadWritesDestinationAndReportsProgress() async throws {
        let body = Data("hello".utf8)
        let sha = "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824"
        DownloadMockURLProtocol.setHandler { _ in
            .init(status: 200, headers: ["Content-Length": "\(body.count)"], body: body)
        }
        let destination = makeDestination()
        let progress = ProgressRecorder()
        try await CloudFileDownloader.download(
            makeRequest(), to: destination, expectedSize: 5, expectedSHA256: sha,
            configuration: configuration(), retryPolicy: retryPolicy
        ) { written, total in
            progress.record(written, total)
        }
        XCTAssertEqual(try Data(contentsOf: destination), body)
        XCTAssertEqual(progress.last?.0, 5)
        XCTAssertEqual(progress.last?.1, 5)
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path + ".part"))
    }

    func testNetworkFailureMidDownloadResumesWithRangeAndCompletesOn206() async throws {
        let lock = NSLock()
        var attempts = 0
        var lastRange: String?
        DownloadMockURLProtocol.setHandler { request in
            lock.lock()
            attempts += 1
            let current = attempts
            if current == 1 {
                lock.unlock()
                return .init(
                    status: 200,
                    headers: ["Content-Length": "5"],
                    body: Data("hel".utf8),
                    failure: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
                )
            }
            lastRange = request.value(forHTTPHeaderField: "Range")
            lock.unlock()
            return .init(
                status: 206,
                headers: ["Content-Range": "bytes 3-4/5", "Content-Length": "2"],
                body: Data("lo".utf8)
            )
        }
        let destination = makeDestination()
        try await CloudFileDownloader.download(
            makeRequest(), to: destination, expectedSize: 5,
            configuration: configuration(), retryPolicy: retryPolicy
        )
        XCTAssertEqual(try Data(contentsOf: destination), Data("hello".utf8))
        lock.lock()
        let range = lastRange
        lock.unlock()
        XCTAssertEqual(range, "bytes=3-")
    }

    func testServerIgnoringRangeWith200OverwritesPartialFile() async throws {
        let lock = NSLock()
        var attempts = 0
        DownloadMockURLProtocol.setHandler { request in
            lock.lock()
            attempts += 1
            let current = attempts
            lock.unlock()
            if current == 1 {
                return .init(
                    status: 200,
                    headers: ["Content-Length": "5"],
                    body: Data("hel".utf8),
                    failure: NSError(domain: NSURLErrorDomain, code: NSURLErrorNetworkConnectionLost)
                )
            }
            XCTAssertEqual(request.value(forHTTPHeaderField: "Range"), "bytes=3-")
            return .init(status: 200, headers: ["Content-Length": "5"], body: Data("hello".utf8))
        }
        let destination = makeDestination()
        try await CloudFileDownloader.download(
            makeRequest(), to: destination, expectedSize: 5,
            configuration: configuration(), retryPolicy: retryPolicy
        )
        XCTAssertEqual(try Data(contentsOf: destination), Data("hello".utf8))
    }

    func testCancellationDuringDownloadRemovesTemporaryFile() async {
        let started = DispatchSemaphore(value: 0)
        DownloadMockURLProtocol.setHandler { _ in
            started.signal()
            return .init(status: 200, hang: true)
        }
        let destination = makeDestination()
        let task = Task {
            try await CloudFileDownloader.download(makeRequest(), to: destination, configuration: configuration(), retryPolicy: retryPolicy)
        }
        XCTAssertEqual(started.wait(timeout: .now() + 3), .success)
        task.cancel()
        do {
            try await task.value
            XCTFail("取消应抛出错误")
        } catch let error as CloudDriveError {
            XCTAssertEqual(error, .cancelled)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path + ".part"))
    }

    func testHelperFunctionsForRangeAndErrorBodies() {
        let full = CloudFileDownloader.parseContentRange("bytes 0-99/100")
        XCTAssertEqual(full?.start, 0)
        XCTAssertEqual(full?.end, 99)
        XCTAssertEqual(full?.total, 100)
        let open = CloudFileDownloader.parseContentRange("bytes 3-4/*")
        XCTAssertEqual(open?.start, 3)
        XCTAssertNil(open?.total)
        XCTAssertNil(CloudFileDownloader.parseContentRange("items 0-1/2"))
        XCTAssertNil(CloudFileDownloader.parseContentRange("bytes 5-3/10"))

        XCTAssertEqual(
            CloudFileDownloader.detectErrorBody(Data("{\"code\":\"20012\",\"message\":\"slow\"}".utf8)),
            .rateLimited("slow")
        )
        XCTAssertNil(CloudFileDownloader.detectErrorBody(Data("not json".utf8)))
        XCTAssertEqual(CloudFileDownloader.detectErrorBody(Data("{\"errno\":0}".utf8)), .invalidResponse)
        XCTAssertEqual(
            CloudFileDownloader.mapError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))),
            .network("设备存储空间不足，无法保存下载文件。")
        )
    }
}
