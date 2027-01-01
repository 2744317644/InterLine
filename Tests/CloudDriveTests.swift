import XCTest
@testable import InterLine
@testable import InterLineCore
@testable import EpubFeature
@testable import RemoteSources

/// 内存实现，替代钥匙串。
private final class InMemorySecretStore: CloudSecretStore, @unchecked Sendable {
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

/// 模拟钥匙串写入失败：所有写入都不落盘且错误状态保持。
private final class FailingSecretStore: CloudSecretStore, @unchecked Sendable {
    func data(forKey key: String) -> Data? { nil }
    func set(_ data: Data?, forKey key: String) {}
    func error(forKey key: String) -> Error? { CloudKeychainError.storageFailed(-34018) }
}

private enum RefreshTestError: Error {
    case boom
}

private actor RefreshCallCounter {
    private var count = 0
    func increment() -> Int {
        count += 1
        return count
    }
    func value() -> Int { count }
}

private actor RefreshGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var arrived = false
    private var arrivalWaiter: CheckedContinuation<Void, Never>?

    func wait() async {
        arrived = true
        arrivalWaiter?.resume()
        arrivalWaiter = nil
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func waitUntilArrived() async {
        if arrived { return }
        await withCheckedContinuation { arrivalWaiter = $0 }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}

/// 按顺序返回预设响应，并记录所有请求。
private final class MockCloudTransport: CloudHTTPTransport, @unchecked Sendable {
    struct Stub {
        let status: Int
        let body: String
        let headers: [String: String]?

        init(status: Int = 200, body: String, headers: [String: String]? = nil) {
            self.status = status
            self.body = body
            self.headers = headers
        }
    }

    private let lock = NSLock()
    private var stubs: [Stub]
    private var recorded: [URLRequest] = []

    init(_ stubs: [Stub]) {
        self.stubs = stubs
    }

    var requests: [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return recorded
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        lock.lock()
        recorded.append(request)
        let stub = stubs.isEmpty ? Stub(status: 500, body: "{}") : stubs.removeFirst()
        lock.unlock()
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://example.invalid")!,
            statusCode: stub.status,
            httpVersion: "HTTP/1.1",
            headerFields: stub.headers
        )!
        return (Data(stub.body.utf8), response)
    }
}

/// 交错响应的阿里云传输桩：第一次刷新请求会等两个实例的旧令牌列表请求（均为 401）都到达后才返回新令牌，
/// 用来验证跨客户端实例的并发刷新合并与令牌轮换。
private actor InterleavingAliyunTransport: CloudHTTPTransport {
    private var refreshCount = 0
    private var listAuthorizations: [String] = []
    private var refreshWaiter: CheckedContinuation<Void, Never>?

    struct Snapshot {
        let refreshCount: Int
        let listAuthorizations: [String]
    }

    func snapshot() -> Snapshot {
        Snapshot(refreshCount: refreshCount, listAuthorizations: listAuthorizations)
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url ?? URL(string: "https://example.invalid")!
        let path = url.path
        let status: Int
        let body: String
        if path.hasSuffix("/oauth/access_token") {
            refreshCount += 1
            if listAuthorizations.filter({ $0 == "Bearer at1" }).count < 2 {
                await withCheckedContinuation { continuation in
                    refreshWaiter = continuation
                }
            }
            status = 200
            body = #"{"token_type":"Bearer","access_token":"at2","refresh_token":"r2","expires_in":7200}"#
        } else if path.hasSuffix("/adrive/v1.0/openFile/list") {
            let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
            listAuthorizations.append(authorization)
            if authorization == "Bearer at1" {
                if listAuthorizations.filter({ $0 == "Bearer at1" }).count >= 2 {
                    refreshWaiter?.resume()
                    refreshWaiter = nil
                }
                status = 401
                body = #"{"code":"AccessTokenExpired","message":"expired","request_id":"r1"}"#
            } else {
                status = 200
                body = #"{"items":[{"file_id":"f1","name":"a.epub","type":"file"}]}"#
            }
        } else {
            status = 404
            body = "{}"
        }
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (Data(body.utf8), response)
    }
}

@MainActor
final class CloudDriveTests: XCTestCase {
    private let fixedNow = Date(timeIntervalSince1970: 1_767_000_000)

    private func queryItems(of request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        var result: [String: String] = [:]
        for item in items { result[item.name] = item.value ?? "" }
        return result
    }

    private func queryValues(of request: URLRequest, name: String) -> [String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.filter { $0.name == name }.map { $0.value ?? "" }
    }

