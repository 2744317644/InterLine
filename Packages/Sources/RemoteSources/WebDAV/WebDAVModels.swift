import Foundation
import SwiftData
import InterLineCore

/// WebDAV 服务器配置（密码独立保存在 iOS Keychain，绝不落盘到 UserDefaults 或备份清单）。
public struct WebDAVServer: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID = UUID()
    public var name: String
    public var baseURL: String
    public var username: String
    /// 浏览导入时的起始子目录（如 "/Books" 或 "/"）。
    public var rootPath: String = "/"
    /// 进度同步与整库备份存放目录（默认 "/InterLine"）。
    public var syncPath: String = "/InterLine"
    /// 是否允许连接局域网自签名 HTTPS 证书（默认关闭，仅用户显式开启）。
    public var allowUntrustedCertificate: Bool = false

    public var trimmed: WebDAVServer {
        WebDAVServer(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURL: baseURL.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            rootPath: Self.normalizePath(rootPath, defaultPath: "/"),
            syncPath: Self.normalizePath(syncPath, defaultPath: "/InterLine"),
            allowUntrustedCertificate: allowUntrustedCertificate
        )
    }

    /// 解析规范化后的基础 URL（自动去掉末尾多余斜杠；仅允许 http/https）。
    public func normalizedBaseURL() -> URL? {
        var raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if !raw.contains("://") {
            raw = "https://" + raw
        }
        while raw.count > 1 && raw.hasSuffix("/") {
            raw.removeLast()
        }
        guard let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    public var displayName: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { return trimmedName }
        return normalizedBaseURL()?.host ?? "WebDAV"
    }

    public var displayHost: String {
        normalizedBaseURL()?.host ?? baseURL
    }

    public var normalizedRootPath: String {
        Self.normalizePath(rootPath, defaultPath: "/")
    }

    public var normalizedSyncPath: String {
        Self.normalizePath(syncPath, defaultPath: "/InterLine")
    }

    public static func normalizePath(_ raw: String, defaultPath: String = "/") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !trimmed.isEmpty, trimmed != "/" else { return defaultPath }
        let segments = trimmed.split(separator: "/").filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        guard !segments.isEmpty else { return "/" }
        return "/" + segments.joined(separator: "/")
    }

    public static func joinPath(_ base: String, child: String) -> String {
        let cleanBase = normalizePath(base, defaultPath: "/")
        let cleanChild = child.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanChild.isEmpty else { return cleanBase }
        return cleanBase == "/" ? "/\(cleanChild)" : "\(cleanBase)/\(cleanChild)"
    }

    public init(
        id: UUID = UUID(),
        name: String,
        baseURL: String,
        username: String,
        rootPath: String = "/",
        syncPath: String = "/InterLine",
        allowUntrustedCertificate: Bool = false
    ) {
        self.id = id
        self.name = name
        self.baseURL = baseURL
        self.username = username
        self.rootPath = rootPath
        self.syncPath = syncPath
        self.allowUntrustedCertificate = allowUntrustedCertificate
    }
}

/// WebDAV 目录条目（文件或文件夹）。
public struct WebDAVEntry: Identifiable, Hashable, Sendable {
    public let path: String
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public let modifiedAt: Date?
    public let etag: String?

    public var id: String { path }

    public init(
        path: String,
        name: String,
        isDirectory: Bool,
        size: Int64,
        modifiedAt: Date? = nil,
        etag: String? = nil
    ) {
        self.path = path
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.etag = etag
    }
}

/// WebDAV 同步设置（存在 UserDefaults，不含任何密码）。
public struct WebDAVSyncConfig: Codable, Equatable, Sendable {
    public var serverID: UUID?
    /// 退出书籍/漫画阅读器时在后台静默同步进度、书签与阅读记录。
    public var autoSyncOnExit: Bool = false
    /// 是否将全局阅读偏好（字号/主题/手势等）一并纳入轻量同步。
    public var syncPreferences: Bool = false
    public var lastSyncedAt: Date?
    public var lastSyncSummary: String?

