import Foundation
import InterLineCore

/// 支持从本机浏览并下载书籍的网盘平台。
public enum CloudProvider: String, CaseIterable, Identifiable, Codable, Sendable {
    case baidu
    case aliyun

    public var id: Self { self }

    public var displayName: String {
        switch self {
        case .baidu: return "百度网盘"
        case .aliyun: return "阿里云盘"
        }
    }
}

/// 网盘目录。百度用绝对路径作为 id 与 path；阿里云盘用 file_id 作为 id，path 仅用于展示和后续子目录拼接。
public struct CloudFolder: Hashable, Identifiable, Sendable {
    public let id: String
    public let name: String
    public let path: String?

    public init(
        id: String,
        name: String,
        path: String? = nil
    ) {
        self.id = id
        self.name = name
        self.path = path
    }
}

/// 网盘中的一项（文件或文件夹）。
public struct CloudEntry: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let isDirectory: Bool
    public let size: Int64
    public let modifiedAt: Date?
    public let path: String?

    public func childFolder(from parent: CloudFolder) -> CloudFolder {
        if let path, !path.isEmpty {
            return CloudFolder(id: path, name: name, path: path)
        }
        let parentPath = parent.path?.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let childPath = parentPath.isEmpty ? "/\(name)" : "/\(parentPath)/\(name)"
        return CloudFolder(id: id, name: name, path: childPath)
    }

    public init(
        id: String,
        name: String,
        isDirectory: Bool,
        size: Int64,
        modifiedAt: Date? = nil,
        path: String? = nil
    ) {
        self.id = id
        self.name = name
        self.isDirectory = isDirectory
        self.size = size
        self.modifiedAt = modifiedAt
        self.path = path
    }
}

/// 一页目录结果。nextMarker 为 nil 表示没有更多。
public struct CloudPage: Equatable, Sendable {
    public let entries: [CloudEntry]
    public let nextMarker: String?

    public init(
        entries: [CloudEntry],
        nextMarker: String? = nil
    ) {
        self.entries = entries
        self.nextMarker = nextMarker
    }
}

/// 阿里云盘可用的存储盘。
public struct CloudDriveOption: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let key: String
    public let name: String
    public let driveId: String

    public var id: String { key }

    public init(
        key: String,
        name: String,
        driveId: String
    ) {
        self.key = key
        self.name = name
        self.driveId = driveId
    }
}

/// 登录会话。访问令牌与刷新令牌只保存在本机钥匙串。
public struct CloudSession: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var accountName: String?
    public var scope: String?
    public var driveId: String?
    public var driveKey: String?
    public var driveOptions: [CloudDriveOption]
    /// 授权时所用开放平台应用的 Client ID / AppKey，用于在内置应用与自定义凭证切换后判定会话是否仍有效。
    public var clientId: String?

    public init(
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
    public func isExpired(at date: Date = Date()) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= date.addingTimeInterval(60)
    }

    public var canRefresh: Bool {
        guard let refreshToken else { return false }
        return !refreshToken.isEmpty
    }
}

/// 用户自行在开放平台申请的应用凭证。
public struct CloudCredentials: Codable, Equatable, Sendable {
    public var clientId: String = ""
    public var clientSecret: String = ""
    public var rootPath: String = ""

    public var trimmed: CloudCredentials {
        CloudCredentials(
            clientId: clientId.trimmingCharacters(in: .whitespacesAndNewlines),
            clientSecret: clientSecret.trimmingCharacters(in: .whitespacesAndNewlines),
            rootPath: rootPath.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    public func isComplete(for provider: CloudProvider) -> Bool {
        let value = trimmed
        switch provider {
        case .baidu:
            return !value.clientId.isEmpty && !value.clientSecret.isEmpty
        case .aliyun:
            return !value.clientId.isEmpty
        }
    }

    /// 空值或 "/" 均视为根目录；其余补前导 "/"、去掉多余的尾随 "/"。
    public func normalizedRootPath() -> String {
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

    public init(
        clientId: String = "",
        clientSecret: String = "",
        rootPath: String = ""
    ) {
        self.clientId = clientId
        self.clientSecret = clientSecret
        self.rootPath = rootPath
    }
}

public enum CloudDriveError: LocalizedError, Equatable, Sendable {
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
    case linkExpired(String)

    public var errorDescription: String? {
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
        case .linkExpired(let message):
            return "下载链接已失效：\(message)"
        }
    }

    public var requiresReauthorization: Bool {
        switch self {
        case .authorizationRequired, .authorizationExpired:
            return true
        default:
            return false
        }
    }

    /// 下载直链过期、被拒绝或登录失效时需要刷新链接后重试的错误。
    public var isDownloadLinkFailure: Bool {
        switch self {
        case .linkExpired, .authorizationExpired, .authorizationRequired:
            return true
        default:
            return false
        }
    }
}

public struct CloudSelectionKey: Hashable, Sendable {
    public let provider: CloudProvider
    public let entryID: String
    /// 账号/存储盘/起始目录作用域，切换后旧勾选自动失效。
    public let scope: String

    public init(
        provider: CloudProvider,
        entryID: String,
        scope: String = ""
    ) {
        self.provider = provider
        self.entryID = entryID
        self.scope = scope
    }
}

public struct CloudDownloadItem: Hashable, Sendable {
    public let provider: CloudProvider
    public let entry: CloudEntry

    public init(
        provider: CloudProvider,
        entry: CloudEntry
    ) {
        self.provider = provider
        self.entry = entry
    }
}

public enum CloudFileNaming {
    /// 只保留最后一段文件名，去掉路径分隔符与 "."/".."，避免写出临时目录。
    public static func safeFilename(_ name: String) -> String {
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
    public var cloudImportExtensions: Set<String> {
        self == .books ? ["epub"] : ["epub", "pdf", "mobi"]
    }

    public func supportsCloudFile(named name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return cloudImportExtensions.contains(ext)
    }

    public var cloudImportFormatHint: String {
        self == .books ? "可导入 EPUB 电子书" : "可导入 EPUB、PDF 或 MOBI 漫画"
    }
}
