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

    init(id: UUID = UUID(), name: String, createdAt: Date = .now, contentKind: String = "book") {
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.contentKind = contentKind
    }
}
