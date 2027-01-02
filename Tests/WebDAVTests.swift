import Foundation
import SwiftData
import XCTest
@testable import InterLine
@testable import InterLineCore
@testable import EpubFeature
@testable import RemoteSources

private final class InMemoryWebDAVSecretStore: CloudSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func data(forKey key: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return storage[key]
    }

    func set(_ data: Data?, forKey key: String) {
        lock.lock(); defer { lock.unlock() }
        storage[key] = data
    }
}

private final class MockWebDAVTransport: WebDAVHTTPTransport, @unchecked Sendable {
    struct Stub {
        let status: Int
        let body: Data
        let headers: [String: String]

        init(status: Int = 200, body: Data = Data(), headers: [String: String] = [:]) {
            self.status = status
            self.body = body
            self.headers = headers
        }

        init(status: Int = 200, text: String, headers: [String: String] = [:]) {
            self.status = status
            self.body = Data(text.utf8)
            self.headers = headers
        }
    }

    private let lock = NSLock()
    private var stubs: [Stub]
    private var recordedRequests: [URLRequest] = []

    init(_ stubs: [Stub]) {
        self.stubs = stubs
    }

    var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recordedRequests
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        recordedRequests.append(request)
        let stub = stubs.isEmpty ? Stub(status: 500) : stubs.removeFirst()
        lock.unlock()
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://example.invalid")!,
            statusCode: stub.status,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        )!
        return (stub.body, response)
    }

    func upload(_ request: URLRequest, fromFile fileURL: URL) async throws -> (Data, HTTPURLResponse) {
        let fileData = (try? Data(contentsOf: fileURL)) ?? Data()
        var copy = request
        copy.httpBody = fileData
        return try await send(copy)
    }

    func download(
        _ request: URLRequest,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let (data, http) = try await send(request)
        guard (200...299).contains(http.statusCode) else {
            throw WebDAVClient.mapHTTPStatus(http.statusCode, path: request.url?.path ?? "", body: data)
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination, options: .atomic)
        let count = Int64(data.count)
        progress(count, count)
    }
}

/// 首次下载原书时只写出半截文件就断网，第二次返回完整内容；清单 GET 返回预置数据，其余路径 404。
private final class PartialThenValidDownloadTransport: WebDAVHTTPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private let manifestData: Data
    private let bookData: Data
    private var bookAttempts = 0

    init(manifestData: Data, bookData: Data) {
        self.manifestData = manifestData
        self.bookData = bookData
    }

    var attempts: Int {
        lock.lock()
        defer { lock.unlock() }
        return bookAttempts
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url ?? URL(string: "https://example.invalid")!
        let isManifest = url.path.hasSuffix("/InterLine.json")
        let response = HTTPURLResponse(
            url: url,
            statusCode: isManifest ? 200 : 404,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (isManifest ? manifestData : Data(), response)
    }

    func upload(_ request: URLRequest, fromFile fileURL: URL) async throws -> (Data, HTTPURLResponse) {
        try await send(request)
    }

    func download(
        _ request: URLRequest,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let url = request.url ?? URL(string: "https://example.invalid")!
        guard url.path.contains("/books/") else {
            throw WebDAVError.notFound(url.path)
        }
        lock.lock()
        bookAttempts += 1
        let attempt = bookAttempts
        lock.unlock()
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        if attempt == 1 {
            let partial = bookData.prefix(max(1, bookData.count / 2))
            try partial.write(to: destination, options: .atomic)
            progress(Int64(partial.count), Int64(bookData.count))
            throw URLError(.networkConnectionLost)
        }
        try bookData.write(to: destination, options: .atomic)
        progress(Int64(bookData.count), Int64(bookData.count))
    }
}

