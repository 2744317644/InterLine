import CryptoKit
import Foundation
import UIKit

/// 沙盒内文件布局：
/// Application Support/Books/<sha256>.<ext>（epub / pdf / mobi）
/// Application Support/Covers/<bookID>.jpg（旧版为 <sha256>.jpg，读取时兼容回退）
/// Caches/ComicPages/<sha256>/（漫画图片缓存目录）
public enum BookStorage {
    @TaskLocal public static var testRoot: URL? = nil
    private static var applicationSupport: URL {
        testRoot ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private static var cachesDirectory: URL {
        testRoot ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    public static var booksDirectory: URL {
        applicationSupport.appendingPathComponent("Books", isDirectory: true)
    }

    public static var coversDirectory: URL {
        applicationSupport.appendingPathComponent("Covers", isDirectory: true)
    }

    public static var comicPagesRoot: URL {
        cachesDirectory.appendingPathComponent("ComicPages", isDirectory: true)
    }

    /// 原文件按格式扩展名存储；默认 epub 兼容旧数据。
    public static func fileURL(forHash hash: String, fileFormat: String = "epub") -> URL {
        let rawExt = fileFormat.lowercased()
        let ext = safeComponent(rawExt.isEmpty ? "epub" : rawExt, fallback: "epub")
        let name = safeComponent(hash, fallback: "invalid")
        return booksDirectory.appendingPathComponent("\(name).\(ext)")
    }

    public static func comicPagesDirectory(forHash hash: String) -> URL {
        comicPagesRoot.appendingPathComponent(safeComponent(hash, fallback: "invalid"), isDirectory: true)
    }


    public static func coverURL(forHash hash: String) -> URL {
        coversDirectory.appendingPathComponent("\(safeComponent(hash, fallback: "invalid")).jpg")
    }

    /// 每本书独立封面文件：同一 hash 以书籍/漫画两种身份导入时不会互相覆盖。
    public static func coverURL(for bookID: UUID) -> URL {
        coversDirectory.appendingPathComponent("\(bookID.uuidString).jpg")
    }

    /// 读取封面时优先取按书 ID 存储的新路径；没有时回退到旧版按 hash 存储的路径。
    public static func existingCoverURL(forHash hash: String, bookID: UUID? = nil) -> URL? {
        let fm = FileManager.default
        if let bookID {
            let current = coverURL(for: bookID)
            if fm.fileExists(atPath: current.path) { return current }
        }
        let legacy = coverURL(forHash: hash)
        return fm.fileExists(atPath: legacy.path) ? legacy : nil
    }

    /// 把标识规范成单个安全路径组件，阻止旧数据或外部数据中的分隔符/`..` 逃逸出存储目录。
    private static func safeComponent(_ raw: String, fallback: String) -> String {
        var result = ""
        for scalar in raw.unicodeScalars {
            let value = scalar.value
            let allowed = (48...57).contains(value) || (65...90).contains(value) || (97...122).contains(value)
                || value == 45 || value == 46 || value == 95
            if allowed {
                result.unicodeScalars.append(scalar)
            } else {
                result.append("_")
            }
        }
        if result.isEmpty || result == "." || result == ".." { return fallback }
        return result
    }

    public static func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: booksDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: coversDirectory, withIntermediateDirectories: true)
    }

    /// 协调读取文件提供器（包括 iCloud），只在本应用新建的临时目录中操作。
    public static func stageImport(_ source: URL) async throws -> URL {
        let staged = beginStaging(source)
        return try await staged.resolve()
    }

    /// CR-401：在收到外部 URL（`.fileImporter` / `.onOpenURL`）的回调第一时刻同步取得安全作用域访问权，
    /// 并立即在后台开始复制到沙盒暂存目录；队列只接收暂存后的沙盒 URL。
    public static func beginStaging(_ source: URL) -> StagedImport {
        let scoped = source.startAccessingSecurityScopedResource()
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let local = folder.appendingPathComponent(source.lastPathComponent)
        let task = Task.detached(priority: .userInitiated) { () throws -> URL in
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            do {
                try Task.checkCancellation()
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                var coordinationError: NSError?
                var copyError: Error?
                NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
                    do { try copyCancellable(from: url, to: local) }
                    catch { copyError = error }
                }
                if let error = copyError ?? coordinationError { throw error }
                try Task.checkCancellation()
                return local
            } catch {
                try? fm.removeItem(at: folder)
                throw error
            }
        }
        return StagedImport(originalURL: source, task: task, cleanupFolder: folder)
    }

    /// 分块复制并检查取消，避免大文件导入取消后仍把文件拷完。
    private static func copyCancellable(from url: URL, to destination: URL) throws {
        let fm = FileManager.default
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        guard fm.createFile(atPath: destination.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let output = try FileHandle(forWritingTo: destination)
        defer { try? output.close() }
        while true {
            try Task.checkCancellation()
            guard let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
            try output.write(contentsOf: chunk)
        }
        try Task.checkCancellation()
    }

    /// 批量导入时在主线程之外逐个读取文件，SwiftData 操作仍由导入器在主线程处理。
    public static func sha256(of url: URL) async throws -> String {
        let task = Task.detached(priority: .userInitiated) { () throws -> String in
            try Task.checkCancellation()
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var hasher = SHA256()
            while true {
                try Task.checkCancellation()
                guard let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty else { break }
                hasher.update(data: chunk)
            }
            return hasher.finalize().map { String(format: "%02x", $0) }.joined()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }
}

/// CR-401：已同步取得安全作用域访问权、并已在后台开始复制到沙盒暂存目录的外部导入文件。
/// 队列消费方通过 `resolve()` 取得沙盒内的暂存 URL；调用方负责清理该 URL 所在临时目录。
public final class StagedImport: @unchecked Sendable {
    public let originalURL: URL
    private let task: Task<URL, Error>
    private let cleanupFolder: URL

    fileprivate init(originalURL: URL, task: Task<URL, Error>, cleanupFolder: URL) {
        self.originalURL = originalURL
        self.task = task
        self.cleanupFolder = cleanupFolder
    }

    public var displayName: String { originalURL.lastPathComponent }

    /// 等待后台复制完成并返回沙盒内暂存文件 URL。
    public func resolve() async throws -> URL {
        try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            cancel()
        }
    }

    /// 取消后台复制并清理临时目录（无论复制是否已经完成）。
    public func cancel() {
        task.cancel()
        let folder = cleanupFolder
        let task = self.task
        Task.detached(priority: .utility) {
            _ = await task.result
            try? FileManager.default.removeItem(at: folder)
        }
    }
}
