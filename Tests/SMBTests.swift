import Foundation
import XCTest
@testable import InterLine
@testable import InterLineCore
@testable import RemoteSources

private final class InMemorySMBSecretStore: CloudSecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: Data] = [:]

    func data(forKey key: String) -> Data? {
        lock.withLock { storage[key] }
    }

    func set(_ data: Data?, forKey key: String) {
        lock.withLock {
            storage[key] = data
        }
    }
}

private struct MockSMBTransport: SMBTransport {
    let shares: [String]
    let directoryItems: [String: [RemoteFileItem]]
    let payloads: [String: Data]

    func listShares() async throws -> [String] {
        shares
    }

    func listDirectory(share: String, subpath: String) async throws -> [RemoteFileItem] {
        let key = subpath.isEmpty ? share : "\(share)/\(subpath)"
        return directoryItems[key] ?? []
    }

    func downloadFile(
        share: String,
        subpath: String,
        expectedSize: Int64?,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let key = "\(share)/\(subpath)"
        guard let data = payloads[key] else {
            throw SMBError.notFound(key)
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: destination)
        progress(Int64(data.count), expectedSize ?? Int64(data.count))
    }
}

@MainActor
final class SMBTests: XCTestCase {
    private func makeDefaults() -> (UserDefaults, String) {
        let suite = "com.interline.tests.smb.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (defaults, suite)
    }

    func testSMBServerNormalizationPortValidationAndVirtualPathSplitting() throws {
        let parsed = SMBServer(
            name: "  家庭 NAS  ",
            host: "  smb://192.168.1.50:4450/Books/LightNovel  ",
            port: 445,
            username: "WORKGROUP\\reader",
            rootPath: "  /SciFi/  "
        ).trimmed

        XCTAssertEqual(parsed.host, "192.168.1.50")
        XCTAssertEqual(parsed.port, 4450)
        XCTAssertEqual(parsed.shareName, "Books")
        XCTAssertEqual(parsed.domain, "WORKGROUP")
        XCTAssertEqual(parsed.username, "reader")
        XCTAssertEqual(parsed.resolvedStartPath, "/Books/SciFi")
        XCTAssertEqual(parsed.displayEndpoint, "192.168.1.50:4450")

        let validated = try parsed.validatedEndpoint()
        XCTAssertEqual(validated.host, "192.168.1.50")
        XCTAssertEqual(validated.port, 4450)

        // 防止非法端口传入 SMBClient 触发 UInt16(port)! 崩溃
        XCTAssertThrowsError(try SMBServer(name: "Bad", host: "192.168.1.50", port: 0).validatedEndpoint()) { error in
            XCTAssertEqual(error as? SMBError, .invalidPort)
        }
        XCTAssertThrowsError(try SMBServer(name: "Bad", host: "192.168.1.50", port: 70000).validatedEndpoint()) { error in
            XCTAssertEqual(error as? SMBError, .invalidPort)
        }
        XCTAssertThrowsError(try SMBServer(name: "Empty", host: "   ", port: 445).validatedEndpoint()) { error in
            XCTAssertEqual(error as? SMBError, .invalidHost)
        }

        // 虚拟路径拆分
        let rootParts = SMBServer.splitVirtualPath("/")
        XCTAssertNil(rootParts.share)
        XCTAssertEqual(rootParts.subpath, "")

        let nestedParts = SMBServer.splitVirtualPath("/Books/Sub/Vol1.epub")
        XCTAssertEqual(nestedParts.share, "Books")
        XCTAssertEqual(nestedParts.subpath, "Sub/Vol1.epub")

        let traversalParts = SMBServer.splitVirtualPath("/Books/../Comics/Ch1.pdf")
        XCTAssertEqual(traversalParts.share, "Books")
        XCTAssertEqual(traversalParts.subpath, "Comics/Ch1.pdf")
    }