@MainActor
final class WebDAVTests: XCTestCase {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "com.interline.tests.webdav.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    private func makeContainer() throws -> ModelContainer {
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self, configurations: config)
    }

    // MARK: - 模型与路径规范化

    func testServerURLAndPathNormalization() {
        let bare = WebDAVServer(name: "坚果云", baseURL: "dav.jianguoyun.com/dav/", username: "user@example.com")
        XCTAssertEqual(bare.normalizedBaseURL()?.absoluteString, "https://dav.jianguoyun.com/dav")
        XCTAssertEqual(bare.displayHost, "dav.jianguoyun.com")

        let lan = WebDAVServer(name: "NAS", baseURL: " http://192.168.1.10:5244/dav/// ", username: "admin")
        XCTAssertEqual(lan.normalizedBaseURL()?.absoluteString, "http://192.168.1.10:5244/dav")

        let invalidScheme = WebDAVServer(name: "Bad", baseURL: "ftp://nas.local/dav", username: "")
        XCTAssertNil(invalidScheme.normalizedBaseURL())
        XCTAssertNil(WebDAVServer(name: "", baseURL: "   ", username: "").normalizedBaseURL())

        XCTAssertEqual(WebDAVServer.normalizePath(""), "/")
        XCTAssertEqual(WebDAVServer.normalizePath("Books\\LightNovel/"), "/Books/LightNovel")
        XCTAssertEqual(WebDAVServer.normalizePath("/../Books/./Test//"), "/Books/Test")
        XCTAssertEqual(WebDAVServer.joinPath("/", child: "InterLine"), "/InterLine")
        XCTAssertEqual(WebDAVServer.joinPath("/InterLine/", child: "/books/demo.epub"), "/InterLine/books/demo.epub")
    }

    // MARK: - PROPFIND XML 解析

    func testXMLParserHandlesMixedPrefixesEncodingSelfDirectoryAndSorting() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:" xmlns:lp1="DAV:">
          <D:response>
            <D:href>/dav/Books/</D:href>
            <D:propstat>
              <D:prop>
                <D:resourcetype><D:collection/></D:resourcetype>
                <D:displayname>Books</D:displayname>
              </D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/Books/%E8%BD%BB%E5%B0%8F%E8%AF%B4.epub</D:href>
            <D:propstat>
              <D:prop>
                <lp1:getcontentlength>1048576</lp1:getcontentlength>
                <lp1:getlastmodified>Tue, 30 Dec 2025 12:00:00 GMT</lp1:getlastmodified>
                <D:getetag>"abc-123"</D:getetag>
                <D:resourcetype/>
              </D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
            <D:propstat>
              <D:prop>
                <D:displayname>SHOULD_BE_IGNORED</D:displayname>
              </D:prop>
              <D:status>HTTP/1.1 404 Not Found</D:status>
            </D:propstat>
          </D:response>
          <d:response xmlns:d="DAV:">
            <d:href>https://dav.example.com/dav/Books/%25E6%25BC%25AB%25E7%2594%25BB/</d:href>
            <d:propstat>
              <d:prop>
                <d:resourcetype><d:collection/></d:resourcetype>
                <d:getlastmodified>2026-01-15T08:30:00Z</d:getlastmodified>
              </d:prop>
              <d:status>HTTP/1.1 200 OK</d:status>
            </d:propstat>
          </d:response>
          <response>
            <href>/dav/Books/Vol2.pdf</href>
            <propstat>
              <prop>
                <getcontentlength>512</getcontentlength>
              </prop>
              <status>HTTP/1.1 200 OK</status>
            </propstat>
          </response>
        </D:multistatus>
        """
        let baseURL = URL(string: "https://dav.example.com/dav")!
        let entries = try WebDAVXMLParser.parseEntries(
            from: Data(xml.utf8),
            baseURL: baseURL,
            requestedDirectoryPath: "/Books"
        )

        // 当前目录自身已被过滤，剩余 1 个子目录 + 2 个文件，且目录排在最前
        XCTAssertEqual(entries.count, 3)
        XCTAssertEqual(entries[0].name, "漫画")
        XCTAssertEqual(entries[0].path, "/Books/漫画")
        XCTAssertTrue(entries[0].isDirectory)
        XCTAssertNotNil(entries[0].modifiedAt)

        let epub = try XCTUnwrap(entries.first { $0.name == "轻小说.epub" })
        XCTAssertEqual(epub.path, "/Books/轻小说.epub")
        XCTAssertEqual(epub.size, 1_048_576)
        XCTAssertEqual(epub.etag, "abc-123")
        XCTAssertNotNil(epub.modifiedAt)
        XCTAssertFalse(epub.isDirectory)

        let pdf = try XCTUnwrap(entries.first { $0.name == "Vol2.pdf" })
        XCTAssertEqual(pdf.size, 512)

        XCTAssertThrowsError(try WebDAVXMLParser.parseEntries(
            from: Data("<not-closed>".utf8),
            baseURL: baseURL,
            requestedDirectoryPath: "/"
        )) { error in
            XCTAssertEqual(error as? WebDAVError, .invalidXML)
        }
    }

    /// CR-506：href 中字面 %/%2F/%23/%3F 不被重复解码；重复 response 去重；非 DAV 命名空间元素不干扰字段解析。
    func testXMLParserPreservesPercentLiteralHrefsDedupesResponsesAndIgnoresForeignNamespaces() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:" xmlns:X="urn:foreign">
          <D:response>
            <D:href>/dav/Books/100%25.pdf</D:href>
            <D:propstat>
              <D:prop><D:getcontentlength>10</D:getcontentlength></D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>https://dav.example.com/dav/Books/a%252Fb%2523c%253Fd.pdf</D:href>
            <D:propstat>
              <D:prop>
                <D:getcontentlength>20</D:getcontentlength>
                <X:getcontentlength>999</X:getcontentlength>
              </D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/Books/dup.pdf</D:href>
            <D:propstat>
              <D:prop><D:getcontentlength>5</D:getcontentlength></D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <D:response>
            <D:href>/dav/Books/dup.pdf</D:href>
            <D:propstat>
              <D:prop><D:getcontentlength>9</D:getcontentlength></D:prop>
              <D:status>HTTP/1.1 200 OK</D:status>
            </D:propstat>
          </D:response>
          <X:response>
            <D:href>/dav/Books/foreign.pdf</D:href>
            <X:propstat>
              <X:prop><X:getcontentlength>77</X:getcontentlength></X:prop>
              <X:status>HTTP/1.1 200 OK</X:status>
            </X:propstat>
          </X:response>
        </D:multistatus>
        """
        let baseURL = URL(string: "https://dav.example.com/dav")!
        let entries = try WebDAVXMLParser.parseEntries(
            from: Data(xml.utf8),
            baseURL: baseURL,
            requestedDirectoryPath: "/Books"
        )
        XCTAssertEqual(entries.count, 3)

        let percent = try XCTUnwrap(entries.first { $0.path == "/Books/100%.pdf" })
        XCTAssertEqual(percent.name, "100%.pdf")
        XCTAssertEqual(percent.size, 10)

        let escaped = try XCTUnwrap(entries.first { $0.path == "/Books/a%2Fb%23c%3Fd.pdf" })
        XCTAssertEqual(escaped.name, "a%2Fb%23c%3Fd.pdf")
        XCTAssertEqual(escaped.size, 20)

        let duplicates = entries.filter { $0.path == "/Books/dup.pdf" }
        XCTAssertEqual(duplicates.count, 1)
        XCTAssertEqual(duplicates.first?.size, 5)
        XCTAssertNil(entries.first { $0.path == "/Books/foreign.pdf" })
    }

    // MARK: - 跨 Host 重定向安全与客户端协议

    func testCrossHostRedirectStripsAuthorizationHeader() {
        var sameHost = URLRequest(url: URL(string: "https://NAS.LOCAL/dav/book.epub")!)
        sameHost.setValue("Basic dXNlcjpwYXNz", forHTTPHeaderField: "Authorization")
        sameHost.setValue("InterLine", forHTTPHeaderField: "X-Custom")
        let kept = URLSessionWebDAVTransport.redirectedRequest(proposed: sameHost, originalHost: "nas.local")
        XCTAssertEqual(kept.value(forHTTPHeaderField: "Authorization"), "Basic dXNlcjpwYXNz")
        XCTAssertEqual(kept.value(forHTTPHeaderField: "X-Custom"), "InterLine")

        var crossHost = URLRequest(url: URL(string: "https://oss-cn-hangzhou.aliyuncs.com/signed-book.epub")!)
        crossHost.setValue("Basic dXNlcjpwYXNz", forHTTPHeaderField: "Authorization")
        crossHost.setValue("InterLine", forHTTPHeaderField: "X-Custom")
        let stripped = URLSessionWebDAVTransport.redirectedRequest(proposed: crossHost, originalHost: "nas.local")
        XCTAssertNil(stripped.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(stripped.value(forHTTPHeaderField: "X-Custom"), "InterLine")
    }

    /// CR-506：HTTPS→HTTP 降级与跨端口重定向都必须剥离 Authorization，同源跳转保留。
    func testRedirectStripsAuthorizationAcrossSchemeDowngradeAndPorts() {
        var downgrade = URLRequest(url: URL(string: "http://nas.local/dav/book.epub")!)
        downgrade.setValue("Basic dXNlcjpwYXNz", forHTTPHeaderField: "Authorization")
        let strippedDowngrade = URLSessionWebDAVTransport.redirectedRequest(
            proposed: downgrade,
            originalHost: "nas.local",
            originalScheme: "https",
            originalPort: 443
        )
        XCTAssertNil(strippedDowngrade.value(forHTTPHeaderField: "Authorization"))

        var otherPort = URLRequest(url: URL(string: "https://nas.local:8443/dav/book.epub")!)
        otherPort.setValue("Basic dXNlcjpwYXNz", forHTTPHeaderField: "Authorization")
        let strippedPort = URLSessionWebDAVTransport.redirectedRequest(
            proposed: otherPort,
            originalHost: "nas.local",
            originalScheme: "https",
            originalPort: 443
        )
        XCTAssertNil(strippedPort.value(forHTTPHeaderField: "Authorization"))

        var sameOrigin = URLRequest(url: URL(string: "https://nas.local:443/dav/other.epub")!)
        sameOrigin.setValue("Basic dXNlcjpwYXNz", forHTTPHeaderField: "Authorization")
        let kept = URLSessionWebDAVTransport.redirectedRequest(
            proposed: sameOrigin,
            originalHost: "nas.local",
            originalScheme: "https",
            originalPort: 443
        )
        XCTAssertEqual(kept.value(forHTTPHeaderField: "Authorization"), "Basic dXNlcjpwYXNz")
    }

    /// CR-506：Retry-After 超大数值夹取到 60s，HTTP 日期与非法输入不崩溃。
    func testRetryAfterDelayClampsHugeValuesAndParsesHTTPDates() {
        XCTAssertEqual(WebDAVClient.retryAfterDelay("7"), 7)
        XCTAssertEqual(WebDAVClient.retryAfterDelay("1e20"), 60)
        XCTAssertEqual(WebDAVClient.retryAfterDelay("999999999999999999999999"), 60)
        XCTAssertEqual(WebDAVClient.retryAfterDelay("-5"), 0)
        XCTAssertNil(WebDAVClient.retryAfterDelay("Infinity"))
        XCTAssertNil(WebDAVClient.retryAfterDelay("not-a-date"))
        XCTAssertNil(WebDAVClient.retryAfterDelay(nil))

        let now = ISO8601DateFormatter().date(from: "2027-01-02T00:00:00Z")!
        XCTAssertEqual(
            WebDAVClient.retryAfterDelay("Sat, 02 Jan 2027 00:00:30 GMT", now: now),
            30
        )
        XCTAssertEqual(
            WebDAVClient.retryAfterDelay("Sat, 02 Jan 2027 00:00:00 GMT", now: now.addingTimeInterval(120)),
            0
        )
        XCTAssertEqual(
            WebDAVClient.retryAfterDelay("Sat, 02 Jan 2027 01:00:00 GMT", now: now),
            60
        )
    }

    /// CR-506：文件上传先 PUT 到 .part 再 MOVE 覆盖目标，避免远端留下半个文件。
    func testAtomicUploadWritesPartThenMovesWithOverwrite() async throws {
        let server = WebDAVServer(
            name: "测试",
            baseURL: "https://dav.example.com/dav",
            username: "alice",
            rootPath: "/Books",
            syncPath: "/InterLine"
        )
        let transport = MockWebDAVTransport([.init(status: 201), .init(status: 201)])
        let client = try WebDAVClient(server: server, password: "secret", transport: transport)
        let local = FileManager.default.temporaryDirectory
            .appendingPathComponent("atomic-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: local) }
        try Data("hello".utf8).write(to: local)

        try await client.uploadFileAtomically(from: local, to: "/InterLine/books/book.epub")

        let requests = transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].httpMethod, "PUT")
        XCTAssertTrue(requests[0].url?.path.hasSuffix("/InterLine/books/book.epub.part") == true)
        XCTAssertEqual(requests[1].httpMethod, "MOVE")
        XCTAssertTrue(requests[1].url?.path.hasSuffix("/InterLine/books/book.epub.part") == true)
        XCTAssertTrue(requests[1].value(forHTTPHeaderField: "Destination")?.hasSuffix("/InterLine/books/book.epub") == true)
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Overwrite"), "T")
    }

    func testClientConnectionEnsureDirectory429RetryAndErrorMapping() async throws {
        let server = WebDAVServer(
            name: "测试",
            baseURL: "https://dav.example.com/dav",
            username: "alice",
            rootPath: "/Books",
            syncPath: "/InterLine"
        )
        let transport = MockWebDAVTransport([
            .init(status: 207, text: "<d:multistatus xmlns:d=\"DAV:\"/>"),
            .init(status: 405),
            .init(status: 201),
            .init(status: 429, headers: ["Retry-After": "0.05"]),
            .init(status: 200, text: "{\"ok\":true}"),
            .init(status: 404),
            .init(status: 401)
        ])
        let client = try WebDAVClient(server: server, password: "secret", transport: transport)

        try await client.testConnection()
        try await client.ensureDirectory(at: "/InterLine/books")
        let fetched = try await client.downloadDataIfPresent(at: "/InterLine/InterLine-sync.json")
        XCTAssertEqual(fetched, Data("{\"ok\":true}".utf8))

        let missing = try await client.downloadDataIfPresent(at: "/InterLine/missing.json")
        XCTAssertNil(missing)

        do {
            try await client.testConnection()
            XCTFail("Expected 401 authenticationFailed")
        } catch let error as WebDAVError {
            XCTAssertEqual(error, .authenticationFailed)
        }

        let requests = transport.requests
        XCTAssertEqual(requests.count, 7)
        XCTAssertEqual(requests[0].httpMethod, "PROPFIND")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Depth"), "0")
        XCTAssertEqual(
            requests[0].value(forHTTPHeaderField: "Authorization"),
            "Basic \(Data("alice:secret".utf8).base64EncodedString())"
        )
        XCTAssertEqual(requests[1].httpMethod, "MKCOL")
        XCTAssertTrue(requests[1].url?.absoluteString.hasSuffix("/dav/InterLine/") == true)
        XCTAssertEqual(requests[2].httpMethod, "MKCOL")
        XCTAssertTrue(requests[2].url?.absoluteString.hasSuffix("/dav/InterLine/books/") == true)
    }

    // MARK: - Store 持久化与密码隔离

    func testStoreCRUDPersistsMetadataAndIsolatesPasswordInSecretStore() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = InMemoryWebDAVSecretStore()

        let store = WebDAVStore(defaults: defaults, secrets: secrets, reloadDefaults: {})
        let server = WebDAVServer(
            name: "家庭 NAS",
            baseURL: "http://192.168.1.50:5244/dav",
            username: "reader"
        )
        let secretPassword = "SuperSecretAppPassword-987654"
        store.saveServer(server, password: secretPassword)

        XCTAssertEqual(store.servers.count, 1)
        XCTAssertEqual(store.syncConfig.serverID, server.id)
        XCTAssertEqual(store.password(for: server.id), secretPassword)

        // 严格校验 UserDefaults 中绝不包含密码明文
        let rawServersData = defaults.data(forKey: WebDAVStore.serversKey) ?? Data()
        let rawConfigData = defaults.data(forKey: WebDAVStore.syncConfigKey) ?? Data()
        XCTAssertFalse(String(decoding: rawServersData, as: UTF8.self).contains(secretPassword))
        XCTAssertFalse(String(decoding: rawConfigData, as: UTF8.self).contains(secretPassword))

        // 重载新实例可还原配置与钥匙串密码
        let reloaded = WebDAVStore(defaults: defaults, secrets: secrets, reloadDefaults: {})
        XCTAssertEqual(reloaded.servers.first?.name, "家庭 NAS")
        XCTAssertEqual(reloaded.password(for: server.id), secretPassword)

        // 删除服务器同时清理钥匙串中的密码
        reloaded.deleteServer(id: server.id)
        XCTAssertTrue(reloaded.servers.isEmpty)
        XCTAssertNil(reloaded.syncConfig.serverID)
        XCTAssertEqual(reloaded.password(for: server.id), "")
    }

    // MARK: - 双向进度合并与端到端同步

    func testSyncMergerResolvesConflictsAndPreservesRemoteOnlyBooks() {
        let day = Date(timeIntervalSince1970: 1_767_000_000)
        let tOlder = day
        let tNewer = day.addingTimeInterval(3600)

        let localA = WebDAVSyncSnapshot.BookProgress(
            key: "book:aaa", kind: "book", hash: "aaa", title: "书 A",
            progress: 0.25, page: 10, count: 100, openedAt: tOlder,
            finishedAt: nil, locatorJSON: nil, bookmarkData: nil, readingPreferences: nil
        )
        let remoteA = WebDAVSyncSnapshot.BookProgress(
            key: "book:aaa", kind: "book", hash: "aaa", title: "书 A",
            progress: 0.68, page: 42, count: 100, openedAt: tNewer,
            finishedAt: nil, locatorJSON: Data("{\"href\":\"ch5\"}".utf8),
            bookmarkData: Data("[1]".utf8), readingPreferences: nil
        )
        let localB = WebDAVSyncSnapshot.BookProgress(
            key: "book:bbb", kind: "book", hash: "bbb", title: "书 B",
            progress: 0.90, page: 90, count: 100, openedAt: tNewer,
            finishedAt: nil, locatorJSON: nil, bookmarkData: nil, readingPreferences: nil
        )
        let remoteB = WebDAVSyncSnapshot.BookProgress(
            key: "book:bbb", kind: "book", hash: "bbb", title: "书 B",
            progress: 0.40, page: 40, count: 100, openedAt: tOlder,
            finishedAt: nil, locatorJSON: nil, bookmarkData: nil, readingPreferences: nil
        )
        let remoteOnlyC = WebDAVSyncSnapshot.BookProgress(
            key: "comic:ccc", kind: "comic", hash: "ccc", title: "iPad 独有漫画",
            progress: 0.50, page: 25, count: 50, openedAt: tNewer,
            finishedAt: nil, locatorJSON: nil, bookmarkData: nil, readingPreferences: nil
        )

        let recID = UUID()
        let localRec = WebDAVSyncSnapshot.ReadingDayRecord(
            id: recID, bookKey: "book:aaa", bookTitle: "书 A", bookAuthor: "作者",
            day: day, updatedAt: tOlder, duration: 600
        )
        let remoteRec = WebDAVSyncSnapshot.ReadingDayRecord(
            id: UUID(), bookKey: "book:aaa", bookTitle: "书 A", bookAuthor: "作者",
            day: day, updatedAt: tNewer, duration: 1800
        )

        let localSnap = WebDAVSyncSnapshot(version: 1, updatedAt: tNewer, books: [localA, localB], records: [localRec], preferences: nil)
        let remoteSnap = WebDAVSyncSnapshot(version: 1, updatedAt: tNewer, books: [remoteA, remoteB, remoteOnlyC], records: [remoteRec], preferences: nil)

        let merged = WebDAVSyncMerger.merge(local: localSnap, remote: remoteSnap, syncPreferences: false, now: tNewer)

        // 书 A 由较新的远端胜出并回写本机；书 B 本机较新触发上传；iPad 独有漫画 C 保留不丢失
        XCTAssertEqual(merged.localBookUpdates.map(\.key), ["book:aaa"])
        XCTAssertEqual(merged.localBookUpdates.first?.progress ?? 0, 0.68, accuracy: 0.0001)
        XCTAssertEqual(merged.mergedSnapshot.books.count, 3)
        XCTAssertTrue(merged.mergedSnapshot.books.contains { $0.key == "comic:ccc" })
        XCTAssertTrue(merged.shouldUpload)

        // 同日阅读记录取较大时长 1800s，并保留本机记录 ID
        XCTAssertEqual(merged.localRecordUpdates.count, 1)
        XCTAssertEqual(merged.localRecordUpdates.first?.id, recID)
        XCTAssertEqual(merged.localRecordUpdates.first?.duration ?? 0, 1800, accuracy: 0.1)
    }

    func testEndToEndSyncProgressNowUpdatesSwiftDataAndUploadsMergedSnapshot() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let container = try makeContainer()

        let day = Date(timeIntervalSince1970: 1_767_000_000)
        let tOlder = day
        let tNewer = day.addingTimeInterval(7200)

        let seedContext = ModelContext(container)
        let localBook1 = Book(
            fileHash: String(repeating: "a", count: 64),
            title: "同步测试书",
            author: "作者甲",
            lastOpenedAt: tOlder,
            totalProgression: 0.20,
            currentPageIndex: 10,
            pageCount: 100
        )
        let localOnlyBook = Book(
            fileHash: String(repeating: "b", count: 64),
            title: "本机新增书",
            author: "作者乙",
            lastOpenedAt: tNewer,
            totalProgression: 0.35,
            currentPageIndex: 15,
            pageCount: 80
        )
        seedContext.insert(localBook1)
        seedContext.insert(localOnlyBook)
        try seedContext.save()

        let remoteSnapshot = WebDAVSyncSnapshot(
            version: 1,
            updatedAt: tNewer,
            books: [
                WebDAVSyncSnapshot.BookProgress(
                    key: "book:\(localBook1.fileHash)",
                    kind: "book",
                    hash: localBook1.fileHash,
                    title: "同步测试书",
                    progress: 0.75,
                    page: 75,
                    count: 100,
                    openedAt: tNewer,
                    finishedAt: nil,
                    locatorJSON: Data("{\"href\":\"ch9\"}".utf8),
                    bookmarkData: Data("[{\"id\":1}]".utf8),
                    readingPreferences: nil
                ),
                WebDAVSyncSnapshot.BookProgress(
                    key: "comic:\(String(repeating: "c", count: 64))",
                    kind: "comic",
                    hash: String(repeating: "c", count: 64),
                    title: "远端漫画",
                    progress: 0.50,
                    page: 20,
                    count: 40,
                    openedAt: tNewer,
                    finishedAt: nil,
                    locatorJSON: nil,
                    bookmarkData: nil,
                    readingPreferences: nil
                )
            ],
            records: [
                WebDAVSyncSnapshot.ReadingDayRecord(
                    id: UUID(),
                    bookKey: "book:\(localBook1.fileHash)",
                    bookTitle: "同步测试书",
                    bookAuthor: "作者甲",
                    day: day,
                    updatedAt: tNewer,
                    duration: 1200
                )
            ],
            preferences: nil
        )
        let remoteJSON = try JSONEncoder().encode(remoteSnapshot)

        let transport = MockWebDAVTransport([
            .init(status: 405),                  // MKCOL /InterLine/
            .init(status: 200, body: remoteJSON), // GET InterLine-sync.json
            .init(status: 204)                   // PUT InterLine-sync.json
        ])

        let store = WebDAVStore(
            defaults: defaults,
            secrets: InMemoryWebDAVSecretStore(),
            transportFactory: { _, _ in transport },
            reloadDefaults: {}
        )
        let server = WebDAVServer(
            name: "测试云",
            baseURL: "https://dav.example.com/dav",
            username: "tester",
            rootPath: "/",
            syncPath: "/InterLine"
        )
        store.saveServer(server, password: "pw")

        let summary = try await store.syncProgressNow(container: container)
        XCTAssertTrue(summary.contains("更新本机 1 本进度"))
        XCTAssertTrue(summary.contains("已上传云端"))
        XCTAssertNotNil(store.syncConfig.lastSyncedAt)

        // 验证本机数据库已更新进度与阅读记录
        let verifyContext = ModelContext(container)
        let books = try verifyContext.fetch(FetchDescriptor<Book>())
        let updated = try XCTUnwrap(books.first { $0.fileHash == localBook1.fileHash })
        XCTAssertEqual(updated.totalProgression, 0.75, accuracy: 0.0001)
        XCTAssertEqual(updated.currentPageIndex, 75)
        XCTAssertEqual(updated.locatorJSON, Data("{\"href\":\"ch9\"}".utf8))

        let records = try verifyContext.fetch(FetchDescriptor<ReadingRecord>())
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.duration ?? 0, 1200, accuracy: 0.1)

        // 验证上传至云端的清单保留了全部 3 本书
        let putReq = try XCTUnwrap(transport.requests.first { $0.httpMethod == "PUT" })
        let uploaded = try JSONDecoder().decode(WebDAVSyncSnapshot.self, from: try XCTUnwrap(putReq.httpBody))
        XCTAssertEqual(uploaded.books.count, 3)
    }

    // MARK: - 后台/前台自动同步冷却与开关守卫

    func testAutoSyncBackgroundAndForegroundGuardsAndCooldowns() throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let container = try makeContainer()
        let transport = MockWebDAVTransport([
            .init(status: 405),
            .init(status: 404),
            .init(status: 204),
            .init(status: 405),
            .init(status: 404),
            .init(status: 204)
        ])
        let store = WebDAVStore(
            defaults: defaults,
            secrets: InMemoryWebDAVSecretStore(),
            transportFactory: { _, _ in transport },
            reloadDefaults: {}
        )
        let server = WebDAVServer(name: "NAS", baseURL: "https://dav.example.com/dav", username: "u")
        store.saveServer(server, password: "p")

        let t0 = Date(timeIntervalSince1970: 1_767_100_000)

        // 自动同步关闭时，退出 / 退后台 / 回前台均不触发
        XCTAssertFalse(store.triggerAutoSyncOnExit(container: container))
        XCTAssertFalse(store.triggerAutoSyncOnBackground(container: container, now: t0))
        XCTAssertFalse(store.triggerAutoSyncOnForeground(container: container, now: t0))

        // 开启自动同步后，退后台首次触发，5 秒冷却内再次触发会被合并跳过
        store.syncConfig.autoSyncOnExit = true
        XCTAssertTrue(store.triggerAutoSyncOnBackground(container: container, minimumInterval: 5, now: t0))
        XCTAssertFalse(store.triggerAutoSyncOnBackground(container: container, minimumInterval: 5, now: t0.addingTimeInterval(2)))
        XCTAssertTrue(store.triggerAutoSyncOnBackground(container: container, minimumInterval: 5, now: t0.addingTimeInterval(6)))

        // 前台同步遵守 60 秒冷却，防止频繁切应用重复请求
        XCTAssertTrue(store.triggerAutoSyncOnForeground(container: container, minimumInterval: 60, now: t0))
        XCTAssertFalse(store.triggerAutoSyncOnForeground(container: container, minimumInterval: 60, now: t0.addingTimeInterval(30)))
        XCTAssertTrue(store.triggerAutoSyncOnForeground(container: container, minimumInterval: 60, now: t0.addingTimeInterval(65)))
    }

    // MARK: - 远端偏好写回与 reloadDefaults 回调

    func testWebDAVSyncInvokesReloadDefaultsWhenApplyingRemotePreferences() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let container = try makeContainer()

        let t0 = Date(timeIntervalSince1970: 1_767_000_000)
        let remotePrefs = LibraryBackup.PreferencesSnapshot(appTheme: "dark", displayHighRefreshLock: false)
        let remoteSnapshot = WebDAVSyncSnapshot(
            version: 1,
            updatedAt: t0.addingTimeInterval(3600),
            books: [],
            records: [],
            preferences: remotePrefs
        )
        let remoteJSON = try JSONEncoder().encode(remoteSnapshot)
        let transport = MockWebDAVTransport([
            .init(status: 405),                   // MKCOL /InterLine/
            .init(status: 200, body: remoteJSON)  // GET InterLine-sync.json
        ])

        var reloadCount = 0
        let store = WebDAVStore(
            defaults: defaults,
            secrets: InMemoryWebDAVSecretStore(),
            transportFactory: { _, _ in transport },
            reloadDefaults: { reloadCount += 1 }
        )
        let server = WebDAVServer(
            name: "测试云",
            baseURL: "https://dav.example.com/dav",
            username: "tester",
            rootPath: "/",
            syncPath: "/InterLine"
        )
        store.saveServer(server, password: "pw")
        store.syncConfig.syncPreferences = true
        store.syncConfig.lastSyncedAt = t0

        let summary = try await store.syncProgressNow(container: container)
        XCTAssertEqual(reloadCount, 1)
        XCTAssertTrue(summary.contains("已同步全局设置"))
        XCTAssertEqual(defaults.string(forKey: "app.theme"), "dark")
        XCTAssertEqual(defaults.object(forKey: "display.highRefreshLock") as? Bool, false)

        // 远端时间戳更新且本机无书籍/记录变更：只发 MKCOL + GET，不触发 PUT 上传
        XCTAssertEqual(transport.requests.compactMap(\.httpMethod), ["MKCOL", "GET"])
    }

    func testWebDAVRestoreLibraryInvokesReloadDefaults() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let container = try makeContainer()

        // LibraryBackup 无 memberwise init：由空容器构造后替换 preferences 快照
        var remoteBackup = try LibraryBackup(context: ModelContext(container), defaults: defaults)
        remoteBackup.preferences = LibraryBackup.PreferencesSnapshot(appTheme: "dark", displayHighRefreshLock: false)
        remoteBackup.fonts = nil
        XCTAssertTrue(remoteBackup.entries.isEmpty)
        let manifestData = try JSONEncoder().encode(remoteBackup)

        // entries 为空、fonts 为 nil：restoreLibraryFromWebDAV 只会请求 1 次 GET manifest
        let transport = MockWebDAVTransport([.init(status: 200, body: manifestData)])
        var reloadCount = 0
        let store = WebDAVStore(
            defaults: defaults,
            secrets: InMemoryWebDAVSecretStore(),
            transportFactory: { _, _ in transport },
            reloadDefaults: { reloadCount += 1 }
        )
        let server = WebDAVServer(
            name: "测试云",
            baseURL: "https://dav.example.com/dav",
            username: "tester",
            rootPath: "/",
            syncPath: "/InterLine"
        )
        store.saveServer(server, password: "pw")

        XCTAssertNil(defaults.string(forKey: "app.theme"))
        XCTAssertEqual(reloadCount, 0)

        let summary = try await store.restoreLibraryFromWebDAV(container: container, onStatus: { _ in })

        XCTAssertEqual(reloadCount, 1)
        XCTAssertTrue(summary.contains("已还原全局设置"))
        XCTAssertEqual(defaults.string(forKey: "app.theme"), "dark")
        XCTAssertEqual(defaults.object(forKey: "display.highRefreshLock") as? Bool, false)
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(transport.requests.first?.httpMethod, "GET")
        XCTAssertEqual(transport.requests.first?.url?.path, "/dav/InterLine/InterLine.json")
    }

    /// CR-506：WebDAV 恢复时单本下载/校验失败只跳过该本，其余书仍正常恢复并写入摘要。
    func testWebDAVRestoreSkipsCorruptBookWithoutVetoingLibrary() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = try makeContainer()
        let context = ModelContext(source)
        let goodData = Data("good-book-\(UUID().uuidString)".utf8)
        let badData = Data("bad-book-\(UUID().uuidString)".utf8)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cr506-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let goodTemp = tempDir.appendingPathComponent("good.epub")
        let badTemp = tempDir.appendingPathComponent("bad.epub")
        try goodData.write(to: goodTemp)
        try badData.write(to: badTemp)
        let goodHash = try await BookStorage.sha256(of: goodTemp)
        let badHash = try await BookStorage.sha256(of: badTemp)
        try BookStorage.ensureDirectories()
        let goodURL = BookStorage.fileURL(forHash: goodHash)
        let badURL = BookStorage.fileURL(forHash: badHash)
        try goodData.write(to: goodURL)
        try badData.write(to: badURL)
        defer {
            try? FileManager.default.removeItem(at: goodURL)
            try? FileManager.default.removeItem(at: badURL)
        }
        context.insert(Book(fileHash: goodHash, title: "完整的一本"))
        context.insert(Book(fileHash: badHash, title: "损坏的一本"))
        try context.save()

        let backup = try LibraryBackup(context: context)
        let directory = try await backup.export()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifestData = try Data(contentsOf: directory.appendingPathComponent("InterLine.json"))
        let manifest = try JSONDecoder().decode(LibraryBackup.self, from: manifestData)
        XCTAssertEqual(manifest.entries.count, 2)

        // 模拟本机没有备份文件，恢复必须走云端下载。
        try FileManager.default.removeItem(at: goodURL)
        try FileManager.default.removeItem(at: badURL)

        var stubs: [MockWebDAVTransport.Stub] = [.init(status: 200, body: manifestData)]
        for entry in manifest.entries {
            if entry.hash == goodHash {
                stubs.append(.init(status: 200, body: goodData))
                stubs.append(.init(status: 404)) // 主封面
                stubs.append(.init(status: 404)) // 兼容旧封面
            } else {
                stubs.append(.init(status: 500)) // 第 1 次下载失败
                stubs.append(.init(status: 500)) // 重试仍失败
            }
        }
        let transport = MockWebDAVTransport(stubs)
        let store = WebDAVStore(
            defaults: defaults,
            secrets: InMemoryWebDAVSecretStore(),
            transportFactory: { _, _ in transport },
            reloadDefaults: {}
        )
        let server = WebDAVServer(
            name: "测试云",
            baseURL: "https://dav.example.com/dav",
            username: "tester",
            rootPath: "/",
            syncPath: "/InterLine"
        )
        store.saveServer(server, password: "pw")

        let target = try makeContainer()
        let summary = try await store.restoreLibraryFromWebDAV(container: target, onStatus: { _ in })
        XCTAssertTrue(summary.contains("1 本下载校验失败已跳过"), summary)
        XCTAssertTrue(summary.contains("损坏的一本"), summary)
        let restored = try ModelContext(target).fetch(FetchDescriptor<Book>())
        XCTAssertEqual(restored.map(\.title), ["完整的一本"])
    }

    /// CR-506：远端原书首次下载中途断开只留下半截文件，恢复流程清理后重传成功，书库只含校验通过的完整书。
    func testWebDAVRestoreRetriesPartialBookDownloadWithoutLeavingCorruptFile() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let source = try makeContainer()
        let context = ModelContext(source)
        let bookData = Data("retry-book-\(UUID().uuidString)".utf8)
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("cr506-part-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let tempURL = tempDir.appendingPathComponent("book.epub")
        try bookData.write(to: tempURL)
        let hash = try await BookStorage.sha256(of: tempURL)
        try BookStorage.ensureDirectories()
        let localURL = BookStorage.fileURL(forHash: hash)
        try bookData.write(to: localURL)
        defer { try? FileManager.default.removeItem(at: localURL) }
        context.insert(Book(fileHash: hash, title: "半截重传"))
        try context.save()
        let backup = try LibraryBackup(context: context)
        let directory = try await backup.export()
        defer { try? FileManager.default.removeItem(at: directory) }
        let manifestData = try Data(contentsOf: directory.appendingPathComponent("InterLine.json"))
        let manifest = try JSONDecoder().decode(LibraryBackup.self, from: manifestData)
        XCTAssertEqual(manifest.entries.count, 1)
        try FileManager.default.removeItem(at: localURL)

        let transport = PartialThenValidDownloadTransport(manifestData: manifestData, bookData: bookData)
        let store = WebDAVStore(
            defaults: defaults,
            secrets: InMemoryWebDAVSecretStore(),
            transportFactory: { _, _ in transport },
            reloadDefaults: {}
        )
        let server = WebDAVServer(
            name: "测试云",
            baseURL: "https://dav.example.com/dav",
            username: "tester",
            rootPath: "/",
            syncPath: "/InterLine"
        )
        store.saveServer(server, password: "pw")

        let target = try makeContainer()
        let summary = try await store.restoreLibraryFromWebDAV(container: target, onStatus: { _ in })
        XCTAssertEqual(transport.attempts, 2, "半截下载失败后应清理暂存并重试完整下载")
        XCTAssertFalse(summary.contains("校验失败"), summary)
        let restored = try ModelContext(target).fetch(FetchDescriptor<Book>())
        XCTAssertEqual(restored.map(\.title), ["半截重传"])
        XCTAssertEqual(restored.map(\.fileHash), [hash])
    }

    // MARK: - 设置搜索索引兼容性

    func testSettingsSearchIndexFindsWebDAVWithoutBreakingBackupPriority() {
        XCTAssertEqual(SettingsSearchIndex.search("webdav").first?.destination, .webdav)
        XCTAssertEqual(SettingsSearchIndex.search("坚果云").first?.destination, .webdav)
        XCTAssertEqual(SettingsSearchIndex.search("nas").first?.destination, .webdav)
        XCTAssertEqual(SettingsSearchIndex.search("备份").first?.destination, .storage)
    }

    // MARK: - 统一远端书籍来源协议适配器（RemoteBookSource）

    func testRemoteBookSourceAdaptersUnifyWebDAVAndCloudListingAndDownload() async throws {
        // 1. WebDAVRemoteBookSource
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <d:multistatus xmlns:d="DAV:">
          <d:response>
            <d:href>/dav/Books/</d:href>
            <d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat>
          </d:response>
          <d:response>
            <d:href>/dav/Books/Novel.epub</d:href>
            <d:propstat><d:prop><d:getcontentlength>4096</d:getcontentlength><d:resourcetype/></d:prop></d:propstat>
          </d:response>
        </d:multistatus>
        """
        let transport = MockWebDAVTransport([.init(status: 207, body: Data(xml.utf8))])
        let server = WebDAVServer(name: "NAS", baseURL: "https://dav.example.com/dav", username: "u", rootPath: "/Books")
        let client = try WebDAVClient(server: server, password: "p", transport: transport)
        let webdavSource: any RemoteBookSource = WebDAVRemoteBookSource(client: client)

        XCTAssertEqual(webdavSource.displayName, "NAS")
        XCTAssertEqual(webdavSource.rootPath, "/Books")
        let webdavPage = try await webdavSource.listItems(at: webdavSource.rootPath)
        XCTAssertNil(webdavPage.nextCursor)
        XCTAssertEqual(webdavPage.items.map(\.name), ["Novel.epub"])
        XCTAssertEqual(webdavPage.items.first?.size, 4096)
    }

    // MARK: - P0 回归：字段级偏好合并与清单预检

    func testSyncMergerMergesPreferencesFieldByFieldWithoutNilWipe() {
        let t0 = Date(timeIntervalSince1970: 1_767_000_000)
        let tNewer = t0.addingTimeInterval(3600)
        let localPrefs = LibraryBackup.PreferencesSnapshot(
            comicTapZones: nil,
            appTheme: "light",
            displayHighRefreshLock: false,
            comicDoubleTapZoom: true
        )
        let remotePrefs = LibraryBackup.PreferencesSnapshot(
            comicTapZones: Data("zones".utf8),
            appTheme: "dark",
            appTint: "松绿",
            displayHighRefreshLock: nil
        )
        let localSnap = WebDAVSyncSnapshot(version: 1, updatedAt: t0, books: [], records: [], preferences: localPrefs)
        let remoteSnap = WebDAVSyncSnapshot(version: 1, updatedAt: tNewer, books: [], records: [], preferences: remotePrefs)

        let remoteNewer = WebDAVSyncMerger.merge(local: localSnap, remote: remoteSnap, syncPreferences: true, now: tNewer)
        let mergedPrefs = remoteNewer.mergedSnapshot.preferences
        XCTAssertEqual(mergedPrefs?.appTheme, "dark", "双方都有值时较新快照胜出")
        XCTAssertEqual(mergedPrefs?.appTint, "松绿", "较新快照独有的字段必须并入")
        XCTAssertEqual(mergedPrefs?.displayHighRefreshLock, false, "较新快照缺省时保留旧快照值，不得被 nil 抹掉")
        XCTAssertTrue(mergedPrefs?.comicDoubleTapZoom == true)
        XCTAssertEqual(mergedPrefs?.comicTapZones, Data("zones".utf8), "本机未设置的键由远端补齐")
        XCTAssertTrue(remoteNewer.applyRemotePreferences)
        XCTAssertTrue(remoteNewer.shouldUpload, "合并结果与本机/远端都不同，需要上传合并后的快照")
        XCTAssertEqual(remoteNewer.mergedSnapshot.version, 2, "D5-A：合并写回的新快照以 version=2 作标记，行为按字段存在性裁决")

        // 本机快照更新时以本机冲突值为准，但远端独有字段仍保留。
        let localNewerSnap = WebDAVSyncSnapshot(version: 1, updatedAt: tNewer, books: [], records: [], preferences: localPrefs)
        let remoteOlderSnap = WebDAVSyncSnapshot(version: 1, updatedAt: t0, books: [], records: [], preferences: remotePrefs)
        let localNewer = WebDAVSyncMerger.merge(local: localNewerSnap, remote: remoteOlderSnap, syncPreferences: true, now: tNewer)
        XCTAssertEqual(localNewer.mergedSnapshot.preferences?.appTheme, "light")
        XCTAssertEqual(localNewer.mergedSnapshot.preferences?.appTint, "松绿")
        XCTAssertEqual(localNewer.mergedSnapshot.preferences?.comicTapZones, Data("zones".utf8))
        XCTAssertTrue(localNewer.applyRemotePreferences, "本机较旧快照缺失的远端独有字段仍需并回本机")

        // 关闭同步时偏好不参与合并：本机不应用远端偏好，合并快照原样保留远端偏好，避免上传时抹掉云端字段。
        let disabled = WebDAVSyncMerger.merge(local: localSnap, remote: remoteSnap, syncPreferences: false, now: tNewer)
        XCTAssertFalse(disabled.applyRemotePreferences)
        XCTAssertEqual(disabled.mergedSnapshot.preferences, remotePrefs)
    }

    func testWebDAVRestoreRejectsTamperedManifestBeforeAnyFileDownload() async throws {
        let container = try makeContainer()
        let baseBackup = try LibraryBackup(context: ModelContext(container))
        let baseObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(baseBackup)) as? [String: Any]
        )
        let tamperedFonts: [[String: String]] = [
            ["file": "../evil.ttf", "hash": String(repeating: "a", count: 64)],
            ["file": "/tmp/evil.ttf", "hash": String(repeating: "a", count: 64)],
            ["file": "evil.exe", "hash": String(repeating: "a", count: 64)],
            ["file": "evil.ttf", "hash": "zz"]
        ]

        for font in tamperedFonts {
            let (defaults, suite) = makeDefaults()
            defer { defaults.removePersistentDomain(forName: suite) }
            var obj = baseObject
            obj["fonts"] = [font]
            let manifestData = try JSONSerialization.data(withJSONObject: obj)
            XCTAssertNoThrow(try JSONDecoder().decode(LibraryBackup.self, from: manifestData))
            let transport = MockWebDAVTransport([.init(status: 200, body: manifestData)])
            let store = WebDAVStore(
                defaults: defaults,
                secrets: InMemoryWebDAVSecretStore(),
                transportFactory: { _, _ in transport },
                reloadDefaults: {}
            )
            let server = WebDAVServer(
                name: "测试云", baseURL: "https://dav.example.com/dav", username: "tester",
                rootPath: "/", syncPath: "/InterLine"
            )
            store.saveServer(server, password: "pw")

            do {
                _ = try await store.restoreLibraryFromWebDAV(container: container, onStatus: { _ in })
                XCTFail("篡改清单必须被拒绝：\(font["file"] ?? "")")
            } catch let error as WebDAVError {
                if case .invalidBackup = error {} else {
                    XCTFail("期望 invalidBackup，实际 \(error)")
                }
            }
            XCTAssertEqual(transport.requests.count, 1, "预检失败必须在下载任何文件之前终止")
            XCTAssertEqual(transport.requests.first?.httpMethod, "GET")
        }
    }

    func testBookmarkSyncMergesUnionAndHonorsTombstones() throws {
        let earlier = Date(timeIntervalSince1970: 1_000)
        let later = Date(timeIntervalSince1970: 2_000)
        let now = Date(timeIntervalSince1970: 3_000)

        let union = BookmarkSync.merge(
            kind: "comic",
            localData: Data("[1,2]".utf8),
            remoteData: Data("[2,3]".utf8),
            localTombstones: [:],
            remoteTombstones: [:],
            localUpdatedAt: earlier,
            remoteUpdatedAt: later,
            now: now
        )
        let unionPages = try JSONDecoder().decode([Int].self, from: try XCTUnwrap(union.bookmarkData))
        XCTAssertEqual(unionPages, [1, 2, 3])
        XCTAssertTrue(union.changedFromLocal)
        XCTAssertTrue(union.tombstones.isEmpty)

        // 本地删除第 1 页（墓碑较新），远端仍保留：[1,2] → [2]
        let deleted = BookmarkSync.merge(
            kind: "comic",
            localData: Data("[2]".utf8),
            remoteData: Data("[1,2]".utf8),
            localTombstones: ["comic|1": now],
            remoteTombstones: [:],
            localUpdatedAt: now,
            remoteUpdatedAt: earlier,
            now: now
        )
        let deletedPages = try JSONDecoder().decode([Int].self, from: try XCTUnwrap(deleted.bookmarkData))
        XCTAssertEqual(deletedPages, [2])
        XCTAssertNotNil(deleted.tombstones["comic|1"], "被墓碑删除的键应保留墓碑")

        let resurrected = BookmarkSync.merge(
            kind: "comic",
            localData: Data("[2]".utf8),
            remoteData: Data("[1,2]".utf8),
            localTombstones: ["comic|1": now],
            remoteTombstones: [:],
            localUpdatedAt: now,
            remoteUpdatedAt: later.addingTimeInterval(1_500),
            now: now.addingTimeInterval(3_000)
        )
        let resurrectedPages = try JSONDecoder().decode([Int].self, from: try XCTUnwrap(resurrected.bookmarkData))
        XCTAssertEqual(resurrectedPages, [1, 2], "远端在墓碑之后的新增应重新生效")
    }

    /// 跨模块回归：验证 `BookmarkSync` 能正确解码、并集合并、墓碑删除并回编码
    /// `EpubFeature` 真实使用的 `JSONEncoder().encode([Data])`（Base64 Readium Locator JSON 数据数组）格式。
    func testBookmarkSyncPreservesAndMergesBase64EncodedReadiumLocatorBookmarks() throws {
        let loc1 = Data(#"{"href":"chapter1.xhtml","type":"application/xhtml+xml","locations":{"progression":0.25}}"#.utf8)
        let loc2 = Data(#"{"href":"chapter2.xhtml","type":"application/xhtml+xml","locations":{"progression":0.50}}"#.utf8)
        let loc3 = Data(#"{"href":"chapter3.xhtml","type":"application/xhtml+xml","locations":{"progression":0.75}}"#.utf8)

        let localData = try JSONEncoder().encode([loc1, loc2])
        let remoteData = try JSONEncoder().encode([loc2, loc3])
        let earlier = Date(timeIntervalSince1970: 1_000)
        let later = Date(timeIntervalSince1970: 2_000)
        let now = Date(timeIntervalSince1970: 3_000)

        let union = BookmarkSync.merge(
            kind: "book",
            localData: localData,
            remoteData: remoteData,
            localTombstones: [:],
            remoteTombstones: [:],
            localUpdatedAt: earlier,
            remoteUpdatedAt: later,
            now: now
        )
        let mergedRecords = try JSONDecoder().decode([Data].self, from: try XCTUnwrap(union.bookmarkData))
        let mergedHrefs = try mergedRecords.compactMap {
            ((try JSONSerialization.jsonObject(with: $0)) as? [String: Any])?["href"] as? String
        }
        XCTAssertEqual(Set(mergedHrefs), ["chapter1.xhtml", "chapter2.xhtml", "chapter3.xhtml"])
        XCTAssertTrue(union.changedFromLocal)

        // 本地删除第 1 章书签后，通过 recordEdits 生成墓碑并与远端仍保留第 1 章的数据合并。
        let afterLocalDelete = try JSONEncoder().encode([loc2])
        let tombstonesData = BookmarkSync.recordEdits(
            kind: "book",
            previous: localData,
            updated: afterLocalDelete,
            existingTombstones: nil,
            now: now
        )
        let deleted = BookmarkSync.merge(
            kind: "book",
            localData: afterLocalDelete,
            remoteData: try JSONEncoder().encode([loc1, loc2]),
            localTombstones: BookmarkSync.decodeTombstones(tombstonesData),
            remoteTombstones: [:],
            localUpdatedAt: now,
            remoteUpdatedAt: earlier,
            now: now.addingTimeInterval(10)
        )
        let afterMergeRecords = try JSONDecoder().decode([Data].self, from: try XCTUnwrap(deleted.bookmarkData))
        let afterMergeHrefs = try afterMergeRecords.compactMap {
            ((try JSONSerialization.jsonObject(with: $0)) as? [String: Any])?["href"] as? String
        }
        XCTAssertEqual(afterMergeHrefs, ["chapter2.xhtml"])
    }

    func testHighRefreshLeaseTTLAndReleaseAll() async throws {
        let suite = "high-refresh-ttl-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let manager = HighRefreshManager(defaults: defaults)
        manager.cooldownDuration = 0
        manager.leaseTTL = 0.25
        manager.isEnabled = true

        let lease = manager.acquire(reason: .comicScroll)
        XCTAssertEqual(manager.activeLeaseCount, 1)
        try await Task.sleep(nanoseconds: 120_000_000)
        lease.renew()
        try await Task.sleep(nanoseconds: 180_000_000)
        XCTAssertEqual(manager.activeLeaseCount, 1, "续期后租约仍应有效")
        try await Task.sleep(nanoseconds: 350_000_000)
        XCTAssertEqual(manager.activeLeaseCount, 0, "TTL 到期后应自动回收租约")

        let scrollLease = manager.acquire(reason: .comicScroll)
        let zoomLease = manager.acquire(reason: .comicZoom)
        XCTAssertEqual(manager.activeLeaseCount, 2)
        manager.releaseAllLeases()
        XCTAssertEqual(manager.activeLeaseCount, 0, "失活/退场应释放全部租约")
        withExtendedLifetime((scrollLease, zoomLease)) {}
    }
}
