import CryptoKit
import Foundation
import UIKit

/// 沙盒内文件布局：
/// Application Support/Books/<sha256>.epub
/// Application Support/Covers/<sha256>.jpg
enum BookStorage {
    private static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    static var booksDirectory: URL {
        applicationSupport.appendingPathComponent("Books", isDirectory: true)
    }

    static var coversDirectory: URL {
        applicationSupport.appendingPathComponent("Covers", isDirectory: true)
    }

    static func fileURL(forHash hash: String) -> URL {
        booksDirectory.appendingPathComponent("\(hash).epub")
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

    static func deleteFiles(forHash hash: String) {
        let fm = FileManager.default
        try? fm.removeItem(at: fileURL(forHash: hash))
        try? fm.removeItem(at: coverURL(forHash: hash))
    }

    /// 流式计算 SHA-256，避免大文件一次性读入内存。
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}