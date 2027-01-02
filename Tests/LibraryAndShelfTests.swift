import Foundation
import CryptoKit
import SwiftData
import SwiftUI
import UIKit
import XCTest
@testable import InterLine
@testable import InterLineCore
@testable import ComicFeature
@testable import EpubFeature
@testable import RemoteSources

/// 书架、系列、封面取色、元数据编辑、Bangumi 刮削与原子入库/删除测试（对应 InterLine/App/ & InterLine/Library/）。
@MainActor
final class LibraryAndShelfTests: XCTestCase {
    enum Failure: Error { case injected }
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }
    private func isolated(_ work: @MainActor (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await BookStorage.$testRoot.withValue(root) { try await work(root) }
    }
    private func size<V: View>(_ view: V, width: CGFloat) -> CGSize {
        let controller = UIHostingController(rootView: view.environment(AppConfigStore()))
        return controller.sizeThatFits(in: CGSize(width: width, height: 2000))
    }
    private func solidImage(color: UIColor, size: CGSize = CGSize(width: 40, height: 60)) -> UIImage {
        UIGraphicsImageRenderer(size: size).image { ctx in
            color.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
        }
    }
    // MARK: - 书架排序、搜索、布局与封面取色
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
        let a = UUID(), missing = UUID(), c = UUID()
        var cycle = FolderCoverCycle(items: [
            .init(hash: "a", bookID: a),
            .init(hash: "missing", bookID: missing),
            .init(hash: "c", bookID: c)
        ], after: c)
        XCTAssertEqual(cycle.next?.bookID, a)
        cycle.advance(loaded: true)
        XCTAssertEqual(cycle.next?.bookID, missing)
        cycle.advance(loaded: false)
        XCTAssertEqual(cycle.next?.bookID, c)
        cycle.advance(loaded: true)
        XCTAssertEqual(cycle.next?.bookID, a)
        XCTAssertEqual(cycle.items.map(\.bookID), [a, c])
    }
    func testFolderWithOneOrNoUsableCover() {
        let only = UUID(), removed = UUID()
        var cycle = FolderCoverCycle(items: [.init(hash: "only", bookID: only)], after: removed)
        XCTAssertEqual(cycle.next?.bookID, only)
        cycle.advance(loaded: false)
        XCTAssertNil(cycle.next)
        XCTAssertNil(FolderCoverCycle(items: []).next)
    }
    func testSearchByTitleOrAuthor() {
        let book = Book(fileHash: "1", title: "星空", author: "Alice", contentKind: "comic")
        XCTAssertTrue(book.matchesShelfSearch(""))
        XCTAssertTrue(book.matchesShelfSearch("星"))
        XCTAssertTrue(book.matchesShelfSearch("alice"))
        XCTAssertFalse(book.matchesShelfSearch("Bob"))
        let seriesBook = Book(fileHash: "2", title: "无名", author: "Bob", contentKind: "book", series: "银河英雄传说")
        XCTAssertTrue(seriesBook.matchesShelfSearch("银河英雄"))
        XCTAssertFalse(seriesBook.matchesShelfSearch("基地"))
    }
    func testBookFolderAndComicCardsHaveTheSameHeight() {
        let originalStyle = UserDefaults.standard.object(forKey: "shelf.style")
        defer { UserDefaults.standard.set(originalStyle, forKey: "shelf.style") }
        for style in ["标准", "紧凑", "大图"] {
            UserDefaults.standard.set(style, forKey: "shelf.style")
            let width = AppAppearance.width(style)
            let short = Book(fileHash: "short", title: "短标题")
            let long = Book(fileHash: "long", title: "我的女性朋友意外地有求必应 01",
                            author: "镜游", totalProgression: 0.5)
            let folder = BookFolder(name: "败犬女主太多了！")
            let expected = size(ShelfBookCell(book: short), width: width)
            XCTAssertEqual(expected.height, width * 1.45, accuracy: 0.5)
            XCTAssertEqual(size(ShelfBookCell(book: long), width: width).height, expected.height, accuracy: 0.5)
            XCTAssertEqual(size(FolderCell(folder: folder, books: [], rotating: false), width: width).height,
                           expected.height, accuracy: 0.5)
            let comic = Book(fileHash: "comic", title: "我的女性朋友意外地有求必应 01",
                             totalProgression: 0.5, contentKind: "comic")
            XCTAssertEqual(size(ShelfBookCell(book: comic), width: width).height, expected.height, accuracy: 0.5)
            comic.pageCount = 100
            XCTAssertEqual(size(ShelfBookCell(book: comic), width: width).height, expected.height, accuracy: 0.5)
        }
    }
    func testListDetailsKeepNaturalTitleHeight() {
        let short = size(ShelfCardDetails(title: "短标题", subtitle: ""), width: 200)
        let long = size(ShelfCardDetails(title: "第一行\n第二行", subtitle: ""), width: 200)
        XCTAssertGreaterThan(long.height, short.height)
    }
    func testGridColumnsAlignToTop() {
        for style in ["标准", "紧凑", "大图"] {
            XCTAssertEqual(AppAppearance.columns(style).first?.alignment, .top)
        }
    }
    func testDominantColorExtractsHueFromVibrantCoverWithWhiteBackground() throws {
        let size = CGSize(width: 60, height: 80)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.25, green: 0.30, blue: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(x: 0, y: 40, width: 60, height: 40))
        }
        let color = try XCTUnwrap(CoverImages.dominantColor(in: image))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertGreaterThan(b, r + 0.3)
        XCTAssertGreaterThan(b, g + 0.3)
    }
    func testDominantColorFallsBackCleanlyOnGrayscaleCover() throws {
        let image = solidImage(color: UIColor(white: 0.4, alpha: 1))
        let color = try XCTUnwrap(CoverImages.dominantColor(in: image))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertEqual(r, g, accuracy: 0.05)
        XCTAssertEqual(g, b, accuracy: 0.05)
    }
    func testDominantAreaBeatsSmallHyperSaturatedBadge() throws {
        // 85% 柔和蓝底 + 5% 高饱和小红角标：主色应仍为蓝色而非被红角标抢走。
        let size = CGSize(width: 60, height: 80)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(red: 0.45, green: 0.62, blue: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 1.0, green: 0.08, blue: 0.08, alpha: 1).setFill()
            ctx.fill(CGRect(x: 42, y: 6, width: 12, height: 20))
        }
        let color = try XCTUnwrap(CoverImages.dominantColor(in: image))
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        color.getRed(&r, green: &g, blue: &b, alpha: &a)
        XCTAssertGreaterThan(b, r + 0.25)
    }
    func testTinyColoredLogoOnGrayscaleCoverFallsBackToNeutral() throws {
        // 黑白漫画封面角落只有约 2% 彩色标识时，不应染成鲜艳彩色。
        let size = CGSize(width: 64, height: 64)
        let image = UIGraphicsImageRenderer(size: size).image { ctx in
            UIColor(white: 0.85, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            UIColor(red: 0.95, green: 0.1, blue: 0.1, alpha: 1).setFill()
            ctx.fill(CGRect(x: 2, y: 2, width: 8, height: 8))
        }
        let color = try XCTUnwrap(CoverImages.dominantColor(in: image))
        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        color.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        XCTAssertLessThan(s, 0.12)
    }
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
    func testReadingStatusUnifiedAcrossFilterAndBadge() throws {
        let context = ModelContext(try container())
        let book = Book(fileHash: "status", title: "状态")
        context.insert(book)

        XCTAssertEqual(book.readingStatus, .unread)
        XCTAssertTrue(ShelfReadingFilter.unread.matches(book))
        XCTAssertFalse(ShelfReadingFilter.reading.matches(book))

        book.lastOpenedAt = .now
        book.totalProgression = 0.001
        XCTAssertEqual(book.readingStatus, .reading)
        XCTAssertTrue(ShelfReadingFilter.reading.matches(book))
        XCTAssertFalse(ShelfReadingFilter.unread.matches(book))

        book.totalProgression = 0.96
        book.finishedAt = .now
        XCTAssertEqual(book.readingStatus, .finished)
        XCTAssertTrue(ShelfReadingFilter.finished.matches(book))
        XCTAssertFalse(ShelfReadingFilter.reading.matches(book))
    }
    func testFinishedToleranceKeepsStatusWhenFlippingBack() throws {
        let context = ModelContext(try container())
        let book = Book(fileHash: "tolerance", title: "容差")
        context.insert(book)
        let session = ReadingSession()

        try session.save(book: book, context: context, progress: 0.99)
        XCTAssertNotNil(book.finishedAt)
        XCTAssertEqual(book.readingStatus, .finished)

        try session.save(book: book, context: context, progress: 0.96)
        XCTAssertNotNil(book.finishedAt)
        XCTAssertEqual(book.readingStatus, .finished)

        try session.save(book: book, context: context, progress: 0.94)
        XCTAssertNil(book.finishedAt)
        XCTAssertEqual(book.readingStatus, .reading)
    }
    func testShelfSectionPersistence() {
        let suite = "com.interline.tests.shelfSection.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = ShelfModel(defaults: defaults)
        XCTAssertEqual(initial.section, .books)

        initial.section = .comics
        let reopenedComics = ShelfModel(defaults: defaults)
        XCTAssertEqual(reopenedComics.section, .comics)

        reopenedComics.section = .books
        let reopenedBooks = ShelfModel(defaults: defaults)
        XCTAssertEqual(reopenedBooks.section, .books)
    }
    // MARK: - 元数据、系列与 Bangumi 刮削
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
            XCTAssertEqual(try Data(contentsOf: BookStorage.coverURL(for: updated.id)), cover)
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
            let coverURL = BookStorage.coverURL(for: book.id)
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
    func testComicFoldersStaySeparateAndDeletionKeepsComics() throws {
        let storage = try container()
        let context = ModelContext(storage)
        let bookFolder = BookFolder(name: "小说")
        let comic = Book(fileHash: "comic", title: "漫画", contentKind: "comic")
        context.insert(bookFolder)
        context.insert(comic)
        try context.save()
        XCTAssertEqual(bookFolder.contentKind, "book")
        XCTAssertThrowsError(try FolderChanges.move([comic.id], into: bookFolder.id, in: storage))
        try FolderChanges.create("漫画系列", kind: "comic", moving: [comic.id], in: storage)
        let reader = ModelContext(storage)
        let folder = try XCTUnwrap(reader.fetch(FetchDescriptor<BookFolder>()).first { $0.contentKind == "comic" })
        XCTAssertEqual(try reader.fetch(FetchDescriptor<Book>()).first?.folderID, folder.id)
        try FolderChanges.rename(folder.id, to: "新系列", in: storage)
        XCTAssertEqual(try ModelContext(storage).fetch(FetchDescriptor<BookFolder>()).first { $0.id == folder.id }?.name, "新系列")
        try LibraryChanges.delete(books: [], folders: [folder.id], in: storage)
        let check = ModelContext(storage)
        XCTAssertNil(try check.fetch(FetchDescriptor<Book>()).first?.folderID)
        XCTAssertEqual(try check.fetch(FetchDescriptor<Book>()).count, 1)
        XCTAssertEqual(try check.fetch(FetchDescriptor<BookFolder>()).map(\.id), [bookFolder.id])
    }
    func testFolderCreationAndMoveRollBackOnSaveFailure() throws {
        enum Injected: Error { case failure }
        let storage = try container()
        let context = ModelContext(storage)
        let comic = Book(fileHash: "comic", title: "漫画", contentKind: "comic")
        let folder = BookFolder(name: "漫画夹", contentKind: "comic")
        context.insert(comic)
        context.insert(folder)
        try context.save()
        XCTAssertThrowsError(try FolderChanges.create("失败", kind: "comic", moving: [comic.id], in: storage,
                                                     save: { _ in throw Injected.failure }))
        XCTAssertThrowsError(try FolderChanges.move([comic.id], into: folder.id, in: storage,
                                                   save: { _ in throw Injected.failure }))
        let check = ModelContext(storage)
        XCTAssertEqual(try check.fetch(FetchDescriptor<BookFolder>()).count, 1)
        XCTAssertNil(try check.fetch(FetchDescriptor<Book>()).first?.folderID)
    }
    func testFolderWaitOperationsSuspendWhileLibraryLockIsHeld() async throws {
        let storage = try container()
        let context = ModelContext(storage)
        let comic = Book(fileHash: "comic-wait", title: "等待测试", contentKind: "comic")
        let folder = BookFolder(name: "目标系列", contentKind: "comic")
        context.insert(comic)
        context.insert(folder)
        try context.save()

        try LibraryChanges.begin()
        let moveTask = Task { @MainActor in
            try await FolderChanges.waitAndMove([comic.id], into: folder.id, in: storage)
        }
        try await Task.sleep(for: .milliseconds(80))
        // 持锁期间同步接口仍拒绝并发写入（CR-402 保留给明确的接口约束），挂起接口则排队等待而不是报忙。
        XCTAssertThrowsError(try FolderChanges.move([comic.id], into: folder.id, in: storage)) { error in
            guard case LibraryChanges.LibraryError.busy = error else {
                return XCTFail("expected busy, got \(error)")
            }
        }
        XCTAssertNil(try ModelContext(storage).fetch(FetchDescriptor<Book>()).first { $0.id == comic.id }?.folderID)
        LibraryChanges.end()
        try await moveTask.value
        XCTAssertEqual(
            try ModelContext(storage).fetch(FetchDescriptor<Book>()).first { $0.id == comic.id }?.folderID,
            folder.id
        )
    }
    func testPendingDeletionWaitsForHeldLibraryLockInsteadOfGivingUp() async throws {
        let storage = try container()
        let context = ModelContext(storage)
        let book = Book(fileHash: "delete-wait", title: "等待删除")
        context.insert(book)
        try context.save()
        let id = book.id

        let deletion = PendingDeletion()
        try LibraryChanges.begin()
        deletion.schedule(message: "已删除", bookIDs: [id], delay: .milliseconds(20)) {
            try LibraryChanges.delete(books: [id], in: storage)
        }
        try await Task.sleep(for: .milliseconds(250))
        // 锁仍被占用：条目保持隐藏等待提交，不会因旧的重试次数耗尽而“复活”。
        XCTAssertTrue(deletion.hiddenBookIDs.contains(id))
        XCTAssertEqual(try ModelContext(storage).fetch(FetchDescriptor<Book>()).count, 1)
        LibraryChanges.end()
        for _ in 0 ..< 40 {
            if (try? ModelContext(storage).fetch(FetchDescriptor<Book>()))?.isEmpty == true { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(try ModelContext(storage).fetch(FetchDescriptor<Book>()).isEmpty)
        XCTAssertFalse(deletion.hiddenBookIDs.contains(id))
        XCTAssertNil(deletion.failure)
    }
    func testBangumiQueryNormalizerAndDetailDecoding() throws {
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "[轻之国度]败犬女主太多了！_01"), "败犬女主太多了！")
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "安可短篇集 第02卷 (EPUB)"), "安可短篇集")
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "青春猪头少年 Vol.3"), "青春猪头少年")

        let detailJSON = Data(#"""
        {
          "id": 456789,
          "name": "負けヒロインが多すぎる! SSS",
          "name_cn": "败犬女主太多了！安可短篇集",
          "summary": "收录正篇未提及的日常短篇故事。",
          "date": "2024-03-18",
          "platform": "轻小说",
          "rating": { "score": 7.9 },
          "images": { "large": "http://lain.bgm.tv/pic/cover/l/demo.jpg" },
          "infobox": [
            { "key": "作者", "value": "雨森焚火" },
            { "key": "出版社", "value": [{ "v": "小学馆" }, { "v": "东立出版社" }] },
            { "key": "ISBN", "value": "978-4-09-453180-0" }
          ]
        }
        """#.utf8)

        let detail = try BangumiClient.decodeDetailResponse(detailJSON)
        XCTAssertEqual(detail.id, 456789)
        XCTAssertEqual(detail.displayTitle, "败犬女主太多了！安可短篇集")
        XCTAssertEqual(detail.author, "雨森焚火")
        XCTAssertEqual(detail.publisher, "小学馆 / 东立出版社")
        XCTAssertEqual(detail.publishDate, "2024-03-18")
        XCTAssertEqual(detail.isbn, "978-4-09-453180-0")
        XCTAssertEqual(detail.summary, "收录正篇未提及的日常短篇故事。")
        XCTAssertEqual(detail.coverURL?.absoluteString, "https://lain.bgm.tv/pic/cover/l/demo.jpg")
    }
    func testBangumiSubjectIDAndVolumeExtractionAndRanking() throws {
        // 1) 链接与条目 ID 识别（不误伤短数字书名）
        XCTAssertEqual(BangumiQueryNormalizer.extractSubjectID(from: "https://chii.in/subject/353000"), 353000)
        XCTAssertEqual(BangumiQueryNormalizer.extractSubjectID(from: "https://bgm.tv/subject/353000?from=search"), 353000)
        XCTAssertEqual(BangumiQueryNormalizer.extractSubjectID(from: "bangumi.tv/subject/353000/"), 353000)
        XCTAssertEqual(BangumiQueryNormalizer.extractSubjectID(from: "#353000"), 353000)
        XCTAssertEqual(BangumiQueryNormalizer.extractSubjectID(from: "353000"), 353000)
        XCTAssertNil(BangumiQueryNormalizer.extractSubjectID(from: "1984"))
        XCTAssertNil(BangumiQueryNormalizer.extractSubjectID(from: "86"))
        XCTAssertNil(BangumiQueryNormalizer.extractSubjectID(from: "败犬女主太多了！ 2"))

        // 2) 卷号提取与初始搜索词保留卷号
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "败犬女主太多了！ 2"), 2)
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "败犬女主太多了第二本"), 2)
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "[轻之国度]败犬女主太多了！_02 (EPUB)"), 2)
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "負けヒロインが多すぎる! (2)"), 2)
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "負けヒロインが多すぎる!（２）"), 2)
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "安可短篇集 第十二卷"), 12)
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "青春猪头少年 Vol.3"), 3)
        XCTAssertNil(BangumiQueryNormalizer.extractVolumeNumber(from: "败犬女主太多了！"))
        XCTAssertNil(BangumiQueryNormalizer.extractVolumeNumber(from: "86"))
        XCTAssertNil(BangumiQueryNormalizer.extractVolumeNumber(from: "1984"))
        XCTAssertNil(BangumiQueryNormalizer.extractVolumeNumber(from: "Re:从零开始的异世界生活 8.5"))
        XCTAssertNil(BangumiQueryNormalizer.extractVolumeNumber(from: "命运石之门0"))

        XCTAssertEqual(BangumiQueryNormalizer.initialSearchQuery(from: "[轻之国度]败犬女主太多了！_02 (EPUB)"), "败犬女主太多了！ 2")
        XCTAssertEqual(BangumiQueryNormalizer.initialSearchQuery(from: "败犬女主太多了！"), "败犬女主太多了！")
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "败犬女主太多了第二本"), "败犬女主太多了")
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "败犬女主太多了2"), "败犬女主太多了")
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "命运石之门0"), "命运石之门0")

        // 3) 关联单行本解码与第 2 卷置顶排序
        let searchJSON = Data(#"""
        {
          "data": [
            {
              "id": 343343,
              "name": "負けヒロインが多すぎる!",
              "name_cn": "败犬女主太多了！",
              "summary": "系列简介",
              "date": "2021-07-21",
              "platform": "轻小说",
              "series": true,
              "volumes": 8,
              "rating": { "score": 7.8 },
              "images": { "medium": "https://lain.bgm.tv/pic/cover/m/series.jpg" }
            }
          ]
        }
        """#.utf8)

        let relationsJSON = Data(#"""
        [
          {
            "id": 343344,
            "type": 1,
            "name": "負けヒロインが多すぎる!",
            "name_cn": "败犬女主太多了！ 1",
            "images": { "medium": "https://lain.bgm.tv/pic/cover/m/v1.jpg" },
            "relation": "单行本"
          },
          {
            "id": 353000,
            "type": 1,
            "name": "負けヒロインが多すぎる! (2)",
            "name_cn": "",
            "images": { "medium": "https://lain.bgm.tv/pic/cover/m/v2.jpg" },
            "relation": "单行本"
          },
          {
            "id": 370001,
            "type": 1,
            "name": "負けヒロインが多すぎる! (3)",
            "name_cn": "败犬女主太多了！ 3",
            "images": { "medium": "https://lain.bgm.tv/pic/cover/m/v3.jpg" },
            "relation": "单行本"
          },
          {
            "id": 464376,
            "type": 2,
            "name": "負けヒロインが多すぎる!",
            "name_cn": "败犬女主太多了！",
            "relation": "动画"
          }
        ]
        """#.utf8)

        let searchResults = try BangumiClient.decodeSearchResponse(searchJSON)
        XCTAssertEqual(searchResults.first?.isSeries, true)
        XCTAssertEqual(searchResults.first?.volumeCount, 8)

        let relations = try BangumiClient.decodeRelatedSubjectsResponse(relationsJSON, inheritedPlatform: "轻小说")
        XCTAssertEqual(relations.volumes.map(\.id), [343344, 353000, 370001])
        XCTAssertEqual(relations.volumes[1].volumeNumber, 2)
        XCTAssertEqual(relations.volumes[1].platform, "轻小说")

        let ranked = BangumiClient.mergeAndRankResults(
            searchResults: searchResults,
            expandedVolumes: relations.volumes,
            preferredVolume: 2
        )
        XCTAssertEqual(ranked.first?.id, 353000)
        XCTAssertEqual(ranked.map(\.id), [353000, 343344, 370001, 343343])
    }
    func testBangumiFolderSeriesAndBatchMatching() {
        let novelSeries = BangumiSubjectSummary(
            id: 343343, name: "負けヒロインが多すぎる!", nameCN: "败犬女主太多了！",
            summary: "", date: "", platform: "轻小说", score: 7.8,
            imageURL: nil, largeImageURL: nil, isSeries: true, volumeCount: 8, relationLabel: "系列"
        )
        let comicSeries = BangumiSubjectSummary(
            id: 380000, name: "負けヒロインが多すぎる! @comic", nameCN: "败犬女主太多了！@comic",
            summary: "", date: "", platform: "漫画", score: 7.4,
            imageURL: nil, largeImageURL: nil, isSeries: true, volumeCount: 4, relationLabel: "系列"
        )
        let vol1Unnumbered = BangumiSubjectSummary(
            id: 343344, name: "負けヒロインが多すぎる!", nameCN: "败犬女主太多了！",
            summary: "", date: "", platform: "轻小说", score: nil,
            imageURL: nil, largeImageURL: nil, isSeries: false, relationLabel: "单行本"
        )
        let vol2 = BangumiSubjectSummary(
            id: 353000, name: "負けヒロインが多すぎる! (2)", nameCN: "",
            summary: "", date: "", platform: "轻小说", score: nil,
            imageURL: nil, largeImageURL: nil, isSeries: false, relationLabel: "单行本"
        )
        let vol3 = BangumiSubjectSummary(
            id: 370001, name: "負けヒロインが多すぎる! (3)", nameCN: "败犬女主太多了！ 3",
            summary: "", date: "", platform: "轻小说", score: nil,
            imageURL: nil, largeImageURL: nil, isSeries: false, relationLabel: "单行本"
        )
        let sssSpecial = BangumiSubjectSummary(
            id: 456789, name: "負けヒロインが多すぎる! SSS", nameCN: "败犬女主太多了！安可短篇集",
            summary: "", date: "", platform: "轻小说", score: nil,
            imageURL: nil, largeImageURL: nil, isSeries: false, relationLabel: "单行本"
        )

        // 系列优先排序 & 书库/漫画分区匹配
        XCTAssertEqual(BangumiClient.rankSeriesFirst([vol2, novelSeries, comicSeries]).first?.id, 343343)
        XCTAssertEqual(BangumiVolumeMatcher.pickBestSeries(from: [comicSeries, novelSeries], contentKind: "book")?.id, 343343)
        XCTAssertEqual(BangumiVolumeMatcher.pickBestSeries(from: [novelSeries, comicSeries], contentKind: "comic")?.id, 380000)

        // 第 1 卷无编号推断（不会误把 SSS 当第 1 卷）
        let volumes = [sssSpecial, vol1Unnumbered, vol2, vol3]
        let volumeMap = BangumiVolumeMatcher.resolveVolumeMap(from: volumes)
        XCTAssertEqual(volumeMap[1]?.id, 343344)
        XCTAssertEqual(volumeMap[2]?.id, 353000)
        XCTAssertEqual(volumeMap[3]?.id, 370001)

        // 文件夹内单行本匹配（对应真实命名：第 1 卷无编号，02/03 带编号，SSS 特殊卷）
        let siblings = ["败犬女主太多了！", "败犬女主太多了！ 02", "败犬女主太多了！ 03", "败犬女主太多了！ SSS"]
        XCTAssertEqual(
            BangumiVolumeMatcher.matchBook(title: "败犬女主太多了！", in: volumes, seriesTitle: "败犬女主太多了！", siblingTitles: siblings)?.id,
            343344
        )
        XCTAssertEqual(
            BangumiVolumeMatcher.matchBook(title: "败犬女主太多了！ 02", in: volumes, seriesTitle: "败犬女主太多了！", siblingTitles: siblings)?.id,
            353000
        )
        XCTAssertEqual(
            BangumiVolumeMatcher.matchBook(title: "败犬女主太多了！ 03", in: volumes, seriesTitle: "败犬女主太多了！", siblingTitles: siblings)?.id,
            370001
        )
        XCTAssertEqual(
            BangumiVolumeMatcher.matchBook(title: "败犬女主太多了！ SSS", in: volumes, seriesTitle: "败犬女主太多了！", siblingTitles: siblings)?.id,
            456789
        )

        // 批量合并草稿：不覆盖本地书名/已有作者/已有封面，只补空白字段并记录 bangumiSubjectID
        let detail = BangumiSubjectDetail(
            id: 353000, title: "败犬女主太多了！ 2", originalTitle: "負けヒロインが多すぎる! (2)",
            author: "雨森焚火", publisher: "小学馆", publishDate: "2021-11-18",
            isbn: "978-4-09-453041-4", summary: "第二卷简介", platform: "轻小说",
            score: 8.1, coverURL: nil
        )
        let mergedBook = BangumiVolumeMatcher.mergeBookDraft(
            existing: BookMetadataDraft(title: "本地自定义书名 02", author: "原作者"),
            detail: detail,
            fallbackSeriesName: "败犬女主太多了！",
            hasExistingCover: true,
            downloadedCover: Data([1, 2, 3])
        )
        XCTAssertEqual(mergedBook.title, "本地自定义书名 02")
        XCTAssertEqual(mergedBook.author, "原作者")
        XCTAssertEqual(mergedBook.summary, "第二卷简介")
        XCTAssertEqual(mergedBook.publisher, "小学馆")
        XCTAssertEqual(mergedBook.series, "败犬女主太多了！")
        XCTAssertEqual(mergedBook.bangumiSubjectID, 353000)
        XCTAssertNil(mergedBook.coverData)

        // 设置内搜索可直达批量刮削入口
        XCTAssertEqual(SettingsSearchIndex.search("刮削").first?.destination, .storage)
        XCTAssertEqual(SettingsSearchIndex.search("bangumi").first?.destination, .storage)
    }
    func testFolderMetadataUpdateClearAndScrapedDetection() throws {
        let container = try self.container()
        let context = ModelContext(container)
        let folder = BookFolder(name: "败犬女主太多了！", contentKind: "book")
        let book = Book(fileHash: "hash-makeine-2", title: "败犬女主太多了！ 02")
        context.insert(folder)
        context.insert(book)
        try context.save()

        XCTAssertFalse(folder.hasScrapedMetadata)
        XCTAssertFalse(book.hasScrapedMetadata)

        let folderDraft = FolderMetadataDraft(
            name: "败犬女主太多了！",
            author: "雨森焚火",
            publisher: "小学馆",
            platform: "轻小说",
            summary: "系列简介内容",
            bangumiScore: 7.8,
            bangumiSubjectID: 343343
        )
        try FolderChanges.updateMetadata(folder.id, draft: folderDraft, in: container)

        let verifyContext = ModelContext(container)
        let updatedFolder = try XCTUnwrap(verifyContext.fetch(FetchDescriptor<BookFolder>()).first { $0.id == folder.id })
        XCTAssertTrue(updatedFolder.hasScrapedMetadata)
        XCTAssertEqual(updatedFolder.author, "雨森焚火")
        XCTAssertEqual(updatedFolder.publisher, "小学馆")
        XCTAssertEqual(updatedFolder.platform, "轻小说")
        XCTAssertEqual(updatedFolder.summary, "系列简介内容")
        XCTAssertEqual(updatedFolder.bangumiScore, 7.8)
        XCTAssertEqual(updatedFolder.bangumiSubjectID, 343343)

        try FolderChanges.clearMetadata(folder.id, in: container)
        let clearedFolder = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<BookFolder>()).first { $0.id == folder.id })
        XCTAssertFalse(clearedFolder.hasScrapedMetadata)
        XCTAssertEqual(clearedFolder.name, "败犬女主太多了！")

        var bookDraft = BookMetadataDraft(book: book)
        bookDraft.bangumiSubjectID = 353000
        bookDraft.seriesIndex = "2"
        bookDraft.subjects = "轻小说，校园、恋爱, 轻小说"
        try BookMetadataChanges.save(bookID: book.id, draft: bookDraft, in: container)
        let updatedBook = try XCTUnwrap(ModelContext(container).fetch(FetchDescriptor<Book>()).first { $0.id == book.id })
        XCTAssertTrue(updatedBook.hasScrapedMetadata)
        XCTAssertEqual(updatedBook.bangumiSubjectID, 353000)
        XCTAssertEqual(updatedBook.seriesIndex, "2")
        XCTAssertEqual(updatedBook.subjectList, ["轻小说", "校园", "恋爱"])
    }
    func testBangumiSearchPaginationDecoding() throws {
        let firstPageJSON = Data(#"""
        {
          "total": 45,
          "limit": 25,
          "offset": 0,
          "data": [
            { "id": 1001, "name": "Test Book 1", "name_cn": "测试书 1", "platform": "轻小说" },
            { "id": 1002, "name": "Test Book 2", "name_cn": "测试书 2", "platform": "轻小说" }
          ]
        }
        """#.utf8)
        let firstPage = try BangumiClient.decodeSearchPageResponse(firstPageJSON, offset: 0)
        XCTAssertEqual(firstPage.items.count, 2)
        XCTAssertEqual(firstPage.total, 45)
        XCTAssertEqual(firstPage.nextOffset, 2)
        XCTAssertTrue(firstPage.hasMore)

        let lastPage = try BangumiClient.decodeSearchPageResponse(firstPageJSON, offset: 43)
        XCTAssertEqual(lastPage.total, 45)
        XCTAssertEqual(lastPage.nextOffset, 45)
        XCTAssertFalse(lastPage.hasMore)

        // 无「第」前缀的卷号格式与括号书名格式（如 "[Kmoe][戰略情人]卷01"）
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "青春之箱 01卷"), 1)
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "青春之箱02册"), 2)
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "青春之箱 12集"), 12)
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "青春之箱 01卷"), "青春之箱")

        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "[Kmoe][戰略情人]卷01"), "戰略情人")
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "[Kmoe][戰略情人]卷01"), 1)
        XCTAssertEqual(BangumiQueryNormalizer.initialSearchQuery(from: "[Kmoe][戰略情人]卷01"), "戰略情人 1")
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "[Vol.moe][青之箱]卷12"), "青之箱")
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "[Vol.moe][青之箱]卷12"), 12)
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "[Kmoe][青春之箱][三浦糀]卷02"), "青春之箱")
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "[戰略情人]卷01"), "戰略情人")
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "[Kmoe][戰略情人][03]"), "戰略情人")
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "[Kmoe][戰略情人][03]"), 3)
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "[Kmoe][戰略情人]01"), "戰略情人")
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "[Kmoe][戰略情人]01"), 1)
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "[某汉化组][戰略情人]卷01(完)"), "戰略情人")
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "[某汉化组][戰略情人]卷01(完)"), 1)
        XCTAssertEqual(BangumiQueryNormalizer.normalizedQuery(from: "敗犬女主太多了！ 卷02"), "敗犬女主太多了！")
        XCTAssertEqual(BangumiQueryNormalizer.extractVolumeNumber(from: "敗犬女主太多了！ 卷02"), 2)

        let aonohakoVolumes = [
            BangumiSubjectSummary(
                id: 344001, name: "アオのハコ (1)", nameCN: "青之箱 (1)",
                summary: "", date: "", platform: "漫画", score: nil,
                imageURL: nil, largeImageURL: nil, isSeries: false, volumeCount: nil, relationLabel: "单行本"
            ),
            BangumiSubjectSummary(
                id: 344002, name: "アオのハコ (2)", nameCN: "青之箱 (2)",
                summary: "", date: "", platform: "漫画", score: nil,
                imageURL: nil, largeImageURL: nil, isSeries: false, volumeCount: nil, relationLabel: "单行本"
            )
        ]
        let siblings = ["青春之箱", "青春之箱 02卷"]
        XCTAssertEqual(
            BangumiVolumeMatcher.matchBook(
                title: "青春之箱",
                in: aonohakoVolumes,
                seriesTitle: "青之箱",
                siblingTitles: siblings
            )?.id,
            344001
        )
        XCTAssertEqual(
            BangumiVolumeMatcher.matchBook(
                title: "青春之箱 02卷",
                in: aonohakoVolumes,
                seriesTitle: "青之箱",
                siblingTitles: siblings
            )?.id,
            344002
        )
    }
    // MARK: - 原子导入、删除与批量重试
    func testImportStagesWithoutTouchingOriginal() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = directory.appendingPathComponent("original.epub")
        let data = Data("unchanged".utf8)
        try data.write(to: original)
        let staged = try await BookStorage.stageImport(original)
        defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
        XCTAssertNotEqual(original, staged)
        XCTAssertEqual(try Data(contentsOf: original), data)
        XCTAssertEqual(try Data(contentsOf: staged), data)
    }
    func testBatchProgressAppearsBeforeProcessingAndContinuesAfterFailure() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let files = ["broken1.epub", "broken2.epub"].map { directory.appendingPathComponent($0) }
        for file in files { try Data("Invalid EPUB".utf8).write(to: file) }
        let model = ShelfModel()
        let container = try container()
        let context = ModelContext(container)
        model.enqueue(files, in: .books, context: context)
        XCTAssertNotNil(model.progress)
        XCTAssertEqual(model.progress?.total, 2)
        for _ in 0..<200 {
            if model.progress == nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertNil(model.progress)
        XCTAssertTrue(model.report?.summary.contains("2 本失败") == true)
        XCTAssertEqual(model.report?.retryItems.count, 2)
        model.retryFailures(context: context)
        XCTAssertEqual(model.progress?.completed, 0)
        XCTAssertEqual(model.progress?.total, 2)
        for _ in 0..<200 {
            if model.progress == nil { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(model.report?.failures.count, 2)
        XCTAssertTrue(files.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertEqual(try context.fetch(FetchDescriptor<Book>()).count, 0)
    }
    func testImportProgressAndSummaryFormatting() {
        let progress = ShelfModel.ImportProgress(
            completed: 2,
            total: 10,
            section: .books,
            filename: "sample.epub",
            itemFraction: 0.5
        )
        XCTAssertEqual(progress.currentIndex, 3)
        XCTAssertEqual(progress.subtitle, "正在导入书籍（3/10）")
        XCTAssertEqual(progress.percent, 25)

        let cloud = ShelfModel.ImportProgress(
            completed: 0,
            total: 4,
            section: .comics,
            filename: "vol1.pdf",
            itemFraction: 0.4,
            detail: "正在下载"
        )
        XCTAssertEqual(cloud.subtitle, "正在下载（1/4）")
        XCTAssertEqual(cloud.percent, 10)

        let cleanSummary = ShelfModel.ImportSummary(
            imported: 10, repaired: 0, duplicates: 0, failed: 0, cancelled: 0
        )
        XCTAssertEqual(cleanSummary.title, "导入完成")
        XCTAssertEqual(cleanSummary.message, "成功 10 本，失败 0 本")

        let mixedSummary = ShelfModel.ImportSummary(
            imported: 6, repaired: 1, duplicates: 2, failed: 1, cancelled: 0
        )
        XCTAssertEqual(mixedSummary.message, "成功 6 本，修复 1 本，跳过重复 2 本，失败 1 本")
    }
    func testRetryOnlyIncludesAccessibleFailuresAndKeepsSections() {
        let list = (0..<8).map { index in
            ShelfModel.ImportFailure(name: "\(index).epub", reason: "模拟失败",
                item: .init(source: .local(URL(fileURLWithPath: "/\(index).epub")),
                            section: index == 1 ? .comics : .books),
                needsReselection: index == 0)
        }
        let report = ShelfModel.ImportReport(summary: "", failures: list)
        XCTAssertEqual(report.failures.count, 8)
        XCTAssertEqual(report.retryItems.count, 7)
        XCTAssertEqual(report.retryItems.first?.section, .comics)
    }
    func testSharedDeletionAndSaveFailureProtectOriginal() async throws {
        try await isolated { root in
            let source = root.appendingPathComponent("sample.epub")
            try EPUBFixture.write(at: source, deflate: false)
            let hash = try await BookStorage.sha256(of: source)
            let files = LibraryFiles()
            _ = try await files.installBook(source, hash: hash, format: "epub", copy: true)
            files.commit()
            let storage = try container()
            let context = ModelContext(storage)
            let a = Book(fileHash: hash, title: "Text")
            let b = Book(fileHash: hash, title: "Comic", totalProgression: 0.8, contentKind: "comic")
            context.insert(a); context.insert(b)
            context.insert(ReadingRecord(bookID: a.id, bookTitle: a.title, day: .now, duration: 60))
            try context.save()
            XCTAssertThrowsError(try LibraryChanges.delete(books: [a.id], in: storage, save: { _ in throw Failure.injected }))
            XCTAssertEqual(try ModelContext(storage).fetch(FetchDescriptor<Book>()).count, 2)
            let original = BookStorage.fileURL(forHash: hash)
            XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
            try LibraryChanges.delete(books: [a.id], in: storage)
            XCTAssertEqual(try ModelContext(storage).fetch(FetchDescriptor<Book>()).count, 1)
            XCTAssertEqual(try ModelContext(storage).fetch(FetchDescriptor<ReadingRecord>()).count, 0)
            XCTAssertEqual(try Data(contentsOf: original), try Data(contentsOf: source))
            XCTAssertEqual(try ModelContext(storage).fetch(FetchDescriptor<Book>()).first?.totalProgression, 0.8)
            try LibraryChanges.delete(books: [b.id], in: storage)
            XCTAssertFalse(FileManager.default.fileExists(atPath: original.path))
        }
    }
    func testSameEPUBImportsIntoBothSectionsAndSurvivorCanExport() async throws {
        try await isolated { root in
            let storage = try container()
            let context = ModelContext(storage)
            let file = root.appendingPathComponent("source.epub")
            try EPUBFixture.write(at: file, deflate: true)
            _ = try await BookImporter(context: context).importBook(from: file)
            try EPUBFixture.write(at: file, deflate: true)
            _ = try await ComicImporter(context: context).importComic(from: file)
            let records = try ModelContext(storage).fetch(FetchDescriptor<Book>())
            XCTAssertEqual(records.count, 2)
            let text = try XCTUnwrap(records.first { $0.contentKind == "book" })
            let comic = try XCTUnwrap(records.first { $0.contentKind == "comic" })
            XCTAssertEqual(text.fileHash, comic.fileHash)
            try LibraryChanges.delete(books: [text.id], in: storage)
            let backup = try LibraryBackup(context: ModelContext(storage))
            let folder = try await backup.export()
            defer { try? FileManager.default.removeItem(at: folder) }
            let read = try await LibraryBackup.read(folder)
            XCTAssertEqual(read.entries.count, 1)
            let original = BookStorage.fileURL(forHash: comic.fileHash)
            let source = try await ComicCache.open(file: original, hash: comic.fileHash, count: comic.pageCount)
            XCTAssertEqual(source.pageCount, 3)
        }
    }
    func testFailedImportDoesNotLeakFilesOrSaveIntoNextBook() async throws {
        try await isolated { root in
            let file = root.appendingPathComponent("first.epub")
            try EPUBFixture.write(at: file, deflate: false)
            let hash = try await BookStorage.sha256(of: file)
            let storage = try container()
            let context = ModelContext(storage)
            do {
                _ = try await ComicImporter(context: context, commit: { _ in throw Failure.injected }).importComic(from: file)
                XCTFail("Expected failure")
            } catch {}
            XCTAssertEqual(try ModelContext(storage).fetch(FetchDescriptor<Book>()).count, 0)
            XCTAssertFalse(FileManager.default.fileExists(atPath: BookStorage.fileURL(forHash: hash).path))
            XCTAssertFalse(FileManager.default.fileExists(atPath: BookStorage.comicPagesDirectory(forHash: hash).path))
            try EPUBFixture.write(at: file, deflate: false)
            _ = try await ComicImporter(context: context).importComic(from: file)
            XCTAssertEqual(try ModelContext(storage).fetch(FetchDescriptor<Book>()).count, 1)
        }
    }

    /// 兼容性回归：用冻结的 V1 模型以无 VersionedSchema 容器落盘写入 Book / BookFolder / ReadingRecord（不含 V2 新增 7 列），
    /// 再用 `InterLineModelContainer`（InterLineSchemaV2 + InterLineMigrationPlan）打开同一 SQLite 文件，
    /// 确保旧版无版本数据库 100% 无损迁移至 V2、零报错且字段完整。
    func testSwiftDataV1SchemaOpensLegacyUnversionedStoreLosslessly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("interline-schema-v1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let storeURL = dir.appendingPathComponent("legacy.store")

        let folderID = UUID()
        let bookID = UUID()
        let comicID = UUID()

        do {
            let legacyConfig = ModelConfiguration(url: storeURL)
            let legacyContainer = try ModelContainer(
                for: InterLineSchemaV1.Book.self, InterLineSchemaV1.ReadingRecord.self, InterLineSchemaV1.BookFolder.self,
                configurations: legacyConfig
            )
            let ctx = ModelContext(legacyContainer)
            let folder = InterLineSchemaV1.BookFolder(id: folderID, name: "约会大作战", contentKind: "book")
            let textBook = InterLineSchemaV1.Book(
                id: bookID,
                fileHash: "legacy-hash-book",
                title: "安可短篇集 1",
                author: "橘公司",
                totalProgression: 0.42,
                folderID: folderID,
                fileFormat: "epub",
                contentKind: "book",
                series: "DATE A LIVE",
                bangumiSubjectID: 12345
            )
            let comicBook = InterLineSchemaV1.Book(
                id: comicID,
                fileHash: "legacy-hash-comic",
                title: "漫画卷 1",
                fileFormat: "pdf",
                contentKind: "comic",
                currentPageIndex: 12,
                pageCount: 165
            )
            let record = InterLineSchemaV1.ReadingRecord(bookID: bookID, bookTitle: textBook.title, day: .now, duration: 360)
            ctx.insert(folder)
            ctx.insert(textBook)
            ctx.insert(comicBook)
            ctx.insert(record)
            try ctx.save()
        }

        let versionedContainer = try InterLineModelContainer.make(url: storeURL)
        let readCtx = ModelContext(versionedContainer)
        let books = try readCtx.fetch(FetchDescriptor<Book>())
        let folders = try readCtx.fetch(FetchDescriptor<BookFolder>())
        let records = try readCtx.fetch(FetchDescriptor<ReadingRecord>())

        XCTAssertEqual(books.count, 2)
        XCTAssertEqual(folders.count, 1)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(folders.first?.id, folderID)
        XCTAssertEqual(records.first?.duration, 360)

        let loadedText = try XCTUnwrap(books.first { $0.id == bookID })
        XCTAssertEqual(loadedText.resolvedContentKind, .book)
        XCTAssertEqual(loadedText.resolvedFileFormat, .epub)
        XCTAssertEqual(loadedText.totalProgression, 0.42, accuracy: 1e-4)
        XCTAssertEqual(loadedText.bangumiSubjectID, 12345)
        XCTAssertNil(loadedText.progressUpdatedAt)
        XCTAssertNil(loadedText.bookmarkTombstones)
        XCTAssertNil(loadedText.currentPageOffsetFraction)
        XCTAssertNil(loadedText.bangumiMatchConfirmed)
        XCTAssertNil(loadedText.bangumiMatchSource)
        XCTAssertTrue(loadedText.isBangumiConfirmed)

        let loadedComic = try XCTUnwrap(books.first { $0.id == comicID })
        XCTAssertEqual(loadedComic.resolvedContentKind, .comic)
        XCTAssertEqual(loadedComic.resolvedFileFormat, .pdf)
        XCTAssertEqual(loadedComic.currentPageIndex, 12)
        XCTAssertEqual(loadedComic.pageCount, 165)

        // 同时验证内存测试工厂容器工作正常。
        let inMemory = try InterLineModelContainer.make(inMemory: true)
        XCTAssertEqual(try ModelContext(inMemory).fetch(FetchDescriptor<Book>()).count, 0)
    }

    /// 跨版本迁移回归：模拟现网 v1.6.0–v1.7.1 携带 `InterLineSchemaV1` 版本哈希落盘的 SQLite 数据库，
    /// 再由 `InterLineModelContainer.make(url:)` 执行 V1 → V2 轻量迁移并验证新旧字段完整读写。
    func testSwiftDataVersionedV1StoreMigratesLightweightToV2Losslessly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("interline-schema-v1-to-v2-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let v1StoreURL = dir.appendingPathComponent("v1.store")

        let folderID = UUID()
        let bookID = UUID()
        let comicID = UUID()

        do {
            let v1Schema = Schema(versionedSchema: InterLineSchemaV1.self)
            let v1Container = try ModelContainer(
                for: v1Schema,
                configurations: [ModelConfiguration(schema: v1Schema, url: v1StoreURL)]
            )
            let ctx = ModelContext(v1Container)
            let folder = InterLineSchemaV1.BookFolder(
                id: folderID,
                name: "冻结 V1 书夹",
                contentKind: "book",
                bangumiSubjectID: 9988
            )
            let textBook = InterLineSchemaV1.Book(
                id: bookID,
                fileHash: "v1-hash-book",
                title: "旧版文字书",
                author: "作者甲",
                totalProgression: 0.55,
                folderID: folderID,
                fileFormat: "epub",
                contentKind: "book",
                wordCount: 42000,
                bangumiSubjectID: 1001
            )
            let comicBook = InterLineSchemaV1.Book(
                id: comicID,
                fileHash: "v1-hash-comic",
                title: "旧版漫画",
                fileFormat: "pdf",
                contentKind: "comic",
                currentPageIndex: 18,
                pageCount: 120
            )
            let record = InterLineSchemaV1.ReadingRecord(bookID: bookID, bookTitle: textBook.title, day: .now, duration: 900)
            ctx.insert(folder)
            ctx.insert(textBook)
            ctx.insert(comicBook)
            ctx.insert(record)
            try ctx.save()
        }

        do {
            let migratedContainer = try InterLineModelContainer.make(url: v1StoreURL)
            let readCtx = ModelContext(migratedContainer)
            let books = try readCtx.fetch(FetchDescriptor<Book>())
            let folders = try readCtx.fetch(FetchDescriptor<BookFolder>())
            let records = try readCtx.fetch(FetchDescriptor<ReadingRecord>())

            XCTAssertEqual(books.count, 2)
            XCTAssertEqual(folders.count, 1)
            XCTAssertEqual(records.count, 1)
            XCTAssertEqual(records.first?.duration, 900)

            let loadedFolder = try XCTUnwrap(folders.first { $0.id == folderID })
            XCTAssertEqual(loadedFolder.name, "冻结 V1 书夹")
            XCTAssertEqual(loadedFolder.bangumiSubjectID, 9988)
            XCTAssertNil(loadedFolder.bangumiMatchConfirmed)
            XCTAssertNil(loadedFolder.bangumiMatchSource)
            XCTAssertTrue(loadedFolder.isBangumiConfirmed)

            let loadedBook = try XCTUnwrap(books.first { $0.id == bookID })
            XCTAssertEqual(loadedBook.title, "旧版文字书")
            XCTAssertEqual(loadedBook.wordCount, 42000)
            XCTAssertEqual(loadedBook.totalProgression, 0.55, accuracy: 1e-4)
            XCTAssertNil(loadedBook.progressUpdatedAt)
            XCTAssertNil(loadedBook.bookmarkTombstones)
            XCTAssertNil(loadedBook.currentPageOffsetFraction)
            XCTAssertNil(loadedBook.bangumiMatchConfirmed)
            XCTAssertNil(loadedBook.bangumiMatchSource)
            XCTAssertTrue(loadedBook.isBangumiConfirmed)

            let loadedComic = try XCTUnwrap(books.first { $0.id == comicID })
            XCTAssertEqual(loadedComic.currentPageIndex, 18)
            XCTAssertEqual(loadedComic.pageCount, 120)

            // 验证迁移后的 V2 新增列可正常写入并持久化。
            loadedBook.currentPageOffsetFraction = 0.64
            loadedBook.bangumiMatchConfirmed = false
            loadedBook.bangumiMatchSource = "auto"
            loadedFolder.bangumiMatchConfirmed = false
            try readCtx.save()
        }

        let reopenedContainer = try InterLineModelContainer.make(url: v1StoreURL)
        let verifyCtx = ModelContext(reopenedContainer)
        let verifiedBook = try XCTUnwrap(verifyCtx.fetch(FetchDescriptor<Book>()).first { $0.id == bookID })
        let verifiedFolder = try XCTUnwrap(verifyCtx.fetch(FetchDescriptor<BookFolder>()).first { $0.id == folderID })
        XCTAssertEqual(verifiedBook.currentPageOffsetFraction ?? -1, 0.64, accuracy: 1e-4)
        XCTAssertEqual(verifiedBook.bangumiMatchConfirmed, false)
        XCTAssertEqual(verifiedBook.bangumiMatchSource, "auto")
        XCTAssertFalse(verifiedBook.isBangumiConfirmed)
        XCTAssertEqual(verifiedFolder.bangumiMatchConfirmed, false)
        XCTAssertFalse(verifiedFolder.isBangumiConfirmed)
    }

    // MARK: - CR-351 同一文件内容按书籍 ID 隔离封面
    func testSameHashBooksKeepIndependentCoversThroughDeleteAndBackup() async throws {
        try await isolated { _ in
            // 两个条目共享同一内容哈希，但格式与书籍 ID 不同；restore 会校验 sha256(file) == hash。
            let sharedHash = SHA256.hash(data: Data("shared-content".utf8))
                .map { String(format: "%02x", $0) }.joined()
            let epubPayload = Data("shared-content".utf8)
            let pdfPayload = Data("shared-content".utf8)
            try BookStorage.ensureDirectories()
            let epubURL = BookStorage.fileURL(forHash: sharedHash, fileFormat: "epub")
            let pdfURL = BookStorage.fileURL(forHash: sharedHash, fileFormat: "pdf")
            try epubPayload.write(to: epubURL)
            try pdfPayload.write(to: pdfURL)
            defer {
                try? FileManager.default.removeItem(at: epubURL)
                try? FileManager.default.removeItem(at: pdfURL)
            }

            let source = try container()
            let context = ModelContext(source)
            let book = Book(
                fileHash: sharedHash,
                title: "同一内容的 EPUB",
                hasCover: true,
                fileFormat: "epub",
                contentKind: "book"
            )
            let comic = Book(
                fileHash: sharedHash,
                title: "同一内容的 PDF 漫画",
                hasCover: true,
                fileFormat: "pdf",
                contentKind: "comic"
            )
            context.insert(book)
            context.insert(comic)
            let epubCover = solidImage(color: .systemRed).pngData()!
            let comicCover = solidImage(color: .systemBlue).pngData()!
            let files = LibraryFiles()
            XCTAssertTrue(files.addCover(epubCover, hash: sharedHash, bookID: book.id))
            XCTAssertTrue(files.addCover(comicCover, hash: sharedHash, bookID: comic.id))
            files.commit()
            try context.save()

            XCTAssertNotEqual(BookStorage.coverURL(for: book.id), BookStorage.coverURL(for: comic.id))
            XCTAssertEqual(try Data(contentsOf: BookStorage.coverURL(for: book.id)), epubCover)
            XCTAssertEqual(try Data(contentsOf: BookStorage.coverURL(for: comic.id)), comicCover)

            let backup = try LibraryBackup(context: context)
            let directory = try await backup.export()
            defer { try? FileManager.default.removeItem(at: directory) }
            XCTAssertEqual(
                try Data(contentsOf: directory.appendingPathComponent("\(book.id.uuidString).jpg")),
                epubCover
            )
            XCTAssertEqual(
                try Data(contentsOf: directory.appendingPathComponent("\(comic.id.uuidString).jpg")),
                comicCover
            )

            let target = try container()
            _ = try await LibraryBackup.restore(from: directory, container: target, reloadDefaults: {})
            let restoredContext = ModelContext(target)
            let restoredBooks = try restoredContext.fetch(FetchDescriptor<Book>())
            let restoredBook = try XCTUnwrap(restoredBooks.first { $0.id == book.id })
            let restoredComic = try XCTUnwrap(restoredBooks.first { $0.id == comic.id })
            XCTAssertTrue(restoredBook.hasCover)
            XCTAssertTrue(restoredComic.hasCover)
            XCTAssertEqual(try Data(contentsOf: BookStorage.coverURL(for: restoredBook.id)), epubCover)
            XCTAssertEqual(try Data(contentsOf: BookStorage.coverURL(for: restoredComic.id)), comicCover)

            try LibraryChanges.delete(books: [book.id], in: source)
            XCTAssertFalse(FileManager.default.fileExists(atPath: BookStorage.coverURL(for: book.id).path))
            XCTAssertTrue(FileManager.default.fileExists(atPath: BookStorage.coverURL(for: comic.id).path))
            XCTAssertEqual(try Data(contentsOf: BookStorage.coverURL(for: comic.id)), comicCover)
            XCTAssertTrue(FileManager.default.fileExists(atPath: epubURL.path))
        }
    }

    // MARK: - CR-417 字数备份、解除刮削关联与旧备份兼容

    @MainActor
    func testCR417BackupKeepsWordCountSupportsClearingAssociationAndLegacyDecoding() throws {
        let container = try InterLineModelContainer.make(inMemory: true)
        let context = ModelContext(container)
        let book = Book(
            fileHash: String(repeating: "cd", count: 32),
            title: "字数书",
            author: "作者",
            fileFormat: "epub",
            contentKind: "book",
            wordCount: 12345,
            bangumiSubjectID: 42,
            bangumiMatchConfirmed: true,
            bangumiMatchSource: "manual"
        )
        context.insert(book)
        try context.save()

        let backup = try LibraryBackup(context: context)
        XCTAssertEqual(backup.entries.first?.wordCount, 12345)
        XCTAssertEqual(backup.entries.first?.bangumiSubjectID, 42)

        // 旧备份缺少 wordCount 字段时应解码为 nil，而不是失败。
        let encoded = try JSONEncoder().encode(backup)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        var entries = try XCTUnwrap(object["entries"] as? [[String: Any]])
        entries[0].removeValue(forKey: "wordCount")
        object["entries"] = entries
        let legacy = try JSONDecoder().decode(LibraryBackup.self, from: try JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(legacy.entries.first?.wordCount)
        try legacy.validateManifest()

        // 显式解除错误刮削关联：三个关联字段一并清空。
        try BookMetadataChanges.save(
            bookID: book.id,
            draft: BookMetadataDraft(book: book),
            in: container,
            clearBangumiAssociation: true
        )
        let verify = ModelContext(container)
        let loaded = try XCTUnwrap(try verify.fetch(FetchDescriptor<Book>()).first { $0.id == book.id })
        XCTAssertNil(loaded.bangumiSubjectID)
        XCTAssertNil(loaded.bangumiMatchConfirmed)
        XCTAssertNil(loaded.bangumiMatchSource)
        XCTAssertEqual(loaded.wordCount, 12345)
    }
}
