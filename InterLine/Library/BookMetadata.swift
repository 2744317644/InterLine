import Foundation
import SwiftData
import UIKit

/// 元数据面板提交的草稿；字段统一裁剪空白，空字符串会保存为 nil。
struct BookMetadataDraft: Equatable {
    var title: String = ""
    var author: String = ""
    var series: String = ""
    var seriesIndex: String = ""
    var publisher: String = ""
    var publishDate: String = ""
    var language: String = ""
    var isbn: String = ""
    var subjects: String = ""
    var summary: String = ""
    var coverData: Data?
    var bangumiSubjectID: Int?

    init(book: Book) {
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

    init(title: String = "", author: String = "", series: String = "", seriesIndex: String = "",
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

    var trimmedTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var trimmedAuthor: String { author.trimmingCharacters(in: .whitespacesAndNewlines) }

    func matches(_ book: Book) -> Bool {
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

    static func clean(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// 拆分逗号/顿号/斜杠/分号分隔的标签字符串，去重并保留顺序。
    static func parseSubjects(_ raw: String) -> [String] {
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

    static func normalizedSubjects(_ raw: String) -> String? {
        let tags = parseSubjects(raw)
        return tags.isEmpty ? nil : tags.joined(separator: ", ")
    }
}

/// 书籍元数据（书名、作者、系列、系列卷号、出版信息、标签分类、简介与封面）的保存回写。
@MainActor
enum BookMetadataChanges {
    enum Failure: LocalizedError {
        case missing
        case emptyTitle

        var errorDescription: String? {
            switch self {
            case .missing: return "书籍已不存在，请刷新后重试。"
            case .emptyTitle: return "书名不能为空。"
            }
        }
    }

    static func save(
        bookID: UUID,
        draft: BookMetadataDraft,
        in container: ModelContainer,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        let title = draft.trimmedTitle
        let author = draft.trimmedAuthor
        guard !title.isEmpty else { throw Failure.emptyTitle }

        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let id = bookID
        guard let book = try context.fetch(
            FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
        ).first else { throw Failure.missing }

        var coverChange: (url: URL, previous: Data?)?
        if let coverData = draft.coverData, !coverData.isEmpty {
            try BookStorage.ensureDirectories()
            let url = BookStorage.coverURL(forHash: book.fileHash)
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
            if let bangumiID = draft.bangumiSubjectID {
                book.bangumiSubjectID = bangumiID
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
    static func encodeCover(_ image: UIImage, maxSize: CGSize = CGSize(width: 600, height: 900)) -> Data? {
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
}