    public init(
        serverID: UUID? = nil,
        autoSyncOnExit: Bool = false,
        syncPreferences: Bool = false,
        lastSyncedAt: Date? = nil,
        lastSyncSummary: String? = nil
    ) {
        self.serverID = serverID
        self.autoSyncOnExit = autoSyncOnExit
        self.syncPreferences = syncPreferences
        self.lastSyncedAt = lastSyncedAt
        self.lastSyncSummary = lastSyncSummary
    }
}

public enum WebDAVError: LocalizedError, Equatable, Sendable {
    case invalidURL
    case serverNotFound
    case authenticationFailed
    case forbidden(String)
    case notFound(String)
    case conflict(String)
    case preconditionFailed
    case rateLimited
    case server(statusCode: Int, message: String)
    case network(String)
    case invalidXML
    case invalidBackup(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "WebDAV 服务器地址格式无效，请检查 http:// 或 https:// 地址。"
        case .serverNotFound:
            return "未找到对应的 WebDAV 服务器配置。"
        case .authenticationFailed:
            return "WebDAV 鉴权失败，请检查用户名、密码或应用专用密码。"
        case .forbidden(let detail):
            return detail.isEmpty ? "服务器拒绝访问（403），请确认目录权限。" : "服务器拒绝访问（403）：\(detail)"
        case .notFound(let path):
            return "远端路径不存在：\(path)"
        case .conflict(let detail):
            return detail.isEmpty ? "远端目录冲突（409），请确认父目录存在。" : "远端目录冲突（409）：\(detail)"
        case .preconditionFailed:
            return "云端文件已被其他设备修改（412），正在重新同步。"
        case .rateLimited:
            return "WebDAV 请求过于频繁（429），请稍后再试。"
        case .server(let code, let message):
            return message.isEmpty ? "WebDAV 服务器返回错误（HTTP \(code)）。" : "WebDAV 服务器错误（HTTP \(code)）：\(message)"
        case .network(let message):
            return "网络连接失败：\(message)"
        case .invalidXML:
            return "无法解析服务器返回的 WebDAV 目录数据。"
        case .invalidBackup(let message):
            return "云端备份数据无效：\(message)"
        case .cancelled:
            return "操作已取消。"
        }
    }
}

/// 轻量跨设备同步清单（存为 `<syncPath>/InterLine-sync.json`）：
/// 仅包含阅读进度、书签、单书偏好、阅读时长记录与可选全局设置，通常仅数 KB，退出阅读时秒级完成。
public struct WebDAVSyncSnapshot: Codable, Equatable, Sendable {
    public struct BookProgress: Codable, Equatable, Sendable {
        public let key: String
        public let kind: String
        public let hash: String
        public let title: String
        public let progress: Double
        public let page: Int
        public let count: Int
        public let openedAt: Date?
        public let finishedAt: Date?
        public let locatorJSON: Data?
        public let bookmarkData: Data?
        public let readingPreferences: Data?
        /// 阅读进度最后真实变化的时间；旧快照缺省时回退 `openedAt`。
        public let progressUpdatedAt: Date?
        /// 已删除书签的墓碑（稳定键 → 删除时间），用于跨设备合并删除。
        public let bookmarkTombstones: [String: Date]?

    public init(
        key: String,
        kind: String,
        hash: String,
        title: String,
        progress: Double,
        page: Int,
        count: Int,
        openedAt: Date? = nil,
        finishedAt: Date? = nil,
        locatorJSON: Data? = nil,
        bookmarkData: Data? = nil,
        readingPreferences: Data? = nil,
        progressUpdatedAt: Date? = nil,
        bookmarkTombstones: [String: Date]? = nil
    ) {
        self.key = key
        self.kind = kind
        self.hash = hash
        self.title = title
        self.progress = progress
        self.page = page
        self.count = count
        self.openedAt = openedAt
        self.finishedAt = finishedAt
        self.locatorJSON = locatorJSON
        self.bookmarkData = bookmarkData
        self.readingPreferences = readingPreferences
        self.progressUpdatedAt = progressUpdatedAt
        self.bookmarkTombstones = bookmarkTombstones
    }
    }

