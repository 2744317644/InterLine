import Foundation
import InterLineCore
import CurlEngine
import ComicFeature
import EpubFeature

/// 支持从本机浏览并下载书籍的网盘平台。
enum CloudProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case baidu
    case aliyun

    var id: Self { self }

    var displayName: String {
        switch self {
        case .baidu: return "百度网盘"
        case .aliyun: return "阿里云盘"
        }
    }
}

/// 网盘目录。百度用绝对路径作为 id 与 path；阿里云盘用 file_id 作为 id，path 仅用于展示和后续子目录拼接。
struct CloudFolder: Hashable, Identifiable, Sendable {
    let id: String
    let name: String
    let path: String?
}

/// 网盘中的一项（文件或文件夹）。
struct CloudEntry: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isDirectory: Bool
    let size: Int64
    let modifiedAt: Date?
    let path: String?

    func childFolder(from parent: CloudFolder) -> CloudFolder {
        if let path, !path.isEmpty {
            return CloudFolder(id: path, name: name, path: path)
        }
        let parentPath = parent.path?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let childPath = parentPath.isEmpty ? "/\(name)" : "/\(parentPath)/\(name)"
        return CloudFolder(id: id, name: name, path: childPath)
    }
}

/// 一页目录结果。nextMarker 为 nil 表示没有更多。
struct CloudPage: Equatable, Sendable {
    let entries: [CloudEntry]
    let nextMarker: String?
}

/// 阿里云盘可用的存储盘。
struct CloudDriveOption: Codable, Equatable, Hashable, Identifiable, Sendable {
    let key: String
    let name: String
    let driveId: String

    var id: String { key }
}

/// 登录会话。访问令牌与刷新令牌只保存在本机钥匙串。
struct CloudSession: Codable, Equatable, Sendable {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Date?
    var accountName: String?
    var scope: String?
    var driveId: String?
    var driveKey: String?
    var driveOptions: [CloudDriveOption]
    /// 授权时所用开放平台应用的 Client ID / AppKey，用于在内置应用与自定义凭证切换后判定会话是否仍有效。
    var clientId: String?

    init(
        accessToken: String,
        refreshToken: String? = nil,
        expiresAt: Date? = nil,
        accountName: String? = nil,
        scope: String? = nil,
        driveId: String? = nil,
        driveKey: String? = nil,
        driveOptions: [CloudDriveOption] = [],
        clientId: String? = nil
    ) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.accountName = accountName
        self.scope = scope
        self.driveId = driveId
        self.driveKey = driveKey
        self.driveOptions = driveOptions
        self.clientId = clientId
    }

    /// 提前 60 秒视为过期，避免请求途中失效。
    func isExpired(at date: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= date.addingTimeInterval(60)
    }

    var canRefresh: Bool {
        guard let refreshToken else { return false }
        return !refreshToken.isEmpty
    }
}

/// 用户自行在开放平台申请的应用凭证。
struct CloudCredentials: Codable, Equatable, Sendable {
    var clientId: String = ""
    var clientSecret: String = ""
    var rootPath: String = ""

    var trimmed: CloudCredentials {
        CloudCredentials(
            clientId: clientId.trimmingCharacters(in: .whitespacesAndNewlines),
            clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines),
            rootPath: rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    func isComplete(for provider: CloudProvider) -> Bool {
        let value = trimmed
        switch provider {
        case .baidu:
            return !value.clientId.isEmpty && !value.clientSecret.isEmpty
        case .aliyun:
            return !value.clientId.isEmpty
        }
    }

    /// 空值或 "/" 均视为根目录；其余补前导 "/"、去掉多余的尾随 "/"。
    func normalizedRootPath() -> String {
        let value = trimmed.rootPath
        guard !value.isEmpty, value != "/" else { return "/" }
        var path = value
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        if !path.hasPrefix("/") {
            path = "/" + path
        }
        return path.isEmpty ? "/" : path
    }
}

enum CloudDriveError: LocalizedError, Equatable, Sendable {
    case notConfigured
    case invalidCredentials(String)
    case authorizationRequired
    case authorizationDenied(String)
    case authorizationExpired(String)
    case permissionDenied(String)
    case notFound(String)
    case rateLimited(String)
    case server(code: String, message: String)
    case network(String)
    case cancelled
    case invalidResponse
    case unsupportedFormat(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "尚未配置开放平台凭证，请先在「网盘导入」中填写。"
        case .invalidCredentials(let message):
            return "开放平台凭证无效：\(message)"
        case .authorizationRequired:
            return "请先登录网盘账号并完成授权。"
        case .authorizationDenied(let message):
            return "授权未完成：\(message)"
        case .authorizationExpired(let message):
            return message
        case .permissionDenied(let message):
            return message
        case .notFound(let message):
            return message
        case .rateLimited(let message):
            return "请求过于频繁，请稍后再试：\(message)"
        case .server(let code, let message):
            return "网盘服务返回错误（\(code)）：\(message)"
        case .network(let message):
            return "网络请求失败：\(message)"
        case .cancelled:
            return "已取消。"
        case .invalidResponse:
            return "网盘返回了无法识别的数据。"
        case .unsupportedFormat(let message):
            return message
        }
    }

    var requiresReauthorization: Bool {
        switch self {
        case .authorizationRequired, .authorizationExpired:
            return true
        default:
            return false
        }
    }
}

struct CloudSelectionKey: Hashable, Sendable {
    let provider: CloudProvider
    let entryID: String
}

struct CloudDownloadItem: Hashable, Sendable {
    let provider: CloudProvider
    let entry: CloudEntry
}

enum CloudFileNaming {
    /// 只保留最后一段文件名，去掉路径分隔符与 "."/".."，避免写出临时目录。
    static func safeFilename(_ name: String) -> String {
        let normalized = name.replacingOccurrences(of: "\\", with: "/")
        let last = normalized.split(separator: "/").last.map(String.init) ?? ""
        let trimmed = last.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed == "." || trimmed == ".." {
            return "download.bin"
        }
        return trimmed
    }
}

extension ShelfSection {
    var cloudImportExtensions: Set<String> {
        self == .books ? ["epub"] : ["epub", "pdf", "mobi"]
    }

    func supportsCloudFile(named name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return cloudImportExtensions.contains(ext)
    }

    var cloudImportFormatHint: String {
        self == .books ? "可导入 EPUB 电子书" : "可导入 EPUB、PDF 或 MOBI 漫画"
    }
}