    private func jsonBody(of request: URLRequest) throws -> [String: Any] {
        let data = try XCTUnwrap(request.httpBody)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func makeSecretStore() -> InMemorySecretStore { InMemorySecretStore() }

    // MARK: - 模型

    func testCredentialsNormalizationAndCompleteness() {
        let blank = CloudCredentials(clientId: "  ", clientSecret: "\n", rootPath: "  ")
        XCTAssertEqual(blank.trimmed.clientId, "")
        XCTAssertFalse(blank.isComplete(for: .baidu))
        XCTAssertFalse(blank.isComplete(for: .aliyun))

        let baidu = CloudCredentials(clientId: " key ", clientSecret: " secret ", rootPath: " apps/demo/ ")
        XCTAssertTrue(baidu.isComplete(for: .baidu))
        XCTAssertEqual(baidu.trimmed.clientId, "key")
        XCTAssertEqual(baidu.normalizedRootPath(), "/apps/demo")

        let aliyun = CloudCredentials(clientId: "id")
        XCTAssertTrue(aliyun.isComplete(for: .aliyun))
        XCTAssertEqual(CloudCredentials(rootPath: "").normalizedRootPath(), "/")
        XCTAssertEqual(CloudCredentials(rootPath: "/").normalizedRootPath(), "/")
        XCTAssertEqual(CloudCredentials(rootPath: "///").normalizedRootPath(), "/")
        XCTAssertEqual(CloudCredentials(rootPath: "apps/demo/").normalizedRootPath(), "/apps/demo")
        XCTAssertEqual(CloudCredentials(rootPath: "/apps/demo//").normalizedRootPath(), "/apps/demo")
    }

    func testSessionExpiryAndRefreshability() {
        let session = CloudSession(accessToken: "at", refreshToken: "rt", expiresAt: fixedNow.addingTimeInterval(120))
        XCTAssertFalse(session.isExpired(at: fixedNow))
        XCTAssertTrue(session.isExpired(at: fixedNow.addingTimeInterval(70)))
        XCTAssertTrue(session.canRefresh)

        let noExpiry = CloudSession(accessToken: "at")
        XCTAssertFalse(noExpiry.isExpired(at: fixedNow.addingTimeInterval(10_000_000)))
        XCTAssertFalse(noExpiry.canRefresh)
        XCTAssertFalse(CloudSession(accessToken: "at", refreshToken: "").canRefresh)
    }

    func testCredentialStoreRoundTripAndClear() {
        let store = CloudCredentialStore(store: makeSecretStore())
        XCTAssertNil(store.credentials(for: .baidu))
        XCTAssertNil(store.session(for: .aliyun))

        let credentials = CloudCredentials(clientId: "key", clientSecret: "secret", rootPath: "/apps/demo")
        let session = CloudSession(
            accessToken: "at",
            refreshToken: "rt",
            expiresAt: fixedNow,
            accountName: "账号",
            driveId: "d1",
            driveKey: "default",
            driveOptions: [CloudDriveOption(key: "default", name: "默认空间", driveId: "d1")]
        )
        store.saveCredentials(credentials, for: .baidu)
        store.saveSession(session, for: .baidu)
        XCTAssertEqual(store.credentials(for: .baidu), credentials)
        XCTAssertEqual(store.session(for: .baidu), session)
        XCTAssertNil(store.session(for: .aliyun))

        store.clearSession(for: .baidu)
        XCTAssertNil(store.session(for: .baidu))
        XCTAssertEqual(store.credentials(for: .baidu), credentials)

        store.saveCredentials(nil, for: .baidu)
        XCTAssertNil(store.credentials(for: .baidu))
    }

    func testChildFolderAndSupportedFormats() {
        let root = CloudFolder(id: "/", name: "百度网盘", path: "/")
        let baiduFolder = CloudEntry(id: "1", name: "sub", isDirectory: true, size: 0, modifiedAt: nil, path: "/apps/demo/sub")
        XCTAssertEqual(baiduFolder.childFolder(from: root), CloudFolder(id: "/apps/demo/sub", name: "sub", path: "/apps/demo/sub"))

        let aliyunRoot = CloudFolder(id: "root", name: "阿里云盘", path: nil)
        let aliyunFolder = CloudEntry(id: "f1", name: "sub", isDirectory: true, size: 0, modifiedAt: nil, path: nil)
        let child = aliyunFolder.childFolder(from: aliyunRoot)
        XCTAssertEqual(child, CloudFolder(id: "f1", name: "sub", path: "/sub"))
        let nested = CloudEntry(id: "f2", name: "deeper", isDirectory: true, size: 0, modifiedAt: nil, path: nil)
        XCTAssertEqual(nested.childFolder(from: child).path, "/sub/deeper")

        XCTAssertTrue(ShelfSection.books.supportsCloudFile(named: "A.EPUB"))
        XCTAssertFalse(ShelfSection.books.supportsCloudFile(named: "a.pdf"))
        XCTAssertFalse(ShelfSection.books.supportsCloudFile(named: "a.mobi"))
        XCTAssertTrue(ShelfSection.comics.supportsCloudFile(named: "a.epub"))
        XCTAssertTrue(ShelfSection.comics.supportsCloudFile(named: "a.PDF"))
        XCTAssertTrue(ShelfSection.comics.supportsCloudFile(named: "a.mobi"))
        XCTAssertFalse(ShelfSection.comics.supportsCloudFile(named: "a.txt"))
    }

    func testSafeFilename() {
        XCTAssertEqual(CloudFileNaming.safeFilename("../../evil.epub"), "evil.epub")
        XCTAssertEqual(CloudFileNaming.safeFilename("a\\b.pdf"), "b.pdf")
        XCTAssertEqual(CloudFileNaming.safeFilename("  book.epub  "), "book.epub")
        XCTAssertEqual(CloudFileNaming.safeFilename(""), "download.bin")
        XCTAssertEqual(CloudFileNaming.safeFilename("/"), "download.bin")
        XCTAssertEqual(CloudFileNaming.safeFilename(".."), "download.bin")
        XCTAssertEqual(CloudFileNaming.safeFilename("."), "download.bin")
    }

    // MARK: - 百度网盘

    func testBaiduRequestBuilders() throws {
        let credentials = CloudCredentials(clientId: "appkey", clientSecret: "secret", rootPath: "/apps/demo")

        let device = try BaiduPanClient.deviceCodeRequest(credentials: credentials)
        XCTAssertEqual(device.url?.host, "openapi.baidu.com")
        XCTAssertEqual(device.url?.path, "/oauth/2.0/device/code")
        XCTAssertEqual(device.value(forHTTPHeaderField: "User-Agent"), "pan.baidu.com")
        let deviceQuery = queryItems(of: device)
        XCTAssertEqual(deviceQuery["response_type"], "device_code")
        XCTAssertEqual(deviceQuery["client_id"], "appkey")
        XCTAssertEqual(deviceQuery["scope"], "basic,netdisk")

        let token = try BaiduPanClient.deviceTokenRequest(credentials: credentials, deviceCode: "dc")
        XCTAssertEqual(token.url?.path, "/oauth/2.0/token")
        let tokenQuery = queryItems(of: token)
        XCTAssertEqual(tokenQuery["grant_type"], "device_token")
        XCTAssertEqual(tokenQuery["code"], "dc")
        XCTAssertEqual(tokenQuery["client_id"], "appkey")
        XCTAssertEqual(tokenQuery["client_secret"], "secret")

        let refresh = try BaiduPanClient.refreshRequest(credentials: credentials, refreshToken: "rt")
        let refreshQuery = queryItems(of: refresh)
        XCTAssertEqual(refreshQuery["grant_type"], "refresh_token")
        XCTAssertEqual(refreshQuery["refresh_token"], "rt")
        XCTAssertEqual(refreshQuery["client_id"], "appkey")
        XCTAssertEqual(refreshQuery["client_secret"], "secret")

        let list = try BaiduPanClient.listRequest(accessToken: "tok", dir: "/apps/demo", start: 100, limit: 100)
        let listQuery = queryItems(of: list)
        XCTAssertEqual(list.url?.path, "/rest/2.0/xpan/file")
        XCTAssertEqual(listQuery["method"], "list")
        XCTAssertEqual(listQuery["access_token"], "tok")
        XCTAssertEqual(listQuery["dir"], "/apps/demo")
        XCTAssertEqual(listQuery["start"], "100")
        XCTAssertEqual(listQuery["limit"], "100")
        XCTAssertEqual(listQuery["order"], "name")
        XCTAssertEqual(listQuery["desc"], "0")
        XCTAssertEqual(listQuery["web"], "0")

        let meta = try BaiduPanClient.fileMetaRequest(accessToken: "tok", fsId: "123")
        XCTAssertEqual(meta.url?.path, "/rest/2.0/xpan/multimedia")
        let metaQuery = queryItems(of: meta)
        XCTAssertEqual(metaQuery["method"], "filemetas")
        XCTAssertEqual(metaQuery["fsids"], "[123]")
        XCTAssertEqual(metaQuery["dlink"], "1")

        XCTAssertThrowsError(try BaiduPanClient.deviceCodeRequest(credentials: CloudCredentials())) { error in
            XCTAssertEqual(error as? CloudDriveError, .notConfigured)
        }
        XCTAssertThrowsError(try BaiduPanClient.deviceTokenRequest(credentials: CloudCredentials(clientId: "only"), deviceCode: "dc")) { error in
            XCTAssertEqual(error as? CloudDriveError, .notConfigured)
        }
    }

    func testBaiduAuthorizedDownloadURL() throws {
        let url = try BaiduPanClient.authorizedDownloadURL(
            dlink: "http://d.pcs.baidu.com/file/x?fid=1&access_token=old",
            accessToken: "new"
        )
        XCTAssertEqual(url.scheme, "https")
        XCTAssertEqual(url.host, "d.pcs.baidu.com")
        XCTAssertEqual(queryValues(of: URLRequest(url: url), name: "access_token"), ["new"])
        XCTAssertEqual(queryValues(of: URLRequest(url: url), name: "fid"), ["1"])
    }

    func testBaiduParseDeviceCodeAndTokenPoll() throws {
        let codeData = Data(#"{"device_code":"dc","user_code":"UC12","verification_url":"https://openapi.baidu.com/oauth/2.0/device","qrcode_url":"https://openapi.baidu.com/qr","expires_in":300,"interval":5}"#.utf8)
        let code = try BaiduPanClient.parseDeviceCode(codeData)
        XCTAssertEqual(code.deviceCode, "dc")
        XCTAssertEqual(code.userCode, "UC12")
        XCTAssertEqual(code.verificationURL.absoluteString, "https://openapi.baidu.com/oauth/2.0/device")
        XCTAssertEqual(code.expiresIn, 300)
        XCTAssertEqual(code.interval, 5)

        XCTAssertEqual(try BaiduPanClient.parseTokenPoll(Data(#"{"error":"authorization_pending"}"#.utf8), now: fixedNow), .pending)
        XCTAssertEqual(try BaiduPanClient.parseTokenPoll(Data(#"{"error":"slow_down"}"#.utf8), now: fixedNow), .slowDown)

        let authorizedData = Data(#"{"access_token":"at","refresh_token":"rt","expires_in":100,"scope":"basic netdisk","baidu_name":"bd","netdisk_name":"nd"}"#.utf8)
        let poll = try BaiduPanClient.parseTokenPoll(authorizedData, now: fixedNow)
        guard case .authorized(let session) = poll else {
            return XCTFail("应解析为已授权")
        }
        XCTAssertEqual(session.accessToken, "at")
        XCTAssertEqual(session.refreshToken, "rt")
        XCTAssertEqual(session.expiresAt, fixedNow.addingTimeInterval(100))
        XCTAssertEqual(session.accountName, "nd")
        XCTAssertEqual(session.scope, "basic netdisk")

        XCTAssertThrowsError(try BaiduPanClient.parseTokenPoll(Data(#"{"error":"access_denied","error_description":"用户拒绝"}"#.utf8), now: fixedNow)) { error in
            XCTAssertEqual(error as? CloudDriveError, .authorizationDenied("用户拒绝"))
        }
        XCTAssertThrowsError(try BaiduPanClient.parseDeviceCode(Data(#"{"error":"invalid_client","error_description":"bad key"}"#.utf8))) { error in
            XCTAssertEqual(error as? CloudDriveError, .invalidCredentials("bad key"))
        }
    }

    func testBaiduParseListPagination() throws {
        let page1 = try BaiduPanClient.parseList(
            Data(#"{"errno":0,"list":[{"fs_id":1,"path":"/apps/demo/a.epub","server_filename":"a.epub","size":10,"isdir":0,"server_mtime":1700000000},{"fs_id":2,"path":"/apps/demo/sub","server_filename":"sub","isdir":1}]}"#.utf8),
            start: 0,
            limit: 2
        )
        XCTAssertEqual(page1.entries.count, 2)
        XCTAssertEqual(page1.entries[0].id, "1")
        XCTAssertEqual(page1.entries[0].name, "a.epub")
        XCTAssertFalse(page1.entries[0].isDirectory)
        XCTAssertEqual(page1.entries[0].modifiedAt, Date(timeIntervalSince1970: 1_700_000_000))
        XCTAssertEqual(page1.entries[1].isDirectory, true)
        XCTAssertEqual(page1.entries[1].size, 0)
        XCTAssertEqual(page1.nextMarker, "2")

        let page2 = try BaiduPanClient.parseList(
            Data(#"{"errno":0,"list":[{"fs_id":3,"server_filename":"b.epub"}]}"#.utf8),
            start: 2,
            limit: 2
        )
        XCTAssertNil(page2.nextMarker)

        XCTAssertThrowsError(try BaiduPanClient.parseList(Data(#"{"errno":-9,"errmsg":"not found"}"#.utf8), start: 0)) { error in
            guard case .notFound = error as? CloudDriveError else { return XCTFail("应为 notFound") }
        }
        XCTAssertEqual(BaiduPanClient.apiError(errno: 20012, errmsg: "frequent"), .rateLimited("frequent"))
        guard case .rateLimited = BaiduPanClient.apiError(errno: 20012, errmsg: "frequent") else {
            return XCTFail("应为限流")
        }
        guard case .permissionDenied(let message) = BaiduPanClient.apiError(errno: -7, errmsg: "forbidden") else {
            return XCTFail("应为无权限")
        }
        XCTAssertTrue(message.contains("/apps"))
    }

    private func makeBaiduClient(
        store: CloudCredentialStore,
        transport: MockCloudTransport,
        credentials: CloudCredentials = CloudCredentials(clientId: "appkey", clientSecret: "secret", rootPath: "/apps/demo")
    ) -> BaiduPanClient {
        let now = fixedNow
        return BaiduPanClient(credentials: credentials, store: store, transport: transport, now: { now })
    }

    func testBaiduListRefreshesExpiredTokenAndRetries() async throws {
        let secret = makeSecretStore()
        let store = CloudCredentialStore(store: secret)
        store.saveSession(
            CloudSession(accessToken: "oldtok", refreshToken: "rt1", expiresAt: fixedNow.addingTimeInterval(3600)),
            for: .baidu
        )
        let transport = MockCloudTransport([
            .init(body: #"{"errno":31045,"errmsg":"token expired"}"#),
            .init(body: #"{"access_token":"newtok","refresh_token":"rt2","expires_in":2592000,"scope":"basic,netdisk"}"#),
            .init(body: #"{"errno":0,"list":[{"fs_id":1,"path":"/apps/demo/a.epub","server_filename":"a.epub","size":123,"isdir":0,"server_mtime":1700000000}]}"#)
        ])
        let client = makeBaiduClient(store: store, transport: transport)
        let folder = CloudFolder(id: "/apps/demo", name: "demo", path: "/apps/demo")
        let page = try await client.list(folder: folder, marker: nil)

        XCTAssertEqual(page.entries.map(\.name), ["a.epub"])
        XCTAssertNil(page.nextMarker)
        let requests = transport.requests
        XCTAssertEqual(requests.count, 3)
        let listQuery = queryItems(of: requests[0])
        XCTAssertEqual(listQuery["access_token"], "oldtok")
        XCTAssertEqual(listQuery["dir"], "/apps/demo")
        XCTAssertEqual(listQuery["start"], "0")
        XCTAssertEqual(listQuery["limit"], "100")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "User-Agent"), "pan.baidu.com")

        let refreshQuery = queryItems(of: requests[1])
        XCTAssertEqual(requests[1].url?.host, "openapi.baidu.com")
        XCTAssertEqual(refreshQuery["grant_type"], "refresh_token")
        XCTAssertEqual(refreshQuery["refresh_token"], "rt1")
        XCTAssertEqual(refreshQuery["client_id"], "appkey")
        XCTAssertEqual(refreshQuery["client_secret"], "secret")
        XCTAssertEqual(queryItems(of: requests[2])["access_token"], "newtok")

        let session = try XCTUnwrap(store.session(for: .baidu))
        XCTAssertEqual(session.accessToken, "newtok")
        XCTAssertEqual(session.refreshToken, "rt2")
        XCTAssertEqual(session.expiresAt, fixedNow.addingTimeInterval(2592000))
    }

    func testBaiduListRefreshesWhenSessionNearlyExpired() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        store.saveSession(
            CloudSession(accessToken: "oldtok", refreshToken: "rt1", expiresAt: fixedNow.addingTimeInterval(30)),
            for: .baidu
        )
        let transport = MockCloudTransport([
            .init(body: #"{"access_token":"newtok","refresh_token":"rt2","expires_in":2592000}"#),
            .init(body: #"{"errno":0,"list":[]}"#)
        ])
        let client = makeBaiduClient(store: store, transport: transport)
        _ = try await client.list(folder: CloudFolder(id: "/", name: "百度网盘", path: "/"), marker: nil)

        let requests = transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].url?.path, "/oauth/2.0/token")
        XCTAssertEqual(queryItems(of: requests[0])["grant_type"], "refresh_token")
        XCTAssertEqual(queryItems(of: requests[1])["access_token"], "newtok")
    }

    func testBaiduPermissionDeniedSuggestsAppsDirectory() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        store.saveSession(
            CloudSession(accessToken: "tok", refreshToken: "rt1", expiresAt: fixedNow.addingTimeInterval(3600)),
            for: .baidu
        )
        let transport = MockCloudTransport([.init(body: #"{"errno":-7,"errmsg":"permission denied"}"#)])
        let client = makeBaiduClient(store: store, transport: transport)
        do {
            _ = try await client.list(folder: CloudFolder(id: "/", name: "百度网盘", path: "/"), marker: nil)
            XCTFail("应抛出无权限错误")
        } catch let error as CloudDriveError {
            guard case .permissionDenied(let message) = error else {
                return XCTFail("应为 permissionDenied，实际 \(error)")
            }
            XCTAssertTrue(message.contains("/apps"))
        }
        XCTAssertNotNil(store.session(for: .baidu))
    }

    func testBaiduRefreshFailureClearsSession() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        store.saveSession(
            CloudSession(accessToken: "oldtok", refreshToken: "rt1", expiresAt: fixedNow.addingTimeInterval(3600)),
            for: .baidu
        )
        let transport = MockCloudTransport([
            .init(body: #"{"errno":31045,"errmsg":"token expired"}"#),
            .init(status: 400, body: #"{"error":"invalid_grant","error_description":"refresh token invalid"}"#)
        ])
        let client = makeBaiduClient(store: store, transport: transport)
        do {
            _ = try await client.list(folder: CloudFolder(id: "/", name: "百度网盘", path: "/"), marker: nil)
            XCTFail("应抛出授权过期")
        } catch let error as CloudDriveError {
            XCTAssertEqual(error, .authorizationExpired("授权已失效，请重新登录百度网盘。"))
            XCTAssertTrue(error.requiresReauthorization)
        }
        XCTAssertNil(store.session(for: .baidu))
    }

    func testBaiduDownloadRequestResolvesFileMeta() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        store.saveSession(
            CloudSession(accessToken: "tok", refreshToken: "rt1", expiresAt: fixedNow.addingTimeInterval(3600)),
            for: .baidu
        )
        let transport = MockCloudTransport([
            .init(body: #"{"errno":0,"list":[{"fs_id":123,"dlink":"http://d.pcs.baidu.com/file/abc?fid=1&access_token=stale"}]}"#)
        ])
        let client = makeBaiduClient(store: store, transport: transport)
        let entry = CloudEntry(id: "123", name: "a.epub", isDirectory: false, size: 10, modifiedAt: nil, path: "/apps/demo/a.epub")
        let request = try await client.downloadRequest(for: entry)

        let metaQuery = queryItems(of: transport.requests[0])
        XCTAssertEqual(metaQuery["method"], "filemetas")
        XCTAssertEqual(metaQuery["fsids"], "[123]")
        XCTAssertEqual(metaQuery["dlink"], "1")
        XCTAssertEqual(metaQuery["access_token"], "tok")

        XCTAssertEqual(request.url?.scheme, "https")
        XCTAssertEqual(request.url?.host, "d.pcs.baidu.com")
        XCTAssertEqual(queryValues(of: request, name: "access_token"), ["tok"])
        XCTAssertEqual(queryValues(of: request, name: "fid"), ["1"])
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "pan.baidu.com")
    }

    // MARK: - 阿里云盘

    func testAliyunPKCEVectorAndVerifierFormat() {
        XCTAssertEqual(AliyunPanClient.codeChallenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"),
                       "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let first = AliyunPanClient.makeCodeVerifier()
        let second = AliyunPanClient.makeCodeVerifier()
        XCTAssertEqual(first.count, 43)
        XCTAssertFalse(first.contains("+"))
        XCTAssertFalse(first.contains("/"))
        XCTAssertFalse(first.contains("="))
        XCTAssertNotEqual(first, second)
    }

    func testAliyunQRCodeAndTokenBodies() throws {
        let request = try AliyunPanClient.qrCodeRequest(clientId: "cid", codeChallenge: "chal")
        XCTAssertEqual(request.url?.absoluteString, "https://openapi.alipan.com/oauth/authorize/qrcode")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        let body = try jsonBody(of: request)
        XCTAssertEqual(body["client_id"] as? String, "cid")
        XCTAssertEqual(body["code_challenge"] as? String, "chal")
        XCTAssertEqual(body["code_challenge_method"] as? String, "S256")
        XCTAssertEqual(body["scopes"] as? [String], ["user:base", "file:all:read"])

        let exchangeWithSecret = AliyunPanClient.tokenExchangeBody(clientId: "cid", clientSecret: "sec", authCode: "ac", codeVerifier: "ver")
        XCTAssertEqual(exchangeWithSecret["grant_type"] as? String, "authorization_code")
        XCTAssertEqual(exchangeWithSecret["code"] as? String, "ac")
        XCTAssertEqual(exchangeWithSecret["code_verifier"] as? String, "ver")
        XCTAssertEqual(exchangeWithSecret["client_secret"] as? String, "sec")
        XCTAssertNil(AliyunPanClient.tokenExchangeBody(clientId: "cid", clientSecret: "", authCode: "ac", codeVerifier: "ver")["client_secret"])

        let refreshWithSecret = AliyunPanClient.refreshBody(clientId: "cid", clientSecret: "sec", refreshToken: "rt")
        XCTAssertEqual(refreshWithSecret["grant_type"] as? String, "refresh_token")
        XCTAssertEqual(refreshWithSecret["refresh_token"] as? String, "rt")
        XCTAssertEqual(refreshWithSecret["client_secret"] as? String, "sec")
        XCTAssertNil(AliyunPanClient.refreshBody(clientId: "cid", clientSecret: "", refreshToken: "rt")["client_secret"])
    }

    func testAliyunParseQRCodeAndStatus() throws {
        let login = try AliyunPanClient.parseQRCode(
            Data(#"{"qrCodeUrl":"https://www.aliyundrive.com/o/abc","sid":"sid1"}"#.utf8),
            codeVerifier: "ver"
        )
        XCTAssertEqual(login.qrCodeURL.absoluteString, "https://www.aliyundrive.com/o/abc")
        XCTAssertEqual(login.sid, "sid1")
        XCTAssertEqual(login.codeVerifier, "ver")
        XCTAssertThrowsError(try AliyunPanClient.parseQRCode(Data(#"{}"#.utf8), codeVerifier: "ver"))

        XCTAssertEqual(try AliyunPanClient.parseQRStatus(Data(#"{"status":"WaitLogin"}"#.utf8)), .waitLogin)
        XCTAssertEqual(try AliyunPanClient.parseQRStatus(Data(#"{"status":"ScanSuccess"}"#.utf8)), .scanSuccess)
        XCTAssertEqual(try AliyunPanClient.parseQRStatus(Data(#"{"status":"LoginSuccess","authCode":"ac"}"#.utf8)), .loginSuccess(authCode: "ac"))
        XCTAssertEqual(try AliyunPanClient.parseQRStatus(Data(#"{"status":"QRCodeExpired"}"#.utf8)), .expired)
        XCTAssertEqual(try AliyunPanClient.parseQRStatus(Data(#"{"status":"Other"}"#.utf8)), .unknown("Other"))
        XCTAssertThrowsError(try AliyunPanClient.parseQRStatus(Data(#"{"status":"LoginSuccess"}"#.utf8)))
    }

    func testAliyunDateParsingAndDriveOptions() throws {
        let expected = Date(timeIntervalSince1970: 1_767_323_045)
        XCTAssertEqual(AliyunPanClient.parseDate("2026-01-02T03:04:05.000Z"), expected)
        XCTAssertEqual(AliyunPanClient.parseDate("2026-01-02T03:04:05Z"), expected)
        XCTAssertNil(AliyunPanClient.parseDate(nil))
        XCTAssertNil(AliyunPanClient.parseDate(""))
        XCTAssertNil(AliyunPanClient.parseDate("not a date"))

        let info = try JSONDecoder().decode(
            AliyunDriveInfoResponse.self,
            from: Data(#"{"user_id":"u1","name":"n","default_drive_id":"d1","resource_drive_id":"","backup_drive_id":"d3"}"#.utf8)
        )
        let options = AliyunPanClient.driveOptions(from: info)
        XCTAssertEqual(options, [
            CloudDriveOption(key: "default", name: "默认空间", driveId: "d1"),
            CloudDriveOption(key: "backup", name: "备份盘", driveId: "d3")
        ])
    }

    func testAliyunErrorMapping() {
        XCTAssertEqual(AliyunPanClient.mapError(code: "RefreshTokenInvalid", message: "x"), .authorizationExpired("登录已过期，请重新授权阿里云盘。"))
        guard case .authorizationExpired = AliyunPanClient.mapError(code: "RefreshTokenExpired", message: "x") else {
            return XCTFail("应为授权过期")
        }
        guard case .invalidCredentials = AliyunPanClient.mapError(code: "InvalidClientId", message: "x") else {
            return XCTFail("应为凭证无效")
        }
        guard case .permissionDenied = AliyunPanClient.mapError(code: "PermissionDenied", message: "x") else {
            return XCTFail("应为无权限")
        }
        guard case .rateLimited = AliyunPanClient.mapError(code: "TooManyRequests", message: "x") else {
            return XCTFail("应为限流")
        }
        XCTAssertEqual(AliyunPanClient.mapError(code: "SomethingElse", message: "msg"), .server(code: "SomethingElse", message: "msg"))
        XCTAssertNil(AliyunPanClient.error(forBody: Data(#"{"items":[]}"#.utf8)))
        XCTAssertEqual(
            AliyunPanClient.error(forBody: Data(#"{"code":"AccessTokenExpired","message":"expired","request_id":"r"}"#.utf8)),
            .server(code: "AccessTokenExpired", message: "expired")
        )
    }

    func testAliyunParseList() throws {
        let page = try AliyunPanClient.parseList(Data(#"{"items":[{"file_id":"f1","name":"folder","type":"folder"},{"file_id":"f2","name":"a.epub","type":"file","size":10,"updated_at":"2026-01-02T03:04:05.000Z"}],"next_marker":"m2"}"#.utf8))
        XCTAssertEqual(page.entries.count, 2)
        XCTAssertEqual(page.entries[0].id, "f1")
        XCTAssertTrue(page.entries[0].isDirectory)
        XCTAssertNil(page.entries[0].path)
        XCTAssertEqual(page.entries[1].name, "a.epub")
        XCTAssertFalse(page.entries[1].isDirectory)
        XCTAssertEqual(page.entries[1].size, 10)
        XCTAssertEqual(page.entries[1].modifiedAt, Date(timeIntervalSince1970: 1_767_323_045))
        XCTAssertEqual(page.nextMarker, "m2")

        let lastPage = try AliyunPanClient.parseList(Data(#"{"items":[],"next_marker":""}"#.utf8))
        XCTAssertNil(lastPage.nextMarker)
        XCTAssertThrowsError(try AliyunPanClient.parseList(Data("not json".utf8)))
    }

    private func makeAliyunClient(
        store: CloudCredentialStore,
        transport: MockCloudTransport,
        credentials: CloudCredentials = CloudCredentials(clientId: "cid", clientSecret: "sec")
    ) -> AliyunPanClient {
        let now = fixedNow
        return AliyunPanClient(credentials: credentials, store: store, transport: transport, now: { now })
    }

    private func seedAliyunSession(
        in store: CloudCredentialStore,
        accessToken: String = "at1",
        refreshToken: String? = "r1",
        driveId: String? = "d1"
    ) {
        store.saveSession(
            CloudSession(
                accessToken: accessToken,
                refreshToken: refreshToken,
                expiresAt: fixedNow.addingTimeInterval(3600),
                driveId: driveId,
                driveKey: driveId == nil ? nil : "default",
                driveOptions: driveId.map { [CloudDriveOption(key: "default", name: "默认空间", driveId: $0)] } ?? []
            ),
            for: .aliyun
        )
    }

    func testAliyunCompleteLoginExchangesTokenAndLoadsDriveInfo() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        let transport = MockCloudTransport([
            .init(body: #"{"token_type":"Bearer","access_token":"at1","refresh_token":"r1","expires_in":7200}"#),
            .init(body: #"{"user_id":"u1","name":"测试用户","default_drive_id":"d1","backup_drive_id":"d3"}"#)
        ])
        let client = makeAliyunClient(store: store, transport: transport)
        try await client.completeLogin(authCode: "ac", codeVerifier: "ver")

        let requests = transport.requests
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[0].url?.path, "/oauth/access_token")
        let tokenBody = try jsonBody(of: requests[0])
        XCTAssertEqual(tokenBody["client_id"] as? String, "cid")
        XCTAssertEqual(tokenBody["client_secret"] as? String, "sec")
        XCTAssertEqual(tokenBody["grant_type"] as? String, "authorization_code")
        XCTAssertEqual(tokenBody["code"] as? String, "ac")
        XCTAssertEqual(tokenBody["code_verifier"] as? String, "ver")

        XCTAssertEqual(requests[1].url?.path, "/adrive/v1.0/user/getDriveInfo")
        XCTAssertEqual(requests[1].value(forHTTPHeaderField: "Authorization"), "Bearer at1")

        let session = try XCTUnwrap(store.session(for: .aliyun))
        XCTAssertEqual(session.accessToken, "at1")
        XCTAssertEqual(session.refreshToken, "r1")
        XCTAssertEqual(session.expiresAt, fixedNow.addingTimeInterval(7200))
        XCTAssertEqual(session.accountName, "测试用户")
        XCTAssertEqual(session.driveId, "d1")
        XCTAssertEqual(session.driveKey, "default")
        XCTAssertEqual(session.driveOptions.map(\.key), ["default", "backup"])
    }

    func testAliyunCompleteLoginFailureClearsSession() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        let transport = MockCloudTransport([
            .init(status: 400, body: #"{"code":"InvalidCode","message":"bad code","request_id":"r"}"#)
        ])
        let client = makeAliyunClient(store: store, transport: transport)
        do {
            try await client.completeLogin(authCode: "bad", codeVerifier: "ver")
            XCTFail("应抛出授权失败")
        } catch let error as CloudDriveError {
            guard case .authorizationDenied = error else {
                return XCTFail("应为 authorizationDenied，实际 \(error)")
            }
        }
        XCTAssertNil(store.session(for: .aliyun))
        XCTAssertEqual(transport.requests.count, 1)
    }

    func testAliyunListSendsDriveBodyAndMarker() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        seedAliyunSession(in: store)
        let transport = MockCloudTransport([
            .init(body: #"{"items":[{"file_id":"f1","name":"folder","type":"folder"},{"file_id":"f2","name":"a.epub","type":"file","size":10,"updated_at":"2026-01-02T03:04:05.000Z"}],"next_marker":"m2"}"#),
            .init(body: #"{"items":[]}"#)
        ])
        let client = makeAliyunClient(store: store, transport: transport)

        let rootPage = try await client.list(folder: CloudFolder(id: "root", name: "默认空间", path: nil), marker: nil)
        XCTAssertEqual(rootPage.entries.map(\.name), ["folder", "a.epub"])
        XCTAssertEqual(rootPage.entries[1].modifiedAt, Date(timeIntervalSince1970: 1_767_323_045))
        XCTAssertEqual(rootPage.nextMarker, "m2")

        let requests = transport.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests[0].url?.absoluteString, "https://openapi.alipan.com/adrive/v1.0/openFile/list")
        XCTAssertEqual(requests[0].httpMethod, "POST")
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer at1")
        let body = try jsonBody(of: requests[0])
        XCTAssertEqual(body["drive_id"] as? String, "d1")
        XCTAssertEqual(body["parent_file_id"] as? String, "root")
        XCTAssertEqual(body["limit"] as? Int, 100)
        XCTAssertEqual(body["order_by"] as? String, "name")
        XCTAssertEqual(body["order_direction"] as? String, "ASC")
        XCTAssertEqual(body["fields"] as? String, "*")
        XCTAssertNil(body["marker"])

        _ = try await client.list(folder: CloudFolder(id: "f1", name: "folder", path: "/folder"), marker: "m2")
        let nextBody = try jsonBody(of: transport.requests[1])
        XCTAssertEqual(nextBody["parent_file_id"] as? String, "f1")
        XCTAssertEqual(nextBody["marker"] as? String, "m2")
    }

    func testAliyunListRefreshesRotatedTokenOnAccessTokenExpired() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        seedAliyunSession(in: store)
        let transport = MockCloudTransport([
            .init(status: 401, body: #"{"code":"AccessTokenExpired","message":"expired","request_id":"r1"}"#),
            .init(body: #"{"token_type":"Bearer","access_token":"at2","refresh_token":"r2","expires_in":7200}"#),
            .init(body: #"{"items":[{"file_id":"f1","name":"a.epub","type":"file"}]}"#)
        ])
        let client = makeAliyunClient(store: store, transport: transport)
        let page = try await client.list(folder: CloudFolder(id: "root", name: "默认空间", path: nil), marker: nil)
        XCTAssertEqual(page.entries.map(\.name), ["a.epub"])

        let requests = transport.requests
        XCTAssertEqual(requests.count, 3)
        XCTAssertEqual(requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer at1")
        XCTAssertEqual(requests[1].url?.path, "/oauth/access_token")
        let refreshBody = try jsonBody(of: requests[1])
        XCTAssertEqual(refreshBody["grant_type"] as? String, "refresh_token")
        XCTAssertEqual(refreshBody["refresh_token"] as? String, "r1")
        XCTAssertEqual(refreshBody["client_id"] as? String, "cid")
        XCTAssertEqual(refreshBody["client_secret"] as? String, "sec")
        XCTAssertEqual(requests[2].value(forHTTPHeaderField: "Authorization"), "Bearer at2")

        let session = try XCTUnwrap(store.session(for: .aliyun))
        XCTAssertEqual(session.accessToken, "at2")
        XCTAssertEqual(session.refreshToken, "r2")
        XCTAssertEqual(session.expiresAt, fixedNow.addingTimeInterval(7200))
        XCTAssertEqual(session.driveId, "d1")
    }

    /// CR-506：两个客户端实例共享同一账号令牌，同时收到 401 时只刷新一次，且不互相覆盖新会话。
    func testTwoAliyunClientsCoalesceConcurrent401RefreshesWithoutDroppingNewSession() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        seedAliyunSession(in: store)
        let transport = InterleavingAliyunTransport()
        let now = fixedNow
        let credentials = CloudCredentials(clientId: "cid", clientSecret: "sec")
        let first = AliyunPanClient(credentials: credentials, store: store, transport: transport, now: { now })
        let second = AliyunPanClient(credentials: credentials, store: store, transport: transport, now: { now })
        let root = CloudFolder(id: "root", name: "默认空间", path: nil)
        async let pageA = first.list(folder: root, marker: nil)
        async let pageB = second.list(folder: root, marker: nil)
        let (a, b) = try await (pageA, pageB)
        XCTAssertEqual(a.entries.map(\.name), ["a.epub"])
        XCTAssertEqual(b.entries.map(\.name), ["a.epub"])

        let snapshot = await transport.snapshot()
        XCTAssertEqual(snapshot.refreshCount, 1, "两个实例并发 401 应只触发一次刷新")
        XCTAssertEqual(snapshot.listAuthorizations, ["Bearer at1", "Bearer at1", "Bearer at2", "Bearer at2"])

        let session = try XCTUnwrap(store.session(for: .aliyun))
        XCTAssertEqual(session.accessToken, "at2")
        XCTAssertEqual(session.refreshToken, "r2")
        XCTAssertEqual(session.expiresAt, fixedNow.addingTimeInterval(7200))
        XCTAssertEqual(session.driveId, "d1")
    }

    func testAliyunRefreshTokenInvalidClearsSession() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        seedAliyunSession(in: store)
        let transport = MockCloudTransport([
            .init(status: 401, body: #"{"code":"AccessTokenExpired","message":"expired","request_id":"r1"}"#),
            .init(status: 400, body: #"{"code":"RefreshTokenInvalid","message":"invalid","request_id":"r2"}"#)
        ])
        let client = makeAliyunClient(store: store, transport: transport)
        do {
            _ = try await client.list(folder: CloudFolder(id: "root", name: "默认空间", path: nil), marker: nil)
            XCTFail("应抛出授权过期")
        } catch let error as CloudDriveError {
            XCTAssertEqual(error, .authorizationExpired("登录已过期，请重新授权阿里云盘。"))
        }
        XCTAssertNil(store.session(for: .aliyun))
    }

    func testAliyunDownloadRequest() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        seedAliyunSession(in: store)
        let transport = MockCloudTransport([
            .init(body: #"{"url":"https://example.com/dl/abc","expiration":"2026-12-21T10:00:00Z","method":"GET"}"#)
        ])
        let client = makeAliyunClient(store: store, transport: transport)
        let entry = CloudEntry(id: "f2", name: "a.epub", isDirectory: false, size: 10, modifiedAt: nil, path: nil)
        let request = try await client.downloadRequest(for: entry)
        XCTAssertEqual(request.url?.absoluteString, "https://example.com/dl/abc")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))

        let metaRequest = transport.requests[0]
        XCTAssertEqual(metaRequest.url?.path, "/adrive/v1.0/openFile/getDownloadUrl")
        let body = try jsonBody(of: metaRequest)
        XCTAssertEqual(body["drive_id"] as? String, "d1")
        XCTAssertEqual(body["file_id"] as? String, "f2")
        XCTAssertEqual(body["expire_sec"] as? Int, 900)
    }

    // MARK: - 全局状态

    func testStoreCredentialsRootFolderAndSessionLifecycle() {
        let secret = makeSecretStore()
        let credentialStore = CloudCredentialStore(store: secret)
        let store = CloudDriveStore(credentialStore: credentialStore)

        XCTAssertFalse(store.isConfigured(.baidu))
        XCTAssertFalse(store.isSignedIn(.baidu))
        XCTAssertNil(store.makeClient(for: .baidu, transport: MockCloudTransport([])))
        XCTAssertEqual(store.rootFolder(for: .baidu).id, "/")
        XCTAssertEqual(store.rootFolder(for: .baidu).name, "百度网盘")
        XCTAssertEqual(store.rootFolder(for: .aliyun).name, "阿里云盘")

        store.saveCredentials(
            CloudCredentials(clientId: " appkey ", clientSecret: " secret ", rootPath: "apps/demo/"),
            for: .baidu
        )
        XCTAssertTrue(store.isConfigured(.baidu))
        XCTAssertEqual(store.credentials[.baidu]?.clientId, "appkey")
        XCTAssertEqual(store.rootFolder(for: .baidu), CloudFolder(id: "/apps/demo", name: "demo", path: "/apps/demo"))

        let session = CloudSession(accessToken: "at", refreshToken: "rt", expiresAt: fixedNow.addingTimeInterval(3600))
        store.saveSession(session, for: .baidu)
        XCTAssertTrue(store.isSignedIn(.baidu))
        XCTAssertNotNil(credentialStore.session(for: .baidu))

        // 仅改起始目录保留登录
        store.saveCredentials(
            CloudCredentials(clientId: "appkey", clientSecret: "secret", rootPath: "/books"),
            for: .baidu
        )
        XCTAssertTrue(store.isSignedIn(.baidu))
        XCTAssertEqual(store.rootFolder(for: .baidu).id, "/books")
        XCTAssertEqual(store.rootFolder(for: .baidu).name, "books")

        // 身份信息变化清除会话
        store.saveCredentials(
            CloudCredentials(clientId: "other", clientSecret: "secret", rootPath: "/books"),
            for: .baidu
        )
        XCTAssertFalse(store.isSignedIn(.baidu))
        XCTAssertNil(credentialStore.session(for: .baidu))
        XCTAssertTrue(store.isConfigured(.baidu))

        // 重新加载能还原持久化状态
        let reloaded = CloudDriveStore(credentialStore: credentialStore)
        XCTAssertEqual(reloaded.credentials[.baidu]?.clientId, "other")
        XCTAssertFalse(reloaded.isSignedIn(.baidu))

        reloaded.signOut(.baidu)
        XCTAssertFalse(reloaded.isSignedIn(.baidu))
        XCTAssertTrue(reloaded.isConfigured(.baidu))

        reloaded.removeCredentials(for: .baidu)
        XCTAssertFalse(reloaded.isConfigured(.baidu))
        XCTAssertNil(credentialStore.credentials(for: .baidu))
        XCTAssertNil(credentialStore.session(for: .baidu))
        XCTAssertFalse(reloaded.credentials.keys.contains(.baidu))
    }

    func testStoreAliyunDriveSelectionAndClientFactory() {
        let credentialStore = CloudCredentialStore(store: makeSecretStore())
        let store = CloudDriveStore(credentialStore: credentialStore)
        store.saveCredentials(CloudCredentials(clientId: "cid"), for: .aliyun)
        XCTAssertTrue(store.isConfigured(.aliyun))
        XCTAssertFalse(store.isSignedIn(.aliyun))

        let options = [
            CloudDriveOption(key: "default", name: "默认空间", driveId: "d1"),
            CloudDriveOption(key: "backup", name: "备份盘", driveId: "d3")
        ]
        let session = CloudSession(
            accessToken: "at",
            refreshToken: "rt",
            expiresAt: fixedNow.addingTimeInterval(3600),
            driveId: "d1",
            driveKey: "default",
            driveOptions: options
        )
        store.saveSession(session, for: .aliyun)
        XCTAssertTrue(store.isSignedIn(.aliyun))
        XCTAssertEqual(store.rootFolder(for: .aliyun), CloudFolder(id: "root", name: "默认空间", path: nil))

        store.selectDrive(options[1], for: .aliyun)
        XCTAssertEqual(store.rootFolder(for: .aliyun).name, "备份盘")
        XCTAssertEqual(credentialStore.session(for: .aliyun)?.driveId, "d3")
        XCTAssertEqual(credentialStore.session(for: .aliyun)?.driveKey, "backup")

        let transport = MockCloudTransport([])
        let aliyunClient = store.makeClient(for: .aliyun, transport: transport)
        XCTAssertEqual(aliyunClient?.provider, .aliyun)
        XCTAssertEqual(aliyunClient?.rootFolder, CloudFolder(id: "root", name: "阿里云盘", path: nil))

        store.saveCredentials(CloudCredentials(clientId: "cid", clientSecret: "sec", rootPath: "/apps/demo"), for: .baidu)
        let baiduClient = store.makeClient(for: .baidu, transport: transport)
        XCTAssertEqual(baiduClient?.provider, .baidu)
        XCTAssertEqual(baiduClient?.rootFolder.id, "/apps/demo")
    }

    func testSelectDriveMergesSelectionIntoNewerKeychainSessionWithoutRollingBackTokens() {
        let credentialStore = CloudCredentialStore(store: makeSecretStore())
        let store = CloudDriveStore(credentialStore: credentialStore)
        store.saveCredentials(CloudCredentials(clientId: "cid"), for: .aliyun)
        let options = [
            CloudDriveOption(key: "default", name: "默认空间", driveId: "d1"),
            CloudDriveOption(key: "backup", name: "备份盘", driveId: "d3")
        ]
        let initial = CloudSession(
            accessToken: "old-at",
            refreshToken: "old-rt",
            expiresAt: fixedNow.addingTimeInterval(3600),
            driveId: "d1",
            driveKey: "default",
            driveOptions: options
        )
        XCTAssertTrue(store.saveSession(initial, for: .aliyun))

        // 模拟刷新在途：轮换后的新令牌已写入钥匙串；onSessionChange 的内存镜像回调尚未在主线程执行，
        // 此时用户切换存储盘，selectDrive 必须基于钥匙串最新会话合并，而不是用内存旧快照回滚令牌。
        var refreshed = initial
        refreshed.accessToken = "new-at"
        refreshed.refreshToken = "new-rt"
        refreshed.expiresAt = fixedNow.addingTimeInterval(7200)
        credentialStore.saveSession(refreshed, for: .aliyun)

        store.selectDrive(options[1], for: .aliyun)

        let stored = credentialStore.session(for: .aliyun)
        XCTAssertEqual(stored?.driveId, "d3")
        XCTAssertEqual(stored?.driveKey, "backup")
        XCTAssertEqual(stored?.accessToken, "new-at", "切换存储盘不得回滚并发刷新写回的新访问令牌")
        XCTAssertEqual(stored?.refreshToken, "new-rt", "切换存储盘不得回滚并发刷新写回的新刷新令牌")
        XCTAssertEqual(stored?.expiresAt, refreshed.expiresAt)
    }

    // MARK: - 内置应用与会话绑定

    func testBuiltInAppsResolvePrefersStoredCredentialsAndKeepsRootPath() {
        let builtIn: [CloudProvider: CloudCredentials] = [
            .baidu: CloudCredentials(clientId: "builtin-key", clientSecret: "builtin-secret"),
            .aliyun: CloudCredentials(clientId: "builtin-ali")
        ]
        XCTAssertEqual(CloudBuiltInApps.resolve(stored: nil, provider: .aliyun, builtIn: builtIn), CloudCredentials(clientId: "builtin-ali"))
        XCTAssertEqual(
            CloudBuiltInApps.resolve(stored: CloudCredentials(clientId: "  "), provider: .aliyun, builtIn: builtIn),
            CloudCredentials(clientId: "builtin-ali")
        )
        // 仅保存起始目录 / 根文件夹 ID 时沿用内置应用并带上目录
        XCTAssertEqual(
            CloudBuiltInApps.resolve(stored: CloudCredentials(rootPath: " folder9 "), provider: .aliyun, builtIn: builtIn),
            CloudCredentials(clientId: "builtin-ali", rootPath: "folder9")
        )
        XCTAssertEqual(
            CloudBuiltInApps.resolve(stored: CloudCredentials(rootPath: "/apps/demo"), provider: .baidu, builtIn: builtIn),
            CloudCredentials(clientId: "builtin-key", clientSecret: "builtin-secret", rootPath: "/apps/demo")
        )
        // 用户自己的完整凭证优先
        XCTAssertEqual(
            CloudBuiltInApps.resolve(stored: CloudCredentials(clientId: "mine", rootPath: "folder9"), provider: .aliyun, builtIn: builtIn),
            CloudCredentials(clientId: "mine", rootPath: "folder9")
        )
        XCTAssertNil(CloudBuiltInApps.resolve(stored: nil, provider: .aliyun, builtIn: [:]))
        // CR-420：不再断言全局静态 `all` 为空——维护者可按 CloudBuiltInApps 注释注入内置应用；
        // 上面的 `builtIn:` 注入用例已覆盖解析优先级，凭证是否入库交由代码评审把关。
    }

    func testStoreUsesBuiltInAppAndFallsBackAfterRemovingCustomCredentials() {
        let credentialStore = CloudCredentialStore(store: makeSecretStore())
        let builtIn: [CloudProvider: CloudCredentials] = [
            .aliyun: CloudCredentials(clientId: "builtin-ali", clientSecret: "bs", rootPath: "builtinFolder")
        ]
        let store = CloudDriveStore(credentialStore: credentialStore, builtIn: builtIn)
        XCTAssertTrue(store.isConfigured(.aliyun))
        XCTAssertTrue(store.hasBuiltInApp(.aliyun))
        XCTAssertTrue(store.usesBuiltInApp(.aliyun))
        XCTAssertEqual(store.configuredCredentials(for: .aliyun)?.clientId, "builtin-ali")
        XCTAssertFalse(store.hasBuiltInApp(.baidu))
        XCTAssertFalse(store.isConfigured(.baidu))
        XCTAssertEqual(store.rootFolder(for: .aliyun).id, "builtinFolder")
        XCTAssertEqual(store.rootFolder(for: .aliyun).name, "阿里云盘")

        let transport = MockCloudTransport([])
        let client = store.makeClient(for: .aliyun, transport: transport)
        XCTAssertEqual(client?.provider, .aliyun)
        XCTAssertEqual(client?.rootFolder.id, "builtinFolder")

        // 内置应用下保存的会话会绑定内置应用的 clientId
        store.saveSession(CloudSession(accessToken: "at", refreshToken: "rt", expiresAt: fixedNow.addingTimeInterval(3600)), for: .aliyun)
        XCTAssertEqual(store.sessions[.aliyun]?.clientId, "builtin-ali")
        XCTAssertTrue(store.isSignedIn(.aliyun))

        // 仅设置根文件夹 ID 时保留内置应用会话，并更新根目录
        store.saveCredentials(CloudCredentials(rootPath: "customFolder"), for: .aliyun)
        XCTAssertTrue(store.usesBuiltInApp(.aliyun))
        XCTAssertEqual(store.configuredCredentials(for: .aliyun), CloudCredentials(clientId: "builtin-ali", clientSecret: "bs", rootPath: "customFolder"))
        XCTAssertEqual(store.rootFolder(for: .aliyun).id, "customFolder")
        XCTAssertTrue(store.isSignedIn(.aliyun))

        // 填写自定义凭证后优先使用自定义，并清除绑定内置应用的会话
        store.saveCredentials(CloudCredentials(clientId: "mine", clientSecret: "s", rootPath: "abc"), for: .aliyun)
        XCTAssertFalse(store.usesBuiltInApp(.aliyun))
        XCTAssertTrue(store.hasBuiltInApp(.aliyun))
        XCTAssertEqual(store.configuredCredentials(for: .aliyun)?.clientId, "mine")
        XCTAssertEqual(store.rootFolder(for: .aliyun).id, "abc")
        XCTAssertFalse(store.isSignedIn(.aliyun))
        XCTAssertNil(credentialStore.session(for: .aliyun))

        store.saveSession(CloudSession(accessToken: "at2", refreshToken: "rt2", expiresAt: fixedNow.addingTimeInterval(3600)), for: .aliyun)
        XCTAssertEqual(store.sessions[.aliyun]?.clientId, "mine")
        XCTAssertEqual(store.makeClient(for: .aliyun, transport: transport)?.rootFolder.id, "abc")

        // 仅改根文件夹保留自定义会话
        store.saveCredentials(CloudCredentials(clientId: "mine", clientSecret: "s", rootPath: "xyz"), for: .aliyun)
        XCTAssertTrue(store.isSignedIn(.aliyun))
        XCTAssertEqual(store.rootFolder(for: .aliyun).id, "xyz")

        // 清除自定义凭证后回退内置应用，同时清除会话
        store.removeCredentials(for: .aliyun)
        XCTAssertTrue(store.usesBuiltInApp(.aliyun))
        XCTAssertTrue(store.isConfigured(.aliyun))
        XCTAssertFalse(store.isSignedIn(.aliyun))
        XCTAssertEqual(store.rootFolder(for: .aliyun).id, "builtinFolder")
        XCTAssertNil(credentialStore.credentials(for: .aliyun))
        XCTAssertNil(credentialStore.session(for: .aliyun))

        // 重新加载后仍回退内置应用
        let reloaded = CloudDriveStore(credentialStore: credentialStore, builtIn: builtIn)
        XCTAssertTrue(reloaded.usesBuiltInApp(.aliyun))
        XCTAssertTrue(reloaded.isConfigured(.aliyun))
    }

    func testStoreReloadMigratesLegacySessionAndClearsMismatchedClient() {
        let credentialStore = CloudCredentialStore(store: makeSecretStore())
        credentialStore.saveCredentials(CloudCredentials(clientId: "cidA"), for: .aliyun)
        credentialStore.saveSession(CloudSession(accessToken: "at", refreshToken: "rt", clientId: "cidB"), for: .aliyun)

        let store = CloudDriveStore(credentialStore: credentialStore, builtIn: [:])
        XCTAssertNil(store.sessions[.aliyun])
        XCTAssertNil(credentialStore.session(for: .aliyun))
        XCTAssertFalse(store.isSignedIn(.aliyun))

        // 旧版本会话没有 clientId，重新加载时迁移为当前生效应用
        credentialStore.saveSession(CloudSession(accessToken: "at", refreshToken: "rt"), for: .aliyun)
        store.reload()
        XCTAssertEqual(store.sessions[.aliyun]?.clientId, "cidA")
        XCTAssertEqual(credentialStore.session(for: .aliyun)?.clientId, "cidA")
        XCTAssertTrue(store.isSignedIn(.aliyun))

        // 会话绑定的应用与当前生效应用不一致时清除
        credentialStore.saveSession(CloudSession(accessToken: "at", refreshToken: "rt", clientId: "cidB"), for: .aliyun)
        store.reload()
        XCTAssertNil(store.sessions[.aliyun])
        XCTAssertNil(credentialStore.session(for: .aliyun))
        XCTAssertFalse(store.isSignedIn(.aliyun))
    }

    func testAliyunCompleteLoginRecordsClientIdAndConfiguredRootFolder() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        let transport = MockCloudTransport([
            .init(body: #"{"token_type":"Bearer","access_token":"at1","refresh_token":"r1","expires_in":7200}"#),
            .init(body: #"{"user_id":"u1","name":"测试用户","default_drive_id":"d1"}"#),
            .init(body: #"{"items":[]}"#)
        ])
        let client = makeAliyunClient(
            store: store,
            transport: transport,
            credentials: CloudCredentials(clientId: "cid", clientSecret: "sec", rootPath: "folder9")
        )
        XCTAssertEqual(client.rootFolder, CloudFolder(id: "folder9", name: "阿里云盘", path: nil))

        try await client.completeLogin(authCode: "ac", codeVerifier: "ver")
        XCTAssertEqual(store.session(for: .aliyun)?.clientId, "cid")

        _ = try await client.list(folder: client.rootFolder, marker: nil)
        XCTAssertEqual(transport.requests.count, 3)
        let listBody = try jsonBody(of: transport.requests[2])
        XCTAssertEqual(listBody["parent_file_id"] as? String, "folder9")
    }

    func testBaiduDeviceLoginRecordsClientId() async throws {
        let store = CloudCredentialStore(store: makeSecretStore())
        let transport = MockCloudTransport([
            .init(body: #"{"access_token":"at","refresh_token":"rt","expires_in":2592000,"scope":"basic,netdisk"}"#)
        ])
        let client = makeBaiduClient(store: store, transport: transport)
        let poll = try await client.pollDeviceToken("dc")
        guard case .authorized(let session) = poll else {
            return XCTFail("应为 authorized，实际 \(poll)")
        }
        XCTAssertEqual(session.clientId, "appkey")
        XCTAssertEqual(store.session(for: .baidu)?.clientId, "appkey")
    }

    func testDownloadSpeedTrackerSmoothsAndFormats() {
        var tracker = DownloadSpeedTracker()
        XCTAssertNil(tracker.sample(totalBytes: 0, at: 10.0))
        // 间隔不足 0.25s 时不产生尖峰读数
        XCTAssertNil(tracker.sample(totalBytes: 512 * 1024, at: 10.1))
        // 0.5s 传输 1 MB => 2.0 MB/s
        let first = tracker.sample(totalBytes: 1024 * 1024, at: 10.5)
        XCTAssertEqual(first ?? 0, 2.0 * 1024 * 1024, accuracy: 1.0)
        // 再过 0.5s 传输 2 MB (瞬时 4.0 MB/s) => EMA: 2.0 * 0.65 + 4.0 * 0.35 = 2.7 MB/s
        let second = tracker.sample(totalBytes: 3 * 1024 * 1024, at: 11.0)
        XCTAssertEqual(second ?? 0, 2.7 * 1024 * 1024, accuracy: 1.0)

        XCTAssertEqual(DownloadSpeedTracker.format(512), "512 B/s")
        XCTAssertEqual(DownloadSpeedTracker.format(256 * 1024), "256 KB/s")
        XCTAssertEqual(DownloadSpeedTracker.format(3.84 * 1024 * 1024), "3.8 MB/s")
        XCTAssertEqual(DownloadSpeedTracker.format(1.25 * 1024 * 1024 * 1024), "1.25 GB/s")
    }

    func testCloudSizeSeparatesUnknownFiles() {
        let size = CloudSelectionSize(sizes: [0, 24, -1, 100])
        XCTAssertEqual(size.known, 124)
        XCTAssertEqual(size.unknown, 2)
    }

    // MARK: - P1 批次（CR-205~211）回归

    func testAliyunRequestEncodesPlusInQueryAndEscapesSidPath() throws {
        let url = try AliyunPanClient.url(
            path: "/adrive/v1.0/openFile/list",
            query: [URLQueryItem(name: "marker", value: "a+b c")]
        )
        XCTAssertTrue(url.absoluteString.contains("marker=a%2Bb%20c"), url.absoluteString)
        let segment = try XCTUnwrap(AliyunPanClient.pathSegment("sid/with+chars?#"))
        XCTAssertFalse(segment.contains("/"))
        XCTAssertFalse(segment.contains("+"))
        XCTAssertFalse(segment.contains("?"))
        XCTAssertFalse(segment.contains("#"))
        XCTAssertNil(AliyunPanClient.pathSegment(""))
    }

    func testBaiduParseListSkipsEntriesWithoutFsId() throws {
        let json = #"{"errno":0,"list":[{"fs_id":123,"path":"/apps/demo/a.epub","server_filename":"a.epub","size":10,"isdir":0},{"path":"/apps/demo/ghost.epub","server_filename":"ghost.epub","size":3,"isdir":0}]}"#
        let page = try BaiduPanClient.parseList(Data(json.utf8), start: 0, limit: 10)
        XCTAssertEqual(page.entries.map(\.id), ["123"])
        XCTAssertEqual(page.entries.map(\.name), ["a.epub"])
        XCTAssertNil(page.nextMarker)

        let limited = try BaiduPanClient.parseList(
            Data(#"{"errno":0,"list":[{"fs_id":1,"path":"/apps/demo/a.epub","server_filename":"a.epub","size":1,"isdir":0},{"fs_id":2,"path":"/apps/demo/b.epub","server_filename":"b.epub","size":1,"isdir":0}]}"#.utf8),
            start: 5,
            limit: 2
        )
        XCTAssertEqual(limited.nextMarker, "7")
    }

    func testRetryTransportBacksOffOnRateLimitAndRetries() async throws {
        let transport = MockCloudTransport([
            .init(status: 429, body: "{}", headers: ["Retry-After": "1"]),
            .init(status: 429, body: #"{"code":"TooManyRequests","message":"降低频率"}"#),
            .init(status: 200, body: #"{"ok":true}"#)
        ])
        let retry = CloudRetryTransport(
            inner: transport,
            policy: CloudRetryPolicy(maxRetries: 2, baseDelay: 0.01, maxDelay: 0.02, requestTimeout: 1),
            sleep: { _ in }
        )
        let (data, response) = try await retry.send(URLRequest(url: URL(string: "https://example.invalid/list")!))
        XCTAssertEqual(response.statusCode, 200)
        XCTAssertEqual(String(data: data, encoding: .utf8), #"{"ok":true}"#)
        XCTAssertEqual(transport.requests.count, 3)
        XCTAssertEqual(
            CloudRetryTransport.retryDelay(
                data: Data(),
                response: HTTPURLResponse(
                    url: URL(string: "https://example.invalid")!,
                    statusCode: 429,
                    httpVersion: nil,
                    headerFields: ["Retry-After": "1e20"]
                )!,
                attempt: 0,
                policy: CloudRetryPolicy(maxRetries: 2, baseDelay: 0.5, maxDelay: 8)
            ),
            8
        )
    }

    func testRetryTransportThrowsRateLimitedAfterRetries() async {
        let transport = MockCloudTransport([
            .init(status: 429, body: #"{"errno":20012,"errmsg":"too many"}"#),
            .init(status: 200, body: #"{"errno":20012,"errmsg":"too many"}"#),
            .init(status: 200, body: #"{"errno":20012,"errmsg":"too many"}"#)
        ])
        let retry = CloudRetryTransport(
            inner: transport,
            policy: CloudRetryPolicy(maxRetries: 2, baseDelay: 0.01, maxDelay: 0.02, requestTimeout: 1),
            sleep: { _ in }
        )
        do {
            _ = try await retry.send(URLRequest(url: URL(string: "https://example.invalid/list")!))
            XCTFail("应抛限流错误")
        } catch let error as CloudDriveError {
            guard case .rateLimited(let message) = error else {
                return XCTFail("应为 rateLimited，实际 \(error)")
            }
            XCTAssertTrue(message.contains("too many"))
        } catch {
            XCTFail("错误类型不对：\(error)")
        }
        XCTAssertEqual(transport.requests.count, 3)
    }

    func testDownloadLinkErrorsAndDownloaderHelpers() {
        XCTAssertTrue(CloudDriveError.linkExpired("x").isDownloadLinkFailure)
        XCTAssertTrue(CloudDriveError.authorizationExpired("x").isDownloadLinkFailure)
        XCTAssertFalse(CloudDriveError.rateLimited("x").isDownloadLinkFailure)

        XCTAssertEqual(CloudFileDownloader.parseContentRange("bytes 10-19/100")?.start, 10)
        XCTAssertEqual(CloudFileDownloader.parseContentRange("bytes 10-19/100")?.end, 19)
        XCTAssertEqual(CloudFileDownloader.parseContentRange("bytes 10-19/100")?.total, 100)
        XCTAssertEqual(CloudFileDownloader.parseContentRange("bytes 10-19/*")?.start, 10)
        XCTAssertNil(CloudFileDownloader.parseContentRange("bytes 10-19/*")?.total)
        XCTAssertNil(CloudFileDownloader.parseContentRange("items 0-1/2"))

        guard case .linkExpired = CloudFileDownloader.detectErrorBody(Data(#"{"code":"AccessTokenExpired","message":"expired"}"#.utf8)) else {
            return XCTFail("应识别为直链失效")
        }
        XCTAssertNil(CloudFileDownloader.detectErrorBody(Data("PK\u{03}\u{04}zipdata".utf8)))
    }

    func testCredentialStoreReportsKeychainWriteFailure() {
        let store = CloudCredentialStore(store: FailingSecretStore())
        let session = CloudSession(accessToken: "at", refreshToken: "rt")
        XCTAssertThrowsError(try store.saveSessionChecked(session, for: .aliyun))
        XCTAssertNotNil(store.sessionError(for: .aliyun))
        XCTAssertNil(store.session(for: .aliyun))
        store.saveSession(session, for: .aliyun)
        XCTAssertNotNil(store.sessionError(for: .aliyun))
    }

    /// CR-506：同一 (provider, clientId) 的并发刷新经 CloudTokenRefreshHub 合并为一次；
    /// 失败后不缓存错误可重试；不同 key 各自独立执行。
    func testTokenRefreshHubCoalescesConcurrentRefreshesAndRetriesAfterFailure() async throws {
        let hub = CloudTokenRefreshHub()
        let calls = RefreshCallCounter()
        let gate = RefreshGate()

        let first = Task {
            try await hub.refresh(key: "aliyun:app-1") {
                _ = await calls.increment()
                await gate.wait()
                return "fresh-token"
            }
        }
        await gate.waitUntilArrived()
        let second = Task {
            try await hub.refresh(key: "aliyun:app-1") {
                _ = await calls.increment()
                return "duplicate-refresh"
            }
        }
        try await Task.sleep(nanoseconds: 100_000_000)
        let before = await calls.value()
        XCTAssertEqual(before, 1, "第二个调用者应复用在途刷新而不是另起一次")
        await gate.open()
        let r1 = try await first.value
        let r2 = try await second.value
        XCTAssertEqual(r1, "fresh-token")
        XCTAssertEqual(r2, "fresh-token", "并发等待者必须共享同一次刷新结果")
        let after = await calls.value()
        XCTAssertEqual(after, 1, "同一 key 的并发刷新只应真正执行一次")

        do {
            _ = try await hub.refresh(key: "baidu:app-2") {
                _ = await calls.increment()
                throw RefreshTestError.boom
            }
            XCTFail("首次刷新应抛错")
        } catch is RefreshTestError {
            // expected
        }
        let recovered = try await hub.refresh(key: "baidu:app-2") {
            _ = await calls.increment()
            return "recovered-token"
        }
        XCTAssertEqual(recovered, "recovered-token", "失败后不应缓存错误，后续刷新必须能重新执行")

        let c = Task { try await hub.refresh(key: "aliyun:app-3") { _ = await calls.increment(); return "c" } }
        let d = Task { try await hub.refresh(key: "baidu:app-4") { _ = await calls.increment(); return "d" } }
        let rc = try await c.value
        let rd = try await d.value
        XCTAssertEqual([rc, rd], ["c", "d"])
        let finalCount = await calls.value()
        XCTAssertEqual(finalCount, 5)
    }
}
