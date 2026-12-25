import Foundation
import SwiftData

/// 书夹（文件夹），用于把书籍归类。书籍通过 Book.folderID 关联，nil 表示在书架根目录。
@Model
final class BookFolder {
    var id: UUID
    var name: String
    var createdAt: Date
    /// 旧书夹默认归入书库，漫画夹独立展示和管理。
    var contentKind: String = "book"
    /// 系列元数据（可通过 Bangumi 刮削系列主条目填充）。
    var author: String?
    var summary: String?
    var publisher: String?
    var platform: String?
    var bangumiScore: Double?
    var bangumiSubjectID: Int?

    init(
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

extension BookFolder {
    var trimmedSummary: String? {
        guard let text = summary?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    var trimmedAuthor: String? {
        guard let text = author?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    var trimmedPublisher: String? {
        guard let text = publisher?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    var trimmedPlatform: String? {
        guard let text = platform?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return text
    }

    /// 是否已有刮削到的系列元数据。
    var hasScrapedMetadata: Bool {
        bangumiSubjectID != nil
            || trimmedSummary != nil
            || trimmedAuthor != nil
            || trimmedPublisher != nil
            || trimmedPlatform != nil
            || (bangumiScore ?? 0) > 0
    }
}