    func testSMBStorePersistsServersAndIsolatesPasswordsInSecretStore() {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let secrets = InMemorySMBSecretStore()

        let store = SMBStore(defaults: defaults, secrets: secrets)
        let server = SMBServer(name: "群晖", host: "nas.local", username: "admin")
        let secretPassword = "MySMBPassword-2027!"
        store.saveServer(server, password: secretPassword)

        XCTAssertEqual(store.servers.count, 1)
        XCTAssertEqual(store.password(for: server.id), secretPassword)

        let rawData = defaults.data(forKey: SMBStore.serversKey) ?? Data()
        XCTAssertFalse(String(decoding: rawData, as: UTF8.self).contains(secretPassword))

        let reloaded = SMBStore(defaults: defaults, secrets: secrets)
        XCTAssertEqual(reloaded.servers.first?.displayName, "群晖")
        XCTAssertEqual(reloaded.password(for: server.id), secretPassword)

        reloaded.deleteServer(id: server.id)
        XCTAssertTrue(reloaded.servers.isEmpty)
        XCTAssertEqual(reloaded.password(for: server.id), "")
    }

    func testSMBRemoteBookSourceListsVirtualSharesAndStreamsDownload() async throws {
        let (defaults, suite) = makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let expectedBytes = Data("epub-smb-binary-payload".utf8)
        let transport = MockSMBTransport(
            shares: ["Books", "Comics"],
            directoryItems: [
                "Books": [
                    RemoteFileItem(id: "/Books/Novel", name: "Novel", path: "/Books/Novel", isDirectory: true, size: 0),
                    RemoteFileItem(id: "/Books/Sample.epub", name: "Sample.epub", path: "/Books/Sample.epub", isDirectory: false, size: Int64(expectedBytes.count)),
                ],
            ],
            payloads: ["Books/Sample.epub": expectedBytes]
        )

        let store = SMBStore(defaults: defaults, secrets: InMemorySMBSecretStore(), transportFactory: { _, _ in transport })
        let server = SMBServer(name: "Home NAS", host: "192.168.1.50")
        let source = try store.makeRemoteSource(for: server)

        // 根目录列出全部共享盘
        let sharesPage = try await source.listItems(at: "/")
        XCTAssertEqual(sharesPage.items.map(\.name), ["Books", "Comics"])
        XCTAssertTrue(sharesPage.items.allSatisfy(\.isDirectory))
        XCTAssertEqual(sharesPage.items.map(\.path), ["/Books", "/Comics"])

        // 进入 Books 共享浏览并流式下载
        let booksPage = try await source.listItems(at: "/Books")
        XCTAssertEqual(booksPage.items.map(\.name), ["Novel", "Sample.epub"])
        let file = try XCTUnwrap(booksPage.items.last)
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent("smb-dl-\(UUID().uuidString).epub")
        defer { try? FileManager.default.removeItem(at: dest) }

        let reported = LockedBytesBox()
        try await source.download(item: file, to: dest) { written, total in
            reported.update(written: written, total: total)
        }
        XCTAssertEqual(try Data(contentsOf: dest), expectedBytes)
        XCTAssertEqual(reported.written, Int64(expectedBytes.count))
    }

    func testSettingsSearchIndexFindsSMB() {
        XCTAssertEqual(SettingsSearchIndex.search("smb").first?.destination, .smb)
        XCTAssertEqual(SettingsSearchIndex.search("samba").first?.destination, .smb)
        XCTAssertEqual(SettingsSearchIndex.search("共享文件夹").first?.destination, .smb)
        XCTAssertTrue(SettingsSearchIndex.search("nas").contains { $0.destination == .smb })
    }
}

private final class LockedBytesBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _written: Int64 = 0
    private var _total: Int64?

    var written: Int64 { lock.withLock { _written } }

    func update(written: Int64, total: Int64?) {
        lock.withLock {
            _written = written
            _total = total
        }
    }
}
