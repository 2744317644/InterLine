import Foundation
import SwiftData

/// 同一段前台阅读只结算一次，跨日按本地日历切分。保存失败保留待提交的时间段。
@MainActor
final class ReadingSession {
    private var start: Date?
    private var pending: [DateInterval] = []

    func resume(at time: Date = .now) {
        if start == nil { start = time }
    }

    func pause(at time: Date = .now) {
        guard let start else { return }
        self.start = nil
        if time.timeIntervalSince(start) >= 5 { pending.append(DateInterval(start: start, end: time)) }
    }

    func durations(calendar: Calendar = .current) -> [Date: Double] {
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

    func save(book: Book, context: ModelContext, locator: Data? = nil, progress: Double? = nil,
              page: Int? = nil, count: Int? = nil, commit: (ModelContext) throws -> Void = { try $0.save() }) throws {
        let previous = (book.locatorJSON, book.totalProgression, book.currentPageIndex, book.pageCount,
                        book.lastOpenedAt, book.finishedAt)
        var existing: [(ReadingRecord, Double, Date)] = []
        var inserted: [ReadingRecord] = []
        do {
            let id = book.id
            for (day, seconds) in durations() {
                let query = FetchDescriptor<ReadingRecord>(predicate: #Predicate { $0.bookID == id && $0.day == day })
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
            if let locator { book.locatorJSON = locator }
            if let page { book.currentPageIndex = page }
            if let count { book.pageCount = count }
            if let progress {
                book.totalProgression = progress
                if progress >= 0.99 && book.finishedAt == nil { book.finishedAt = .now }
                if progress < 0.95 { book.finishedAt = nil }
            }
            book.lastOpenedAt = .now
            try commit(context)
            pending.removeAll()
        } catch {
            (book.locatorJSON, book.totalProgression, book.currentPageIndex, book.pageCount,
             book.lastOpenedAt, book.finishedAt) = previous
            for (record, seconds, date) in existing {
                record.duration = seconds
                record.updatedAt = date
            }
            for record in inserted { context.delete(record) }
            throw error
        }
    }
}
