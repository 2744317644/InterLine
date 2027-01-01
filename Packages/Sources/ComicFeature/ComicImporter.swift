import Foundation
import PDFKit
import SwiftData
import UIKit
import InterLineCore

public enum ComicImportError: LocalizedError {
    case unsupportedFormat
    case invalidPDF

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "只支持导入 .epub、.pdf、.mobi 文件。"
        case .invalidPDF: return "无法解析该 PDF 文件。"
        }
    }
}

/// 漫画导入管线（与书架导入互不相通）：
/// 安全作用域访问 → SHA-256 去重 → 按扩展名拷贝原文件 → 解析元数据 / 抽帧到缓存目录 → SwiftData 入库。
@MainActor
public struct ComicImporter {
    private let context: ModelContext
    private let commit: (ModelContext) throws -> Void

    public init(context: ModelContext, commit: @escaping (ModelContext) throws -> Void = { try $0.save() }) {
        self.context = ModelContext(context.container)
        self.context.autosaveEnabled = false
        self.commit = commit
    }

    public func importComic(from sourceURL: URL) async throws -> BookImportOutcome {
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
        var publisher: String?
        var summary: String?
        var isbn: String?
        var publishDate: String?
        var language: String?
        var coverData: Data?
        let pageCount: Int
        if ext == "pdf" {
            guard let source = await Self.openPDF(at: destination), source.pageCount > 0 else {
                throw ComicImportError.invalidPDF
            }
            pageCount = source.pageCount
            if let attributes = source.documentAttributes {
                if let value = Self.nonEmpty(attributes[PDFDocumentAttribute.titleAttribute] as? String) {
                    title = value
                }
                if let value = Self.nonEmpty(attributes[PDFDocumentAttribute.authorAttribute] as? String) {
                    author = value
                }
                summary = Self.nonEmpty(attributes[PDFDocumentAttribute.subjectAttribute] as? String)
                if let date = attributes[PDFDocumentAttribute.creationDateAttribute] as? Date {
                    publishDate = Self.dateText(date)
                } else if let text = Self.nonEmpty(attributes[PDFDocumentAttribute.creationDateAttribute] as? String) {
                    publishDate = String(text.prefix(10))
                }
            }
            let image = await source.image(at: 0, targetSize: CGSize(width: 600, height: 900))
            coverData = await Self.encode(image)
        } else {
            let result = try await ComicCache.rebuild(file: destination, hash: hash, files: files)
            pageCount = result.count
            title = result.title ?? fallbackTitle
            author = result.author ?? ""
            publisher = result.publisher
            summary = result.summary
            isbn = result.isbn
            publishDate = result.publishDate
            language = result.language
            coverData = result.cover
        }
        let bookID = UUID()
        let hasCover = files.addCover(coverData, hash: hash, bookID: bookID)
        let book = Book(
            id: bookID,
            fileHash: hash,
            title: title,
            author: author,
            language: language,
            writingDirection: "ltr",
            layoutType: "fixed",
            hasCover: hasCover,
            fileFormat: ext,
            contentKind: "comic",
            currentPageIndex: 0,
            pageCount: pageCount,
            series: nil,
            publisher: publisher,
            publishDate: publishDate,
            isbn: isbn,
            summary: summary
        )
        context.insert(book)
        do { try commit(context) } catch { context.rollback(); throw error }
        files.commit()
        return .imported(book)
    }

    private nonisolated static func openPDF(at url: URL) async -> PDFComicPageSource? {
        PDFComicPageSource(fileURL: url)
    }

    private nonisolated static func encode(_ image: UIImage?) async -> Data? {
        image?.jpegData(compressionQuality: 0.85)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func dateText(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return "" }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }
}
