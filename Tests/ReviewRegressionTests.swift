import XCTest
import SwiftData
import ReadiumShared
@testable import InterLine

@MainActor
final class ReviewRegressionTests: XCTestCase {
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

    func testEndianReadingKeepsMOBIFieldsBigEndian() {
        let bytes = Data([0x50, 0x4b, 0x03, 0x04])
        XCTAssertEqual(bytes.readUInt32LE(at: 0), 0x04034b50)
        XCTAssertEqual(bytes.readUInt32BE(at: 0), 0x504b0304)
        XCTAssertEqual(bytes.readUInt16LE(at: 0), 0x4b50)
        XCTAssertEqual(bytes.readUInt16BE(at: 0), 0x504b)
    }

    func testStoredAndDeflatedEPUBUseSpineOrderAndExcludeUnusedImages() async throws {
        try await isolated { root in
            for deflate in [false, true] {
                let file = root.appendingPathComponent("test.epub")
                try EPUBFixture.write(at: file, deflate: deflate)
                let cache = root.appendingPathComponent(UUID().uuidString)
                let result = try EPUBImageExtractor.extractImages(from: file, cacheDirectory: cache)
                XCTAssertEqual(result.pages.count, 3)
                XCTAssertEqual(try Data(contentsOf: result.pages[0]), EPUBFixture.png)
                XCTAssertEqual(try Data(contentsOf: result.pages[1]), EPUBFixture.pngA)
                XCTAssertEqual(try Data(contentsOf: result.pages[2]), EPUBFixture.png)
                XCTAssertEqual(result.cover, EPUBFixture.png)
                let hash = try await BookStorage.sha256(of: file)
                let source = try await ComicCache.open(file: file, hash: hash, count: 3)
                XCTAssertEqual(source.pageCount, 3)
                let dir = BookStorage.comicPagesDirectory(forHash: hash)
                let page = dir.appendingPathComponent("000002.png")
                try FileManager.default.removeItem(at: page)
                XCTAssertFalse(ComicCache.valid(dir, hash: hash, count: 3))
                let rebuilt = try await ComicCache.open(file: file, hash: hash, count: 3)
                XCTAssertEqual(rebuilt.pageCount, 3)
                XCTAssertTrue(ComicCache.valid(dir, hash: hash, count: 3))
            }
        }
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

    func testRestoreToCleanRootAndRepairMissingBookPreservesProgress() async throws {
        try await isolated { root in
            let file = root.appendingPathComponent("source.epub")
            try EPUBFixture.write(at: file, deflate: false)
            let hash = try await BookStorage.sha256(of: file)
            let files = LibraryFiles()
            _ = try await files.installBook(file, hash: hash, format: "epub", copy: true)
            files.commit()
            let storage = try container()
            let context = ModelContext(storage)
            let book = Book(fileHash: hash, title: "Text", totalProgression: 0.8)
            context.insert(book)
            try context.save()
            let backup = try LibraryBackup(context: context)
            let folder = try await backup.export()
            defer { try? FileManager.default.removeItem(at: folder) }
            let clean = root.appendingPathComponent("clean")
            let target = try container()
            try await BookStorage.$testRoot.withValue(clean) {
                do {
                    _ = try await LibraryBackup.restore(from: folder, container: target, commit: { _ in throw Failure.injected })
                    XCTFail("Expected failure")
                } catch {}
                XCTAssertFalse(FileManager.default.fileExists(atPath: BookStorage.fileURL(forHash: hash).path))
                _ = try await LibraryBackup.restore(from: folder, container: target)
                let url = BookStorage.fileURL(forHash: hash)
                XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: file))
                try FileManager.default.removeItem(at: url)
                _ = try await LibraryBackup.restore(from: folder, container: target)
                XCTAssertEqual(try ModelContext(target).fetch(FetchDescriptor<Book>()).first?.totalProgression, 0.8)
                XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: file))
            }
            try FileManager.default.removeItem(at: BookStorage.fileURL(forHash: hash))
            let copy = root.appendingPathComponent("again.epub")
            try FileManager.default.copyItem(at: file, to: copy)
            let result = try await BookImporter(context: context).importBook(from: copy)
            guard case .repaired = result else { return XCTFail("Expected repair") }
            XCTAssertEqual(try ModelContext(storage).fetch(FetchDescriptor<Book>()).first?.totalProgression, 0.8)
        }
    }

    func testSessionSplitsAtMidnightAndRetryDoesNotDoubleCount() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 23, minute: 55))!
        let session = ReadingSession()
        session.resume(at: start)
        session.pause(at: start.addingTimeInterval(900))
        XCTAssertEqual(session.durations(calendar: calendar).values.sorted(), [300, 600])
        session.pause(at: start.addingTimeInterval(1200))
        let storage = try container()
        let context = ModelContext(storage)
        let book = Book(fileHash: "test", title: "Comic", locatorJSON: Data("old".utf8), contentKind: "comic")
        context.insert(book)
        try context.save()
        XCTAssertThrowsError(try session.save(book: book, context: context, locator: Data("new".utf8),
                                              commit: { _ in throw Failure.injected }))
        XCTAssertEqual(book.locatorJSON, Data("old".utf8))
        try session.save(book: book, context: context)
        try session.save(book: book, context: context)
        let records = try ModelContext(storage).fetch(FetchDescriptor<ReadingRecord>())
        XCTAssertEqual(records.reduce(0) { $0 + $1.duration }, 900)
    }

    func testEverySpreadChangesOnceAndLastSpreadAlreadyIncludesLastPage() {
        for count in 1...100 {
            for cover in [false, true] {
                let layout = ComicSpread(count: count, double: true, coverAlone: cover)
                var page = 0
                var visited = Set<Int>()
                while visited.insert(page).inserted {
                    let current = layout.pages(at: page)
                    let next = layout.target(from: page, forward: true)
                    if current.last == count - 1 {
                        XCTAssertEqual(next, page)
                        break
                    }
                    XCTAssertNotEqual(current, layout.pages(at: next))
                    page = next
                }
                XCTAssertEqual(layout.pages(at: page).last, count - 1)
            }
        }
    }
}