    public struct ReadingDayRecord: Codable, Equatable, Sendable {
        public let id: UUID
        public let bookKey: String
        public let bookTitle: String
        public let bookAuthor: String
        public let day: Date
        public let updatedAt: Date
        public let duration: Double

    public init(
        id: UUID,
        bookKey: String,
        bookTitle: String,
        bookAuthor: String,
        day: Date,
        updatedAt: Date,
        duration: Double
    ) {
        self.id = id
        self.bookKey = bookKey
        self.bookTitle = bookTitle
        self.bookAuthor = bookAuthor
        self.day = day
        self.updatedAt = updatedAt
        self.duration = duration
    }
    }

    public var version: Int = 1
    public var updatedAt: Date = Date()
    public var books: [BookProgress]
    public var records: [ReadingDayRecord]
    public var preferences: LibraryBackup.PreferencesSnapshot?

    public init(
        version: Int = 1,
        updatedAt: Date = Date(),
        books: [BookProgress],
        records: [ReadingDayRecord],
        preferences: LibraryBackup.PreferencesSnapshot? = nil
    ) {
        self.version = version
        self.updatedAt = updatedAt
        self.books = books
        self.records = records
        self.preferences = preferences
    }
}

extension WebDAVSyncSnapshot.BookProgress {
    @MainActor public init(_ book: Book) {
        let tombstones = BookmarkSync.decodeTombstones(book.bookmarkTombstones)
        self.init(
            key: "\(book.contentKind):\(book.fileHash)",
            kind: book.contentKind,
            hash: book.fileHash,
            title: book.title,
            progress: book.totalProgression,
            page: book.currentPageIndex,
            count: book.pageCount,
            openedAt: book.lastOpenedAt,
            finishedAt: book.finishedAt,
            locatorJSON: book.locatorJSON,
            bookmarkData: book.bookmarkData,
            readingPreferences: book.readingPreferences,
            progressUpdatedAt: book.progressUpdatedAt,
            bookmarkTombstones: tombstones.isEmpty ? nil : tombstones
        )
    }
}

/// 跨设备同步合并结果与纯函数合并器（无外部副作用，便于单元测试完整覆盖冲突策略）。
public enum WebDAVSyncMerger {
    public struct MergeResult: Equatable, Sendable {
        public let mergedSnapshot: WebDAVSyncSnapshot
        /// 需要写回本机数据库的书籍进度条目（key -> 胜出的远端条目）。
        public let localBookUpdates: [WebDAVSyncSnapshot.BookProgress]
        /// 需要新增或更新时长的本机阅读记录。
        public let localRecordUpdates: [WebDAVSyncSnapshot.ReadingDayRecord]
        /// 是否需要把合并后的清单回传至 WebDAV。
        public let shouldUpload: Bool
        /// 是否需要应用远端全局偏好。
        public let applyRemotePreferences: Bool

    public init(
        mergedSnapshot: WebDAVSyncSnapshot,
        localBookUpdates: [WebDAVSyncSnapshot.BookProgress],
        localRecordUpdates: [WebDAVSyncSnapshot.ReadingDayRecord],
        shouldUpload: Bool,
        applyRemotePreferences: Bool
    ) {
        self.mergedSnapshot = mergedSnapshot
        self.localBookUpdates = localBookUpdates
        self.localRecordUpdates = localRecordUpdates
        self.shouldUpload = shouldUpload
        self.applyRemotePreferences = applyRemotePreferences
    }
    }

