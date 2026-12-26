import XCTest
import SwiftData
import UIKit
import WebKit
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
        let bottomVisible = ReaderViewModel.verticalHUDInsets(
            showProgress: true, showBattery: true, showTime: true
        )
        XCTAssertEqual(bottomVisible.top, 8)
        XCTAssertEqual(bottomVisible.bottom, 32)

        let onlyProgress = ReaderViewModel.verticalHUDInsets(
            showProgress: true, showBattery: false, showTime: false
        )
        XCTAssertEqual(onlyProgress.top, 8)
        XCTAssertEqual(onlyProgress.bottom, 32)

        let allHidden = ReaderViewModel.verticalHUDInsets(
            showProgress: false, showBattery: false, showTime: false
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

    func testLetterSpacingSettingsClampingAndReset() throws {
        var settings = ReaderSettings()
        XCTAssertFalse(settings.isLetterSpacingEnabled)
        XCTAssertNil(settings.activeLetterSpacing)

        settings.isLetterSpacingEnabled = true
        XCTAssertEqual(settings.activeLetterSpacing, 0.05)

        settings.letterSpacing = 0.8
        XCTAssertEqual(settings.activeLetterSpacing, 0.3)

        settings.letterSpacing = -0.2
        XCTAssertEqual(settings.activeLetterSpacing, 0)

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ReaderSettings.self, from: data)
        XCTAssertTrue(decoded.isLetterSpacingEnabled)
        XCTAssertEqual(decoded.letterSpacing, -0.2)

        settings.resetTypography()
        XCTAssertFalse(settings.isLetterSpacingEnabled)
        XCTAssertNil(settings.activeLetterSpacing)
    }

    func testComicSingleBookOverrideAndReset() throws {
        let key = "comic.settings.v1"
        let backup = UserDefaults.standard.data(forKey: key)
        defer { UserDefaults.standard.set(backup, forKey: key) }

        let shared = ComicSettingsStore()
        shared.settings.layout = .vertical
        shared.settings.rightToLeft = false

        let comic = Book(fileHash: "comic-override-test", title: "Manga Vol 1", fileFormat: "pdf", contentKind: "comic")
        let local = ComicSettingsStore(book: comic, shared: shared)
        XCTAssertTrue(local.supportsOverride)
        XCTAssertFalse(local.isIndependent)

        local.setIndependent(true)
        local.settings.layout = .single
        local.settings.rightToLeft = true

        XCTAssertEqual(shared.settings.layout, .vertical)
        XCTAssertFalse(shared.settings.rightToLeft)
        XCTAssertNotNil(comic.readingPreferences)

        let reloaded = ComicSettingsStore(book: comic, shared: shared)
        XCTAssertTrue(reloaded.isIndependent)
        XCTAssertEqual(reloaded.settings.layout, .single)
        XCTAssertTrue(reloaded.settings.rightToLeft)

        reloaded.setIndependent(false)
        XCTAssertNil(comic.readingPreferences)
        XCTAssertEqual(reloaded.settings.layout, .vertical)
        XCTAssertFalse(reloaded.settings.rightToLeft)
    }

    func testBackupRoundTripPreservesGlobalPreferencesAndFonts() async throws {
        let sourceSuite = "test.backup.source.\(UUID().uuidString)"
        let targetSuite = "test.backup.target.\(UUID().uuidString)"
        let sourceDefaults = try XCTUnwrap(UserDefaults(suiteName: sourceSuite))
        let targetDefaults = try XCTUnwrap(UserDefaults(suiteName: targetSuite))
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            targetDefaults.removePersistentDomain(forName: targetSuite)
        }

        sourceDefaults.set("dark", forKey: "app.theme")
        sourceDefaults.set("松绿", forKey: "app.tint")
        sourceDefaults.set(false, forKey: "app.haptics")
        sourceDefaults.set(false, forKey: "shelf.rotateFolderCover")
        sourceDefaults.set(45, forKey: "stats.dailyGoalMinutes")
        sourceDefaults.set(true, forKey: "reading.lockPortrait")
        sourceDefaults.set(true, forKey: "comic.doubleTapZoom")
        sourceDefaults.set(false, forKey: "display.highRefreshLock")

        try FileManager.default.createDirectory(at: ImportedFont.directory, withIntermediateDirectories: true)
        let fontFilename = "test-\(UUID().uuidString).ttf"
        let fontURL = ImportedFont.directory.appendingPathComponent(fontFilename)
        let fontData = Data("mock-font-payload-\(UUID().uuidString)".utf8)
        try fontData.write(to: fontURL)
        defer { try? FileManager.default.removeItem(at: fontURL) }

        let source = try container()
        let backup = try LibraryBackup(context: ModelContext(source), defaults: sourceDefaults)
        let exported = try await backup.export()
        defer { try? FileManager.default.removeItem(at: exported) }

        try FileManager.default.removeItem(at: fontURL)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fontURL.path))

        let target = try container()
        let report = try await LibraryBackup.restore(from: exported, container: target, defaults: targetDefaults)
        XCTAssertTrue(report.contains("恢复 1 个字体"))
        XCTAssertTrue(report.contains("已还原全局设置"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fontURL.path))
        XCTAssertEqual(try Data(contentsOf: fontURL), fontData)
        XCTAssertEqual(targetDefaults.string(forKey: "app.theme"), "dark")
        XCTAssertEqual(targetDefaults.string(forKey: "app.tint"), "松绿")
        XCTAssertEqual(targetDefaults.object(forKey: "app.haptics") as? Bool, false)
        XCTAssertEqual(targetDefaults.object(forKey: "shelf.rotateFolderCover") as? Bool, false)
        XCTAssertEqual(targetDefaults.object(forKey: "stats.dailyGoalMinutes") as? Int, 45)
        XCTAssertEqual(targetDefaults.object(forKey: "reading.lockPortrait") as? Bool, true)
        XCTAssertEqual(targetDefaults.object(forKey: "comic.doubleTapZoom") as? Bool, true)
        XCTAssertEqual(targetDefaults.object(forKey: "display.highRefreshLock") as? Bool, false)
    }

    func testComicThumbnailScrubberSampling() {
        XCTAssertEqual(ComicThumbnailScrubber.sampledPages(count: 0, slots: 10, mirrored: false), [])
        XCTAssertEqual(ComicThumbnailScrubber.sampledPages(count: 1, slots: 10, mirrored: false), [0])
        XCTAssertEqual(ComicThumbnailScrubber.sampledPages(count: 4, slots: 10, mirrored: false), [0, 1, 2, 3])
        XCTAssertEqual(ComicThumbnailScrubber.sampledPages(count: 4, slots: 10, mirrored: true), [3, 2, 1, 0])

        let ltr = ComicThumbnailScrubber.sampledPages(count: 160, slots: 11, mirrored: false)
        XCTAssertEqual(ltr.count, 11)
        XCTAssertEqual(ltr.first, 0)
        XCTAssertEqual(ltr.last, 159)

        let rtl = ComicThumbnailScrubber.sampledPages(count: 160, slots: 11, mirrored: true)
        XCTAssertEqual(rtl, ltr.reversed())
    }

    @MainActor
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

    func testComicAnimatePageTurnSetting() throws {
        var settings = ComicReaderSettings()
        XCTAssertTrue(settings.isPageTurnAnimated)

        settings.animatePageTurn = false
        XCTAssertFalse(settings.isPageTurnAnimated)

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ComicReaderSettings.self, from: data)
        XCTAssertFalse(decoded.isPageTurnAnimated)
    }

    func testComicPagedSizingFitModes() {
        let viewport = CGSize(width: 400, height: 800)
        let pageSize = CGSize(width: 1000, height: 1500) // 2:3 竖页

        let fitFull = ComicPagedSizing.baseContentSize(
            for: 0, viewport: viewport, fit: "完整显示", source: DummyComicSource(size: pageSize)
        )
        XCTAssertEqual(fitFull.width, 400, accuracy: 0.5)
        XCTAssertEqual(fitFull.height, 600, accuracy: 0.5)

        let fitWidth = ComicPagedSizing.baseContentSize(
            for: 0, viewport: viewport, fit: "适宽", source: DummyComicSource(size: pageSize)
        )
        XCTAssertEqual(fitWidth.width, 400, accuracy: 0.5)
        XCTAssertEqual(fitWidth.height, 600, accuracy: 0.5)

        let fitHeight = ComicPagedSizing.baseContentSize(
            for: 0, viewport: viewport, fit: "适高", source: DummyComicSource(size: pageSize)
        )
        XCTAssertEqual(fitHeight.width, 533.33, accuracy: 0.5)
        XCTAssertEqual(fitHeight.height, 800, accuracy: 0.5)
    }

    func testComicVerticalLayoutGeometry() {
        let layout = ComicVerticalLayout()
        layout.pageCount = 3
        layout.spacing = 10
        layout.zoomScale = 1.0
        layout.aspectRatio = { _ in 1.5 }

        let collection = UICollectionView(frame: CGRect(x: 0, y: 0, width: 400, height: 800), collectionViewLayout: layout)
        layout.prepare()

        XCTAssertEqual(collection.collectionViewLayout.collectionViewContentSize.width, 400, accuracy: 0.5)
        XCTAssertEqual(collection.collectionViewLayout.collectionViewContentSize.height, 1820, accuracy: 0.5)
        XCTAssertEqual(layout.indexOfPage(atOffsetY: 0), 0)
        XCTAssertEqual(layout.indexOfPage(atOffsetY: 615), 1)
        XCTAssertEqual(layout.indexOfPage(atOffsetY: 1300), 2)

        layout.zoomScale = 2.0
        layout.prepare()
        XCTAssertEqual(layout.collectionViewContentSize.width, 800, accuracy: 0.5)
        XCTAssertEqual(layout.frameForPage(1)?.minY ?? -1, 1210, accuracy: 0.5)
    }

    func testSettingsSearchIndexMatchesKeywordsAndAliases() {
        XCTAssertTrue(SettingsSearchIndex.search("").isEmpty)
        XCTAssertTrue(SettingsSearchIndex.search("   ").isEmpty)

        XCTAssertEqual(SettingsSearchIndex.search("120hz").first?.destination, .display)
        XCTAssertEqual(SettingsSearchIndex.search("日漫").first?.destination, .comic)
        XCTAssertEqual(SettingsSearchIndex.search("白边").first?.destination, .comic)
        XCTAssertEqual(SettingsSearchIndex.search("九宫格").first?.destination, .gestures)
        XCTAssertEqual(SettingsSearchIndex.search("备份").first?.destination, .storage)
        XCTAssertEqual(SettingsSearchIndex.search("百度").first?.destination, .cloud)

        let multiTerm = SettingsSearchIndex.search("电子书 字体")
        XCTAssertFalse(multiTerm.isEmpty)
        XCTAssertTrue(multiTerm.allSatisfy { $0.destination == .ebook })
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

    func testEPUBMetadataExportAndBangumiTagsRoundTrip() async throws {
        // 1) Bangumi 标签与卷号解析
        let detailJSON = Data(#"""
        {
          "id": 353000,
          "name": "負けヒロインが多すぎる! (2)",
          "name_cn": "败犬女主太多了！ 2",
          "summary": "第二卷剧情简介 & 青春喜剧。",
          "date": "2021-11-18",
          "platform": "轻小说",
          "series": false,
          "meta_tags": ["轻小说", "校园"],
          "tags": [
            { "name": "恋爱", "count": 180 },
            { "name": "青春", "count": 120 },
            { "name": "校园", "count": 90 }
          ],
          "infobox": [
            { "key": "作者", "value": "雨森焚火" },
            { "key": "出版社", "value": "小学馆" },
            { "key": "ISBN", "value": "978-4-09-453041-4" }
          ]
        }
        """#.utf8)
        let detail = try BangumiClient.decodeDetailResponse(detailJSON)
        XCTAssertEqual(detail.volumeIndexText, "2")
        XCTAssertEqual(detail.tags, ["轻小说", "校园", "恋爱", "青春"])

        // 2) EPUB 导出写入全部元数据并用 Readium 回读验证
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("epub-export-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sourceURL = dir.appendingPathComponent("source.epub")
        let exportedURL = dir.appendingPathComponent("exported.epub")
        try EPUBFixture.writeNovel(at: sourceURL, language: "ja", rtl: true)

        let exportMeta = EPUBExportMetadata(
            title: "败犬女主太多了！ 2",
            author: "雨森焚火",
            series: "败犬女主太多了！",
            seriesIndex: "2",
            publisher: "小学馆",
            publishDate: "2021-11-18",
            language: "zh-CN",
            isbn: "978-4-09-453041-4",
            subjects: ["轻小说", "校园", "恋爱"],
            summary: "第二卷剧情简介 & <青春>喜剧。",
            coverJPEGData: EPUBFixture.pngA
        )
        try EPUBMetadataExporter.exportEPUB(from: sourceURL, to: exportedURL, metadata: exportMeta)

        // 验证 EPUB 规范：第一个 ZIP 条目必须是无压缩的 mimetype
        let exportedBytes = try Data(contentsOf: exportedURL)
        XCTAssertTrue(exportedBytes.count > 60)
        XCTAssertEqual(String(data: exportedBytes.subdata(in: 30..<38), encoding: .utf8), "mimetype")
        XCTAssertEqual(String(data: exportedBytes.subdata(in: 38..<58), encoding: .utf8), "application/epub+zip")

        // 用 Readium 重新打开导出的 EPUB，验证所有写入字段均可被标准阅读器正确解析
        let publication = try await ReadiumService.shared.open(fileURL: exportedURL)
        XCTAssertEqual(publication.metadata.title, "败犬女主太多了！ 2")
        XCTAssertEqual(publication.metadata.authors.map(\.name), ["雨森焚火"])
        XCTAssertEqual(publication.metadata.publishers.map(\.name), ["小学馆"])
        XCTAssertEqual(publication.metadata.description, "第二卷剧情简介 & <青春>喜剧。")
        XCTAssertEqual(publication.metadata.subjects.map(\.name), ["轻小说", "校园", "恋爱"])
        XCTAssertEqual(publication.metadata.belongsToSeries.first?.name, "败犬女主太多了！")
        XCTAssertEqual(publication.metadata.belongsToSeries.first?.position, 2)

        // 设置内搜索可直达书本导出
        XCTAssertEqual(SettingsSearchIndex.search("书本导出").first?.destination, .storage)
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

    func testReaderThemesAndPageTurnStyles() throws {
        var settings = ReaderSettings()
        XCTAssertEqual(settings.resolvedPageTurnStyle, .slide)
        XCTAssertEqual(settings.resolvedColorMode, .device)
        XCTAssertEqual(settings.resolvedThemePreset, .original)

        settings.resolvedPageTurnStyle = .curl
        XCTAssertFalse(settings.scroll)
        XCTAssertEqual(settings.resolvedPageTurnStyle, .curl)

        settings.resolvedPageTurnStyle = .scroll
        XCTAssertTrue(settings.scroll)
        XCTAssertEqual(settings.resolvedPageTurnStyle, .scroll)

        settings.resolvedPageTurnStyle = .fastFade
        XCTAssertFalse(settings.scroll)
        XCTAssertEqual(settings.resolvedPageTurnStyle, .fastFade)

        settings.applyThemePreset(.calm)
        XCTAssertEqual(settings.resolvedThemePreset, .calm)
        XCTAssertEqual(settings.font, .serif)
        XCTAssertFalse(settings.isActivePresetCustomized)

        settings.fontWeight = .bold
        XCTAssertTrue(settings.isActivePresetCustomized)

        settings.resolvedColorMode = .ambient
        XCTAssertTrue(settings.effectiveColorModeIsDark(systemIsDark: false, screenBrightness: 0.15))
        XCTAssertFalse(settings.effectiveColorModeIsDark(systemIsDark: true, screenBrightness: 0.65))

        settings.applyThemePreset(.quiet)
        XCTAssertTrue(settings.isDarkAppearance(systemIsDark: false, screenBrightness: 0.8))

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ReaderSettings.self, from: encoded)
        XCTAssertEqual(decoded.resolvedPageTurnStyle, .fastFade)
        XCTAssertEqual(decoded.resolvedColorMode, .ambient)
        XCTAssertEqual(decoded.resolvedThemePreset, .quiet)
    }

    func testHighRefreshManagerGlobalToggleAndPowerState() {
        let suiteName = "com.interline.tests.highrefresh.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = HighRefreshManager(defaults: defaults)
        manager.setForegroundForTesting(true)
        manager.setLowPowerModeForTesting(false)

        XCTAssertTrue(manager.isEnabled)
        XCTAssertTrue(manager.shouldRunDisplayLink)

        manager.isEnabled = false
        XCTAssertEqual(defaults.object(forKey: HighRefreshManager.defaultsKey) as? Bool, false)
        XCTAssertFalse(manager.shouldRunDisplayLink)

        defaults.set(true, forKey: HighRefreshManager.defaultsKey)
        manager.reloadFromDefaults()
        XCTAssertTrue(manager.isEnabled)
        XCTAssertTrue(manager.shouldRunDisplayLink)

        manager.setLowPowerModeForTesting(true)
        XCTAssertFalse(manager.shouldRunDisplayLink)

        manager.setLowPowerModeForTesting(false)
        XCTAssertTrue(manager.shouldRunDisplayLink)

        manager.setForegroundForTesting(false)
        XCTAssertFalse(manager.shouldRunDisplayLink)
    }

    func testComicBookmarksGridLayoutAndHeroGeometry() {
        // LTR 5 页 -> [0,1], [2,3], [4]
        let ltrSpreads = ComicBookmarksGridLayoutModel.allSpreads(pageCount: 5, rightToLeft: false)
        XCTAssertEqual(ltrSpreads.map(\.pages), [[0, 1], [2, 3], [4]])
        let ltrSlots = ComicBookmarksGridLayoutModel.orderedForTwoColumnGrid(ltrSpreads, rightToLeft: false)
        XCTAssertEqual(ltrSlots.count, 3)
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 0, in: ltrSlots), 0)
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 3, in: ltrSlots), 1)
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 4, in: ltrSlots), 2)

        // RTL 5 页 -> spreads: [1,0], [3,2], [4]; 2 列行内从右往左排，最后单卡靠右对齐
        let rtlSpreads = ComicBookmarksGridLayoutModel.allSpreads(pageCount: 5, rightToLeft: true)
        XCTAssertEqual(rtlSpreads.map(\.pages), [[1, 0], [3, 2], [4]])
        let rtlSlots = ComicBookmarksGridLayoutModel.orderedForTwoColumnGrid(rtlSpreads, rightToLeft: true)
        XCTAssertEqual(rtlSlots.count, 4)
        XCTAssertEqual(rtlSlots[0]?.pages, [3, 2])
        XCTAssertEqual(rtlSlots[1]?.pages, [1, 0])
        XCTAssertNil(rtlSlots[2])
        XCTAssertEqual(rtlSlots[3]?.pages, [4])
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 2, in: rtlSlots), 0)
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 0, in: rtlSlots), 1)
        XCTAssertEqual(ComicBookmarksGridLayoutModel.slotIndex(containingPage: 4, in: rtlSlots), 3)

        // aspectFitRect: 竖屏漫画在更高容器中上下居中留白，不含多余边距
        let fitted = ComicHeroGeometry.aspectFitRect(
            imageSize: CGSize(width: 1000, height: 1500),
            in: CGRect(x: 0, y: 0, width: 390, height: 844)
        )
        XCTAssertEqual(fitted.width, 390, accuracy: 0.5)
        XCTAssertEqual(fitted.height, 585, accuracy: 0.5)
        XCTAssertEqual(fitted.minX, 0, accuracy: 0.5)
        XCTAssertEqual(fitted.minY, 129.5, accuracy: 0.5)

        // centeredOffsetY: 首页贴顶(-topInset)、中间页严格居中、尾页贴底
        let topOffset = ComicHeroGeometry.centeredOffsetY(
            forItemFrame: CGRect(x: 14, y: 8, width: 174, height: 126),
            contentHeight: 4000,
            viewportHeight: 844,
            topInset: 125,
            bottomInset: 34
        )
        XCTAssertEqual(topOffset, -125, accuracy: 0.5)

        let midOffset = ComicHeroGeometry.centeredOffsetY(
            forItemFrame: CGRect(x: 14, y: 2000, width: 174, height: 126),
            contentHeight: 4000,
            viewportHeight: 844,
            topInset: 125,
            bottomInset: 34
        )
        // 可视区高度 = 844 - 125 - 34 = 685，中心在 125 + 342.5 = 467.5，item midY = 2063 -> 1595.5
        XCTAssertEqual(midOffset, 1595.5, accuracy: 0.5)

        let bottomOffset = ComicHeroGeometry.centeredOffsetY(
            forItemFrame: CGRect(x: 14, y: 3860, width: 174, height: 126),
            contentHeight: 4000,
            viewportHeight: 844,
            topInset: 125,
            bottomInset: 34
        )
        XCTAssertEqual(bottomOffset, 3190, accuracy: 0.5)
    }

    func testApplyCanvasColorDoesNotPaintOverlaySiblings() {
        let root = UIView(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        let paginationScroll = UIScrollView(frame: root.bounds)
        let spreadContainer = UIView(frame: root.bounds)
        let webView = WKWebView(frame: root.bounds)
        let overlaySiblingInsideScroll = UIView(frame: root.bounds)
        overlaySiblingInsideScroll.backgroundColor = nil
        let overlaySiblingInsideSpread = UIView(frame: root.bounds)
        overlaySiblingInsideSpread.backgroundColor = .clear

        spreadContainer.addSubview(webView)
        spreadContainer.addSubview(overlaySiblingInsideSpread)
        paginationScroll.addSubview(spreadContainer)
        paginationScroll.addSubview(overlaySiblingInsideScroll)
        root.addSubview(paginationScroll)

        let targetColor = UIColor(red: 0.96, green: 0.94, blue: 0.90, alpha: 1)
        let found = ReaderViewModel.applyCanvasColor(targetColor, in: root, preservesPublisherCanvas: false)

        XCTAssertTrue(found)
        XCTAssertEqual(paginationScroll.backgroundColor, targetColor)
        XCTAssertEqual(spreadContainer.backgroundColor, targetColor)
        XCTAssertEqual(webView.scrollView.backgroundColor, targetColor)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        XCTAssertTrue(webView.underPageBackgroundColor?.getRed(&r, green: &g, blue: &b, alpha: &a) == true)
        XCTAssertEqual(r, 0.96, accuracy: 0.01)
        XCTAssertEqual(g, 0.94, accuracy: 0.01)
        XCTAssertEqual(b, 0.90, accuracy: 0.01)
        XCTAssertEqual(a, 1.0, accuracy: 0.01)
        // 绝不涂抹 WKWebView 兄弟/浮层视图，防止 iOS 26 内部浮层变不透明白屏。
        XCTAssertNil(overlaySiblingInsideScroll.backgroundColor)
        XCTAssertEqual(overlaySiblingInsideSpread.backgroundColor, .clear)
    }
}

private final class DummyComicSource: ComicPageSource {
    let size: CGSize
    init(size: CGSize) { self.size = size }
    var pageCount: Int { 1 }
    func pageSize(at index: Int) -> CGSize { size }
    func cachedImage(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) -> UIImage? { nil }
    func image(at index: Int, targetSize: CGSize, options: ComicPageRenderOptions) async -> UIImage? { nil }
    func prefetch(indices: [Int], targetSize: CGSize, options: ComicPageRenderOptions) {}
}
