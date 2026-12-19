import XCTest
@testable import InterLine

@MainActor
final class ShelfTests: XCTestCase {
    func testNaturalTitleAndAuthorOrder() {
        let ten = Book(fileHash: "10", title: "第10卷", author: "Alice")
        let two = Book(fileHash: "2", title: "第2卷", author: "Alice")
        let one = Book(fileHash: "1", title: "第1卷", author: "Bob")
        let zero = Book(fileHash: "0", title: "第0卷", author: "  ")
        let books = [ten, zero, one, two]

        XCTAssertEqual(ShelfSort.title.ordered(books).map(\.fileHash), ["0", "1", "2", "10"])
        XCTAssertEqual(ShelfSort.author.ordered(books).map(\.fileHash), ["2", "10", "1", "0"])
    }

    func testNewestFirstAndUnreadLast() {
        let early = Date(timeIntervalSince1970: 10)
        let late = Date(timeIntervalSince1970: 20)
        let a = Book(fileHash: "a", title: "A", addedAt: late)
        let b = Book(fileHash: "b", title: "B", addedAt: early, lastOpenedAt: late)
        let c = Book(fileHash: "c", title: "C", addedAt: late, lastOpenedAt: early)
        let books = [c, b, a]

        XCTAssertEqual(ShelfSort.added.ordered(books).map(\.fileHash), ["a", "c", "b"])
        XCTAssertEqual(ShelfSort.recent.ordered(books).map(\.fileHash), ["b", "c", "a"])
    }

    func testFolderCoversWrapAndSkipMissingImages() {
        var cycle = FolderCoverCycle(hashes: ["a", "missing", "c"], after: "c")
        XCTAssertEqual(cycle.next, "a")
        cycle.advance(loaded: true)
        XCTAssertEqual(cycle.next, "missing")
        cycle.advance(loaded: false)
        XCTAssertEqual(cycle.next, "c")
        cycle.advance(loaded: true)
        XCTAssertEqual(cycle.next, "a")
        XCTAssertEqual(cycle.hashes, ["a", "c"])
    }

    func testFolderWithOneOrNoUsableCover() {
        var cycle = FolderCoverCycle(hashes: ["only"], after: "removed")
        XCTAssertEqual(cycle.next, "only")
        cycle.advance(loaded: false)
        XCTAssertNil(cycle.next)
        XCTAssertNil(FolderCoverCycle(hashes: []).next)
    }

    func testSearchByTitleOrAuthor() {
        let book = Book(fileHash: "1", title: "星空", author: "Alice", contentKind: "comic")
        XCTAssertTrue(book.matchesShelfSearch(""))
        XCTAssertTrue(book.matchesShelfSearch("星"))
        XCTAssertTrue(book.matchesShelfSearch("alice"))
        XCTAssertFalse(book.matchesShelfSearch("Bob"))
    }
}
