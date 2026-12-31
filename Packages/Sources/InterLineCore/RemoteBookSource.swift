import Foundation

/// 远端书籍来源的统一文件条目抽象（屏蔽百度网盘、阿里云盘与 WebDAV 的协议字段差异）。
public struct RemoteFileItem: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let isDirectory: Bool
    public let size: Int64
    public let modifiedAt: Date?
    public let etag: String?

    public init(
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
}

/// 远端目录分页结果（`nextCursor == nil` 表示没有更多条目）。
public struct RemoteFilePage: Equatable, Sendable {
    public let items: [RemoteFileItem]
    public let nextCursor: String?

    public init(items: [RemoteFileItem], nextCursor: String? = nil) {
        self.items = items
        self.nextCursor = nextCursor
    }
}

/// 统一远端书籍来源协议：
/// 屏蔽百度网盘 / 阿里云盘 / WebDAV（及未来 SMB / OPDS）在目录浏览与流式下载上的实现差异，
/// 让导入与浏览流程面向协议而非具体后端编程。
public protocol RemoteBookSource: Sendable {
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
    public func listItems(at path: String) async throws -> RemoteFilePage {
        try await listItems(at: path, cursor: nil)
    }
}
