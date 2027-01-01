import Foundation
import InterLineCore

extension RemoteFileItem {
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

extension WebDAVStore {
    public func makeRemoteSource(for server: WebDAVServer, passwordOverride: String? = nil) throws -> WebDAVRemoteBookSource {
        WebDAVRemoteBookSource(client: try makeClient(for: server, passwordOverride: passwordOverride))
    }

    public func makeRemoteSource(serverID: UUID) throws -> WebDAVRemoteBookSource {
        WebDAVRemoteBookSource(client: try makeClient(serverID: serverID))
    }
}
