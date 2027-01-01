import Foundation

/// 书架排序方式（书名 / 作者 / 导入时间 / 最近阅读），同名回退到书名再按书籍 ID 稳定排序。
public enum ShelfSort: String, CaseIterable, Identifiable, Sendable {
    case title = "书名"
    case author = "作者"
    case added = "导入时间"
    case recent = "最近阅读"

    public var id: Self { self }

    public func ordered(_ books: [Book]) -> [Book] {
        books.sorted { lhs, rhs in
            switch self {
            case .author:
                let a = lhs.author.trimmingCharacters(in: .whitespacesAndNewlines)
                let b = rhs.author.trimmingCharacters(in: .whitespacesAndNewlines)
                if a.isEmpty != b.isEmpty { return !a.isEmpty }
                let result = a.localizedStandardCompare(b)
                if result != .orderedSame { return result == .orderedAscending }
            case .added:
                if lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }
            case .recent:
                let a = lhs.lastOpenedAt ?? .distantPast
                let b = rhs.lastOpenedAt ?? .distantPast
                if a != b { return a > b }
            case .title:
                break
            }
            let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}

/// 书架的阅读状态筛选，口径与角标、继续阅读卡片和统计一致。
public enum ShelfReadingFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "全部"
    case reading = "在读"
    case unread = "未读"
    case finished = "已读"

    public var id: Self { self }

    public func matches(_ book: Book) -> Bool {
        switch self {
        case .all: return true
        case .unread: return book.readingStatus == .unread
        case .reading: return book.readingStatus == .reading
        case .finished: return book.readingStatus == .finished
        }
    }
}
