import Foundation
import ReadiumShared
import SwiftData

/// 本地书架书籍模型。字段与后端规范第 3 节 books 表对齐，
/// 但按需求去掉 syncStatus / serverSeq / isDeleted 等同步字段。
@Model
final class Book {
    @Attribute(.unique) var id: UUID
    /// EPUB 文件 SHA-256，用于本地去重与文件定位。
    var fileHash: String
    var title: String
    var author: String
    var language: String?
    /// 系列、系列卷号、出版社、出版日期、ISBN、标签分类与简介，均可由用户在元数据面板编辑。
    var series: String?
    var seriesIndex: String?
    var publisher: String?
    var publishDate: String?
    var isbn: String?
    var subjects: String?
    var summary: String?
    /// ltr / rtl / vertical-rl
    var writingDirection: String
    /// reflowable / fixed
    var layoutType: String
    var addedAt: Date
    var lastOpenedAt: Date?
    /// Readium Locator 的 JSON 序列化（防抖持久化）。
    var locatorJSON: Data?
    /// 各书签的 Readium Locator，与退出时保存的阅读进度分开存储。
    var bookmarkData: Data?
    var readingPreferences: Data?
    var totalProgression: Double
    var hasCover: Bool
    /// 读完时间（进度达到 99% 时记录，回退到 95% 以下清空）。
    var finishedAt: Date?
    /// 所属书夹；nil 表示在书架根目录。
    var folderID: UUID?
    /// epub / pdf / mobi
    var fileFormat: String = "epub"
    /// book（书架文字书）/ comic（漫画）
    var contentKind: String = "book"
    var currentPageIndex: Int = 0
    var pageCount: Int = 0
    /// 导入时统计的正文字数；漫画与图片包为 0。
    var wordCount: Int = 0
    /// 已关联的 Bangumi 条目 ID（用于批量刮削时跳过已刮削书籍）。
    var bangumiSubjectID: Int?

    init(
        id: UUID = UUID(),
        fileHash: String,
        title: String,
        author: String = "",
        language: String? = nil,
        writingDirection: String = "ltr",
        layoutType: String = "reflowable",
        addedAt: Date = .now,
        lastOpenedAt: Date? = nil,
        locatorJSON: Data? = nil,
        totalProgression: Double = 0,
        hasCover: Bool = false,
        finishedAt: Date? = nil,
        folderID: UUID? = nil,
        fileFormat: String = "epub",
        contentKind: String = "book",
        currentPageIndex: Int = 0,
        pageCount: Int = 0,
        series: String? = nil,
        seriesIndex: String? = nil,
        publisher: String? = nil,
        publishDate: String? = nil,
        isbn: String? = nil,
        subjects: String? = nil,
        summary: String? = nil,
        wordCount: Int = 0,
        bangumiSubjectID: Int? = nil
    ) {
        self.id = id
        self.fileHash = fileHash
        self.title = title
        self.author = author
        self.language = language
        self.series = series
        self.seriesIndex = seriesIndex
        self.publisher = publisher
        self.publishDate = publishDate
        self.isbn = isbn
        self.subjects = subjects
        self.summary = summary
        self.wordCount = wordCount
        self.bangumiSubjectID = bangumiSubjectID
        self.writingDirection = writingDirection
        self.layoutType = layoutType
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
        self.locatorJSON = locatorJSON
        self.totalProgression = totalProgression
        self.hasCover = hasCover
        self.finishedAt = finishedAt
        self.folderID = folderID
        self.fileFormat = fileFormat
        self.contentKind = contentKind
        self.currentPageIndex = currentPageIndex
        self.pageCount = pageCount
    }
}

extension Book {
    /// 反序列化上次阅读位置（Readium 3.x：Locator(jsonData:)）。
    var locator: Locator? {
        guard let data = locatorJSON else { return nil }
        return try? Locator(jsonData: data)
    }

    /// 规范化后的标签分类数组（用于详情展示与 EPUB `dc:subject` 写入）。
    var subjectList: [String] {
        BookMetadataDraft.parseSubjects(subjects ?? "")
    }

    /// 是否已经具备刮削元数据（已记录 Bangumi 条目 ID，或已有非空简介）。
    var hasScrapedMetadata: Bool {
        if bangumiSubjectID != nil { return true }
        return !(summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }
}

/// 统一的阅读状态口径：筛选、角标、继续阅读卡片与统计共用。
/// 读完以 finishedAt 为准（99% 标记、回翻到 95% 以下清除，容差见 ReadingSession）。
enum BookReadingStatus {
    case unread, reading, finished
}

/// 强类型书籍内容归属枚举（包装持久化字符串字段 `contentKind`，不改动底层 SwiftData 列定义）。
enum BookContentKind: String, Codable, CaseIterable, Sendable {
    case book
    case comic
}

/// 强类型书籍文件格式枚举（包装持久化字符串字段 `fileFormat`，不改动底层 SwiftData 列定义）。
enum BookFileFormat: String, Codable, CaseIterable, Sendable {
    case epub
    case pdf
    case mobi
}

extension Book {
    var readingStatus: BookReadingStatus {
        if finishedAt != nil { return .finished }
        return lastOpenedAt == nil ? .unread : .reading
    }

    /// 强类型内容归属视图：读/写透传至 `contentKind` 字符串字段，保持数据库向后兼容。
    var resolvedContentKind: BookContentKind {
        get { BookContentKind(rawValue: contentKind.lowercased()) ?? .book }
        set { contentKind = newValue.rawValue }
    }

    /// 强类型文件格式视图：读/写透传至 `fileFormat` 字符串字段，保持数据库向后兼容。
    var resolvedFileFormat: BookFileFormat {
        get { BookFileFormat(rawValue: fileFormat.lowercased()) ?? .epub }
        set { fileFormat = newValue.rawValue }
    }
}
