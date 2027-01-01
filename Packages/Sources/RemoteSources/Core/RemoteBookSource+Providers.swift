import Foundation
import InterLineCore

extension RemoteFileItem {
    public init(cloudEntry: CloudEntry, parentPath: String? = nil) {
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

    public init(webDAVEntry: WebDAVEntry) {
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

    public func toCloudEntry() -> CloudEntry {
        CloudEntry(
            id: id,
            name: name,
            isDirectory: isDirectory,
            size: size,
            modifiedAt: modifiedAt,
            path: path.hasPrefix("/") ? path : nil
        )
    }

    public func toWebDAVEntry() -> WebDAVEntry {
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

/// 网盘（百度网盘 / 阿里云盘）的 `RemoteBookSource` 适配器。
public struct CloudRemoteBookSource: RemoteBookSource {
    public typealias RequestDownloader = @Sendable (URLRequest, URL, @escaping @Sendable (Int64, Int64?) -> Void) async throws -> Void

    private let client: any CloudDriveClient
    private let downloader: RequestDownloader

    public init(
        client: any CloudDriveClient,
        downloader: @escaping RequestDownloader = { request, destination, progress in
            try await CloudFileDownloader.download(request, to: destination, progress: progress)
        }
    ) {
        self.client = client
        self.downloader = downloader
    }

    public var sourceID: String { "cloud.\(client.provider.rawValue)" }
    public var displayName: String { client.provider.displayName }
    public var rootPath: String { client.rootFolder.id }

    public func listItems(at path: String, cursor: String?) async throws -> RemoteFilePage {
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

    public func download(
        item: RemoteFileItem,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        do {
            let request = try await client.downloadRequest(for: item.toCloudEntry())
            try await downloader(request, destination, progress)
        } catch let error as CloudDriveError where error.isDownloadLinkFailure {
            // 下载直链过期或 401/403：重新拉取一次直链后重试，覆盖自定义 downloader 的调用方。
            let refreshed = try await client.downloadRequest(for: item.toCloudEntry())
            try await downloader(refreshed, destination, progress)
        }
    }
}

/// WebDAV 服务器的 `RemoteBookSource` 适配器。
public struct WebDAVRemoteBookSource: RemoteBookSource {
    private let client: WebDAVClient

    public init(client: WebDAVClient) {
        self.client = client
    }

    public var sourceID: String { "webdav.\(client.server.id.uuidString)" }
    public var displayName: String { client.server.displayName }
    public var rootPath: String { client.server.normalizedRootPath }

    public func listItems(at path: String, cursor: String?) async throws -> RemoteFilePage {
        let targetPath = path.isEmpty ? rootPath : path
        let entries = try await client.listDirectory(at: targetPath)
        return RemoteFilePage(
            items: entries.map(RemoteFileItem.init(webDAVEntry:)),
            nextCursor: nil
        )
    }

    public func download(
        item: RemoteFileItem,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        try await client.downloadFile(at: item.path, to: destination, progress: progress)
    }
}

extension CloudDriveStore {
    public func makeRemoteSource(
        for provider: CloudProvider,
        transport: CloudHTTPTransport = CloudRetryTransport()
    ) -> CloudRemoteBookSource? {
        guard let client = makeClient(for: provider, transport: transport) else { return nil }
        return CloudRemoteBookSource(client: client)
    }
}

extension WebDAVStore {
    public func makeRemoteSource(for server: WebDAVServer, passwordOverride: String? = nil) throws -> WebDAVRemoteBookSource {
        WebDAVRemoteBookSource(client: try makeClient(for: server, passwordOverride: passwordOverride))
    }

    public func makeRemoteSource(serverID: UUID) throws -> WebDAVRemoteBookSource {
        WebDAVRemoteBookSource(client: try makeClient(serverID: serverID))
    }
}
