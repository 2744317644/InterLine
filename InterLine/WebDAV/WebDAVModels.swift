import Foundation
import SwiftData
import InterLineCore
import CurlEngine
import ComicFeature
import EpubFeature

/// WebDAV 服务器配置（密码独立保存在 iOS Keychain，绝不落盘到 UserDefaults 或备份清单）。
struct WebDAVServer: Identifiable, Codable, Equatable, Hashable, Sendable {
    var id: UUID = UUID()
    var name: String
    var baseURL: String
    var username: String
    /// 浏览导入时的起始子目录（如 "/Books" 或 "/"）。
    var rootPath: String = "/"
    /// 进度同步与整库备份存放目录（默认 "/InterLine"）。
    var syncPath: String = "/InterLine"
    /// 是否允许连接局域网自签名 HTTPS 证书（默认关闭，仅用户显式开启）。
    var allowUntrustedCertificate: Bool = false

    var trimmed: WebDAVServer {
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
    func normalizedBaseURL() -> URL? {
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

    var displayName: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { return trimmedName }
        return normalizedBaseURL()?.host ?? "WebDAV"
    }

    var displayHost: String {
        normalizedBaseURL()?.host ?? baseURL
    }

    var normalizedRootPath: String {
        Self.normalizePath(rootPath, defaultPath: "/")
    }

    var normalizedSyncPath: String {
        Self.normalizePath(syncPath, defaultPath: "/InterLine")
    }

    static func normalizePath(_ raw: String, defaultPath: String = "/") -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !trimmed.isEmpty, trimmed != "/" else { return defaultPath }
        let segments = trimmed.split(separator: "/").filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        guard !segments.isEmpty else { return "/" }
        return "/" + segments.joined(separator: "/")
    }

    static func joinPath(_ base: String, child: String) -> String {
        let cleanBase = normalizePath(base, defaultPath: "/")
        let cleanChild = child.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard !cleanChild.isEmpty else { return cleanBase }
        return cleanBase == "/" ? "/\(cleanChild)" : "\(cleanBase)/\(cleanChild)"
    }
}

/// WebDAV 目录条目（文件或文件夹）。
struct WebDAVEntry: Identifiable, Hashable, Sendable {
    let path: String
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modifiedAt: Date?
    let etag: String?

    var id: String { path }
}

/// WebDAV 同步设置（存在 UserDefaults，不含任何密码）。
struct WebDAVSyncConfig: Codable, Equatable, Sendable {
    var serverID: UUID?
    /// 退出书籍/漫画阅读器时在后台静默同步进度、书签与阅读记录。
    var autoSyncOnExit: Bool = false
    /// 是否将全局阅读偏好（字号/主题/手势等）一并纳入轻量同步。
    var syncPreferences: Bool = false
    var lastSyncedAt: Date?
    var lastSyncSummary: String?
}

enum WebDAVError: LocalizedError, Equatable, Sendable {
    case invalidURL
    case serverNotFound
    case authenticationFailed
    case forbidden(String)
    case notFound(String)
    case conflict(String)
    case rateLimited
    case server(statusCode: Int, message: String)
    case network(String)
    case invalidXML
    case invalidBackup(String)
    case cancelled

    var errorDescription: String? {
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
struct WebDAVSyncSnapshot: Codable, Equatable, Sendable {
    struct BookProgress: Codable, Equatable, Sendable {
        let key: String
        let kind: String
        let hash: String
        let title: String
        let progress: Double
        let page: Int
        let count: Int
        let openedAt: Date?
        let finishedAt: Date?
        let locatorJSON: Data?
        let bookmarkData: Data?
        let readingPreferences: Data?
    }

    struct ReadingDayRecord: Codable, Equatable, Sendable {
        let id: UUID
        let bookKey: String
        let bookTitle: String
        let bookAuthor: String
        let day: Date
        let updatedAt: Date
        let duration: Double
    }

    var version: Int = 1
    var updatedAt: Date = Date()
    var books: [BookProgress]
    var records: [ReadingDayRecord]
    var preferences: LibraryBackup.PreferencesSnapshot?
}

extension WebDAVSyncSnapshot.BookProgress {
    @MainActor init(_ book: Book) {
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
            readingPreferences: book.readingPreferences
        )
    }
}

/// 跨设备同步合并结果与纯函数合并器（无外部副作用，便于单元测试完整覆盖冲突策略）。
enum WebDAVSyncMerger {
    struct MergeResult: Equatable, Sendable {
        let mergedSnapshot: WebDAVSyncSnapshot
        /// 需要写回本机数据库的书籍进度条目（key -> 胜出的远端条目）。
        let localBookUpdates: [WebDAVSyncSnapshot.BookProgress]
        /// 需要新增或更新时长的本机阅读记录。
        let localRecordUpdates: [WebDAVSyncSnapshot.ReadingDayRecord]
        /// 是否需要把合并后的清单回传至 WebDAV。
        let shouldUpload: Bool
        /// 是否需要应用远端全局偏好。
        let applyRemotePreferences: Bool
    }

    static func merge(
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
                let winner = resolveBookProgress(local: l, remote: r)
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
            if let remotePrefs = remote.preferences, remote.updatedAt > local.updatedAt {
                mergedPrefs = remotePrefs
                applyRemotePrefs = remotePrefs != local.preferences
            } else if let localPrefs = local.preferences {
                mergedPrefs = localPrefs
                if localPrefs != remote.preferences {
                    shouldUpload = true
                }
            }
        }

        let snapshot = WebDAVSyncSnapshot(
            version: 1,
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
        remote: WebDAVSyncSnapshot.BookProgress
    ) -> WebDAVSyncSnapshot.BookProgress {
        let localDate = local.openedAt ?? .distantPast
        let remoteDate = remote.openedAt ?? .distantPast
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
        return WebDAVSyncSnapshot.BookProgress(
            key: primary.key,
            kind: primary.kind,
            hash: primary.hash,
            title: primary.title,
            progress: primary.progress,
            page: primary.page,
            count: max(primary.count, secondary.count),
            openedAt: maxDate(primary.openedAt, secondary.openedAt),
            finishedAt: primary.finishedAt ?? secondary.finishedAt,
            locatorJSON: primary.locatorJSON ?? secondary.locatorJSON,
            bookmarkData: primary.bookmarkData ?? secondary.bookmarkData,
            readingPreferences: primary.readingPreferences ?? secondary.readingPreferences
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
