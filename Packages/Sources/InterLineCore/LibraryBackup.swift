import Foundation
import SwiftData

/// 备份目录可直接用「文件」浏览。仅有数据和书籍，漫画页缓存按需重建。
public struct LibraryBackup: Codable, Sendable {
    public struct Entry: Codable, Sendable {
        public let id: UUID
        public let hash, format, kind, title, author, direction, layout: String
        public let language: String?
        public let series, publisher, publishDate, isbn, summary: String?
        public let added: Date
        public let opened, finished: Date?
        public let folder: UUID?
        public let page, count: Int
        public let progress: Double
        public let locator, bookmarks, preferences: Data?
        public var bangumiSubjectID: Int? = nil
        public var seriesIndex: String? = nil
        public var subjects: String? = nil

        public var filename: String { "\(hash).\(format)" }
        public var key: String { "\(kind):\(hash)" }

        @MainActor public init(_ book: Book) {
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

    public struct Folder: Codable, Sendable {
        public let id: UUID
        public let name: String
        public let created: Date
        public var kind: String? = nil
        public var author: String? = nil
        public var summary: String? = nil
        public var publisher: String? = nil
        public var platform: String? = nil
        public var bangumiScore: Double? = nil
        public var bangumiSubjectID: Int? = nil

    public init(
        id: UUID,
        name: String,
        created: Date,
        kind: String? = nil,
        author: String? = nil,
        summary: String? = nil,
        publisher: String? = nil,
        platform: String? = nil,
        bangumiScore: Double? = nil,
        bangumiSubjectID: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.created = created
        self.kind = kind
        self.author = author
        self.summary = summary
        self.publisher = publisher
        self.platform = platform
        self.bangumiScore = bangumiScore
        self.bangumiSubjectID = bangumiSubjectID
    }
    }

    public struct Record: Codable, Sendable {
        public let id, book: UUID
        public let day, updated: Date
        public let seconds: Double
    }

    public struct FontFile: Codable, Sendable {
        public let file: String
        public let hash: String

    public init(
        file: String,
        hash: String
    ) {
        self.file = file
        self.hash = hash
    }
    }

    /// 全局阅读与界面偏好快照（所有字段可选，保证旧版本备份可正常解码）。
    public struct PreferencesSnapshot: Codable, Sendable, Equatable {
        public var readerSettings: Data?
        public var comicSettings: Data?
        public var tapZones: Data?
        public var comicTapZones: Data?
        public var appTheme: String?
        public var appTint: String?
        public var appHaptics: Bool?
        public var shelfStyle: String?
        public var shelfLastReadCard: Bool?
        public var shelfShowFormatBadge: Bool?
        public var shelfShowProgressBadge: Bool?
        public var shelfRotateFolderCover: Bool?
        public var readingEdge: Double?
        public var readingAwake: Bool?
        public var readingVolumeKeys: Bool?
        public var readingLockPortrait: Bool?
        public var hudShowProgress: Bool?
        public var hudShowBattery: Bool?
        public var hudShowTime: Bool?
        public var hudBatteryStyle: String?
        public var hudProgressStyle: String?
        public var statusBarMode: String?
        public var displayHighRefreshLock: Bool?
        public var comicAutoDouble: Bool?
        public var comicDoubleTapZoom: Bool?
        public var comicZoom: Double?
        public var comicFit: String?
        public var dailyGoalMinutes: Int?

        public static func capture(from defaults: UserDefaults = .standard) -> PreferencesSnapshot {
            PreferencesSnapshot(
                readerSettings: defaults.data(forKey: "reader.settings.v2"),
                comicSettings: defaults.data(forKey: "comic.settings.v1"),
                tapZones: defaults.data(forKey: "reader.tapZones.v1"),
                comicTapZones: defaults.data(forKey: "reader.tapZones.comic.v1"),
                appTheme: defaults.string(forKey: AppConfigKeys.appTheme.rawKey),
                appTint: defaults.string(forKey: AppConfigKeys.appTint.rawKey),
                appHaptics: defaults.object(forKey: AppConfigKeys.appHaptics.rawKey) as? Bool,
                shelfStyle: defaults.string(forKey: AppConfigKeys.shelfStyle.rawKey),
                shelfLastReadCard: defaults.object(forKey: AppConfigKeys.shelfLastReadCard.rawKey) as? Bool,
                shelfShowFormatBadge: defaults.object(forKey: AppConfigKeys.shelfShowFormatBadge.rawKey) as? Bool,
                shelfShowProgressBadge: defaults.object(forKey: AppConfigKeys.shelfShowProgressBadge.rawKey) as? Bool,
                shelfRotateFolderCover: defaults.object(forKey: AppConfigKeys.shelfRotateFolderCover.rawKey) as? Bool,
                readingEdge: defaults.object(forKey: AppConfigKeys.readingEdge.rawKey) as? Double,
                readingAwake: defaults.object(forKey: AppConfigKeys.readingAwake.rawKey) as? Bool,
                readingVolumeKeys: defaults.object(forKey: AppConfigKeys.readingVolumeKeys.rawKey) as? Bool,
                readingLockPortrait: defaults.object(forKey: AppConfigKeys.readingLockPortrait.rawKey) as? Bool,
                hudShowProgress: defaults.object(forKey: AppConfigKeys.hudShowProgress.rawKey) as? Bool,
                hudShowBattery: defaults.object(forKey: AppConfigKeys.hudShowBattery.rawKey) as? Bool,
                hudShowTime: defaults.object(forKey: AppConfigKeys.hudShowTime.rawKey) as? Bool,
                hudBatteryStyle: defaults.string(forKey: AppConfigKeys.hudBatteryStyle.rawKey),
                hudProgressStyle: defaults.string(forKey: AppConfigKeys.hudProgressStyle.rawKey),
                statusBarMode: defaults.string(forKey: AppConfigKeys.readerStatusBarMode.rawKey),
                displayHighRefreshLock: defaults.object(forKey: AppConfigKeys.highRefreshLock.rawKey) as? Bool,
                comicAutoDouble: defaults.object(forKey: AppConfigKeys.comicAutoDouble.rawKey) as? Bool,
                comicDoubleTapZoom: defaults.object(forKey: AppConfigKeys.comicDoubleTapZoom.rawKey) as? Bool,
                comicZoom: defaults.object(forKey: AppConfigKeys.comicZoom.rawKey) as? Double,
                comicFit: defaults.string(forKey: AppConfigKeys.comicFit.rawKey),
                dailyGoalMinutes: defaults.object(forKey: AppConfigKeys.dailyGoalMinutes.rawKey) as? Int
            )
        }

        public func apply(to defaults: UserDefaults = .standard) {
            if let readerSettings { defaults.set(readerSettings, forKey: "reader.settings.v2") }
            if let comicSettings { defaults.set(comicSettings, forKey: "comic.settings.v1") }
            if let tapZones { defaults.set(tapZones, forKey: "reader.tapZones.v1") }
            if let comicTapZones { defaults.set(comicTapZones, forKey: "reader.tapZones.comic.v1") }
            if let appTheme { defaults.set(appTheme, forKey: AppConfigKeys.appTheme.rawKey) }
            if let appTint { defaults.set(appTint, forKey: AppConfigKeys.appTint.rawKey) }
            if let appHaptics { defaults.set(appHaptics, forKey: AppConfigKeys.appHaptics.rawKey) }
            if let shelfStyle { defaults.set(shelfStyle, forKey: AppConfigKeys.shelfStyle.rawKey) }
            if let shelfLastReadCard { defaults.set(shelfLastReadCard, forKey: AppConfigKeys.shelfLastReadCard.rawKey) }
            if let shelfShowFormatBadge { defaults.set(shelfShowFormatBadge, forKey: AppConfigKeys.shelfShowFormatBadge.rawKey) }
            if let shelfShowProgressBadge { defaults.set(shelfShowProgressBadge, forKey: AppConfigKeys.shelfShowProgressBadge.rawKey) }
            if let shelfRotateFolderCover { defaults.set(shelfRotateFolderCover, forKey: AppConfigKeys.shelfRotateFolderCover.rawKey) }
            if let readingEdge { defaults.set(readingEdge, forKey: AppConfigKeys.readingEdge.rawKey) }
            if let readingAwake { defaults.set(readingAwake, forKey: AppConfigKeys.readingAwake.rawKey) }
            if let readingVolumeKeys { defaults.set(readingVolumeKeys, forKey: AppConfigKeys.readingVolumeKeys.rawKey) }
            if let readingLockPortrait { defaults.set(readingLockPortrait, forKey: AppConfigKeys.readingLockPortrait.rawKey) }
            if let hudShowProgress { defaults.set(hudShowProgress, forKey: AppConfigKeys.hudShowProgress.rawKey) }
            if let hudShowBattery { defaults.set(hudShowBattery, forKey: AppConfigKeys.hudShowBattery.rawKey) }
            if let hudShowTime { defaults.set(hudShowTime, forKey: AppConfigKeys.hudShowTime.rawKey) }
            if let hudBatteryStyle { defaults.set(hudBatteryStyle, forKey: AppConfigKeys.hudBatteryStyle.rawKey) }
            if let hudProgressStyle { defaults.set(hudProgressStyle, forKey: AppConfigKeys.hudProgressStyle.rawKey) }
            if let statusBarMode { defaults.set(statusBarMode, forKey: AppConfigKeys.readerStatusBarMode.rawKey) }
            if let displayHighRefreshLock { defaults.set(displayHighRefreshLock, forKey: AppConfigKeys.highRefreshLock.rawKey) }
            if let comicAutoDouble { defaults.set(comicAutoDouble, forKey: AppConfigKeys.comicAutoDouble.rawKey) }
            if let comicDoubleTapZoom { defaults.set(comicDoubleTapZoom, forKey: AppConfigKeys.comicDoubleTapZoom.rawKey) }
            if let comicZoom { defaults.set(comicZoom, forKey: AppConfigKeys.comicZoom.rawKey) }
            if let comicFit { defaults.set(comicFit, forKey: AppConfigKeys.comicFit.rawKey) }
            if let dailyGoalMinutes { defaults.set(dailyGoalMinutes, forKey: AppConfigKeys.dailyGoalMinutes.rawKey) }
        }

    public init(
        readerSettings: Data? = nil,
        comicSettings: Data? = nil,
        tapZones: Data? = nil,
        comicTapZones: Data? = nil,
        appTheme: String? = nil,
        appTint: String? = nil,
        appHaptics: Bool? = nil,
        shelfStyle: String? = nil,
        shelfLastReadCard: Bool? = nil,
        shelfShowFormatBadge: Bool? = nil,
        shelfShowProgressBadge: Bool? = nil,
        shelfRotateFolderCover: Bool? = nil,
        readingEdge: Double? = nil,
        readingAwake: Bool? = nil,
        readingVolumeKeys: Bool? = nil,
        readingLockPortrait: Bool? = nil,
        hudShowProgress: Bool? = nil,
        hudShowBattery: Bool? = nil,
        hudShowTime: Bool? = nil,
        hudBatteryStyle: String? = nil,
        hudProgressStyle: String? = nil,
        statusBarMode: String? = nil,
        displayHighRefreshLock: Bool? = nil,
        comicAutoDouble: Bool? = nil,
        comicDoubleTapZoom: Bool? = nil,
        comicZoom: Double? = nil,
        comicFit: String? = nil,
        dailyGoalMinutes: Int? = nil
    ) {
        self.readerSettings = readerSettings
        self.comicSettings = comicSettings
        self.tapZones = tapZones
        self.comicTapZones = comicTapZones
        self.appTheme = appTheme
        self.appTint = appTint
        self.appHaptics = appHaptics
        self.shelfStyle = shelfStyle
        self.shelfLastReadCard = shelfLastReadCard
        self.shelfShowFormatBadge = shelfShowFormatBadge
        self.shelfShowProgressBadge = shelfShowProgressBadge
        self.shelfRotateFolderCover = shelfRotateFolderCover
        self.readingEdge = readingEdge
        self.readingAwake = readingAwake
        self.readingVolumeKeys = readingVolumeKeys
        self.readingLockPortrait = readingLockPortrait
        self.hudShowProgress = hudShowProgress
        self.hudShowBattery = hudShowBattery
        self.hudShowTime = hudShowTime
        self.hudBatteryStyle = hudBatteryStyle
        self.hudProgressStyle = hudProgressStyle
        self.statusBarMode = statusBarMode
        self.displayHighRefreshLock = displayHighRefreshLock
        self.comicAutoDouble = comicAutoDouble
        self.comicDoubleTapZoom = comicDoubleTapZoom
        self.comicZoom = comicZoom
        self.comicFit = comicFit
        self.dailyGoalMinutes = dailyGoalMinutes
    }
    }

    public let version: Int
    public let entries: [Entry]
    public let folders: [Folder]
    public let records: [Record]
    public var preferences: PreferencesSnapshot? = nil
    public var fonts: [FontFile]? = nil

    @MainActor public init(context: ModelContext, defaults: UserDefaults = .standard) throws {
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

    public func export() async throws -> URL {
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

    public static func read(_ directory: URL) async throws -> LibraryBackup {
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

    @MainActor public static func restore(
        from directory: URL,
        container: ModelContainer,
        defaults: UserDefaults = .standard,
        reloadDefaults: @MainActor () -> Void,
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
            reloadDefaults()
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
