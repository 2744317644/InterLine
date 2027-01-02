import Foundation
import SwiftData

/// 固化已发布版本（v1.6.0–v1.7.1）落盘使用的 V1 SQLite 结构（Schema.Version(1, 0, 0)）：
/// 模型名、字段名、类型、唯一约束与默认值与当时发布的代码 100% 一致，
/// 确保现网老用户覆盖升级时 `InterLineMigrationPlan` 能准确匹配 `Z_METADATA` 版本哈希并无损迁移至 V2。
/// 严禁再原地修改本命名空间内的模型定义；后续非兼容变更须新增 V3 并追加迁移阶段。
public enum InterLineSchemaV1: VersionedSchema {
    public static var versionIdentifier = Schema.Version(1, 0, 0)

    public static var models: [any PersistentModel.Type] {
        [Self.Book.self, Self.ReadingRecord.self, Self.BookFolder.self]
    }

    @Model
    public final class Book {
        @Attribute(.unique) public var id: UUID
        public var fileHash: String
        public var title: String
        public var author: String
        public var language: String?
        public var series: String?
        public var seriesIndex: String?
        public var publisher: String?
        public var publishDate: String?
        public var isbn: String?
        public var subjects: String?
        public var summary: String?
        public var writingDirection: String
        public var layoutType: String
        public var addedAt: Date
        public var lastOpenedAt: Date?
        public var locatorJSON: Data?
        public var bookmarkData: Data?
        public var readingPreferences: Data?
        public var totalProgression: Double
        public var hasCover: Bool
        public var finishedAt: Date?
        public var folderID: UUID?
        public var fileFormat: String = "epub"
        public var contentKind: String = "book"
        public var currentPageIndex: Int = 0
        public var pageCount: Int = 0
        public var wordCount: Int = 0
        public var bangumiSubjectID: Int?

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

    @Model
    public final class BookFolder {
        public var id: UUID
        public var name: String
        public var createdAt: Date
        public var contentKind: String = "book"
        public var author: String?
        public var summary: String?
        public var publisher: String?
        public var platform: String?
        public var bangumiScore: Double?
        public var bangumiSubjectID: Int?

        public init(
            id: UUID = UUID(),
            name: String,
            createdAt: Date = .now,
            contentKind: String = "book",
            author: String? = nil,
            summary: String? = nil,
            publisher: String? = nil,
            platform: String? = nil,
            bangumiScore: Double? = nil,
            bangumiSubjectID: Int? = nil
        ) {
            self.id = id
            self.name = name
            self.createdAt = createdAt
            self.contentKind = contentKind
            self.author = author
            self.summary = summary
            self.publisher = publisher
            self.platform = platform
            self.bangumiScore = bangumiScore
            self.bangumiSubjectID = bangumiSubjectID
        }
    }

    @Model
    public final class ReadingRecord {
        public var id: UUID
        public var bookID: UUID
        public var bookTitle: String
        public var bookAuthor: String
        public var day: Date
        public var duration: Double
        public var updatedAt: Date

        public init(
            id: UUID = UUID(),
            bookID: UUID,
            bookTitle: String,
            bookAuthor: String = "",
            day: Date,
            duration: Double,
            updatedAt: Date = .now
        ) {
            self.id = id
            self.bookID = bookID
            self.bookTitle = bookTitle
            self.bookAuthor = bookAuthor
            self.day = day
            self.duration = duration
            self.updatedAt = updatedAt
        }
    }
}

/// V2 基线（Schema.Version(2, 0, 0)）：在 V1 基础上新增 7 个可选列：
/// - `Book`: `progressUpdatedAt`、`bookmarkTombstones`、`currentPageOffsetFraction`、`bangumiMatchConfirmed`、`bangumiMatchSource`
/// - `BookFolder`: `bangumiMatchConfirmed`、`bangumiMatchSource`
public enum InterLineSchemaV2: VersionedSchema {
    public static var versionIdentifier = Schema.Version(2, 0, 0)

    public static var models: [any PersistentModel.Type] {
        [Book.self, ReadingRecord.self, BookFolder.self]
    }
}

public enum InterLineMigrationPlan: SchemaMigrationPlan {
    public static var schemas: [any VersionedSchema.Type] {
        [InterLineSchemaV1.self, InterLineSchemaV2.self]
    }

    public static var stages: [MigrationStage] {
        [
            .lightweight(fromVersion: InterLineSchemaV1.self, toVersion: InterLineSchemaV2.self),
        ]
    }
}

/// 统一的 SwiftData 容器工厂：App 生产入口与单元测试共享同一份版本化 Schema 与迁移计划。
public enum InterLineModelContainer {
    public static let currentSchema = Schema(versionedSchema: InterLineSchemaV2.self)

    public static func make(inMemory: Bool = false) throws -> ModelContainer {
        let config = ModelConfiguration(
            schema: currentSchema,
            isStoredInMemoryOnly: inMemory
        )
        return try ModelContainer(
            for: currentSchema,
            migrationPlan: InterLineMigrationPlan.self,
            configurations: [config]
        )
    }

    /// 打开指定路径的持久化数据库文件（供旧版无版本库 / 版本化 V1 → V2 迁移单测与校验使用）。
    public static func make(url: URL) throws -> ModelContainer {
        let config = ModelConfiguration(
            schema: currentSchema,
            url: url
        )
        return try ModelContainer(
            for: currentSchema,
            migrationPlan: InterLineMigrationPlan.self,
            configurations: [config]
        )
    }
}
