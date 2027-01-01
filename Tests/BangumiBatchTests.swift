import Foundation
import SwiftData
import UIKit
import XCTest
@testable import InterLineCore
@testable import RemoteSources

/// CR-504：BangumiClient 协议注入与 429 退避、缓存/取消不落库回归测试。
@MainActor
final class BangumiBatchTests: XCTestCase {
    private final class CallCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        func increment() -> Int {
            lock.lock()
            defer { lock.unlock() }
            count += 1
            return count
        }
        var value: Int {
            lock.lock()
            defer { lock.unlock() }
            return count
        }
    }

    private final class StubBangumiClient: BangumiClientProtocol, @unchecked Sendable {
        private let lock = NSLock()
        private var searchCalls = 0
        private let searchHandler: @Sendable (String) async throws -> [BangumiSubjectSummary]

        init(searchHandler: @escaping @Sendable (String) async throws -> [BangumiSubjectSummary]) {
            self.searchHandler = searchHandler
        }

        var searchCallCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return searchCalls
        }

        func searchBooks(keyword: String, preferSeries: Bool, limit: Int) async throws -> [BangumiSubjectSummary] {
            lock.lock()
            searchCalls += 1
            lock.unlock()
            return try await searchHandler(keyword)
        }

        func fetchRelatedSubjects(subjectID: Int, inheritedPlatform: String) async throws -> BangumiSubjectRelations {
            throw URLError(.unsupportedURL)
        }

        func fetchDetail(id: Int) async throws -> BangumiSubjectDetail {
            throw URLError(.unsupportedURL)
        }

        func downloadCover(from url: URL) async throws -> Data {
            throw URLError(.unsupportedURL)
        }
    }

    private func container() throws -> ModelContainer {
        try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    private func waitUntil(_ timeout: TimeInterval = 5, _ condition: @escaping @MainActor () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testRetryDelayParsesRetryAfterAndFallsBackToExponentialBackoff() {
        let url = URL(string: "https://api.bgm.tv/test")!
        let seconds = HTTPURLResponse(url: url, statusCode: 429, httpVersion: "HTTP/1.1",
                                      headerFields: ["Retry-After": "7"])!
        XCTAssertEqual(BangumiClient.retryDelay(response: seconds, attempt: 0), 7)
        let capped = HTTPURLResponse(url: url, statusCode: 429, httpVersion: "HTTP/1.1",
                                     headerFields: ["Retry-After": "600"])!
        XCTAssertEqual(BangumiClient.retryDelay(response: capped, attempt: 0), 30)
        let missing = HTTPURLResponse(url: url, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: nil)!
        XCTAssertEqual(BangumiClient.retryDelay(response: missing, attempt: 0), 1)
        XCTAssertEqual(BangumiClient.retryDelay(response: missing, attempt: 2), 4)
    }

    func testDownloadCoverRetriesOn429AndReturnsEncodedJPEG() async throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8), format: format)
        let png = renderer.image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }.pngData()!
        XCTAssertFalse(png.isEmpty)

        let counter = CallCounter()
        DownloadMockURLProtocol.setHandler { _ in
            let call = counter.increment()
            if call == 1 {
                return DownloadMockURLProtocol.Response(status: 429, headers: ["Retry-After": "0"])
            }
            return DownloadMockURLProtocol.Response(status: 200, headers: ["Content-Type": "image/png"], body: png)
        }
        defer { DownloadMockURLProtocol.setHandler(nil) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = BangumiClient(session: session)
        let data = try await client.downloadCover(from: URL(string: "https://api.bgm.tv/cover.png")!)

        XCTAssertEqual(counter.value, 2)
        XCTAssertGreaterThan(data.count, 2)
        XCTAssertEqual(Array(data.prefix(2)), [0xFF, 0xD8])
    }

    func testDownloadCoverDoesNotRetryNon429ServerErrors() async throws {
        let counter = CallCounter()
        DownloadMockURLProtocol.setHandler { _ in
            _ = counter.increment()
            return DownloadMockURLProtocol.Response(status: 500)
        }
        defer { DownloadMockURLProtocol.setHandler(nil) }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [DownloadMockURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let client = BangumiClient(session: session)
        do {
            _ = try await client.downloadCover(from: URL(string: "https://api.bgm.tv/cover.png")!)
            XCTFail("非 429/503 错误不应重试且应抛错")
        } catch BangumiError.httpStatus(let code) {
            XCTAssertEqual(code, 500)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        XCTAssertEqual(counter.value, 1)
    }

    func testControllerNetworkFailureCountsWithoutPersisting() async throws {
        let container = try container()
        container.mainContext.insert(Book(fileHash: "bg-1", title: "测试之书", author: "作者"))
        try container.mainContext.save()

        let stub = StubBangumiClient { _ in throw URLError(.cannotConnectToHost) }
        let controller = BangumiBatchScrapeController(client: stub)
        controller.startLibraryBatch(includeFolders: false, skipScraped: false, container: container)
        await waitUntil { !controller.isRunning }

        XCTAssertEqual(controller.phase, .completed)
        XCTAssertGreaterThanOrEqual(controller.networkFailureCount, 1)
        XCTAssertEqual(controller.updatedBooksCount, 0)
        XCTAssertEqual(stub.searchCallCount, 1)
        let books = try container.mainContext.fetch(FetchDescriptor<Book>())
        XCTAssertEqual(books.count, 1)
        XCTAssertNil(books.first?.bangumiSubjectID)
        XCTAssertNil(books.first?.bangumiMatchConfirmed)
    }

    func testControllerCancelDoesNotWriteOrCacheFailure() async throws {
        let container = try container()
        container.mainContext.insert(Book(fileHash: "bg-2", title: "取消之书", author: "作者"))
        try container.mainContext.save()

        let stub = StubBangumiClient { _ in
            try await Task.sleep(nanoseconds: 2_000_000_000)
            throw URLError(.timedOut)
        }
        let controller = BangumiBatchScrapeController(client: stub)
        controller.startLibraryBatch(includeFolders: false, skipScraped: false, container: container)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertTrue(controller.isRunning)
        controller.cancel()
        await waitUntil { !controller.isRunning }

        XCTAssertEqual(controller.phase, .cancelled)
        XCTAssertEqual(controller.updatedBooksCount, 0)
        XCTAssertEqual(controller.failedCount, 0)
        let books = try container.mainContext.fetch(FetchDescriptor<Book>())
        XCTAssertNil(books.first?.bangumiSubjectID)
        XCTAssertNil(books.first?.bangumiMatchConfirmed)
    }
}
