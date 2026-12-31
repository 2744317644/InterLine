import CryptoKit
import Foundation
import UIKit

/// 沙盒内文件布局：
/// Application Support/Books/<sha256>.<ext>（epub / pdf / mobi）
/// Application Support/Covers/<sha256>.jpg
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
        let ext = fileFormat.lowercased().isEmpty ? "epub" : fileFormat.lowercased()
        return booksDirectory.appendingPathComponent("\(hash).\(ext)")
    }

    public static func comicPagesDirectory(forHash hash: String) -> URL {
        comicPagesRoot.appendingPathComponent(hash, isDirectory: true)
    }


    public static func coverURL(forHash hash: String) -> URL {
        coversDirectory.appendingPathComponent("\(hash).jpg")
    }


    public static func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: booksDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: coversDirectory, withIntermediateDirectories: true)
    }

    /// 协调读取文件提供器（包括 iCloud），只在本应用新建的临时目录中操作。
    public static func stageImport(_ source: URL) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            let fm = FileManager.default
            let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let local = folder.appendingPathComponent(source.lastPathComponent)
            var coordinationError: NSError?
            var copyError: Error?
            NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
                do { try fm.copyItem(at: url, to: local) }
                catch { copyError = error }
            }
            if let error = copyError ?? coordinationError {
                try? fm.removeItem(at: folder)
                throw error
            }
            return local
        }.value
    }

    /// 批量导入时在主线程之外逐个读取文件，SwiftData 操作仍由导入器在主线程处理。
    public static func sha256(of url: URL) async throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
