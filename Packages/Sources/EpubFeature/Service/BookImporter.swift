import Foundation
import ReadiumShared
import SwiftData
import UIKit
import InterLineCore

public enum BookImportError: LocalizedError {
    case notEPUBExtension

    public var errorDescription: String? {
        switch self {
        case .notEPUBExtension: return "只支持导入 .epub 文件。"
        }
    }
}

/// 本地导入管线：
/// 安全作用域访问 → SHA-256 去重 → 拷贝进沙盒 → Readium 解析 → 封面提取 → SwiftData 入库。
@MainActor
public struct BookImporter {
    private let context: ModelContext
    private let commit: (ModelContext) throws -> Void

    public init(context: ModelContext, commit: @escaping (ModelContext) throws -> Void = { try $0.save() }) {
        // 复用调用方传入的 context（含其中尚未保存的变更），不再私自新建 context。
        self.context = context
        self.commit = commit
    }

    public func importBook(from sourceURL: URL) async throws -> BookImportOutcome {
        guard sourceURL.pathExtension.lowercased() == "epub" else {
            throw BookImportError.notEPUBExtension
        }
        try Task.checkCancellation()

        // 哈希/解析/封面/字数都在全局写锁之外执行；仅在安装文件与提交数据库时短暂持锁。
        // 先复制到应用临时目录，不移动调用方原文件，解析期间也不受书库删除影响。
        let hash = try await BookStorage.sha256(of: sourceURL)
        try Task.checkCancellation()
        let stagedURL = try await BookStorage.stageImport(sourceURL)
        defer { try? FileManager.default.removeItem(at: stagedURL.deletingLastPathComponent()) }
        try Task.checkCancellation()
        let files = LibraryFiles()
        defer { files.rollback() }

        // 秒传：书架内已存在相同哈希的书直接复用（漫画区独立，不互通）。
        let descriptor = FetchDescriptor<Book>(
            predicate: #Predicate { $0.fileHash == hash && $0.contentKind == "book" }
        )
        if let existing = try context.fetch(descriptor).first {
            let format = existing.fileFormat.isEmpty ? "epub" : existing.fileFormat
            try LibraryChanges.begin()
            defer { LibraryChanges.end() }
            let changed = try await files.installBook(stagedURL, hash: hash, format: format)
            try Task.checkCancellation()
            files.commit()
            return changed ? .repaired(existing) : .alreadyInLibrary(existing)
        }

        try Task.checkCancellation()
        let publication = try await ReadiumService.shared.open(fileURL: stagedURL)
        try Task.checkCancellation()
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
        let bookID = UUID()
        var hasCover = false
        if let cover = try? await publication.coverFitting(maxSize: CGSize(width: 600, height: 900)).get(),
           let data = cover.jpegData(compressionQuality: 0.85)
        {
            try Task.checkCancellation()
            hasCover = files.addCover(data, hash: hash, bookID: bookID)
        }

        // 导入时统计正文字数，供详情页展示；解析失败不影响导入。
        try Task.checkCancellation()
        let wordCountTask = Task.detached(priority: .utility) {
            EPUBWordCounter.count(fileURL: stagedURL)
        }
        let wordCount = await withTaskCancellationHandler {
            await wordCountTask.value
        } onCancel: {
            wordCountTask.cancel()
        }
        try Task.checkCancellation()
        let book = Book(
            id: bookID,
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
        // 提交临界区：安装书库文件 + 入库。
        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        if let existing = try context.fetch(descriptor).first {
            files.commit()
            return .alreadyInLibrary(existing)
        }
        _ = try await files.installBook(stagedURL, hash: hash, format: "epub")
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
