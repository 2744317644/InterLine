import Foundation
import SwiftData

/// 本地书架书籍模型。字段与后端规范第 3 节 books 表对齐，
/// 但按需求去掉 syncStatus / serverSeq / isDeleted 等同步字段。
@Model
public final class Book {
    @Attribute(.unique) public var id: UUID
    /// EPUB 文件 SHA-256，用于本地去重与文件定位。
    public var fileHash: String
    public var title: String
    public var author: String
    public var language: String?
    /// 系列、系列卷号、出版社、出版日期、ISBN、标签分类与简介，均可由用户在元数据面板编辑。
    public var series: String?
    public var seriesIndex: String?
    public var publisher: String?
    public var publishDate: String?
    public var isbn: String?
    public var subjects: String?
    public var summary: String?
    /// ltr / rtl / vertical-rl
    public var writingDirection: String
    /// reflowable / fixed
    public var layoutType: String
    public var addedAt: Date
    public var lastOpenedAt: Date?
    /// Readium Locator 的 JSON 序列化（防抖持久化）。
    public var locatorJSON: Data?
    /// 各书签的 Readium Locator，与退出时保存的阅读进度分开存储。
    public var bookmarkData: Data?
    /// 阅读进度最后真正发生变化的时间（WebDAV 冲突裁决用；仅打开书不刷新）。
    public var progressUpdatedAt: Date?
    /// 书签删除墓碑（稳定键 → 删除时间），用于跨设备合并删除，不参与本地展示。
    public var bookmarkTombstones: Data?
    public var readingPreferences: Data?
    public var totalProgression: Double
    public var hasCover: Bool
    /// 读完时间（进度达到 99% 时记录，回退到 95% 以下清空）。
    public var finishedAt: Date?
    /// 所属书夹；nil 表示在书架根目录。
    public var folderID: UUID?
    /// epub / pdf / mobi
    public var fileFormat: String = "epub"
    /// book（书架文字书）/ comic（漫画）
    public var contentKind: String = "book"
    public var currentPageIndex: Int = 0
    /// 条漫当前页内的阅读偏移比例（0…1），用于长图页内位置恢复（CR-338）。
    public var currentPageOffsetFraction: Double?
    public var pageCount: Int = 0
    /// 导入时统计的正文字数；漫画与图片包为 0。
    public var wordCount: Int = 0
    /// 已关联的 Bangumi 条目 ID（用于批量刮削时跳过已刮削书籍）。
    public var bangumiSubjectID: Int?
    /// Bangumi 匹配是否已经用户确认（nil 表示旧数据/手动关联，视为已确认；CR-346）。
    public var bangumiMatchConfirmed: Bool?
    /// 匹配来源："auto"（自动匹配，未确认）或 "manual"（用户手动选择/确认）。
    public var bangumiMatchSource: String?

    public init(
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
        progressUpdatedAt: Date? = nil,
        bookmarkTombstones: Data? = nil,
        totalProgression: Double = 0,
        hasCover: Bool = false,
        finishedAt: Date? = nil,
        folderID: UUID? = nil,
        fileFormat: String = "epub",
        contentKind: String = "book",
        currentPageIndex: Int = 0,
        currentPageOffsetFraction: Double? = nil,
        pageCount: Int = 0,
        series: String? = nil,
        seriesIndex: String? = nil,
        publisher: String? = nil,
        publishDate: String? = nil,
        isbn: String? = nil,
        subjects: String? = nil,
        summary: String? = nil,
        wordCount: Int = 0,
        bangumiSubjectID: Int? = nil,
        bangumiMatchConfirmed: Bool? = nil,
        bangumiMatchSource: String? = nil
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
        self.bangumiMatchConfirmed = bangumiMatchConfirmed
        self.bangumiMatchSource = bangumiMatchSource
        self.writingDirection = writingDirection
        self.layoutType = layoutType
        self.addedAt = addedAt
        self.lastOpenedAt = lastOpenedAt
        self.locatorJSON = locatorJSON
        self.progressUpdatedAt = progressUpdatedAt
        self.bookmarkTombstones = bookmarkTombstones
        self.totalProgression = totalProgression
        self.hasCover = hasCover
        self.finishedAt = finishedAt
        self.folderID = folderID
        self.fileFormat = fileFormat
        self.contentKind = contentKind
        self.currentPageIndex = currentPageIndex
        self.currentPageOffsetFraction = currentPageOffsetFraction
        self.pageCount = pageCount
    }
}

extension Book {
    /// 规范化后的标签分类数组（用于详情展示与 EPUB `dc:subject` 写入）。
    public var subjectList: [String] {
        BookMetadataDraft.parseSubjects(subjects ?? "")
    }

    /// 是否已经具备刮削元数据（已记录 Bangumi 条目 ID，或已有非空简介）。
    public var hasScrapedMetadata: Bool {
        guard isBangumiConfirmed else { return false }
        if bangumiSubjectID != nil { return true }
        return !(summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
    }

    /// 旧备份/旧数据缺少确认字段时视为已确认，只有自动匹配明确写入 false 才需要人工确认。
    public var isBangumiConfirmed: Bool {
        bangumiMatchConfirmed ?? true
    }
}

/// 统一的阅读状态口径：筛选、角标、继续阅读卡片与统计共用。
/// 读完以 finishedAt 为准（99% 标记、回翻到 95% 以下清除，容差见 ReadingSession）。
public enum BookReadingStatus {
    case unread, reading, finished
}

/// 强类型书籍内容归属枚举（包装持久化字符串字段 `contentKind`，不改动底层 SwiftData 列定义）。
public enum BookContentKind: String, Codable, CaseIterable, Sendable {
    case book
    case comic
}

/// 强类型书籍文件格式枚举（包装持久化字符串字段 `fileFormat`，不改动底层 SwiftData 列定义）。
public enum BookFileFormat: String, Codable, CaseIterable, Sendable {
    case epub
    case pdf
    case mobi
}

extension Book {
    public var readingStatus: BookReadingStatus {
        if finishedAt != nil { return .finished }
        return lastOpenedAt == nil ? .unread : .reading
    }

    /// 强类型内容归属视图：读/写透传至 `contentKind` 字符串字段，保持数据库向后兼容。
    public var resolvedContentKind: BookContentKind {
        get { BookContentKind(rawValue: contentKind.lowercased()) ?? .book }
        set { contentKind = newValue.rawValue }
    }

    /// 强类型文件格式视图：读/写透传至 `fileFormat` 字符串字段，保持数据库向后兼容。
    public var resolvedFileFormat: BookFileFormat {
        get { BookFileFormat(rawValue: fileFormat.lowercased()) ?? .epub }
        set { fileFormat = newValue.rawValue }
    }
}
