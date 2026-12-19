import XCTest
import ReadiumShared
import SwiftData
@testable import InterLine

@MainActor
final class ComicFolderAndContentsTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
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

    func testBackupPreservesComicFolderKindAndDecodesLegacyFolders() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await BookStorage.$testRoot.withValue(root) {
            let storage = try container()
            let context = ModelContext(storage)
            let source = root.appendingPathComponent("source.epub")
            try EPUBFixture.write(at: source, deflate: false)
            let hash = try await BookStorage.sha256(of: source)
            try BookStorage.ensureDirectories()
            try FileManager.default.copyItem(at: source, to: BookStorage.fileURL(forHash: hash))
            let folder = BookFolder(name: "漫画系列", contentKind: "comic")
            let comic = Book(fileHash: hash, title: "漫画", folderID: folder.id, contentKind: "comic")
            context.insert(folder)
            context.insert(comic)
            try context.save()
            let backup = try LibraryBackup(context: context)
            let directory = try await backup.export()
            defer { try? FileManager.default.removeItem(at: directory) }
            let target = try container()
            _ = try await LibraryBackup.restore(from: directory, container: target)
            let check = ModelContext(target)
            XCTAssertEqual(try check.fetch(FetchDescriptor<BookFolder>()).first?.contentKind, "comic")
            XCTAssertEqual(try check.fetch(FetchDescriptor<Book>()).first?.folderID, folder.id)
            let legacy = Data("{\"id\":\"\(UUID().uuidString)\",\"name\":\"旧书夹\",\"created\":0}".utf8)
            XCTAssertNil(try JSONDecoder().decode(LibraryBackup.Folder.self, from: legacy).kind)
        }
    }

    private func entry(_ href: String, _ title: String, depth: Int = 0) throws -> TOCEntry {
        TOCEntry(title: title, link: Link(href: href, title: title), depth: depth)
    }

    func testContentsSelectOnlyOneChapterAndPreferFragment() throws {
        let parent = try entry("chapter.xhtml", "第一章")
        let child = try entry("chapter.xhtml#second", "第二节", depth: 1)
        let encoded = try entry("next%20chapter.xhtml", "下一章")
        let entries = [parent, child, encoded]
        let locator = Locator(href: try XCTUnwrap(AnyURL(string: "chapter.xhtml")), mediaType: .xhtml,
                              title: "第一章", locations: .init(fragments: ["second"]))
        XCTAssertEqual(ReaderContentsIndex.currentEntry(in: entries, locator: locator)?.id, child.id)
        let byTitle = Locator(href: try XCTUnwrap(AnyURL(string: "chapter.xhtml")), mediaType: .xhtml, title: "第二节")
        XCTAssertEqual(ReaderContentsIndex.currentEntry(in: entries, locator: byTitle)?.id, child.id)
        let byPath = Locator(href: try XCTUnwrap(AnyURL(string: "next%20chapter.xhtml")), mediaType: .xhtml)
        XCTAssertEqual(ReaderContentsIndex.currentEntry(in: entries, locator: byPath)?.id, encoded.id)
        XCTAssertNil(ReaderContentsIndex.currentEntry(in: entries, locator: nil))
        XCTAssertNil(ReaderContentsIndex.currentEntry(in: [], locator: locator))
    }
}
