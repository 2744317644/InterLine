import Foundation
import PDFKit
import SwiftData
import UIKit

enum ComicImportError: LocalizedError {
    case unsupportedFormat
    case invalidPDF

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "只支持导入 .epub、.pdf、.mobi 文件。"
        case .invalidPDF: return "无法解析该 PDF 文件。"
        }
    }
}

/// 漫画导入管线（与书架导入互不相通）：
/// 安全作用域访问 → SHA-256 去重 → 按扩展名拷贝原文件 → 解析元数据 / 抽帧到缓存目录 → SwiftData 入库。
@MainActor
struct ComicImporter {
    private let context: ModelContext
    private let commit: (ModelContext) throws -> Void

    init(context: ModelContext, commit: @escaping (ModelContext) throws -> Void = { try $0.save() }) {
        self.context = ModelContext(context.container)
        self.context.autosaveEnabled = false
        self.commit = commit
    }

    func importComic(from sourceURL: URL) async throws -> BookImportOutcome {
        let ext = sourceURL.pathExtension.lowercased()
        guard ["epub", "pdf", "mobi"].contains(ext) else {
            throw ComicImportError.unsupportedFormat
        }

        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        let files = LibraryFiles()
        defer { files.rollback() }
        let hash = try await BookStorage.sha256(of: sourceURL)

        // 秒传：漫画区已存在相同哈希直接复用（不影响书架）。
        let descriptor = FetchDescriptor<Book>(
            predicate: #Predicate { $0.fileHash == hash && $0.contentKind == "comic" }
        )
        let existing = try context.fetch(descriptor).first
        let format = existing?.fileFormat ?? ext
        let changed = try await files.installBook(sourceURL, hash: hash, format: format)
        if let existing {
            files.commit()
            return changed ? .repaired(existing) : .alreadyInLibrary(existing)
        }
        let destination = BookStorage.fileURL(forHash: hash, fileFormat: format)
        let fallbackTitle = sourceURL.deletingPathExtension().lastPathComponent
        var title = fallbackTitle
        var author = ""
        var coverData: Data?
        let pageCount: Int
        if ext == "pdf" {
            guard let source = PDFComicPageSource(fileURL: destination), source.pageCount > 0 else {
                throw ComicImportError.invalidPDF
            }
            pageCount = source.pageCount
            let image = await source.image(at: 0, targetSize: CGSize(width: 600, height: 900))
            coverData = await Self.encode(image)
        } else {
            let result = try await ComicCache.rebuild(file: destination, hash: hash, files: files)
            pageCount = result.count
            title = result.title ?? fallbackTitle
            author = result.author ?? ""
            coverData = result.cover
        }
        let hasCover = files.addCover(coverData, hash: hash)
        let book = Book(
            fileHash: hash,
            title: title,
            author: author,
            language: nil,
            writingDirection: "ltr",
            layoutType: "fixed",
            hasCover: hasCover,
            fileFormat: ext,
            contentKind: "comic",
            currentPageIndex: 0,
            pageCount: pageCount
        )
        context.insert(book)
        do { try commit(context) } catch { context.rollback(); throw error }
        files.commit()
        return .imported(book)
    }

    private nonisolated static func encode(_ image: UIImage?) async -> Data? {
        image?.jpegData(compressionQuality: 0.85)
    }
}
