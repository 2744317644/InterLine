import Foundation
import ImageIO
import UIKit
import InterLineCore
import CurlEngine

/// 漫画缓存目录校验失败的具体原因。
enum ComicCacheError: ImportDiagnosticError {
    case manifestInvalid(hash: String, reason: String)
    case emptyPageDirectory(hash: String)

    var errorDescription: String? {
        switch self {
        case .manifestInvalid:
            return "漫画缓存校验失败，页面清单不可用。"
        case .emptyPageDirectory:
            return "漫画缓存目录中没有可用的页面图片。"
        }
    }

    var diagnosticDetail: String {
        switch self {
        case .manifestInvalid(let hash, let reason):
            return "文件哈希 \(hash)：\(reason)。"
        case .emptyPageDirectory(let hash):
            return "文件哈希 \(hash)：缓存目录里没有可解码的页面图片。"
        }
    }
}

enum ComicCache {
    private struct Manifest: Codable {
        let version: Int
        let hash: String
        let pages: [String]
        let sizes: [Int]
    }

    struct Details {
        let count: Int
        let title: String?
        let author: String?
        let publisher: String?
        let summary: String?
        let isbn: String?
        let publishDate: String?
        let language: String?
        let cover: Data?
    }

    private static let version = 2

    static func valid(_ dir: URL, hash: String, count: Int) -> Bool {
        invalidReason(dir, hash: hash, count: count) == nil
    }

    /// 缓存目录不可用时返回具体原因，导入失败明细据此说明问题。
    static func invalidReason(_ dir: URL, hash: String, count: Int) -> String? {
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("pages.json")) else {
            return "缺少 pages.json 清单"
        }
        guard let manifest = try? JSONDecoder().decode(Manifest.self, from: data) else {
            return "pages.json 无法解析"
        }
        guard manifest.version == version else {
            return "清单版本 \(manifest.version) 与当前版本 \(version) 不一致"
        }
        guard manifest.hash == hash else {
            return "清单记录的文件哈希与当前文件不一致"
        }
        guard !manifest.pages.isEmpty else { return "清单中没有任何页面" }
        guard count == 0 || manifest.pages.count == count else {
            return "清单页面数 \(manifest.pages.count) 与预期的 \(count) 不一致"
        }
        guard manifest.pages.count == manifest.sizes.count else {
            return "清单页面数与尺寸记录数不一致"
        }
        guard let files = try? fm.contentsOfDirectory(atPath: dir.path) else {
            return "缓存目录无法读取"
        }
        guard Set(files) == Set(manifest.pages + ["pages.json"]) else {
            return "缓存目录内容与清单不一致"
        }
        for (name, size) in zip(manifest.pages, manifest.sizes) {
            let values = try? dir.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey])
            guard size > 0, values?.fileSize == size else {
                return "页面 \(name) 的大小与清单不一致"
            }
        }
        return nil
    }

    static func rebuild(file: URL, hash: String, files: LibraryFiles) async throws -> Details {
        let fm = FileManager.default
        let target = BookStorage.comicPagesDirectory(forHash: hash)
        let temp = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let pages: [URL]
        let title: String?
        let author: String?
        let publisher: String?
        let summary: String?
        let isbn: String?
        let publishDate: String?
        let language: String?
        let cover: Data?
        if file.pathExtension.lowercased() == "mobi" {
            let result = try MOBIImageExtractor.extract(from: file, cacheDirectory: temp)
            pages = result.imageURLs
            title = result.title
            author = result.author
            publisher = result.publisher
            summary = result.summary
            isbn = result.isbn
            publishDate = result.publishDate
            language = result.language
            cover = result.coverData
        } else {
            let result = try EPUBImageExtractor.extractImages(from: file, cacheDirectory: temp)
            pages = result.pages
            title = nil
            author = nil
            publisher = nil
            summary = nil
            isbn = nil
            publishDate = nil
            language = nil
            cover = result.cover
        }
        let manifest = Manifest(version: version, hash: hash, pages: pages.map(\.lastPathComponent),
                                sizes: try pages.map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 })
        try JSONEncoder().encode(manifest).write(to: temp.appendingPathComponent("pages.json"), options: .atomic)
        if let reason = invalidReason(temp, hash: hash, count: pages.count) {
            throw ComicCacheError.manifestInvalid(hash: hash, reason: reason)
        }
        let thumbnail = cover.flatMap { CoverImages.thumbnail(data: $0) }
            ?? pages.first.flatMap { CoverImages.thumbnail(url: $0, pixels: 900) }
        try Task.checkCancellation()
        try files.install(temp, at: target)
        return Details(count: pages.count, title: title, author: author,
                       publisher: publisher, summary: summary, isbn: isbn,
                       publishDate: publishDate, language: language,
                       cover: thumbnail?.jpegData(compressionQuality: 0.85))
    }

    static func open(file: URL, hash: String, count: Int) async throws -> ImageDirectoryComicPageSource {
        try await MainActor.run { try LibraryChanges.begin() }
        do {
            let target = BookStorage.comicPagesDirectory(forHash: hash)
            if !valid(target, hash: hash, count: count) {
                let files = LibraryFiles()
                defer { files.rollback() }
                _ = try await rebuild(file: file, hash: hash, files: files)
                files.commit()
            }
            let source = ImageDirectoryComicPageSource(directory: target)
            guard source.pageCount > 0 else { throw ComicCacheError.emptyPageDirectory(hash: hash) }
            await MainActor.run { LibraryChanges.end() }
            return source
        } catch {
            await MainActor.run { LibraryChanges.end() }
            throw error
        }
    }
}