    public static func merge(
        local: WebDAVSyncSnapshot,
        remote: WebDAVSyncSnapshot?,
        syncPreferences: Bool,
        now: Date = Date()
    ) -> MergeResult {
        guard let remote else {
            var initial = local
            initial.updatedAt = now
            if !syncPreferences { initial.preferences = nil }
            return MergeResult(
                mergedSnapshot: initial,
                localBookUpdates: [],
                localRecordUpdates: [],
                shouldUpload: true,
                applyRemotePreferences: false
            )
        }

        let localBooks = Dictionary(local.books.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let remoteBooks = Dictionary(remote.books.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })
        let allBookKeys = Set(localBooks.keys).union(remoteBooks.keys).sorted()

        var mergedBooks: [WebDAVSyncSnapshot.BookProgress] = []
        var localBookUpdates: [WebDAVSyncSnapshot.BookProgress] = []
        var shouldUpload = false

        for key in allBookKeys {
            switch (localBooks[key], remoteBooks[key]) {
            case let (l?, nil):
                mergedBooks.append(l)
                shouldUpload = true
            case let (nil, r?):
                // 远端有但本机尚未导入的书：保留在云端清单里，绝不删掉其他设备的进度。
                mergedBooks.append(r)
            case let (l?, r?):
                let winner = resolveBookProgress(
                    local: l,
                    remote: r,
                    localUpdatedAt: local.updatedAt,
                    remoteUpdatedAt: remote.updatedAt,
                    now: now
                )
                mergedBooks.append(winner)
                if winner != l {
                    localBookUpdates.append(winner)
                }
                if winner != r {
                    shouldUpload = true
                }
            case (nil, nil):
                break
            }
        }

        // 阅读记录按 (bookKey, 自然日) 归并，取更大时长，避免多端同日阅读互相覆盖。
        func recordSlot(_ r: WebDAVSyncSnapshot.ReadingDayRecord) -> String {
            let dayStamp = Int64(Calendar(identifier: .gregorian).startOfDay(for: r.day).timeIntervalSince1970)
            return "\(r.bookKey)|\(dayStamp)"
        }

        var localRecordMap: [String: WebDAVSyncSnapshot.ReadingDayRecord] = [:]
        for r in local.records {
            let slot = recordSlot(r)
            if let existing = localRecordMap[slot] {
                if r.duration > existing.duration { localRecordMap[slot] = r }
            } else {
                localRecordMap[slot] = r
            }
        }
        var remoteRecordMap: [String: WebDAVSyncSnapshot.ReadingDayRecord] = [:]
        for r in remote.records {
            let slot = recordSlot(r)
            if let existing = remoteRecordMap[slot] {
                if r.duration > existing.duration { remoteRecordMap[slot] = r }
            } else {
                remoteRecordMap[slot] = r
            }
        }

        let allSlots = Set(localRecordMap.keys).union(remoteRecordMap.keys).sorted()
        var mergedRecords: [WebDAVSyncSnapshot.ReadingDayRecord] = []
        var localRecordUpdates: [WebDAVSyncSnapshot.ReadingDayRecord] = []

        for slot in allSlots {
            switch (localRecordMap[slot], remoteRecordMap[slot]) {
            case let (l?, nil):
                mergedRecords.append(l)
                shouldUpload = true
            case let (nil, r?):
                mergedRecords.append(r)
                if localBooks[r.bookKey] != nil {
                    localRecordUpdates.append(r)
                }
            case let (l?, r?):
                if r.duration > l.duration + 0.5 {
                    let merged = WebDAVSyncSnapshot.ReadingDayRecord(
                        id: l.id,
                        bookKey: l.bookKey,
                        bookTitle: l.bookTitle,
                        bookAuthor: l.bookAuthor,
                        day: l.day,
                        updatedAt: max(l.updatedAt, r.updatedAt),
                        duration: r.duration
                    )
                    mergedRecords.append(merged)
                    localRecordUpdates.append(merged)
                } else {
                    mergedRecords.append(l)
                    if l.duration > r.duration + 0.5 {
                        shouldUpload = true
                    }
                }
            case (nil, nil):
                break
            }
        }

        var mergedPrefs: LibraryBackup.PreferencesSnapshot? = remote.preferences
        var applyRemotePrefs = false
        if syncPreferences {
            if local.preferences != nil || remote.preferences != nil {
                // 逐字段合并：nil 不清掉另一端已有值，双方都有值时取 updatedAt 较新快照的值。
                let merged = LibraryBackup.PreferencesSnapshot.merge(
                    local: local.preferences,
                    remote: remote.preferences,
                    remoteIsNewer: remote.updatedAt > local.updatedAt
                )
                mergedPrefs = merged
                applyRemotePrefs = merged != local.preferences
                if merged != remote.preferences {
                    shouldUpload = true
                }
            } else {
                mergedPrefs = nil
            }
        }

        let snapshot = WebDAVSyncSnapshot(
            version: 2,
            updatedAt: shouldUpload ? now : remote.updatedAt,
            books: mergedBooks,
            records: mergedRecords,
            preferences: mergedPrefs
        )
        return MergeResult(
            mergedSnapshot: snapshot,
            localBookUpdates: localBookUpdates,
            localRecordUpdates: localRecordUpdates,
            shouldUpload: shouldUpload,
            applyRemotePreferences: applyRemotePrefs
        )
    }

