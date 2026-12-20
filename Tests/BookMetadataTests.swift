import XCTest
import SwiftData
@testable import InterLine

@MainActor
final class BookMetadataTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    func testMetadataSaveWritesBookRecordsAndCover() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try BookStorage.$testRoot.withValue(root) {
            let storage = try container()
            let context = ModelContext(storage)
            let hash = String(repeating: "a", count: 64)
            let book = Book(fileHash: hash, title: "旧书名", author: "旧作者", contentKind: "comic")
            context.insert(book)
            context.insert(ReadingRecord(bookID: book.id, bookTitle: "旧书名", bookAuthor: "旧作者",
                                         day: .now, duration: 60))
            try context.save()

            let cover = Data("new-cover".utf8)
            let draft = BookMetadataDraft(
                title: " 新书名 ", author: " 新作者 ",
                series: " 新系列 ", publisher: " 新出版社 ", publishDate: " 2024-05-01 ",
                language: " zh-CN ", isbn: " 9780000000000 ", summary: " 新的简介 ",
                coverData: cover
            )
            try BookMetadataChanges.save(bookID: book.id, draft: draft, in: storage)

            let check = ModelContext(storage)
            let updated = try XCTUnwrap(check.fetch(FetchDescriptor<Book>()).first)
            XCTAssertEqual(updated.title, "新书名")
            XCTAssertEqual(updated.author, "新作者")
            XCTAssertEqual(updated.series, "新系列")
            XCTAssertEqual(updated.publisher, "新出版社")
            XCTAssertEqual(updated.publishDate, "2024-05-01")
            XCTAssertEqual(updated.language, "zh-CN")
            XCTAssertEqual(updated.isbn, "9780000000000")
            XCTAssertEqual(updated.summary, "新的简介")
            XCTAssertTrue(updated.hasCover)
            XCTAssertEqual(try Data(contentsOf: BookStorage.coverURL(forHash: hash)), cover)
            let record = try XCTUnwrap(check.fetch(FetchDescriptor<ReadingRecord>()).first)
            XCTAssertEqual(record.bookTitle, "新书名")
            XCTAssertEqual(record.bookAuthor, "新作者")
        }
    }

    func testMetadataSaveClearsEmptyOptionalFields() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try BookStorage.$testRoot.withValue(root) {
            let storage = try container()
            let context = ModelContext(storage)
            let book = Book(fileHash: String(repeating: "c", count: 64), title: "书名", author: "作者",
                            language: "zh", series: "系列", publisher: "出版社",
                            publishDate: "2020", isbn: "123", summary: "简介")
            context.insert(book)
            try context.save()

            let draft = BookMetadataDraft(title: "书名", author: "作者", series: "  ", publisher: "\n",
                                          publishDate: " ", language: "", isbn: " ", summary: "")
            try BookMetadataChanges.save(bookID: book.id, draft: draft, in: storage)

            let check = ModelContext(storage)
            let updated = try XCTUnwrap(check.fetch(FetchDescriptor<Book>()).first)
            XCTAssertNil(updated.series)
            XCTAssertNil(updated.publisher)
            XCTAssertNil(updated.publishDate)
            XCTAssertNil(updated.language)
            XCTAssertNil(updated.isbn)
            XCTAssertNil(updated.summary)
        }
    }

    func testMetadataSaveRejectsEmptyTitleAndRollsBackCover() throws {
        enum Injected: Error { case failure }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try BookStorage.$testRoot.withValue(root) {
            let storage = try container()
            let context = ModelContext(storage)
            let hash = String(repeating: "b", count: 64)
            let book = Book(fileHash: hash, title: "原书名", author: "原作者")
            context.insert(book)
            try context.save()

            XCTAssertThrowsError(try BookMetadataChanges.save(
                bookID: book.id, draft: BookMetadataDraft(title: "  ", author: "新作者"), in: storage
            ))

            try BookStorage.ensureDirectories()
            let coverURL = BookStorage.coverURL(forHash: hash)
            let oldCover = Data("old-cover".utf8)
            try oldCover.write(to: coverURL)

            let draft = BookMetadataDraft(title: "新书名", author: "新作者",
                                          coverData: Data("new-cover".utf8))
            XCTAssertThrowsError(try BookMetadataChanges.save(
                bookID: book.id, draft: draft, in: storage,
                save: { _ in throw Injected.failure }
            ))

            let check = ModelContext(storage)
            let unchanged = try XCTUnwrap(check.fetch(FetchDescriptor<Book>()).first)
            XCTAssertEqual(unchanged.title, "原书名")
            XCTAssertEqual(unchanged.author, "原作者")
            XCTAssertFalse(unchanged.hasCover)
            XCTAssertEqual(try Data(contentsOf: coverURL), oldCover)
        }
    }

    func testDraftMatchesNormalizesWhitespace() {
        let book = Book(fileHash: String(repeating: "d", count: 64), title: "书名", author: "作者",
                        language: "zh", series: "系列", publisher: nil,
                        publishDate: nil, isbn: nil, summary: nil)
        var draft = BookMetadataDraft(book: book)
        XCTAssertTrue(draft.matches(book))
        draft.title = " 书名 "
        draft.summary = "  "
        XCTAssertTrue(draft.matches(book))
        draft.series = "新系列"
        XCTAssertFalse(draft.matches(book))
    }
}
