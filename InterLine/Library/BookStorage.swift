import CryptoKit
import Foundation
import UIKit

/// 沙盒内文件布局：
/// Application Support/Books/<sha256>.<ext>（epub / pdf / mobi）
/// Application Support/Covers/<sha256>.jpg
/// Caches/ComicPages/<sha256>/（漫画图片缓存目录）
enum BookStorage {
    private static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    private static var cachesDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    }

    static var booksDirectory: URL {
        applicationSupport.appendingPathComponent("Books", isDirectory: true)
    }

    static var coversDirectory: URL {
        applicationSupport.appendingPathComponent("Covers", isDirectory: true)
    }

    static var comicPagesRoot: URL {
        cachesDirectory.appendingPathComponent("ComicPages", isDirectory: true)
    }

    /// 原文件按格式扩展名存储；默认 epub 兼容旧数据。
    static func fileURL(forHash hash: String, fileFormat: String = "epub") -> URL {
        let ext = fileFormat.lowercased().isEmpty ? "epub" : fileFormat.lowercased()
        return booksDirectory.appendingPathComponent("\(hash).\(ext)")
    }

    static func comicPagesDirectory(forHash hash: String) -> URL {
        comicPagesRoot.appendingPathComponent(hash, isDirectory: true)
    }

    static func ensureComicPagesDirectory(forHash hash: String) throws -> URL {
        let dir = comicPagesDirectory(forHash: hash)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    static func coverURL(forHash hash: String) -> URL {
        coversDirectory.appendingPathComponent("\(hash).jpg")
    }

    static func coverImage(forHash hash: String) -> UIImage? {
        UIImage(contentsOfFile: coverURL(forHash: hash).path)
    }

    static func ensureDirectories() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: booksDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: coversDirectory, withIntermediateDirectories: true)
    }

    /// 删除某书籍关联的全部本地文件：所有扩展名的原文件、封面与漫画页缓存目录。
    static func deleteFiles(forHash hash: String) {
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: booksDirectory, includingPropertiesForKeys: nil) {
            for file in files where file.deletingPathExtension().lastPathComponent == hash {
                try? fm.removeItem(at: file)
            }
        }
        try? fm.removeItem(at: coverURL(forHash: hash))
        try? fm.removeItem(at: comicPagesDirectory(forHash: hash))
    }

    /// 协调读取文件提供器（包括 iCloud），只在本应用新建的临时目录中操作。
    static func stageImport(_ source: URL) async throws -> URL {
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
    static func sha256(of url: URL) async throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// 书库和漫画可共用同一份原文件，返回本次是否创建了新副本。
    static func moveStagedFileIfNeeded(from source: URL, to destination: URL) async throws -> Bool {
        try ensureDirectories()
        guard !FileManager.default.fileExists(atPath: destination.path) else { return false }
        try FileManager.default.moveItem(at: source, to: destination)
        return true
    }
}
