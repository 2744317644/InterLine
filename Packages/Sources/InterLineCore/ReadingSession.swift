import Foundation
import SwiftData

/// 读完判定：全书进度 `totalProgression` 是「页首位置」在位置表上的线性插值，
/// 末页页首往往只有 0.95–0.99（取决于位置表粒度/字号），用它当完成阈值会让大字版提前、
/// 小字版推迟标记已读完。位置表可用时以「到达最后一个位置」为准；页内进度接近尾端作为
/// 滚动/固定版面收尾的补充；没有位置表时才退回总进度阈值。
public enum ReadingCompletion {
    public static func isCompleted(
        totalProgression: Double?,
        pageProgression: Double?,
        position: Int?,
        positionCount: Int
    ) -> Bool {
        if positionCount > 0, let position, position > 0 {
            if position >= positionCount { return true }
            if let pageProgression, pageProgression >= 0.99, (totalProgression ?? 0) >= 0.995 {
                return true
            }
            return false
        }
        if let pageProgression, pageProgression >= 0.99, (totalProgression ?? 0) >= 0.995 {
            return true
        }
        return (totalProgression ?? 0) >= 0.999
    }
}

public enum ReadingActivityNotifications {
    /// 阅读时长/进度成功落库后发出，统计页据此刷新聚合快照（CR-415）。
    public static let didChange = Notification.Name("ReadingActivity.didChange")
}

/// 同一段前台阅读只结算一次，跨日按本地日历切分。保存失败保留待提交的时间段。
@MainActor
public final class ReadingSession {
    /// 单段连续阅读时长上限（防止系统时钟跳变或遗漏失活回调导致写入异常时长）。
    public static let maxSegmentDuration: TimeInterval = 4 * 3600

    private var start: Date?
    private var pending: [DateInterval] = []

    public func resume(at time: Date = .now) {
        if start == nil { start = time }
    }

    public func pause(at time: Date = .now) {
        guard let start else { return }
        self.start = nil
        let elapsed = time.timeIntervalSince(start)
        if elapsed >= 5 {
            let clampedEnd = start.addingTimeInterval(min(elapsed, Self.maxSegmentDuration))
            pending.append(DateInterval(start: start, end: clampedEnd))
        }
    }

    /// 前台持续阅读时按周期滚动结算，避免长时阅读后闪退或断电丢失全部时长。
    public func checkpoint(at time: Date = .now, minimumInterval: TimeInterval = 60) {
        guard let start else { return }
        let elapsed = time.timeIntervalSince(start)
        guard elapsed >= minimumInterval else { return }
        let clampedEnd = start.addingTimeInterval(min(elapsed, Self.maxSegmentDuration))
        pending.append(DateInterval(start: start, end: clampedEnd))
        self.start = time
    }

    public func durations(calendar: Calendar = .current) -> [Date: Double] {
        var result: [Date: Double] = [:]
        for segment in pending {
            var cursor = segment.start
            while cursor < segment.end, let day = calendar.dateInterval(of: .day, for: cursor) {
                let end = min(day.end, segment.end)
                result[day.start, default: 0] += end.timeIntervalSince(cursor)
                cursor = end
            }
        }
        return result
    }

    public func save(book: Book, context: ModelContext, locator: Data? = nil, progress: Double? = nil,
              page: Int? = nil, count: Int? = nil, pageOffsetFraction: Double? = nil,
              completed: Bool? = nil,
              commit: (ModelContext) throws -> Void = { try $0.save() }) throws {
        let previous = (book.locatorJSON, book.totalProgression, book.currentPageIndex, book.pageCount,
                        book.currentPageOffsetFraction, book.lastOpenedAt, book.finishedAt, book.progressUpdatedAt)
        var existing: [(ReadingRecord, Double, Date)] = []
        var inserted: [ReadingRecord] = []
        do {
            let id = book.id
            for (day, seconds) in durations() {
                // CR-414：ReadingRecord.day 存的是「当地 00:00」对应的绝对时间。
                // 跨时区恢复/旅行后同一自然日的旧记录绝对时刻不同，按区间匹配才能累加到同一条。
                let nextDay = Calendar.current.date(byAdding: .day, value: 1, to: day)
                    ?? day.addingTimeInterval(86_400)
                let query = FetchDescriptor<ReadingRecord>(
                    predicate: #Predicate { $0.bookID == id && $0.day >= day && $0.day < nextDay }
                )
                if let record = try context.fetch(query).first {
                    existing.append((record, record.duration, record.updatedAt))
                    record.duration += seconds
                    record.updatedAt = .now
                } else {
                    let record = ReadingRecord(bookID: id, bookTitle: book.title, bookAuthor: book.author,
                                               day: day, duration: seconds)
                    context.insert(record)
                    inserted.append(record)
                }
            }
            let locatorChanged = locator != nil && locator != previous.0
            let pageChanged = page != nil && page != previous.2
            let offsetChanged = pageOffsetFraction != nil && pageOffsetFraction != previous.4
            if let locator { book.locatorJSON = locator }
            if let page { book.currentPageIndex = page }
            if let count { book.pageCount = count }
            if let pageOffsetFraction { book.currentPageOffsetFraction = pageOffsetFraction }
            if let progress {
                book.totalProgression = progress
            }
            if let completed {
                if completed, book.finishedAt == nil { book.finishedAt = .now }
                if !completed, (progress ?? book.totalProgression) < 0.95 { book.finishedAt = nil }
            } else if let progress {
                // 未提供完成判定的调用方（旧测试/旧入口）保留 0.99 阈值语义。
                if progress >= 0.99 && book.finishedAt == nil { book.finishedAt = .now }
                if progress < 0.95 { book.finishedAt = nil }
            }
            // 仅当阅读位置/页码真实变化时才推进进度时间；单纯打开书或切后台不刷新。
            if locatorChanged || pageChanged || offsetChanged { book.progressUpdatedAt = .now }
            book.lastOpenedAt = .now
            try commit(context)
            pending.removeAll()
            NotificationCenter.default.post(name: ReadingActivityNotifications.didChange, object: nil)
        } catch {
            (book.locatorJSON, book.totalProgression, book.currentPageIndex, book.pageCount,
             book.currentPageOffsetFraction, book.lastOpenedAt, book.finishedAt, book.progressUpdatedAt) = previous
            for (record, seconds, date) in existing {
                record.duration = seconds
                record.updatedAt = date
            }
            for record in inserted { context.delete(record) }
            throw error
        }
    }

    public init() {}
}
