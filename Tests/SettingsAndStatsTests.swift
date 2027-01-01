import Foundation
import SwiftData
import UIKit
import XCTest
@testable import InterLine
@testable import InterLineCore
@testable import EpubFeature
@testable import RemoteSources

/// 全局设置搜索、整库备份恢复、EPUB 元数据导出与阅读时长统计测试（对应 InterLine/Settings/ & InterLine/Stats/）。
@MainActor
final class SettingsAndStatsTests: XCTestCase {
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
    // MARK: - 整库备份、恢复与元数据导出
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
        _ = try await LibraryBackup.restore(from: directory, container: target, reloadDefaults: {})
        let restoredContext = ModelContext(target)
        let restored = try XCTUnwrap(restoredContext.fetch(FetchDescriptor<Book>()).first)
        XCTAssertEqual(restored.title, book.title)
        XCTAssertEqual(restored.bookmarkData, book.bookmarkData)
        XCTAssertEqual(restored.readingPreferences, book.readingPreferences)
        XCTAssertEqual(restored.folderID, folder.id)
        XCTAssertEqual(try restoredContext.fetch(FetchDescriptor<ReadingRecord>()).count, 1)
        restored.totalProgression = 0.8
        try restoredContext.save()
        _ = try await LibraryBackup.restore(from: directory, container: target, reloadDefaults: {})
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
            _ = try await LibraryBackup.restore(from: root, container: target, reloadDefaults: {})
            XCTFail("Should reject unsupported backup")
        } catch {
            XCTAssertEqual(try ModelContext(target).fetch(FetchDescriptor<Book>()).count, 0)
        }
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
        let report = try await LibraryBackup.restore(from: exported, container: target, defaults: targetDefaults, reloadDefaults: {})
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

    func testBackupRestoreInvokesReloadDefaultsAndRefreshesStores() async throws {
        let sourceSuite = "test.backup.reload.source.\(UUID().uuidString)"
        let targetSuite = "test.backup.reload.target.\(UUID().uuidString)"
        let sourceDefaults = try XCTUnwrap(UserDefaults(suiteName: sourceSuite))
        let targetDefaults = try XCTUnwrap(UserDefaults(suiteName: targetSuite))
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            targetDefaults.removePersistentDomain(forName: targetSuite)
        }

        sourceDefaults.set("dark", forKey: "app.theme")
        sourceDefaults.set(false, forKey: "display.highRefreshLock")

        let source = try container()
        let backup = try LibraryBackup(context: ModelContext(source), defaults: sourceDefaults)
        let exported = try await backup.export()
        defer { try? FileManager.default.removeItem(at: exported) }

        let target = try container()
        let targetConfig = AppConfigStore(defaults: targetDefaults)
        let targetHighRefresh = HighRefreshManager(defaults: targetDefaults)
        XCTAssertEqual(targetConfig[AppConfigKeys.appTheme], "auto")
        XCTAssertTrue(targetHighRefresh.isEnabled)

        var reloadCount = 0
        let summary = try await LibraryBackup.restore(
            from: exported,
            container: target,
            defaults: targetDefaults,
            reloadDefaults: {
                reloadCount += 1
                targetConfig.reloadFromDefaults()
                targetHighRefresh.reloadFromDefaults()
            }
        )

        XCTAssertEqual(reloadCount, 1, "有 preferences 时 reloadDefaults 必须恰好调用一次")
        XCTAssertTrue(summary.contains("已还原全局设置"))
        XCTAssertEqual(targetDefaults.string(forKey: "app.theme"), "dark")
        XCTAssertEqual(targetDefaults.object(forKey: "display.highRefreshLock") as? Bool, false)
        XCTAssertEqual(targetConfig[AppConfigKeys.appTheme], "dark")
        XCTAssertFalse(targetHighRefresh.isEnabled)
    }

    func testBackupRestoreWithoutPreferencesSkipsReloadDefaults() async throws {
        let sourceSuite = "test.backup.noprefs.source.\(UUID().uuidString)"
        let targetSuite = "test.backup.noprefs.target.\(UUID().uuidString)"
        let sourceDefaults = try XCTUnwrap(UserDefaults(suiteName: sourceSuite))
        let targetDefaults = try XCTUnwrap(UserDefaults(suiteName: targetSuite))
        defer {
            sourceDefaults.removePersistentDomain(forName: sourceSuite)
            targetDefaults.removePersistentDomain(forName: targetSuite)
        }

        sourceDefaults.set("dark", forKey: "app.theme")
        let source = try container()
        var backup = try LibraryBackup(context: ModelContext(source), defaults: sourceDefaults)
        backup.preferences = nil
        backup.fonts = nil

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("backup-no-prefs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try JSONEncoder().encode(backup).write(to: root.appendingPathComponent("InterLine.json"), options: .atomic)

        let manifestURL = root.appendingPathComponent("InterLine.json")
        let rawObject = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        XCTAssertTrue(rawObject["preferences"] == nil || rawObject["preferences"] is NSNull, "manifest 中不应包含非空 preferences")

        targetDefaults.set("light", forKey: "app.theme")
        let target = try container()
        let targetConfig = AppConfigStore(defaults: targetDefaults)
        let targetHighRefresh = HighRefreshManager(defaults: targetDefaults)

        var reloadCount = 0
        let summary = try await LibraryBackup.restore(
            from: root,
            container: target,
            defaults: targetDefaults,
            reloadDefaults: {
                reloadCount += 1
                targetConfig.reloadFromDefaults()
                targetHighRefresh.reloadFromDefaults()
            }
        )

        XCTAssertEqual(reloadCount, 0, "preferences == nil 时不应调用 reloadDefaults")
        XCTAssertFalse(summary.contains("已还原全局设置"))
        XCTAssertEqual(targetDefaults.string(forKey: "app.theme"), "light")
        XCTAssertEqual(targetConfig[AppConfigKeys.appTheme], "light")
        XCTAssertTrue(targetHighRefresh.isEnabled)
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
            _ = try await LibraryBackup.restore(from: directory, container: target, reloadDefaults: {})
            let check = ModelContext(target)
            XCTAssertEqual(try check.fetch(FetchDescriptor<BookFolder>()).first?.contentKind, "comic")
            XCTAssertEqual(try check.fetch(FetchDescriptor<Book>()).first?.folderID, folder.id)
            let legacy = Data("{\"id\":\"\(UUID().uuidString)\",\"name\":\"旧书夹\",\"created\":0}".utf8)
            XCTAssertNil(try JSONDecoder().decode(LibraryBackup.Folder.self, from: legacy).kind)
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
                    _ = try await LibraryBackup.restore(from: folder, container: target, reloadDefaults: {}, commit: { _ in throw Failure.injected })
                    XCTFail("Expected failure")
                } catch {}
                XCTAssertFalse(FileManager.default.fileExists(atPath: BookStorage.fileURL(forHash: hash).path))
                _ = try await LibraryBackup.restore(from: folder, container: target, reloadDefaults: {})
                let url = BookStorage.fileURL(forHash: hash)
                XCTAssertEqual(try Data(contentsOf: url), try Data(contentsOf: file))
                try FileManager.default.removeItem(at: url)
                _ = try await LibraryBackup.restore(from: folder, container: target, reloadDefaults: {})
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
    // MARK: - 全局设置全文搜索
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
        XCTAssertTrue(SettingsSearchIndex.search("漫画卷页").contains { $0.destination == .comic })
        XCTAssertTrue(SettingsSearchIndex.search("诊断日志").contains { $0.destination == .about })
    }

    func testSettingsSearchIndexMatchesControlTitlesAndSubpageRoutes() throws {
        // CR-412：排障中因「layout/quickAction/category/token」泛词误命中的配置项被移除
        XCTAssertFalse(SettingsSearchIndex.search("layout").contains { $0.destination == .ebook })
        XCTAssertFalse(SettingsSearchIndex.search("quickAction").contains { $0.destination == .comic })
        XCTAssertFalse(SettingsSearchIndex.search("category").contains { $0.destination == .ebook })

        // 控件原标题/关键词能命中对应条目，并能直达三级子页
        XCTAssertEqual(SettingsSearchIndex.search("行距、字间距与段落").first?.subpage, .ebookAdvancedTypography)
        XCTAssertEqual(SettingsSearchIndex.search("行距、字间距与段落").first?.destination, .ebook)
        XCTAssertEqual(SettingsSearchIndex.search("管理导入字体").first?.subpage, .ebookImportedFonts)
        XCTAssertEqual(SettingsSearchIndex.search("漫画点击区域").first?.subpage, .comicTapZones)
        XCTAssertEqual(SettingsSearchIndex.search("显示上次阅读卡片").first?.id, "shelf.lastRead")
        XCTAssertTrue(SettingsSearchIndex.search("自动夜间模式").contains { $0.id == "ebook.autoNight" })
        XCTAssertTrue(SettingsSearchIndex.search("翻页方式").contains { $0.id == "ebook.page" })
        XCTAssertTrue(SettingsSearchIndex.search("适配与缩放").contains { $0.id == "comic.zoom" })
        XCTAssertEqual(SettingsSearchIndex.search("适配与缩放").first?.path, "漫画 · 适配与缩放 / 翻页")
        XCTAssertTrue(SettingsSearchIndex.search("恢复默认设置").contains { $0.id == "ebook.reset" })
        XCTAssertTrue(SettingsSearchIndex.search("电量显示").contains { $0.destination == .hud })
        XCTAssertTrue(SettingsSearchIndex.search("进度显示").contains { $0.destination == .hud })
        XCTAssertTrue(SettingsSearchIndex.search("卷页").contains { $0.id == "ebook.page" })
        XCTAssertTrue(SettingsSearchIndex.search("滑动").contains { $0.id == "ebook.page" })

        // 搜索二级标题时仍能带到所属设置页
        XCTAssertEqual(SettingsSearchIndex.search("画面").first?.destination, .comic)
        XCTAssertTrue(SettingsSearchIndex.search("点击区域").contains { $0.id == "gestures.tapZones" })
    }

    func testDiagnosticsLogRingBufferExportAndAnalyzer() throws {
        let prevEnabled = DiagnosticsLog.isFileLoggingEnabled
        DiagnosticsLog.isFileLoggingEnabled = false
        DiagnosticsLog.clear()
        defer {
            DiagnosticsLog.clear()
            DiagnosticsLog.isFileLoggingEnabled = prevEnabled
        }

        DiagnosticsLog.log(.turn, "turn: navigator direct forward=true animated=false style=none expectedNoAnim=true")
        DiagnosticsLog.log(.turn, "turn: curl no-snapshot direct forward=true moved=true")
        DiagnosticsLog.log(.canvas, "captureCanvas: href=ch1.xhtml canvasMismatch=true")
        DiagnosticsLog.log(.layout, "trailingGuard: trimmed=2 href=ch1.xhtml")
        DiagnosticsLog.log(.curl, "animateTurn: refused forward=true")

        let report = DiagnosticsLog.buildReportText(extraContext: ["TestRun": "1"])
        XCTAssertTrue(report.contains("# InterLine Diagnostic Log"))
        XCTAssertTrue(report.contains("# TestRun: 1"))
        XCTAssertTrue(report.contains("[ANIMATION_DROPPED] x1"))
        XCTAssertTrue(report.contains("[CANVAS_MISMATCH] x1"))
        XCTAssertTrue(report.contains("[BLANK_PAGE_OR_FRAME] x1"))
        XCTAssertTrue(report.contains("[CURL_ENGINE_STALL] x1"))

        let summary = DiagnosticLogAnalyzer.analyze(report)
        XCTAssertEqual(summary.findings.map(\.code), [
            "ANIMATION_DROPPED",
            "CANVAS_MISMATCH",
            "BLANK_PAGE_OR_FRAME",
            "CURL_ENGINE_STALL"
        ])

        let exportedURL = DiagnosticsLog.exportReportURL()
        defer { try? FileManager.default.removeItem(at: exportedURL) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: exportedURL.path))
    }

    /// CR-506：开启文件日志后超过 2MB 轮转到 interline-diag.1.log，当前文件受上限约束，追加与读取并发安全。
    func testDiagnosticsLogFileRotationAndConcurrentRead() throws {
        let prevEnabled = DiagnosticsLog.isFileLoggingEnabled
        DiagnosticsLog.clear()
        DiagnosticsLog.isFileLoggingEnabled = true
        defer {
            DiagnosticsLog.clear()
            DiagnosticsLog.isFileLoggingEnabled = prevEnabled
        }

        let payload = String(repeating: "x", count: 4000)
        for index in 0..<600 {
            DiagnosticsLog.log(.lifecycle, "rotate-\(index)-\(payload)")
        }
        // collectRecentEvents 在串行 ioQueue 上同步，顺带排空已入队的落盘任务。
        _ = DiagnosticsLog.collectRecentEvents()

        let fm = FileManager.default
        let rotated = DiagnosticsLog.fileURL.deletingLastPathComponent().appendingPathComponent("interline-diag.1.log")
        XCTAssertTrue(fm.fileExists(atPath: rotated.path), "超过 2MB 应轮转到 interline-diag.1.log")
        let currentSize = (try fm.attributesOfItem(atPath: DiagnosticsLog.fileURL.path)[.size] as? Int) ?? 0
        XCTAssertGreaterThan(currentSize, 0)
        XCTAssertLessThanOrEqual(currentSize, 2_000_000 + 8_192, "当前日志文件应受 2MB 上限约束")

        let group = DispatchGroup()
        let eventsLock = NSLock()
        var snapshots: [[String]] = []
        for worker in 0..<4 {
            group.enter()
            DispatchQueue.global().async {
                for _ in 0..<5 {
                    DiagnosticsLog.log(.lifecycle, "concurrent-\(worker)")
                    let lines = DiagnosticsLog.collectRecentEvents()
                    eventsLock.lock()
                    snapshots.append(lines)
                    eventsLock.unlock()
                }
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 30), .success)
        XCTAssertEqual(snapshots.count, 20)
        let merged = DiagnosticsLog.collectRecentEvents().joined(separator: "\n")
        XCTAssertTrue(merged.contains("concurrent-"), "并发追加的事件应出现在读取结果中")
        XCTAssertTrue(merged.contains("rotate-599-"), "最新轮转批次的事件应保留在读取结果中")
    }
    // MARK: - 阅读会话统计与月历图表
    func testReadingSessionCheckpointAndDurationCap() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22, hour: 10, minute: 0))!
        let session = ReadingSession()
        session.resume(at: start)
        session.checkpoint(at: start.addingTimeInterval(120))
        session.pause(at: start.addingTimeInterval(180))
        let total = session.durations(calendar: calendar).values.reduce(0, +)
        XCTAssertEqual(total, 180, accuracy: 0.01)

        // 时钟前跳 10 小时应被截断到 maxSegmentDuration。
        let jumpSession = ReadingSession()
        jumpSession.resume(at: start)
        jumpSession.pause(at: start.addingTimeInterval(10 * 3600))
        let capped = jumpSession.durations(calendar: calendar).values.reduce(0, +)
        XCTAssertEqual(capped, ReadingSession.maxSegmentDuration, accuracy: 0.01)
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
    func testMonthlyChartsExcludeOtherMonthsAndInactiveDaysFromAverage() throws {
        let calendar = Calendar(identifier: .gregorian)
        let month = try XCTUnwrap(calendar.date(from: DateComponents(year: 2020, month: 2, day: 1)))
        let records = try [-1, 0, 0, 2, 29].map { offset in
            ReadingRecord(bookID: UUID(), bookTitle: "测试",
                          day: try XCTUnwrap(calendar.date(byAdding: .day, value: offset, to: month)),
                          duration: 120)
        }
        let data = ReadingChartData(records: records, month: month, calendar: calendar)
        XCTAssertEqual(data.daily.count, 29)
        XCTAssertEqual(data.daily.first?.minutes, 4)
        XCTAssertEqual(data.cumulative.last?.minutes, 6)
        XCTAssertEqual(data.average, 3)
        let summary = ReadingSummary(records: records, month: month, calendar: calendar)
        XCTAssertEqual(summary.monthTotal, 360)
        XCTAssertEqual(summary.total, 600)
    }

    func testReadingActivityAggregatorMatchesLegacyTotalsAndStreaks() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 12, hour: 10)))
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date {
            calendar.date(byAdding: .day, value: offset, to: today) ?? today
        }
        let points = [
            ReadingActivityPoint(day: day(0), duration: 600),
            ReadingActivityPoint(day: day(0), duration: 300),
            ReadingActivityPoint(day: day(-1), duration: 900),
            ReadingActivityPoint(day: day(-2), duration: 0),
            ReadingActivityPoint(day: day(-3), duration: 300),
            ReadingActivityPoint(day: day(-7), duration: 1800),
            ReadingActivityPoint(day: day(-10), duration: 7200)
        ]
        let result = ReadingActivityAggregator.aggregate(points: points, now: now, calendar: calendar)
        XCTAssertEqual(result.totalDuration, 11100)
        XCTAssertEqual(result.activeDayCount, 5)
        XCTAssertEqual(result.average, 2220, accuracy: 0.001)
        XCTAssertEqual(result.todayDuration, 900)
        XCTAssertEqual(result.streak, 2)
        XCTAssertTrue(result.readToday)
        // now 为 2026-03-12（周四）：本周从 3/9 起，上周从 3/2 起（3/2 7200 + 3/5 1800 = 9000）。
        XCTAssertEqual(result.currentWeekDuration, 2100)
        XCTAssertEqual(result.previousWeekDuration, 9000)
    }

    // MARK: - 修复清单 P0 回归：恢复合并、偏好语义与字体回滚

    func testRestoreMergesRecordsForExistingBookAndUsesReplacePreferences() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await BookStorage.$testRoot.withValue(root) {
            let sourceSuite = "test.backup.merge.source.\(UUID().uuidString)"
            let targetSuite = "test.backup.merge.target.\(UUID().uuidString)"
            let sourceDefaults = try XCTUnwrap(UserDefaults(suiteName: sourceSuite))
            let targetDefaults = try XCTUnwrap(UserDefaults(suiteName: targetSuite))
            defer {
                sourceDefaults.removePersistentDomain(forName: sourceSuite)
                targetDefaults.removePersistentDomain(forName: targetSuite)
            }
            sourceDefaults.set("dark", forKey: "app.theme")
            targetDefaults.set("light", forKey: "app.theme")
            targetDefaults.set("松绿", forKey: "app.tint")
            targetDefaults.set(Data([1, 2, 3]), forKey: "reader.tapZones.comic.v1")
            targetDefaults.set(true, forKey: "custom.keep")

            let data = Data(UUID().uuidString.utf8)
            let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try data.write(to: temporary)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let hash = try await BookStorage.sha256(of: temporary)
            try BookStorage.ensureDirectories()
            let sourceFile = BookStorage.fileURL(forHash: hash)
            try data.write(to: sourceFile)

            let day = Calendar.current.startOfDay(for: Date(timeIntervalSince1970: 1_700_000_000))
            let source = try container()
            let sourceContext = ModelContext(source)
            let sourceBook = Book(fileHash: hash, title: "Source", totalProgression: 0.4)
            sourceContext.insert(sourceBook)
            let sourceRecord = ReadingRecord(
                bookID: sourceBook.id, bookTitle: sourceBook.title, day: day,
                duration: 120, updatedAt: day.addingTimeInterval(120)
            )
            sourceContext.insert(sourceRecord)
            try sourceContext.save()
            let backup = try LibraryBackup(context: sourceContext, defaults: sourceDefaults)
            let exported = try await backup.export()
            defer { try? FileManager.default.removeItem(at: exported) }

            let target = try container()
            let targetContext = ModelContext(target)
            let existing = Book(fileHash: hash, title: "Existing")
            targetContext.insert(existing)
            let existingRecord = ReadingRecord(
                bookID: existing.id, bookTitle: existing.title, day: day,
                duration: 30, updatedAt: day.addingTimeInterval(30)
            )
            targetContext.insert(existingRecord)
            try targetContext.save()

            var reloadCount = 0
            let firstReport = try await LibraryBackup.restore(
                from: exported, container: target, defaults: targetDefaults,
                reloadDefaults: { reloadCount += 1 }
            )

            let check = ModelContext(target)
            let books = try check.fetch(FetchDescriptor<Book>())
            XCTAssertEqual(books.count, 1, "同 kind+hash 的既有书不得被重复插入")
            XCTAssertEqual(books.first?.id, existing.id)
            let records = try check.fetch(FetchDescriptor<ReadingRecord>())
            XCTAssertEqual(records.count, 1, "同一本书同一天的记录必须合并而不是并存")
            XCTAssertEqual(records.first?.bookID, existing.id)
            XCTAssertEqual(records.first?.duration ?? 0, 120, accuracy: 1e-6, "合并取较长时长")
            XCTAssertTrue(firstReport.contains("合并 1 条阅读记录"), firstReport)

            // 整库恢复为替换语义：快照中缺省（nil）的受管键要清回默认，快照外键保留。
            XCTAssertEqual(targetDefaults.string(forKey: "app.theme"), "dark")
            XCTAssertNil(targetDefaults.string(forKey: "app.tint"))
            XCTAssertNil(targetDefaults.data(forKey: "reader.tapZones.comic.v1"))
            XCTAssertEqual(targetDefaults.bool(forKey: "custom.keep"), true)
            XCTAssertEqual(reloadCount, 1)

            // 重复恢复幂等。
            let secondReport = try await LibraryBackup.restore(
                from: exported, container: target, defaults: targetDefaults,
                reloadDefaults: {}
            )
            let recheck = ModelContext(target)
            XCTAssertEqual(try recheck.fetch(FetchDescriptor<Book>()).count, 1)
            let recheckRecords = try recheck.fetch(FetchDescriptor<ReadingRecord>())
            XCTAssertEqual(recheckRecords.count, 1)
            XCTAssertEqual(recheckRecords.first?.duration ?? 0, 120, accuracy: 1e-6)
            XCTAssertFalse(secondReport.contains("合并"), secondReport)
        }
    }

    func testPreferencesSnapshotMergeAndApplySemantics() throws {
        let local = LibraryBackup.PreferencesSnapshot(
            appTheme: "light", displayHighRefreshLock: false, comicDoubleTapZoom: true
        )
        let remote = LibraryBackup.PreferencesSnapshot(
            comicTapZones: Data("zones".utf8), appTheme: "dark", appTint: "松绿"
        )

        let remoteNewer = LibraryBackup.PreferencesSnapshot.merge(
            local: local, remote: remote, remoteIsNewer: true
        )
        XCTAssertEqual(remoteNewer.appTheme, "dark")
        XCTAssertEqual(remoteNewer.appTint, "松绿")
        XCTAssertEqual(remoteNewer.displayHighRefreshLock, false)
        XCTAssertTrue(remoteNewer.comicDoubleTapZoom == true)
        XCTAssertEqual(remoteNewer.comicTapZones, Data("zones".utf8))

        let localNewer = LibraryBackup.PreferencesSnapshot.merge(
            local: local, remote: remote, remoteIsNewer: false
        )
        XCTAssertEqual(localNewer.appTheme, "light")
        XCTAssertEqual(localNewer.appTint, "松绿", "一方缺省时保留另一方非 nil 值")
        XCTAssertEqual(localNewer.comicTapZones, Data("zones".utf8))

        let suite = "test.backup.apply.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("old", forKey: "app.theme")
        defaults.set("old-tint", forKey: "app.tint")
        defaults.set(true, forKey: "display.highRefreshLock")
        defaults.set("keep", forKey: "custom.unmanaged")

        let snapshot = LibraryBackup.PreferencesSnapshot(appTheme: "dark")
        snapshot.applyMerge(to: defaults)
        XCTAssertEqual(defaults.string(forKey: "app.theme"), "dark")
        XCTAssertEqual(defaults.string(forKey: "app.tint"), "old-tint", "增量合并的 nil 不得清除本机值")
        XCTAssertEqual(defaults.object(forKey: "display.highRefreshLock") as? Bool, true)

        snapshot.applyRestore(to: defaults)
        XCTAssertEqual(defaults.string(forKey: "app.theme"), "dark")
        XCTAssertNil(defaults.string(forKey: "app.tint"), "整库恢复的 nil 受管字段应删除回默认")
        XCTAssertNil(defaults.object(forKey: "display.highRefreshLock"))
        XCTAssertEqual(defaults.string(forKey: "custom.unmanaged"), "keep", "快照外键不得被动")
    }

    func testRestoreRollsBackInstalledFontWhenCommitFails() async throws {
        try FileManager.default.createDirectory(at: ImportedFont.directory, withIntermediateDirectories: true)
        let fontFilename = "rollback-\(UUID().uuidString).ttf"
        let fontURL = ImportedFont.directory.appendingPathComponent(fontFilename)
        let fontData = Data("font-rollback-\(UUID().uuidString)".utf8)
        try fontData.write(to: fontURL)
        defer { try? FileManager.default.removeItem(at: fontURL) }

        let source = try container()
        let backup = try LibraryBackup(context: ModelContext(source))
        let exported = try await backup.export()
        defer { try? FileManager.default.removeItem(at: exported) }
        try FileManager.default.removeItem(at: fontURL)

        let target = try container()
        do {
            _ = try await LibraryBackup.restore(
                from: exported, container: target,
                reloadDefaults: {},
                commit: { _ in throw Failure.injected }
            )
            XCTFail("commit 失败必须抛出")
        } catch {
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: fontURL.path),
                "字体必须在数据库提交前安装并纳入 LibraryFiles 回滚，失败后不得残留"
            )
        }
    }
}
