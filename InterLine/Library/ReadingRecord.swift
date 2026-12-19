import Foundation
import SwiftData

/// 每日每本书的累计阅读时长（秒），用于统计页的累计/平均时间与月历。
@Model
final class ReadingRecord {
    var id: UUID
    var bookID: UUID
    var bookTitle: String
    var bookAuthor: String
    /// 当天 00:00（本地时区）。
    var day: Date
    var duration: Double
    var updatedAt: Date

    init(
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

enum ReadingTimeFormat {
    static func string(from seconds: Double) -> String {
        let totalMinutes = Int(seconds / 60)
        if totalMinutes < 1 {
            return seconds > 0 ? "不足1分钟" : "0分钟"
        }
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 {
            return minutes > 0 ? "\(hours)小时\(minutes)分" : "\(hours)小时"
        }
        return "\(minutes)分钟"
    }
}
