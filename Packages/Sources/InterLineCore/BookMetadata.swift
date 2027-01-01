import Foundation
import ImageIO
import SwiftData
import UIKit

/// 元数据面板提交的草稿；字段统一裁剪空白，空字符串会保存为 nil。
public struct BookMetadataDraft: Equatable {
    public var title: String = ""
    public var author: String = ""
    public var series: String = ""
    public var seriesIndex: String = ""
    public var publisher: String = ""
    public var publishDate: String = ""
    public var language: String = ""
    public var isbn: String = ""
    public var subjects: String = ""
    public var summary: String = ""
    public var coverData: Data?
    public var bangumiSubjectID: Int?

    public init(book: Book) {
        title = book.title
        author = book.author
        series = book.series ?? ""
        seriesIndex = book.seriesIndex ?? ""
        publisher = book.publisher ?? ""
        publishDate = book.publishDate ?? ""
        language = book.language ?? ""
        isbn = book.isbn ?? ""
        subjects = book.subjects ?? ""
        summary = book.summary ?? ""
        coverData = nil
        bangumiSubjectID = book.bangumiSubjectID
    }

    public init(title: String = "", author: String = "", series: String = "", seriesIndex: String = "",
         publisher: String = "", publishDate: String = "", language: String = "", isbn: String = "",
         subjects: String = "", summary: String = "", coverData: Data? = nil, bangumiSubjectID: Int? = nil) {
        self.title = title
        self.author = author
        self.series = series
        self.seriesIndex = seriesIndex
        self.publisher = publisher
        self.publishDate = publishDate
        self.language = language
        self.isbn = isbn
        self.subjects = subjects
        self.summary = summary
        self.coverData = coverData
        self.bangumiSubjectID = bangumiSubjectID
    }

    public var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    public var trimmedAuthor: String { author.trimmingCharacters(in: .whitespacesAndNewlines) }

    public func matches(_ book: Book) -> Bool {
        coverData == nil
            && trimmedTitle == book.title
            && trimmedAuthor == book.author
            && Self.clean(series) == book.series
            && Self.clean(seriesIndex) == book.seriesIndex
            && Self.clean(publisher) == book.publisher
            && Self.clean(publishDate) == book.publishDate
            && Self.clean(language) == book.language
            && Self.clean(isbn) == book.isbn
            && Self.normalizedSubjects(subjects) == book.subjects
            && Self.clean(summary) == book.summary
            && bangumiSubjectID == book.bangumiSubjectID
    }

    public static func clean(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 拆分逗号/顿号/斜杠/分号分隔的标签字符串，去重并保留顺序。
    public static func parseSubjects(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;；/\n")
        var seen: Set<String> = []
        var result: [String] = []
        for piece in raw.components(separatedBy: separators) {
            let trimmed = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }
        return result
    }

    public static func normalizedSubjects(_ raw: String) -> String? {
        let tags = parseSubjects(raw)
        return tags.isEmpty ? nil : tags.joined(separator: ", ")
    }
}

/// 书籍元数据（书名、作者、系列、系列卷号、出版信息、标签分类、简介与封面）的保存回写。
@MainActor
public enum BookMetadataChanges {
    public enum Failure: LocalizedError {
        case missing
        case emptyTitle

        public var errorDescription: String? {
            switch self {
            case .missing: return "书籍已不存在，请刷新后重试。"
            case .emptyTitle: return "书名不能为空。"
            }
        }
    }

    public static func save(
        bookID: UUID,
        draft: BookMetadataDraft,
        in container: ModelContainer,
        save: (ModelContext) throws -> Void = { try $0.save() },
        bangumiMatchConfirmed: Bool? = nil,
        bangumiMatchSource: String? = nil,
        clearBangumiAssociation: Bool = false
    ) throws {
        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        try performSave(
            bookID: bookID, draft: draft, in: container, save: save,
            bangumiMatchConfirmed: bangumiMatchConfirmed,
            bangumiMatchSource: bangumiMatchSource,
            clearBangumiAssociation: clearBangumiAssociation
        )
    }

    /// CR-402：遇锁时挂起等待而不是直接报忙。
    public static func waitAndSave(
        bookID: UUID,
        draft: BookMetadataDraft,
        in container: ModelContainer,
        save: (ModelContext) throws -> Void = { try $0.save() },
        bangumiMatchConfirmed: Bool? = nil,
        bangumiMatchSource: String? = nil,
        clearBangumiAssociation: Bool = false
    ) async throws {
        try await LibraryChanges.beginWaiting()
        defer { LibraryChanges.end() }
        try performSave(
            bookID: bookID, draft: draft, in: container, save: save,
            bangumiMatchConfirmed: bangumiMatchConfirmed,
            bangumiMatchSource: bangumiMatchSource,
            clearBangumiAssociation: clearBangumiAssociation
        )
    }

