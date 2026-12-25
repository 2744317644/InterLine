import Foundation
import SwiftData

/// 备份目录可直接用「文件」浏览。仅有数据和书籍，漫画页缓存按需重建。
struct LibraryBackup: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let id: UUID
        let hash, format, kind, title, author, direction, layout: String
        let language: String?
        let series, publisher, publishDate, isbn, summary: String?
        let added: Date
        let opened, finished: Date?
        let folder: UUID?
        let page, count: Int
        let progress: Double
        let locator, bookmarks, preferences: Data?
        var bangumiSubjectID: Int? = nil
        var seriesIndex: String? = nil
        var subjects: String? = nil

        var filename: String { "\(hash).\(format)" }
        var key: String { "\(kind):\(hash)" }

        @MainActor init(_ book: Book) {
            id = book.id
            hash = book.fileHash
            format = book.fileFormat
            kind = book.contentKind
            title = book.title
            author = book.author
            direction = book.writingDirection
            layout = book.layoutType
            language = book.language
            series = book.series
            seriesIndex = book.seriesIndex
            publisher = book.publisher
            publishDate = book.publishDate
            isbn = book.isbn
            subjects = book.subjects
            summary = book.summary
            added = book.addedAt
            opened = book.lastOpenedAt
            finished = book.finishedAt
            folder = book.folderID
            page = book.currentPageIndex
            count = book.pageCount
            progress = book.totalProgression
            locator = book.locatorJSON
            bookmarks = book.bookmarkData
            preferences = book.readingPreferences
            bangumiSubjectID = book.bangumiSubjectID
        }
    }

    struct Folder: Codable, Sendable {
        let id: UUID
        let name: String
        let created: Date
        var kind: String? = nil
        var author: String? = nil
        var summary: String? = nil
        var publisher: String? = nil
        var platform: String? = nil
        var bangumiScore: Double? = nil
        var bangumiSubjectID: Int? = nil
    }

    struct Record: Codable, Sendable {
        let id, book: UUID
        let day, updated: Date
        let seconds: Double
    }

    struct FontFile: Codable, Sendable {
        let file: String
        let hash: String
    }

    /// 全局阅读与界面偏好快照（所有字段可选，保证旧版本备份可正常解码）。
    struct PreferencesSnapshot: Codable, Sendable, Equatable {
        var readerSettings: Data?
        var comicSettings: Data?
        var tapZones: Data?
        var comicTapZones: Data?
        var appTheme: String?
        var appTint: String?
        var appHaptics: Bool?
        var shelfStyle: String?
        var shelfLastReadCard: Bool?
        var shelfShowFormatBadge: Bool?
        var shelfShowProgressBadge: Bool?
        var shelfRotateFolderCover: Bool?
        var readingEdge: Double?
        var readingAwake: Bool?
        var readingVolumeKeys: Bool?
        var readingLockPortrait: Bool?
        var hudShowProgress: Bool?
        var hudShowBattery: Bool?
        var hudShowTime: Bool?
        var hudBatteryStyle: String?
        var hudProgressStyle: String?
        var statusBarMode: String?
        var displayHighRefreshLock: Bool?
        var comicAutoDouble: Bool?
        var comicDoubleTapZoom: Bool?
        var comicZoom: Double?
        var comicFit: String?
        var dailyGoalMinutes: Int?

        static func capture(from defaults: UserDefaults = .standard) -> PreferencesSnapshot {
            PreferencesSnapshot(
                readerSettings: defaults.data(forKey: "reader.settings.v2"),
                comicSettings: defaults.data(forKey: "comic.settings.v1"),
                tapZones: defaults.data(forKey: "reader.tapZones.v1"),
                comicTapZones: defaults.data(forKey: "reader.tapZones.comic.v1"),
                appTheme: defaults.string(forKey: "app.theme"),
                appTint: defaults.string(forKey: "app.tint"),
                appHaptics: defaults.object(forKey: "app.haptics") as? Bool,
                shelfStyle: defaults.string(forKey: "shelf.style"),
                shelfLastReadCard: defaults.object(forKey: "shelf.lastReadCard") as? Bool,
                shelfShowFormatBadge: defaults.object(forKey: "shelf.showFormatBadge") as? Bool,
                shelfShowProgressBadge: defaults.object(forKey: "shelf.showProgressBadge") as? Bool,
                shelfRotateFolderCover: defaults.object(forKey: "shelf.rotateFolderCover") as? Bool,
                readingEdge: defaults.object(forKey: "reading.edge") as? Double,
                readingAwake: defaults.object(forKey: "reading.awake") as? Bool,
                readingVolumeKeys: defaults.object(forKey: "reading.volumeKeys") as? Bool,
                readingLockPortrait: defaults.object(forKey: "reading.lockPortrait") as? Bool,
                hudShowProgress: defaults.object(forKey: "hud.showProgress") as? Bool,
                hudShowBattery: defaults.object(forKey: "hud.showBattery") as? Bool,
                hudShowTime: defaults.object(forKey: "hud.showTime") as? Bool,
                hudBatteryStyle: defaults.string(forKey: "hud.batteryStyle"),
                hudProgressStyle: defaults.string(forKey: "hud.progressStyle"),
                statusBarMode: defaults.string(forKey: "reader.statusBarMode"),
                displayHighRefreshLock: defaults.object(forKey: "display.highRefreshLock") as? Bool,
                comicAutoDouble: defaults.object(forKey: "comic.autoDouble") as? Bool,
                comicDoubleTapZoom: defaults.object(forKey: "comic.doubleTapZoom") as? Bool,
                comicZoom: defaults.object(forKey: "comic.zoom") as? Double,
                comicFit: defaults.string(forKey: "comic.fit"),
                dailyGoalMinutes: defaults.object(forKey: "stats.dailyGoalMinutes") as? Int
            )
        }

        func apply(to defaults: UserDefaults = .standard) {
            if let readerSettings { defaults.set(readerSettings, forKey: "reader.settings.v2") }
            if let comicSettings { defaults.set(comicSettings, forKey: "comic.settings.v1") }
            if let tapZones { defaults.set(tapZones, forKey: "reader.tapZones.v1") }
            if let comicTapZones { defaults.set(comicTapZones, forKey: "reader.tapZones.comic.v1") }
            if let appTheme { defaults.set(appTheme, forKey: "app.theme") }
            if let appTint { defaults.set(appTint, forKey: "app.tint") }
            if let appHaptics { defaults.set(appHaptics, forKey: "app.haptics") }
            if let shelfStyle { defaults.set(shelfStyle, forKey: "shelf.style") }
            if let shelfLastReadCard { defaults.set(shelfLastReadCard, forKey: "shelf.lastReadCard") }
            if let shelfShowFormatBadge { defaults.set(shelfShowFormatBadge, forKey: "shelf.showFormatBadge") }
            if let shelfShowProgressBadge { defaults.set(shelfShowProgressBadge, forKey: "shelf.showProgressBadge") }
            if let shelfRotateFolderCover { defaults.set(shelfRotateFolderCover, forKey: "shelf.rotateFolderCover") }
            if let readingEdge { defaults.set(readingEdge, forKey: "reading.edge") }
            if let readingAwake { defaults.set(readingAwake, forKey: "reading.awake") }
            if let readingVolumeKeys { defaults.set(readingVolumeKeys, forKey: "reading.volumeKeys") }
            if let readingLockPortrait { defaults.set(readingLockPortrait, forKey: "reading.lockPortrait") }
            if let hudShowProgress { defaults.set(hudShowProgress, forKey: "hud.showProgress") }
            if let hudShowBattery { defaults.set(hudShowBattery, forKey: "hud.showBattery") }
            if let hudShowTime { defaults.set(hudShowTime, forKey: "hud.showTime") }
            if let hudBatteryStyle { defaults.set(hudBatteryStyle, forKey: "hud.batteryStyle") }
            if let hudProgressStyle { defaults.set(hudProgressStyle, forKey: "hud.progressStyle") }
            if let statusBarMode { defaults.set(statusBarMode, forKey: "reader.statusBarMode") }
            if let displayHighRefreshLock { defaults.set(displayHighRefreshLock, forKey: "display.highRefreshLock") }
            if let comicAutoDouble { defaults.set(comicAutoDouble, forKey: "comic.autoDouble") }
            if let comicDoubleTapZoom { defaults.set(comicDoubleTapZoom, forKey: "comic.doubleTapZoom") }
            if let comicZoom { defaults.set(comicZoom, forKey: "comic.zoom") }
            if let comicFit { defaults.set(comicFit, forKey: "comic.fit") }
            if let dailyGoalMinutes { defaults.set(dailyGoalMinutes, forKey: "stats.dailyGoalMinutes") }
        }
    }

    let version: Int
    let entries: [Entry]
    let folders: [Folder]
    let records: [Record]
    var preferences: PreferencesSnapshot? = nil
    var fonts: [FontFile]? = nil

    @MainActor init(context: ModelContext, defaults: UserDefaults = .standard) throws {
        version = 1
        entries = try context.fetch(FetchDescriptor<Book>()).map { Entry($0) }
        folders = try context.fetch(FetchDescriptor<BookFolder>()).map {
            Folder(
                id: $0.id,
                name: $0.name,
                created: $0.createdAt,
                kind: $0.contentKind,
                author: $0.author,
                summary: $0.summary,
                publisher: $0.publisher,
                platform: $0.platform,
                bangumiScore: $0.bangumiScore,
                bangumiSubjectID: $0.bangumiSubjectID
            )
        }
        records = try context.fetch(FetchDescriptor<ReadingRecord>()).map {
            Record(id: $0.id, book: $0.bookID, day: $0.day, updated: $0.updatedAt, seconds: $0.duration)
        }
        preferences = PreferencesSnapshot.capture(from: defaults)
    }

    func export() async throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("行间备份-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        do {
            for item in entries {
                let destination = root.appendingPathComponent(item.filename)
                if !fm.fileExists(atPath: destination.path) {
                    try fm.copyItem(at: BookStorage.fileURL(forHash: item.hash, fileFormat: item.format), to: destination)
                }
                let cover = BookStorage.coverURL(forHash: item.hash)
                let copy = root.appendingPathComponent(cover.lastPathComponent)
                if fm.fileExists(atPath: cover.path), !fm.fileExists(atPath: copy.path) {
                    try fm.copyItem(at: cover, to: copy)
                }
            }
            var exported = self
            let installedFonts = ImportedFont.installed()
            if !installedFonts.isEmpty {
                let fontsDir = root.appendingPathComponent("fonts", isDirectory: true)
                try fm.createDirectory(at: fontsDir, withIntermediateDirectories: true)
                var manifest: [FontFile] = []
                for font in installedFonts {
                    guard let source = font.url else { continue }
                    let destination = fontsDir.appendingPathComponent(font.file)
                    if !fm.fileExists(atPath: destination.path) {
                        try fm.copyItem(at: source, to: destination)
                    }
                    let hash = try await BookStorage.sha256(of: destination)
                    manifest.append(FontFile(file: font.file, hash: hash))
                }
                if !manifest.isEmpty {
                    exported.fonts = manifest
                }
            }
            try JSONEncoder().encode(exported).write(to: root.appendingPathComponent("InterLine.json"), options: .atomic)
            return root
        } catch {
            try? fm.removeItem(at: root)
            throw error
        }
    }

    static func read(_ directory: URL) async throws -> LibraryBackup {
        let file = directory.appendingPathComponent("InterLine.json")
        let bundle = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        guard bundle.version == 1,
              Set(bundle.entries.map(\.id)).count == bundle.entries.count,
              Set(bundle.entries.map(\.key)).count == bundle.entries.count,
              Set(bundle.folders.map(\.id)).count == bundle.folders.count,
              bundle.folders.allSatisfy({ $0.kind == nil || ["book", "comic"].contains($0.kind ?? "") }),
              bundle.records.allSatisfy({ $0.seconds >= 0 && $0.seconds <= 172800 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for item in bundle.entries {
            guard item.hash.utf8.count == 64, item.hash.allSatisfy({ $0.isHexDigit && $0.isASCII }),
                  ["book", "comic"].contains(item.kind), ["epub", "mobi", "pdf"].contains(item.format),
                  (0...1).contains(item.progress), item.count >= 0, item.page >= 0,
                  item.page < max(item.count, 1) else { throw CocoaError(.fileReadCorruptFile) }
            let file = directory.appendingPathComponent(item.filename)
            guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                  try await BookStorage.sha256(of: file) == item.hash else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        if let fonts = bundle.fonts {
            let fontsDir = directory.appendingPathComponent("fonts", isDirectory: true)
            for font in fonts {
                let ext = (font.file as NSString).pathExtension.lowercased()
                guard (font.file as NSString).lastPathComponent == font.file,
                      ["ttf", "otf"].contains(ext),
                      font.hash.utf8.count == 64,
                      font.hash.allSatisfy({ $0.isHexDigit && $0.isASCII }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let fontURL = fontsDir.appendingPathComponent(font.file)
                guard try fontURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
                      try fontURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                      try await BookStorage.sha256(of: fontURL) == font.hash else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
        }
        return bundle
    }

    @MainActor static func restore(
        from directory: URL,
        container: ModelContainer,
        defaults: UserDefaults = .standard,
        readerStore: ReaderSettingsStore? = nil,
        comicStore: ComicSettingsStore? = nil,
        interactionStore: ReaderInteractionStore? = nil,
        highRefreshManager: HighRefreshManager? = nil,
        commit: (ModelContext) throws -> Void = { try $0.save() }
    ) async throws -> String {
        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        let files = LibraryFiles()
        defer { files.rollback() }
        let scoped = directory.startAccessingSecurityScopedResource()
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
        let backup = try await read(directory)
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let existing = try context.fetch(FetchDescriptor<Book>())
        let keys = Set(existing.map { "\($0.contentKind):\($0.fileHash)" })
        let ids = Set(existing.map(\.id))
        let newItems = backup.entries.filter { !keys.contains($0.key) && !ids.contains($0.id) }
        let newIDs = Set(newItems.map(\.id))
        var repaired = 0
        for item in backup.entries where newIDs.contains(item.id) || keys.contains(item.key) {
            let changed = try await files.installBook(directory.appendingPathComponent(item.filename),
                                                      hash: item.hash, format: item.format, copy: true)
            if changed && !newIDs.contains(item.id) { repaired += 1 }
            let cover = directory.appendingPathComponent(item.hash + ".jpg")
            if FileManager.default.fileExists(atPath: cover.path) {
                let info = try cover.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
                if !FileManager.default.fileExists(atPath: BookStorage.coverURL(forHash: item.hash).path) {
                    guard files.addCover(try Data(contentsOf: cover), hash: item.hash) else { throw CocoaError(.fileWriteUnknown) }
                }
            }
        }
        for book in existing {
            book.hasCover = FileManager.default.fileExists(atPath: BookStorage.coverURL(forHash: book.fileHash).path)
        }
        var folders = Dictionary(uniqueKeysWithValues: try context.fetch(FetchDescriptor<BookFolder>()).map { ($0.id, $0.contentKind) })
        for folder in backup.folders where folders[folder.id] == nil {
            let kind = folder.kind ?? "book"
            folders[folder.id] = kind
            context.insert(BookFolder(
                id: folder.id,
                name: folder.name,
                createdAt: folder.created,
                contentKind: kind,
                author: folder.author,
                summary: folder.summary,
                publisher: folder.publisher,
                platform: folder.platform,
                bangumiScore: folder.bangumiScore,
                bangumiSubjectID: folder.bangumiSubjectID
            ))
        }
        var inserted: [UUID: Book] = [:]
        for item in newItems {
            let book = Book(id: item.id, fileHash: item.hash, title: item.title, author: item.author,
                            language: item.language, writingDirection: item.direction, layoutType: item.layout,
                            addedAt: item.added, lastOpenedAt: item.opened, locatorJSON: item.locator,
                            totalProgression: item.progress,
                            hasCover: FileManager.default.fileExists(atPath: BookStorage.coverURL(forHash: item.hash).path),
                            finishedAt: item.finished, folderID: item.folder.flatMap { folders[$0] == item.kind ? $0 : nil },
                            fileFormat: item.format, contentKind: item.kind, currentPageIndex: item.page, pageCount: item.count,
                            series: item.series, seriesIndex: item.seriesIndex, publisher: item.publisher,
                            publishDate: item.publishDate, isbn: item.isbn, subjects: item.subjects,
                            summary: item.summary, bangumiSubjectID: item.bangumiSubjectID)
            book.bookmarkData = item.bookmarks
            book.readingPreferences = item.preferences
            context.insert(book)
            inserted[book.id] = book
        }
        var recordIDs = Set(try context.fetch(FetchDescriptor<ReadingRecord>()).map(\.id))
        for row in backup.records {
            guard let book = inserted[row.book], recordIDs.insert(row.id).inserted else { continue }
            context.insert(ReadingRecord(id: row.id, bookID: book.id, bookTitle: book.title,
                                         bookAuthor: book.author, day: row.day, duration: row.seconds, updatedAt: row.updated))
        }
        do { try commit(context) } catch { context.rollback(); throw error }
        files.commit()
        var restoredFonts = 0
        if let fonts = backup.fonts, !fonts.isEmpty {
            let fm = FileManager.default
            try fm.createDirectory(at: ImportedFont.directory, withIntermediateDirectories: true)
            let fontsDir = directory.appendingPathComponent("fonts", isDirectory: true)
            for font in fonts {
                let target = ImportedFont.directory.appendingPathComponent(font.file)
                if !fm.fileExists(atPath: target.path) {
                    try fm.copyItem(at: fontsDir.appendingPathComponent(font.file), to: target)
                    restoredFonts += 1
                }
            }
        }
        if let prefs = backup.preferences {
            prefs.apply(to: defaults)
            readerStore?.reloadFromDefaults()
            comicStore?.reloadFromDefaults()
            interactionStore?.reloadFromDefaults()
            highRefreshManager?.reloadFromDefaults()
        }
        var summary = "恢复 \(newItems.count) 本，修复 \(repaired) 本，跳过 \(backup.entries.count - newItems.count - repaired) 本"
        if restoredFonts > 0 {
            summary += "，恢复 \(restoredFonts) 个字体"
        }
        if backup.preferences != nil {
            summary += "，并已还原全局设置"
        }
        return summary + "。"
    }
}
