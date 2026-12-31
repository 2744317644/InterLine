import Foundation
import SwiftData

/// 每日每本书的累计阅读时长（秒），用于统计页的累计/平均时间与月历。
@Model
public final class ReadingRecord {
    public var id: UUID
    public var bookID: UUID
    public var bookTitle: String
    public var bookAuthor: String
    /// 当天 00:00（本地时区）。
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

public enum ReadingTimeFormat {
    public static func string(from seconds: Double) -> String {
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
