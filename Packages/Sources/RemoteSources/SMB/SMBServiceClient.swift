import Foundation
import InterLineCore
import SMBClient

/// SMB 网络传输抽象（生产环境走 `LiveSMBTransport`，单测可注入 Mock）。
public protocol SMBTransport: Sendable {
    func listShares() async throws -> [String]
    func listDirectory(share: String, subpath: String) async throws -> [RemoteFileItem]
    func downloadFile(
        share: String,
        subpath: String,
        expectedSize: Int64?,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws
}

/// 将非 `Sendable` 的 `SMBClient` 严格隔离在 Actor 内，避免 Swift 6 并发警告与数据竞争。
private actor SMBSessionActor {
    private let server: SMBServer
    private let password: String

    init(server: SMBServer, password: String) {
        self.server = server.trimmed
        self.password = password
    }

    private func withLoggedInClient<T>(
        share: String? = nil,
        _ work: (SMBClient) async throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let endpoint = try server.validatedEndpoint()
        let client = SMBClient(host: endpoint.host, port: endpoint.port)
        let user = server.username.isEmpty ? nil : server.username
        let pwd: String? = (user == nil && password.isEmpty) ? nil : password
        let dom = server.domain.isEmpty ? nil : server.domain
        do {
            try await client.login(username: user, password: pwd, domain: dom)
        } catch {
            throw Self.mapError(error, context: endpoint.host)
        }
        defer {
            Task {
                if share != nil {
                    _ = try? await client.disconnectShare()
                }
                _ = try? await client.logoff()
            }
        }
        if let share {
            do {
                try await client.connectShare(share)
            } catch {
                throw Self.mapError(error, context: share)
            }
        }
        do {
            return try await work(client)
        } catch let error as SMBError {
            throw error
        } catch is CancellationError {
            throw SMBError.cancelled
        } catch {
            throw Self.mapError(error, context: share ?? endpoint.host)
        }
    }

    func listShares() async throws -> [String] {
        try await withLoggedInClient { client in
            let shares = try await client.listShares()
            return shares
                .filter { share in
                    let baseType = share.type.rawValue & 0x0FFFFFFF
                    return baseType == 0 && share.name.uppercased() != "IPC$"
                }
                .map(\.name)
                .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
    }

    func listDirectory(share: String, subpath: String) async throws -> [RemoteFileItem] {
        try await withLoggedInClient(share: share) { client in
            let smbPath = Self.smbPath(from: subpath)
            let files = try await client.listDirectory(path: smbPath)
            return files
                .filter { $0.name != "." && $0.name != ".." && !$0.name.isEmpty }
                .map { file in
                    let virtualPath = subpath.isEmpty
                        ? "/\(share)/\(file.name)"
                        : "/\(share)/\(subpath)/\(file.name)"
                    let normalized = SMBServer.normalizePath(virtualPath)
                    return RemoteFileItem(
                        id: normalized,
                        name: file.name,
                        path: normalized,
                        isDirectory: file.isDirectory,
                        size: Int64(clamping: file.size),
                        modifiedAt: file.lastWriteTime,
                        etag: nil
                    )
                }
                .sorted { lhs, rhs in
                    if lhs.isDirectory != rhs.isDirectory {
                        return lhs.isDirectory
                    }
                    return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
                }
        }
    }

    func downloadFile(
        share: String,
        subpath: String,
        expectedSize: Int64?,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        try await withLoggedInClient(share: share) { client in
            let fm = FileManager.default
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let tempURL = destination.deletingLastPathComponent()
                .appendingPathComponent(".smb-tmp-\(UUID().uuidString)")
            defer { try? fm.removeItem(at: tempURL) }

            let smbPath = Self.smbPath(from: subpath)
            let totalHint = (expectedSize ?? 0) > 0 ? expectedSize : nil
            var lastReportAt: CFAbsoluteTime = 0
            try await client.download(path: smbPath, localPath: tempURL, overwrite: true) { fraction in
                let now = CFAbsoluteTimeGetCurrent()
                let safeFraction = fraction.isFinite ? min(max(fraction, 0), 1) : 0
                guard safeFraction >= 1 || now - lastReportAt >= 0.1 else { return }
                lastReportAt = now
                if let totalHint {
                    progress(Int64((Double(totalHint) * safeFraction).rounded()), totalHint)
                }
            }
            try Task.checkCancellation()
            if fm.fileExists(atPath: destination.path) {
                try fm.removeItem(at: destination)
            }
            try fm.moveItem(at: tempURL, to: destination)
            let finalSize = ((try? fm.attributesOfItem(atPath: destination.path)[.size]) as? NSNumber)?.int64Value ?? 0
            progress(finalSize, totalHint ?? (finalSize > 0 ? finalSize : nil))
        }
    }

    private static func smbPath(from subpath: String) -> String {
        let trimmed = subpath.trimmingCharacters(in: CharacterSet(charactersIn: "/\\ "))
        guard !trimmed.isEmpty else { return "" }
        return trimmed.replacingOccurrences(of: "/", with: "\\")
    }

    private static func mapError(_ error: Error, context: String) -> SMBError {
        if let smb = error as? SMBError { return smb }
        if error is CancellationError { return .cancelled }
        let desc = String(describing: error)
        let lower = desc.lowercased()
        if lower.contains("logon") || lower.contains("password") || lower.contains("auth") || lower.contains("0xc000006d") {
            return .authenticationFailed(error.localizedDescription)
        }
        if lower.contains("accessdenied") || lower.contains("access_denied") || lower.contains("0xc0000022") {
            return .accessDenied(context)
        }
        if lower.contains("objectnamenotfound") || lower.contains("objectpathnotfound") || lower.contains("notfound") || lower.contains("0xc0000034") || lower.contains("0xc000003a") {
            return .notFound(context)
        }
        if lower.contains("cancel") {
            return .cancelled
        }
        return .network(error.localizedDescription)
    }
}

/// 生产环境 SMB2/3 传输实现（基于纯 Swift `SMBClient 0.3.1`）。
public struct LiveSMBTransport: SMBTransport {
    private let session: SMBSessionActor

    public init(server: SMBServer, password: String) {
        self.session = SMBSessionActor(server: server, password: password)
    }

    public func listShares() async throws -> [String] {
        try await session.listShares()
    }

    public func listDirectory(share: String, subpath: String) async throws -> [RemoteFileItem] {
        try await session.listDirectory(share: share, subpath: subpath)
    }

    public func downloadFile(
        share: String,
        subpath: String,
        expectedSize: Int64?,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        try await session.downloadFile(
            share: share,
            subpath: subpath,
            expectedSize: expectedSize,
            to: destination,
            progress: progress
        )
    }
}

/// SMB 局域网共享的统一 `RemoteBookSource` 适配器。
public struct SMBRemoteBookSource: RemoteBookSource {
    public let server: SMBServer
    private let transport: any SMBTransport

    public init(server: SMBServer, transport: any SMBTransport) {
        self.server = server.trimmed
        self.transport = transport
    }

    public var sourceID: String { "smb.\(server.id.uuidString)" }
    public var displayName: String { server.displayName }
    public var rootPath: String { server.resolvedStartPath }

    public func listItems(at path: String, cursor: String?) async throws -> RemoteFilePage {
        let target = path.isEmpty ? rootPath : path
        let parts = SMBServer.splitVirtualPath(target, defaultShare: server.shareName)
        guard let share = parts.share else {
            let shares = try await transport.listShares()
            let items = shares.map { name in
                RemoteFileItem(
                    id: "/\(name)",
                    name: name,
                    path: "/\(name)",
                    isDirectory: true,
                    size: 0,
                    modifiedAt: nil,
                    etag: nil
                )
            }
            return RemoteFilePage(items: items, nextCursor: nil)
        }
        let items = try await transport.listDirectory(share: share, subpath: parts.subpath)
        return RemoteFilePage(items: items, nextCursor: nil)
    }

    public func download(
        item: RemoteFileItem,
        to destination: URL,
        progress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws {
        let parts = SMBServer.splitVirtualPath(item.path, defaultShare: server.shareName)
        guard let share = parts.share, !parts.subpath.isEmpty else {
            throw SMBError.shareRequired
        }
        let expected: Int64? = item.size > 0 ? item.size : nil
        try await transport.downloadFile(
            share: share,
            subpath: parts.subpath,
            expectedSize: expected,
            to: destination,
            progress: progress
        )
    }
}