    private static func performSave(
        bookID: UUID,
        draft: BookMetadataDraft,
        in container: ModelContainer,
        save: (ModelContext) throws -> Void,
        bangumiMatchConfirmed: Bool?,
        bangumiMatchSource: String?,
        clearBangumiAssociation: Bool
    ) throws {
        let title = draft.trimmedTitle
        let author = draft.trimmedAuthor
        guard !title.isEmpty else { throw Failure.emptyTitle }

        let context = ModelContext(container)
        context.autosaveEnabled = false
        let id = bookID
        guard let book = try context.fetch(
            FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
        ).first else { throw Failure.missing }

        var coverChange: (url: URL, previous: Data?)?
        if let coverData = draft.coverData, !coverData.isEmpty {
            try BookStorage.ensureDirectories()
            // CR-351：封面按书籍 ID 存储，同一 hash 的书籍与漫画互不覆盖。
            let url = BookStorage.coverURL(for: book.id)
            let fm = FileManager.default
            let previous = fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            try coverData.write(to: url, options: .atomic)
            coverChange = (url, previous)
            book.hasCover = true
        }

        do {
            book.title = title
            book.author = author
            book.series = BookMetadataDraft.clean(draft.series)
            book.seriesIndex = BookMetadataDraft.clean(draft.seriesIndex)
            book.publisher = BookMetadataDraft.clean(draft.publisher)
            book.publishDate = BookMetadataDraft.clean(draft.publishDate)
            book.language = BookMetadataDraft.clean(draft.language)
            book.isbn = BookMetadataDraft.clean(draft.isbn)
            book.subjects = BookMetadataDraft.normalizedSubjects(draft.subjects)
            book.summary = BookMetadataDraft.clean(draft.summary)
            let previousSubjectID = book.bangumiSubjectID
            if clearBangumiAssociation {
                // CR-417：显式解除错误刮削关联（手动清空必邦古 ID 时走这里）。
                book.bangumiSubjectID = nil
                book.bangumiMatchConfirmed = nil
                book.bangumiMatchSource = nil
            } else if let bangumiID = draft.bangumiSubjectID {
                book.bangumiSubjectID = bangumiID
            }
            // CR-346：自动批量匹配传入明确的确认标记；手工应用/手动编辑保存的关联视为已确认。
            if clearBangumiAssociation {
                // 已在上方整体清零。
            } else if let bangumiMatchConfirmed {
                book.bangumiMatchConfirmed = bangumiMatchConfirmed
                book.bangumiMatchSource = bangumiMatchSource
            } else if let currentSubjectID = book.bangumiSubjectID,
                      currentSubjectID != previousSubjectID || book.bangumiMatchConfirmed == false {
                book.bangumiMatchConfirmed = true
                book.bangumiMatchSource = bangumiMatchSource ?? "manual"
            }
            let records = try context.fetch(
                FetchDescriptor<ReadingRecord>(predicate: #Predicate { $0.bookID == id })
            )
            for record in records {
                record.bookTitle = title
                record.bookAuthor = author
            }
            try save(context)
            if coverChange != nil { CoverImages.invalidate(hash: book.fileHash) }
        } catch {
            context.rollback()
            if let coverChange {
                if let previous = coverChange.previous {
                    try? previous.write(to: coverChange.url, options: .atomic)
                } else {
                    try? FileManager.default.removeItem(at: coverChange.url)
                }
            }
            throw error
        }
    }

    /// 将相册图片缩放并编码为封面 JPEG（最长边限制在 600×900 内）。
    public static func encodeCover(_ image: UIImage, maxSize: CGSize = CGSize(width: 600, height: 900)) -> Data? {
        let width = image.size.width
        let height = image.size.height
        guard width > 0, height > 0 else { return nil }
        let scale = min(maxSize.width / width, maxSize.height / height, 1)
        let target = CGSize(width: max(1, (width * scale).rounded()),
                            height: max(1, (height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let resized = renderer.image { _ in
            UIColor.white.setFill()
            UIBezierPath(rect: CGRect(origin: .zero, size: target)).fill()
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }

    /// CR-347：非隔离的 ImageIO 下采样编码（不依赖 UIKit 渲染上下文，可在后台线程调用）。
    public nonisolated static func encodeCover(data: Data, maxPixelSize: Int = 900) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize)
        ]
        guard let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, thumbnail, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}
