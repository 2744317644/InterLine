import Foundation
import ImageIO
import UIKit
import InterLineCore

/// 漫画缓存目录校验失败的具体原因。
public enum ComicCacheError: ImportDiagnosticError {
    case manifestInvalid(hash: String, reason: String)
    case emptyPageDirectory(hash: String)

    public var errorDescription: String? {
        switch self {
        case .manifestInvalid:
            return "漫画缓存校验失败，页面清单不可用。"
        case .emptyPageDirectory:
            return "漫画缓存目录中没有可用的页面图片。"
        }
    }

    public var diagnosticDetail: String {
        switch self {
        case .manifestInvalid(let hash, let reason):
            return "文件哈希 \(hash)：\(reason)。"
        case .emptyPageDirectory(let hash):
            return "文件哈希 \(hash)：缓存目录里没有可解码的页面图片。"
        }
    }
}

public enum ComicCache {
    private struct Manifest: Codable {
        let version: Int
        let hash: String
        let pages: [String]
        let sizes: [Int]
    }

    public struct Details {
        public let count: Int
        public let title: String?
        public let author: String?
        public let publisher: String?
        public let summary: String?
        public let isbn: String?
        public let publishDate: String?
        public let language: String?
        public let cover: Data?

    public init(
        count: Int,
        title: String? = nil,
        author: String? = nil,
        publisher: String? = nil,
        summary: String? = nil,
        isbn: String? = nil,
        publishDate: String? = nil,
        language: String? = nil,
        cover: Data? = nil
    ) {
        self.count = count
        self.title = title
        self.author = author
        self.publisher = publisher
        self.summary = summary
        self.isbn = isbn
        self.publishDate = publishDate
        self.language = language
        self.cover = cover
    }
    }

    private static let version = 2

    public static func valid(_ dir: URL, hash: String, count: Int) -> Bool {
        invalidReason(dir, hash: hash, count: count) == nil
    }

    /// 缓存目录不可用时返回具体原因，导入失败明细据此说明问题。
    public static func invalidReason(_ dir: URL, hash: String, count: Int) -> String? {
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
            let url = dir.appendingPathComponent(name)
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            guard size > 0, values?.fileSize == size else {
                return "页面 \(name) 的大小与清单不一致"
            }
            guard isDecodablePage(at: url) else {
                return "页面 \(name) 无法解码或超出像素上限"
            }
        }
        return nil
    }

    /// 校验缓存页面是否可被 ImageIO 完整识别：文件完整、有尺寸、像素面积受限。
    /// 只做头部/状态扫描，不做整页解码，避免每次打开漫画都付出全量解码成本。
    private static func isDecodablePage(at url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetCount(source) > 0,
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width.isFinite, height.isFinite, width > 0, height > 0,
              width * height <= 64_000_000 else { return false }
        return true
    }

    public static func rebuild(file: URL, hash: String, files: LibraryFiles) async throws -> Details {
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

    /// 以缓存目录的修改时间作为 LRU 最近访问时间（CR-345）。
    public static func markAccessed(hash: String) {
        let dir = BookStorage.comicPagesDirectory(forHash: hash)
        guard FileManager.default.fileExists(atPath: dir.path) else { return }
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: dir.path)
    }

    /// 启动/清理时的缓存回收：删除非 hash 命名的暂存/`.old-` 目录、库中不再引用的孤儿缓存目录，
    /// 并按最近访问时间把总量压到 `maxBytes` 以内。正在被阅读的目录由调用方并入 `validHashes` 保护。
    public static func cleanupOrphans(
        validHashes: Set<String>,
        maxBytes: Int64 = 2 * 1024 * 1024 * 1024
    ) {
        let root = BookStorage.comicPagesRoot
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
        var candidates: [(url: URL, bytes: Int64, accessed: Date)] = []
        for name in names {
            let url = root.appendingPathComponent(name)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else { continue }
            let isHashName = name.count == 64 && name.allSatisfy(\.isHexDigit)
            if !isHashName || !validHashes.contains(name) {
                try? fm.removeItem(at: url)
                continue
            }
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .contentModificationDateKey])
            let bytes = Int64(values?.totalFileAllocatedSize ?? 0)
            let accessed = values?.contentModificationDate ?? .distantPast
            candidates.append((url, bytes, accessed))
        }
        var total = candidates.reduce(Int64(0)) { $0 + $1.bytes }
        guard total > maxBytes else { return }
        candidates.sort { $0.accessed < $1.accessed }
        for candidate in candidates where total > maxBytes {
            try? fm.removeItem(at: candidate.url)
            total -= candidate.bytes
        }
    }

    public static func open(file: URL, hash: String, count: Int) async throws -> ImageDirectoryComicPageSource {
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
            markAccessed(hash: hash)
            await MainActor.run { LibraryChanges.end() }
            return source
        } catch {
            await MainActor.run { LibraryChanges.end() }
            throw error
        }
    }
}
