import Foundation
import ReadiumShared
import SwiftData
import UIKit

enum BookImportError: LocalizedError {
    case notEPUBExtension

    var errorDescription: String? {
        switch self {
        case .notEPUBExtension: return "只支持导入 .epub 文件。"
        }
    }
}

enum BookImportOutcome {
    case imported(Book)
    case alreadyInLibrary(Book)
}

/// 本地导入管线：
/// 安全作用域访问 → SHA-256 去重 → 拷贝进沙盒 → Readium 解析 → 封面提取 → SwiftData 入库。
@MainActor
struct BookImporter {
    let context: ModelContext

    func importBook(from sourceURL: URL) async throws -> BookImportOutcome {
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { sourceURL.stopAccessingSecurityScopedResource() }
        }

        guard sourceURL.pathExtension.lowercased() == "epub" else {
            throw BookImportError.notEPUBExtension
        }

        let hash = try await BookStorage.sha256(of: sourceURL)

        // 秒传：书架内已存在相同哈希的书直接复用（漫画区独立，不互通）。
        let descriptor = FetchDescriptor<Book>(
            predicate: #Predicate { $0.fileHash == hash && $0.contentKind == "book" }
        )
        if let existing = try context.fetch(descriptor).first {
            cleanupTemporaryCopy(at: sourceURL)
            return .alreadyInLibrary(existing)
        }

        let destination = BookStorage.fileURL(forHash: hash, fileFormat: "epub")
        let didCopy = try await BookStorage.copyIfNeeded(from: sourceURL, to: destination)
        // 安全拷贝完成后清理临时副本。
        cleanupTemporaryCopy(at: sourceURL)

        let publication: Publication
        do {
            publication = try await ReadiumService.shared.open(fileURL: destination)
        } catch {
            if didCopy { try? FileManager.default.removeItem(at: destination) }
            throw error
        }
        let metadata = publication.metadata

        let title = metadata.title ?? sourceURL.deletingPathExtension().lastPathComponent
        let author = metadata.authors.map(\.name).joined(separator: ", ")
        let language = metadata.languages.first
        let writingDirection: String = (metadata.readingProgression == .rtl) ? "rtl" : "ltr"
        let layoutType = (metadata.layout == .fixed) ? "fixed" : "reflowable"

        // 封面提取：缩到 600x900 内存放为 JPEG。
        var hasCover = false
        if let cover = try? await publication.coverFitting(maxSize: CGSize(width: 600, height: 900)).get(),
           let data = cover.jpegData(compressionQuality: 0.85)
        {
            try? data.write(to: BookStorage.coverURL(forHash: hash))
            hasCover = true
        }

        let book = Book(
            fileHash: hash,
            title: title,
            author: author,
            language: language,
            writingDirection: writingDirection,
            layoutType: layoutType,
            hasCover: hasCover,
            fileFormat: "epub",
            contentKind: "book"
        )
        context.insert(book)
        try context.save()
        return .imported(book)
    }

    /// 导入完成后清理 App 自己产生的临时副本：
    /// 「用其他应用打开」的 Documents/Inbox 文件，以及文档选择器 asCopy 的 tmp 拷贝。
    private func cleanupTemporaryCopy(at url: URL) {
        let path = url.standardizedFileURL.path
        let tmpPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
        guard path.contains("/Documents/Inbox/") || path.hasPrefix(tmpPath) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