    private static func resolveBookProgress(
        local: WebDAVSyncSnapshot.BookProgress,
        remote: WebDAVSyncSnapshot.BookProgress,
        localUpdatedAt: Date,
        remoteUpdatedAt: Date,
        now: Date
    ) -> WebDAVSyncSnapshot.BookProgress {
        let localDate = local.progressUpdatedAt ?? local.openedAt ?? .distantPast
        let remoteDate = remote.progressUpdatedAt ?? remote.openedAt ?? .distantPast
        let remoteWins: Bool
        if abs(remoteDate.timeIntervalSince(localDate)) > 1.0 {
            remoteWins = remoteDate > localDate
        } else if abs(remote.progress - local.progress) > 0.0001 {
            remoteWins = remote.progress > local.progress
        } else {
            remoteWins = false
        }
        let primary = remoteWins ? remote : local
        let secondary = remoteWins ? local : remote
        // 无重读动作的大幅回退保护：胜者几乎回到开头、败者有实质进度时保留败者进度（时间戳仍取胜者）。
        let progressSource: WebDAVSyncSnapshot.BookProgress
        if primary.progress < 0.01, secondary.progress > 0.3, primary.page == 0 {
            progressSource = secondary
        } else {
            progressSource = primary
        }
        let tombstones = BookmarkSync.merge(
            kind: primary.kind,
            localData: local.bookmarkData,
            remoteData: remote.bookmarkData,
            localTombstones: local.bookmarkTombstones ?? [:],
            remoteTombstones: remote.bookmarkTombstones ?? [:],
            localUpdatedAt: localUpdatedAt,
            remoteUpdatedAt: remoteUpdatedAt,
            now: now
        )
        return WebDAVSyncSnapshot.BookProgress(
            key: primary.key,
            kind: primary.kind,
            hash: primary.hash,
            title: primary.title,
            progress: progressSource.progress,
            page: progressSource.page,
            count: max(primary.count, secondary.count),
            openedAt: maxDate(primary.openedAt, secondary.openedAt),
            finishedAt: primary.finishedAt ?? secondary.finishedAt,
            locatorJSON: primary.locatorJSON ?? secondary.locatorJSON,
            bookmarkData: tombstones.bookmarkData,
            readingPreferences: primary.readingPreferences ?? secondary.readingPreferences,
            progressUpdatedAt: primary.progressUpdatedAt,
            bookmarkTombstones: tombstones.tombstones.isEmpty ? nil : tombstones.tombstones
        )
    }

    private static func maxDate(_ a: Date?, _ b: Date?) -> Date? {
        switch (a, b) {
        case let (lhs?, rhs?): return max(lhs, rhs)
        case let (lhs?, nil): return lhs
        case let (nil, rhs?): return rhs
        case (nil, nil): return nil
        }
    }
}
