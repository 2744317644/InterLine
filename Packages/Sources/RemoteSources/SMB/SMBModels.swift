import Foundation

/// SMB2/3 局域网共享服务器配置（密码独立保存在 iOS Keychain，绝不落盘到 UserDefaults 或备份清单）。
public struct SMBServer: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: UUID
    public var name: String
    public var host: String
    public var port: Int
    /// 留空表示访客 / 匿名登录；支持 `DOMAIN\user` 或 `DOMAIN;user` 自动拆分域。
    public var username: String
    public var domain: String
    /// 默认挂载的共享名；留空时打开浏览器的根路径 `"/"` 将自动列出服务器上的全部磁盘共享。
    public var shareName: String
    /// 指定 `shareName` 时的起始子目录（默认 `"/"`）。
    public var rootPath: String

    public init(
        id: UUID = UUID(),
        name: String,
        host: String,
        port: Int = 445,
        username: String = "",
        domain: String = "",
        shareName: String = "",
        rootPath: String = "/"
    ) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.username = username
        self.domain = domain
        self.shareName = shareName
        self.rootPath = rootPath
    }

    /// 规范化输入（自动剥离 `smb://` 前缀、提取 `host:port` 与尾随共享路径、拆分 `DOMAIN\user`）。
    public var trimmed: SMBServer {
        let endpoint = Self.parseEndpoint(host: host, port: port, shareName: shareName)
        let auth = Self.parseDomainAndUser(username: username, domain: domain)
        return SMBServer(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            host: endpoint.host,
            port: endpoint.port,
            username: auth.username,
            domain: auth.domain,
            shareName: endpoint.shareName,
            rootPath: Self.normalizePath(rootPath, defaultPath: "/")
        )
    }

    public var displayName: String {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedName.isEmpty { return trimmedName }
        let cleanHost = trimmed.host
        return cleanHost.isEmpty ? "SMB 共享" : cleanHost
    }

    public var displayEndpoint: String {
        let clean = trimmed
        guard !clean.host.isEmpty else { return "" }
        return clean.port == 445 ? clean.host : "\(clean.host):\(clean.port)"
    }

    public var isGuest: Bool {
        trimmed.username.isEmpty
    }

    /// 浏览器打开时的虚拟起始路径：未指定 `shareName` 返回 `"/"`（枚举全部共享盘）；
    /// 指定了 `shareName` 返回 `"/<shareName>"` 或 `"/<shareName>/<rootPath>"`。
    public var resolvedStartPath: String {
        let clean = trimmed
        guard !clean.shareName.isEmpty else { return "/" }
        let shareRoot = "/\(clean.shareName)"
        guard clean.rootPath != "/" else { return shareRoot }
        return Self.joinPath(shareRoot, child: clean.rootPath)
    }

    /// 严格校验主机名与端口范围（阻止 `SMBClient` 内部 `UInt16(port)!` 在非法端口时崩溃）。
    public func validatedEndpoint() throws -> (host: String, port: Int) {
        let clean = trimmed
        guard !clean.host.isEmpty,
              !clean.host.contains(where: { $0.isWhitespace || $0 == "/" || $0 == "\\" }) else {
            throw SMBError.invalidHost
        }
        guard (1...65535).contains(clean.port) else {
            throw SMBError.invalidPort
        }
        return (clean.host, clean.port)
    }

    /// 解析 `host` 字段（剥离 `smb://`、提取 `host:port` 与首段共享名）。
    public static func parseEndpoint(host rawHost: String, port rawPort: Int, shareName rawShare: String = "") -> (host: String, port: Int, shareName: String) {
        var working = rawHost.trimmingCharacters(in: .whitespacesAndNewlines)
        if working.lowercased().hasPrefix("smb://") {
            working = String(working.dropFirst(6))
        } else if working.lowercased().hasPrefix("cifs://") {
            working = String(working.dropFirst(7))
        }
        // 去掉 Windows UNC 前缀 `\\`。
        while working.hasPrefix("\\") {
            working.removeFirst()
        }
        working = working.replacingOccurrences(of: "\\", with: "/")

        var extractedShare = rawShare.trimmingCharacters(in: CharacterSet(charactersIn: "/\\ "))
        if let slashIndex = working.firstIndex(of: "/") {
            let pathPart = String(working[working.index(after: slashIndex)...])
            working = String(working[..<slashIndex])
            if extractedShare.isEmpty {
                let firstSegment = pathPart.split(separator: "/").first.map(String.init) ?? ""
                extractedShare = firstSegment.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        var resolvedPort = rawPort
        // IPv6 字面量 `[fe80::1]:445` 或普通 `host:4450`。
        if working.hasPrefix("[") {
            if let closeBracket = working.firstIndex(of: "]") {
                let remainder = working[working.index(after: closeBracket)...]
                if remainder.hasPrefix(":"), let parsed = Int(remainder.dropFirst()) {
                    resolvedPort = parsed
                }
                working = String(working[working.index(after: working.startIndex)..<closeBracket])
            }
        } else if let colon = working.lastIndex(of: ":"),
                  working.firstIndex(of: ":") == colon,
                  let parsed = Int(working[working.index(after: colon)...]) {
            resolvedPort = parsed
            working = String(working[..<colon])
        }

        return (working.trimmingCharacters(in: .whitespacesAndNewlines), resolvedPort, extractedShare)
    }

    /// 拆分 `DOMAIN\user` 或 `DOMAIN;user`；已显式填写 `domain` 时不覆盖。
    public static func parseDomainAndUser(username rawUser: String, domain rawDomain: String) -> (domain: String, username: String) {
        let trimmedDomain = rawDomain.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedUser = rawUser.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedDomain.isEmpty else {
            return (trimmedDomain, trimmedUser)
        }
        if let sep = trimmedUser.firstIndex(where: { $0 == "\\" || $0 == ";" }) {
            let dom = String(trimmedUser[..<sep]).trimmingCharacters(in: .whitespacesAndNewlines)
            let usr = String(trimmedUser[trimmedUser.index(after: sep)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            return (dom, usr)
        }
        return ("", trimmedUser)
    }

    /// 规范化虚拟路径（统一 `/` 分隔，过滤空段、`.` 与 `..`）。
    public static func normalizePath(_ raw: String, defaultPath: String = "/") -> String {
        let replaced = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\", with: "/")
        guard !replaced.isEmpty, replaced != "/" else { return defaultPath }
        let segments = replaced.split(separator: "/").filter { !$0.isEmpty && $0 != "." && $0 != ".." }
        guard !segments.isEmpty else { return "/" }
        return "/" + segments.joined(separator: "/")
    }

    public static func joinPath(_ base: String, child: String) -> String {
        let cleanBase = normalizePath(base, defaultPath: "/")
        let cleanChild = child.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !cleanChild.isEmpty else { return cleanBase }
        return cleanBase == "/" ? normalizePath("/\(cleanChild)") : normalizePath("\(cleanBase)/\(cleanChild)")
    }

    /// 将虚拟路径 `"/<share>/<subpath>"` 拆解为 `(share, subpath)`；根 `"/"` 在无默认共享时返回 `(nil, "")`。
    public static func splitVirtualPath(_ path: String, defaultShare: String = "") -> (share: String?, subpath: String) {
        let normalized = normalizePath(path, defaultPath: "/")
        let segments = normalized.split(separator: "/").map(String.init)
        guard let first = segments.first else {
            let cleanDefault = defaultShare.trimmingCharacters(in: CharacterSet(charactersIn: "/\\ "))
            return cleanDefault.isEmpty ? (nil, "") : (cleanDefault, "")
        }
        let remainder = segments.dropFirst().joined(separator: "/")
        return (first, remainder)
    }
}

public enum SMBError: LocalizedError, Equatable, Sendable {
    case invalidHost
    case invalidPort
    case serverNotFound
    case shareRequired
    case authenticationFailed(String)
    case accessDenied(String)
    case notFound(String)
    case network(String)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .invalidHost:
            return "SMB 主机名或 IP 地址格式无效，请检查后重试。"
        case .invalidPort:
            return "SMB 端口必须在 1 到 65535 之间（默认 445）。"
        case .serverNotFound:
            return "未找到对应的 SMB 服务器配置。"
        case .shareRequired:
            return "请先进入具体的共享文件夹再导入文件。"
        case .authenticationFailed(let detail):
            return detail.isEmpty ? "SMB 登录鉴权失败，请检查用户名、密码或域设置。" : "SMB 登录鉴权失败：\(detail)"
        case .accessDenied(let detail):
            return detail.isEmpty ? "SMB 服务器拒绝访问该共享或目录。" : "SMB 拒绝访问：\(detail)"
        case .notFound(let path):
            return "SMB 远端路径不存在：\(path)"
        case .network(let message):
            return "SMB 连接失败：\(message)"
        case .cancelled:
            return "操作已取消。"
        }
    }
}
