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
    case repaired(Book)
    case alreadyInLibrary(Book)
}

/// 本地导入管线：
/// 安全作用域访问 → SHA-256 去重 → 拷贝进沙盒 → Readium 解析 → 封面提取 → SwiftData 入库。
@MainActor
struct BookImporter {
    private let context: ModelContext
    private let commit: (ModelContext) throws -> Void

    init(context: ModelContext, commit: @escaping (ModelContext) throws -> Void = { try $0.save() }) {
        self.context = ModelContext(context.container)
        self.context.autosaveEnabled = false
        self.commit = commit
    }

    func importBook(from sourceURL: URL) async throws -> BookImportOutcome {
        guard sourceURL.pathExtension.lowercased() == "epub" else {
            throw BookImportError.notEPUBExtension
        }

        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        let files = LibraryFiles()
        defer { files.rollback() }
        let hash = try await BookStorage.sha256(of: sourceURL)

        // 秒传：书架内已存在相同哈希的书直接复用（漫画区独立，不互通）。
        let descriptor = FetchDescriptor<Book>(
            predicate: #Predicate { $0.fileHash == hash && $0.contentKind == "book" }
        )
        let existing = try context.fetch(descriptor).first
        let format = existing?.fileFormat ?? "epub"
        let changed = try await files.installBook(sourceURL, hash: hash, format: format)
        if let existing {
            files.commit()
            return changed ? .repaired(existing) : .alreadyInLibrary(existing)
        }
        let destination = BookStorage.fileURL(forHash: hash, fileFormat: format)
        let publication = try await ReadiumService.shared.open(fileURL: destination)
        let metadata = publication.metadata

        let title = metadata.title ?? sourceURL.deletingPathExtension().lastPathComponent
        let author = metadata.authors.map(\.name).joined(separator: ", ")
        let language = metadata.languages.first
        let writingDirection: String = (metadata.readingProgression == .rtl) ? "rtl" : "ltr"
        let layoutType = (metadata.layout == .fixed) ? "fixed" : "reflowable"
        let series = Self.nonEmpty(metadata.belongsToSeries.map(\.name).joined(separator: ", "))
        let seriesIndex: String? = metadata.belongsToSeries.first?.position.map { pos in
            pos.truncatingRemainder(dividingBy: 1) == 0 ? String(Int(pos)) : String(pos)
        }
        let publisher = Self.nonEmpty(metadata.publishers.map(\.name).joined(separator: ", "))
        let publishDate = metadata.published.map { date -> String in
            let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
            guard let year = parts.year, let month = parts.month, let day = parts.day else { return "" }
            return String(format: "%04d-%02d-%02d", year, month, day)
        }
        let identifier = metadata.identifier ?? ""
        let isbn = identifier.lowercased().contains("isbn")
            ? Self.nonEmpty(identifier.replacingOccurrences(of: "urn:isbn:", with: "", options: .caseInsensitive))
            : nil
        let subjects = BookMetadataDraft.normalizedSubjects(metadata.subjects.map(\.name).joined(separator: ", "))
        let summary = Self.nonEmpty(metadata.description)

        // 封面提取：缩到 600x900 内存放为 JPEG。
        var hasCover = false
        if let cover = try? await publication.coverFitting(maxSize: CGSize(width: 600, height: 900)).get(),
           let data = cover.jpegData(compressionQuality: 0.85)
        {
            hasCover = files.addCover(data, hash: hash)
        }

        // 导入时统计正文字数，供详情页展示；解析失败不影响导入。
        let wordCount = await Task.detached { EPUBWordCounter.count(fileURL: destination) }.value
        let book = Book(
            fileHash: hash,
            title: title,
            author: author,
            language: language,
            writingDirection: writingDirection,
            layoutType: layoutType,
            hasCover: hasCover,
            fileFormat: "epub",
            contentKind: "book",
            series: series,
            seriesIndex: seriesIndex,
            publisher: publisher,
            publishDate: Self.nonEmpty(publishDate),
            isbn: isbn,
            subjects: subjects,
            summary: summary,
            wordCount: wordCount
        )
        context.insert(book)
        do { try commit(context) } catch { context.rollback(); throw error }
        files.commit()
        return .imported(book)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

}
