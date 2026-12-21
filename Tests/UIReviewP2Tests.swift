import SwiftData
import XCTest
@testable import InterLine

/// UI_REVIEW 第二批（P2，11–18）中可单测部分的回归测试。
@MainActor
final class UIReviewP2Tests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    // MARK: 14 搜索匹配书名、作者与系列名

    func testBookSearchMatchesTitleAndAuthor() throws {
        let context = ModelContext(try container())
        let book = Book(fileHash: "search-book", title: "银河帝国：基地")
        book.author = "阿西莫夫"
        context.insert(book)

        XCTAssertTrue(book.matchesShelfSearch("基地"))
        XCTAssertTrue(book.matchesShelfSearch("阿西莫夫"))
        XCTAssertFalse(book.matchesShelfSearch("三体"))
        XCTAssertTrue(book.matchesShelfSearch(""))
    }

    func testSeriesSearchMatchesName() throws {
        let context = ModelContext(try container())
        let folder = BookFolder(name: "银河帝国系列", contentKind: "book")
        context.insert(folder)

        XCTAssertTrue(folder.matchesShelfSearch("银河帝国"))
        XCTAssertFalse(folder.matchesShelfSearch("基地"))
    }

    // MARK: 16 系列默认阅读目标与封面定位

    func testDefaultStartBookPrefersLastRead() throws {
        let context = ModelContext(try container())
        let first = Book(fileHash: "vol-1", title: "第 1 卷")
        let second = Book(fileHash: "vol-2", title: "第 2 卷")
        let third = Book(fileHash: "vol-3", title: "第 3 卷")
        [first, second, third].forEach { context.insert($0) }
        second.lastOpenedAt = .distantPast
        third.lastOpenedAt = .now

        let start = FolderBooksView.defaultStartBook(in: [first, second, third])
        XCTAssertEqual(start?.id, third.id)
    }

    func testDefaultStartBookFallsBackToTitleOrder() throws {
        let context = ModelContext(try container())
        let tenth = Book(fileHash: "vol-10", title: "第 10 卷")
        let second = Book(fileHash: "vol-2", title: "第 2 卷")
        [tenth, second].forEach { context.insert($0) }

        let start = FolderBooksView.defaultStartBook(in: [tenth, second])
        XCTAssertEqual(start?.id, second.id)
        XCTAssertNil(FolderBooksView.defaultStartBook(in: []))
    }

    func testFanPositionUsesTitleOrderIndependentOfGridSort() throws {
        let context = ModelContext(try container())
        let tenth = Book(fileHash: "fan-10", title: "第 10 卷")
        let second = Book(fileHash: "fan-2", title: "第 2 卷")
        [tenth, second].forEach { context.insert($0) }
        second.lastOpenedAt = .now

        let fanBooks = ShelfSort.title.ordered([tenth, second])
        let start = FolderBooksView.defaultStartBook(in: [tenth, second])
        let index = fanBooks.firstIndex { $0.id == start?.id }
        XCTAssertEqual(index, 0)
        XCTAssertEqual(fanBooks.count, 2)
    }
}