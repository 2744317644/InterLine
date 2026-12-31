import Foundation

/// 远端书籍来源的统一文件条目抽象（屏蔽百度网盘、阿里云盘与 WebDAV 的协议字段差异）。
struct RemoteFileItem: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let path: String
    let isDirectory: Bool
    let size: Int64
    let modifiedAt: Date?
    let etag: String?

    init(
        id: String,
        name: String,
        path: String,
        isDirectory: Bool,
        size: Int64,
        modifiedAt: Date? = nil,
        etag: String? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.etag = etag
    }

    init(cloudEntry: CloudEntry, parentPath: String? = nil) {
        let resolvedPath: String
        if let path = cloudEntry.path, !path.isEmpty {
            resolvedPath = path
        } else if let parentPath, !parentPath.isEmpty {
            let cleanParent = parentPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            resolvedPath = cleanParent.isEmpty ? "/\(cloudEntry.name)" : "/\(cleanParent)/\(cloudEntry.name)"
        } else {
            resolvedPath = cloudEntry.id
        }
        self.init(
            id: cloudEntry.id,
            name: cloudEntry.name,
            path: resolvedPath,
            isDirectory: cloudEntry.isDirectory,
            size: cloudEntry.size,
            modifiedAt: cloudEntry.modifiedAt,
            etag: nil
        )
    }

    init(webDAVEntry: WebDAVEntry) {
        self.init(
            id: webDAVEntry.id,
            name: webDAVEntry.name,
            path: webDAVEntry.path,
            isDirectory: webDAVEntry.isDirectory,
            size: webDAVEntry.size,
            modifiedAt: webDAVEntry.modifiedAt,
            etag: webDAVEntry.etag
        )
    }

    func toCloudEntry() -> CloudEntry {
        CloudEntry(
            id: id,
            name: name,
            isDirectory: isDirectory,
            size: size,
            modifiedAt: modifiedAt,
            path: path.hasPrefix("/") ? path : nil
        )
    }

    func toWebDAVEntry() -> WebDAVEntry {
        WebDAVEntry(
            path: path,
            name: name,
            isDirectory: isDirectory,
            size: size,
            modifiedAt: modifiedAt,
            etag: etag
        )
    }
}

/// 远端目录分页结果（`nextCursor == nil` 表示没有更多条目）。
struct RemoteFilePage: Equatable, Sendable {
    let items: [RemoteFileItem]
    let nextCursor: String?

    init(items: [RemoteFileItem], nextCursor: String? = nil) {
        self.items = items
        self.nextCursor = nextCursor
    }
}

/// 统一远端书籍来源协议：
/// 屏蔽百度网盘 / 阿里云盘 / WebDAV（及未来 SMB / OPDS）在目录浏览与流式下载上的实现差异，
/// 让导入与浏览流程面向协议而非具体后端编程。
protocol RemoteBookSource: Sendable {
    var sourceID: String { get }
    var displayName: String { get }
    var rootPath: String { get }

    func listItems(at path: String, cursor: String?) async throws -> RemoteFilePage
    func download(
        item: RemoteFileItem,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws
}

extension RemoteBookSource {
    func listItems(at path: String) async throws -> RemoteFilePage {
        try await listItems(at: path, cursor: nil)
    }
}

/// 网盘（百度网盘 / 阿里云盘）的 `RemoteBookSource` 适配器。
struct CloudRemoteBookSource: RemoteBookSource {
    typealias RequestDownloader = @Sendable (URLRequest, URL, @escaping @Sendable (Int64, Int64?) -> Void) async throws -> Void

    private let client: any CloudDriveClient
    private let downloader: RequestDownloader

    init(
        client: any CloudDriveClient,
        downloader: @escaping RequestDownloader = { request, destination, progress in
            try await CloudFileDownloader.download(request, to: destination, progress: progress)
        }
    ) {
        self.client = client
        self.downloader = downloader
    }

    var sourceID: String { "cloud.\(client.provider.rawValue)" }
    var displayName: String { client.provider.displayName }
    var rootPath: String { client.rootFolder.id }

    func listItems(at path: String, cursor: String?) async throws -> RemoteFilePage {
        let folder: CloudFolder
        if path.isEmpty || path == client.rootFolder.id {
            folder = client.rootFolder
        } else {
            let name = (path as NSString).lastPathComponent
            let resolvedPath = path.hasPrefix("/") ? path : nil
            folder = CloudFolder(id: path, name: name.isEmpty ? displayName : name, path: resolvedPath)
        }
        let page = try await client.list(folder: folder, marker: cursor)
        return RemoteFilePage(
            items: page.entries.map { RemoteFileItem(cloudEntry: $0, parentPath: folder.path) },
            nextCursor: page.nextMarker
        )
    }

    func download(
        item: RemoteFileItem,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let request = try await client.downloadRequest(for: item.toCloudEntry())
        try await downloader(request, destination, progress)
    }
}

/// WebDAV 服务器的 `RemoteBookSource` 适配器。
struct WebDAVRemoteBookSource: RemoteBookSource {
    private let client: WebDAVClient

    init(client: WebDAVClient) {
        self.client = client
    }

    var sourceID: String { "webdav.\(client.server.id.uuidString)" }
    var displayName: String { client.server.displayName }
    var rootPath: String { client.server.normalizedRootPath }

    func listItems(at path: String, cursor: String?) async throws -> RemoteFilePage {
        let targetPath = path.isEmpty ? rootPath : path
        let entries = try await client.listDirectory(at: targetPath)
        return RemoteFilePage(
            items: entries.map(RemoteFileItem.init(webDAVEntry:)),
            nextCursor: nil
        )
    }

    func download(
        item: RemoteFileItem,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        try await client.downloadFile(at: item.path, to: destination, progress: progress)
    }
}

extension CloudDriveStore {
    func makeRemoteSource(
        for provider: CloudProvider,
        transport: CloudHTTPTransport = URLSessionCloudTransport()
    ) -> CloudRemoteBookSource? {
        guard let client = makeClient(for: provider, transport: transport) else { return nil }
        return CloudRemoteBookSource(client: client)
    }
}

extension WebDAVStore {
    func makeRemoteSource(for server: WebDAVServer, passwordOverride: String? = nil) throws -> WebDAVRemoteBookSource {
        WebDAVRemoteBookSource(client: try makeClient(for: server, passwordOverride: passwordOverride))
    }

    func makeRemoteSource(serverID: UUID) throws -> WebDAVRemoteBookSource {
        WebDAVRemoteBookSource(client: try makeClient(serverID: serverID))
    }
}
