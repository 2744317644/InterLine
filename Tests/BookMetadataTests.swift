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
            try BookMetadataChanges.save(bookID: book.id, title: " 新书名 ", author: " 新作者 ",
                                         coverData: cover, in: storage)

            let check = ModelContext(storage)
            let updated = try XCTUnwrap(check.fetch(FetchDescriptor<Book>()).first)
            XCTAssertEqual(updated.title, "新书名")
            XCTAssertEqual(updated.author, "新作者")
            XCTAssertTrue(updated.hasCover)
            XCTAssertEqual(try Data(contentsOf: BookStorage.coverURL(forHash: hash)), cover)
            let record = try XCTUnwrap(check.fetch(FetchDescriptor<ReadingRecord>()).first)
            XCTAssertEqual(record.bookTitle, "新书名")
            XCTAssertEqual(record.bookAuthor, "新作者")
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

            XCTAssertThrowsError(try BookMetadataChanges.save(bookID: book.id, title: "  ", author: "新作者",
                                                             coverData: nil, in: storage))

            try BookStorage.ensureDirectories()
            let coverURL = BookStorage.coverURL(forHash: hash)
            let oldCover = Data("old-cover".utf8)
            try oldCover.write(to: coverURL)

            XCTAssertThrowsError(try BookMetadataChanges.save(
                bookID: book.id, title: "新书名", author: "新作者",
                coverData: Data("new-cover".utf8), in: storage,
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
}
