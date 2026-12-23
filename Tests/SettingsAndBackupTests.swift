import XCTest
import SwiftData
@testable import InterLine

@MainActor
final class SettingsAndBackupTests: XCTestCase {
    private func container() throws -> ModelContainer {
        try ModelContainer(for: Book.self, ReadingRecord.self, BookFolder.self,
                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
    }

    func testExistingSettingsDecodeWithoutImportedFont() throws {
        let data = Data(#"{"theme":"dark","fontSize":1.2,"pageMargins":1.4,"scroll":false,"usePublisherStyles":false,"font":"serif","cjkEnhancement":true}"#.utf8)
        let settings = try JSONDecoder().decode(ReaderSettings.self, from: data)
        XCTAssertEqual(settings.theme, .dark)
        XCTAssertEqual(settings.fontSize, 1.2)
        XCTAssertNil(settings.importedFont)
    }

    func testSingleBookOverrideAndReset() throws {
        let defaults = UserDefaults.standard.data(forKey: "reader.settings.v2")
        defer { UserDefaults.standard.set(defaults, forKey: "reader.settings.v2") }
        let shared = ReaderSettingsStore()
        shared.settings.fontSize = 1
        let book = Book(fileHash: "test", title: "Test")
        let local = ReaderSettingsStore(book: book, shared: shared)
        local.setIndependent(true)
        local.settings.fontSize = 1.8
        XCTAssertEqual(shared.settings.fontSize, 1)
        XCTAssertNotNil(book.readingPreferences)
        local.setIndependent(false)
        XCTAssertNil(book.readingPreferences)
        XCTAssertEqual(local.settings.fontSize, 1)
    }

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

    func testBackupRoundTripPreservesDataAndSkipsExisting() async throws {
        let source = try container()
        let context = ModelContext(source)
        let data = Data(UUID().uuidString.utf8)
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try data.write(to: temporary)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let hash = try await BookStorage.sha256(of: temporary)
        try BookStorage.ensureDirectories()
        let file = BookStorage.fileURL(forHash: hash)
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let folder = BookFolder(name: "Test")
        context.insert(folder)
        let book = Book(fileHash: hash, title: "Example", totalProgression: 0.4, folderID: folder.id)
        book.bookmarkData = Data("bookmark".utf8)
        book.readingPreferences = try JSONEncoder().encode(ReaderSettings())
        context.insert(book)
        context.insert(ReadingRecord(bookID: book.id, bookTitle: book.title, day: .now, duration: 90))
        try context.save()
        let backup = try LibraryBackup(context: context)
        let directory = try await backup.export()
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = try container()
        _ = try await LibraryBackup.restore(from: directory, container: target)
        let restoredContext = ModelContext(target)
        let restored = try XCTUnwrap(restoredContext.fetch(FetchDescriptor<Book>()).first)
        XCTAssertEqual(restored.title, book.title)
        XCTAssertEqual(restored.bookmarkData, book.bookmarkData)
        XCTAssertEqual(restored.readingPreferences, book.readingPreferences)
        XCTAssertEqual(restored.folderID, folder.id)
        XCTAssertEqual(try restoredContext.fetch(FetchDescriptor<ReadingRecord>()).count, 1)
        restored.totalProgression = 0.8
        try restoredContext.save()
        _ = try await LibraryBackup.restore(from: directory, container: target)
        let check = ModelContext(target)
        XCTAssertEqual(try check.fetch(FetchDescriptor<Book>()).count, 1)
        XCTAssertEqual(try check.fetch(FetchDescriptor<Book>()).first?.totalProgression, 0.8)
        XCTAssertEqual(try check.fetch(FetchDescriptor<ReadingRecord>()).count, 1)
    }

    func testUnsupportedBackupRejectedBeforeWritingRecords() async throws {
        let source = try container()
        let json = try JSONEncoder().encode(LibraryBackup(context: ModelContext(source)))
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        obj["version"] = 900
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try JSONSerialization.data(withJSONObject: obj).write(to: root.appendingPathComponent("InterLine.json"))
        let target = try container()
        do {
            _ = try await LibraryBackup.restore(from: root, container: target)
            XCTFail("Should reject unsupported backup")
        } catch {
            XCTAssertEqual(try ModelContext(target).fetch(FetchDescriptor<Book>()).count, 0)
        }
    }

    func testVerticalHUDInsetsAreSymmetricAndShrinkWhenHidden() {
        let allVisible = ReaderViewModel.verticalHUDInsets(
            showChapter: true, showProgress: true, showBattery: true, showTime: true
        )
        XCTAssertEqual(allVisible.top, 32)
        XCTAssertEqual(allVisible.bottom, 32)

        let topHidden = ReaderViewModel.verticalHUDInsets(
            showChapter: false, showProgress: true, showBattery: false, showTime: false
        )
        XCTAssertEqual(topHidden.top, 8)
        XCTAssertEqual(topHidden.bottom, 32)

        let allHidden = ReaderViewModel.verticalHUDInsets(
            showChapter: false, showProgress: false, showBattery: false, showTime: false
        )
        XCTAssertEqual(allHidden.top, 8)
        XCTAssertEqual(allHidden.bottom, 8)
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
}
