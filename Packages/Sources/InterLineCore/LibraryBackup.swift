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
        /// CR-417：旧备份没有该字段，缺省时恢复为 0；新备份保留字数统计。
        public var wordCount: Int? = nil
        public var bangumiSubjectID: Int? = nil
        public var bangumiMatchConfirmed: Bool? = nil
        public var bangumiMatchSource: String? = nil
        public var seriesIndex: String? = nil
        public var subjects: String? = nil

        public var filename: String { "\(hash).\(format)" }
        public var key: String { "\(kind):\(hash)" }

        public init(_ book: Book) {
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
            wordCount = book.wordCount
            bangumiSubjectID = book.bangumiSubjectID
            bangumiMatchConfirmed = book.bangumiMatchConfirmed
            bangumiMatchSource = book.bangumiMatchSource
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
        public var bangumiMatchConfirmed: Bool? = nil
        public var bangumiMatchSource: String? = nil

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
        bangumiSubjectID: Int? = nil,
        bangumiMatchConfirmed: Bool? = nil,
        bangumiMatchSource: String? = nil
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
        self.bangumiMatchConfirmed = bangumiMatchConfirmed
        self.bangumiMatchSource = bangumiMatchSource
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
                readerSettings: defaults.data(forKey: AppConfigKeys.readerSettingsV2.rawKey),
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

        /// 诊断用：该偏好键在快照中是否有非 nil 字段值（CR-507 覆盖测试遍历 `AppConfigKeys.allRawKeys` 使用）。
        public func containsValue(forRawKey rawKey: String) -> Bool {
            switch rawKey {
            case AppConfigKeys.readerSettingsV2.rawKey: return readerSettings != nil
            case AppConfigKeys.comicSettingsV1.rawKey: return comicSettings != nil
            case "reader.tapZones.v1": return tapZones != nil
            case "reader.tapZones.comic.v1": return comicTapZones != nil
            case AppConfigKeys.appTheme.rawKey: return appTheme != nil
            case AppConfigKeys.appTint.rawKey: return appTint != nil
            case AppConfigKeys.appHaptics.rawKey: return appHaptics != nil
            case AppConfigKeys.shelfStyle.rawKey: return shelfStyle != nil
            case AppConfigKeys.shelfLastReadCard.rawKey: return shelfLastReadCard != nil
            case AppConfigKeys.shelfShowFormatBadge.rawKey: return shelfShowFormatBadge != nil
            case AppConfigKeys.shelfShowProgressBadge.rawKey: return shelfShowProgressBadge != nil
            case AppConfigKeys.shelfRotateFolderCover.rawKey: return shelfRotateFolderCover != nil
            case AppConfigKeys.readingEdge.rawKey: return readingEdge != nil
            case AppConfigKeys.readingAwake.rawKey: return readingAwake != nil
            case AppConfigKeys.readingVolumeKeys.rawKey: return readingVolumeKeys != nil
            case AppConfigKeys.readingLockPortrait.rawKey: return readingLockPortrait != nil
            case AppConfigKeys.hudShowProgress.rawKey: return hudShowProgress != nil
            case AppConfigKeys.hudShowBattery.rawKey: return hudShowBattery != nil
            case AppConfigKeys.hudShowTime.rawKey: return hudShowTime != nil
            case AppConfigKeys.hudBatteryStyle.rawKey: return hudBatteryStyle != nil
            case AppConfigKeys.hudProgressStyle.rawKey: return hudProgressStyle != nil
            case AppConfigKeys.readerStatusBarMode.rawKey: return statusBarMode != nil
            case AppConfigKeys.highRefreshLock.rawKey: return displayHighRefreshLock != nil
            case AppConfigKeys.comicAutoDouble.rawKey: return comicAutoDouble != nil
            case AppConfigKeys.comicDoubleTapZoom.rawKey: return comicDoubleTapZoom != nil
            case AppConfigKeys.comicZoom.rawKey: return comicZoom != nil
            case AppConfigKeys.comicFit.rawKey: return comicFit != nil
            case AppConfigKeys.dailyGoalMinutes.rawKey: return dailyGoalMinutes != nil
            default: return false
            }
        }

        /// 整库恢复：替换语义。快照管理的 28 个键里，非 nil 写回，nil 清除以回到默认值；快照之外的键不动。
        public func applyRestore(to defaults: UserDefaults = .standard) {
            func restore<T>(_ value: T?, _ key: String) {
                if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
            }
            restore(readerSettings, AppConfigKeys.readerSettingsV2.rawKey)
            restore(comicSettings, "comic.settings.v1")
            restore(tapZones, "reader.tapZones.v1")
            restore(comicTapZones, "reader.tapZones.comic.v1")
            restore(appTheme, AppConfigKeys.appTheme.rawKey)
            restore(appTint, AppConfigKeys.appTint.rawKey)
            restore(appHaptics, AppConfigKeys.appHaptics.rawKey)
            restore(shelfStyle, AppConfigKeys.shelfStyle.rawKey)
            restore(shelfLastReadCard, AppConfigKeys.shelfLastReadCard.rawKey)
            restore(shelfShowFormatBadge, AppConfigKeys.shelfShowFormatBadge.rawKey)
            restore(shelfShowProgressBadge, AppConfigKeys.shelfShowProgressBadge.rawKey)
            restore(shelfRotateFolderCover, AppConfigKeys.shelfRotateFolderCover.rawKey)
            restore(readingEdge, AppConfigKeys.readingEdge.rawKey)
            restore(readingAwake, AppConfigKeys.readingAwake.rawKey)
            restore(readingVolumeKeys, AppConfigKeys.readingVolumeKeys.rawKey)
            restore(readingLockPortrait, AppConfigKeys.readingLockPortrait.rawKey)
            restore(hudShowProgress, AppConfigKeys.hudShowProgress.rawKey)
            restore(hudShowBattery, AppConfigKeys.hudShowBattery.rawKey)
            restore(hudShowTime, AppConfigKeys.hudShowTime.rawKey)
            restore(hudBatteryStyle, AppConfigKeys.hudBatteryStyle.rawKey)
            restore(hudProgressStyle, AppConfigKeys.hudProgressStyle.rawKey)
            restore(statusBarMode, AppConfigKeys.readerStatusBarMode.rawKey)
            restore(displayHighRefreshLock, AppConfigKeys.highRefreshLock.rawKey)
            restore(comicAutoDouble, AppConfigKeys.comicAutoDouble.rawKey)
            restore(comicDoubleTapZoom, AppConfigKeys.comicDoubleTapZoom.rawKey)
            restore(comicZoom, AppConfigKeys.comicZoom.rawKey)
            restore(comicFit, AppConfigKeys.comicFit.rawKey)
            restore(dailyGoalMinutes, AppConfigKeys.dailyGoalMinutes.rawKey)
        }

        /// WebDAV 增量同步：合并语义。只写非 nil 字段，nil 表示「这一端未设置」而非清除。
        public func applyMerge(to defaults: UserDefaults = .standard) {
            if let readerSettings { defaults.set(readerSettings, forKey: AppConfigKeys.readerSettingsV2.rawKey) }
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

        /// 逐字段合并：双方都有值时取 `updatedAt` 较新快照的值，只有一方有值时取该值（nil 不覆盖非 nil）。
        public static func merge(
            local: PreferencesSnapshot?,
            remote: PreferencesSnapshot?,
            remoteIsNewer: Bool
        ) -> PreferencesSnapshot {
            let l = local ?? PreferencesSnapshot()
            let r = remote ?? PreferencesSnapshot()
            let primary = remoteIsNewer ? r : l
            let secondary = remoteIsNewer ? l : r
            return PreferencesSnapshot(
                readerSettings: primary.readerSettings ?? secondary.readerSettings,
                comicSettings: primary.comicSettings ?? secondary.comicSettings,
                tapZones: primary.tapZones ?? secondary.tapZones,
                comicTapZones: primary.comicTapZones ?? secondary.comicTapZones,
                appTheme: primary.appTheme ?? secondary.appTheme,
                appTint: primary.appTint ?? secondary.appTint,
                appHaptics: primary.appHaptics ?? secondary.appHaptics,
                shelfStyle: primary.shelfStyle ?? secondary.shelfStyle,
                shelfLastReadCard: primary.shelfLastReadCard ?? secondary.shelfLastReadCard,
                shelfShowFormatBadge: primary.shelfShowFormatBadge ?? secondary.shelfShowFormatBadge,
                shelfShowProgressBadge: primary.shelfShowProgressBadge ?? secondary.shelfShowProgressBadge,
                shelfRotateFolderCover: primary.shelfRotateFolderCover ?? secondary.shelfRotateFolderCover,
                readingEdge: primary.readingEdge ?? secondary.readingEdge,
                readingAwake: primary.readingAwake ?? secondary.readingAwake,
                readingVolumeKeys: primary.readingVolumeKeys ?? secondary.readingVolumeKeys,
                readingLockPortrait: primary.readingLockPortrait ?? secondary.readingLockPortrait,
                hudShowProgress: primary.hudShowProgress ?? secondary.hudShowProgress,
                hudShowBattery: primary.hudShowBattery ?? secondary.hudShowBattery,
                hudShowTime: primary.hudShowTime ?? secondary.hudShowTime,
                hudBatteryStyle: primary.hudBatteryStyle ?? secondary.hudBatteryStyle,
                hudProgressStyle: primary.hudProgressStyle ?? secondary.hudProgressStyle,
                statusBarMode: primary.statusBarMode ?? secondary.statusBarMode,
                displayHighRefreshLock: primary.displayHighRefreshLock ?? secondary.displayHighRefreshLock,
                comicAutoDouble: primary.comicAutoDouble ?? secondary.comicAutoDouble,
                comicDoubleTapZoom: primary.comicDoubleTapZoom ?? secondary.comicDoubleTapZoom,
                comicZoom: primary.comicZoom ?? secondary.comicZoom,
                comicFit: primary.comicFit ?? secondary.comicFit,
                dailyGoalMinutes: primary.dailyGoalMinutes ?? secondary.dailyGoalMinutes
            )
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

    public init(context: ModelContext, defaults: UserDefaults = .standard) throws {
        // CR-416：清单版本跟随当前 SwiftData Schema 主版本，不再硬编码。
        version = Self.manifestVersion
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
                bangumiSubjectID: $0.bangumiSubjectID,
                bangumiMatchConfirmed: $0.bangumiMatchConfirmed,
                bangumiMatchSource: $0.bangumiMatchSource
            )
        }
        records = try context.fetch(FetchDescriptor<ReadingRecord>()).map {
            Record(id: $0.id, book: $0.bookID, day: $0.day, updated: $0.updatedAt, seconds: $0.duration)
        }
        preferences = PreferencesSnapshot.capture(from: defaults)
    }

    /// CR-416：在后台用独立 `ModelContext` 抓取全库快照，避免主线程整表 fetch。
    public static func snapshot(container: ModelContainer, defaults: UserDefaults = .standard) async throws -> LibraryBackup {
        try await Task.detached(priority: .userInitiated) {
            let context = ModelContext(container)
            return try LibraryBackup(context: context, defaults: defaults)
        }.value
    }

    public func export() async throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("行间备份-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        do {
            for item in entries {
                let destination = root.appendingPathComponent(item.filename)
                if !fm.fileExists(atPath: destination.path) {
                    let source = BookStorage.fileURL(forHash: item.hash, fileFormat: item.format)
                    // CR-416：同卷优先硬链接，避免导出期间磁盘占用翻倍；跨卷/失败回退复制。
                    do {
                        try fm.linkItem(at: source, to: destination)
                    } catch {
                        try fm.copyItem(at: source, to: destination)
                    }
                }
                // CR-351：备份封面按条目的书籍 ID 命名，同一 hash 的不同书各自独立。
                let copy = root.appendingPathComponent("\(item.id.uuidString).jpg")
                if let cover = BookStorage.existingCoverURL(forHash: item.hash, bookID: item.id),
                   !fm.fileExists(atPath: copy.path) {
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

    /// CR-416：当前备份清单版本，与 SwiftData Schema 主版本绑定。
    public static var manifestVersion: Int { InterLineSchemaV1.versionIdentifier.major }

    /// CR-416：启动时清理被强杀/未呈现遗留的临时导出目录（保留 24 小时内）。
    public static func cleanupStaleExports(olderThan interval: TimeInterval = 24 * 60 * 60) {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let items = try? fm.contentsOfDirectory(
            at: tmp,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-interval)
        for item in items {
            let values = try? item.resourceValues(forKeys: [.isDirectoryKey, .contentModificationDateKey])
            guard values?.isDirectory == true,
                  (item.lastPathComponent.hasPrefix("行间备份-") || item.lastPathComponent.hasPrefix("InterLineExport-")),
                  let modified = values?.contentModificationDate, modified < cutoff else { continue }
            try? fm.removeItem(at: item)
        }
    }

    /// 只校验清单本身（不读取备份目录里的文件），供本地恢复与 WebDAV 下载前预检共用。
    public func validateManifest() throws {
        guard version == Self.manifestVersion || version == 1,
              Set(entries.map(\.id)).count == entries.count,
              Set(entries.map(\.key)).count == entries.count,
              Set(folders.map(\.id)).count == folders.count,
              folders.allSatisfy({ $0.kind == nil || ["book", "comic"].contains($0.kind ?? "") }),
              records.allSatisfy({ $0.seconds >= 0 && $0.seconds <= 172800 }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        for item in entries {
            guard item.hash.utf8.count == 64, item.hash.allSatisfy({ $0.isHexDigit && $0.isASCII }),
                  ["book", "comic"].contains(item.kind), ["epub", "mobi", "pdf"].contains(item.format),
                  (0...1).contains(item.progress), item.count >= 0, item.page >= 0,
                  item.page < max(item.count, 1) else { throw CocoaError(.fileReadCorruptFile) }
        }
        if let fonts {
            guard Set(fonts.map(\.file)).count == fonts.count else { throw CocoaError(.fileReadCorruptFile) }
            for font in fonts {
                let ext = (font.file as NSString).pathExtension.lowercased()
                guard (font.file as NSString).lastPathComponent == font.file,
                      !font.file.contains("/"), !font.file.contains("\\"),
                      font.file != ".", font.file != "..",
                      ["ttf", "otf"].contains(ext),
                      font.hash.utf8.count == 64,
                      font.hash.allSatisfy({ $0.isHexDigit && $0.isASCII }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
            }
        }
    }

    /// 把清单中的文件名解析为 `root` 下的直接子路径；任何分隔符、`..` 或越界路径都视为损坏清单。
    public static func stagedURL(in root: URL, name: String) throws -> URL {
        guard !name.isEmpty,
              (name as NSString).lastPathComponent == name,
              !name.contains("/"), !name.contains("\\"),
              name != ".", name != ".." else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let base = root.standardizedFileURL
        let url = base.appendingPathComponent(name).standardizedFileURL
        guard url.path.hasPrefix(base.path.hasSuffix("/") ? base.path : base.path + "/") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return url
    }

    public static func read(_ directory: URL) async throws -> LibraryBackup {
        let file = directory.appendingPathComponent("InterLine.json")
        let bundle = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        try bundle.validateManifest()
        for item in bundle.entries {
            let file = try stagedURL(in: directory, name: item.filename)
            guard try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
                  try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true,
                  try await BookStorage.sha256(of: file) == item.hash else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
        if let fonts = bundle.fonts {
            let fontsDir = directory.appendingPathComponent("fonts", isDirectory: true)
            for font in fonts {
                let fontURL = try stagedURL(in: fontsDir, name: font.file)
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
        let existingByKey = Dictionary(existing.map { ("\($0.contentKind):\($0.fileHash)", $0) }, uniquingKeysWith: { first, _ in first })
        let existingByID = Dictionary(existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let keys = Set(existingByKey.keys)
        let ids = Set(existingByID.keys)
        let newItems = backup.entries.filter { !keys.contains($0.key) && !ids.contains($0.id) }
        let newIDs = Set(newItems.map(\.id))
        var repaired = 0
        for item in backup.entries where newIDs.contains(item.id) || keys.contains(item.key) {
            let stagedBook = try Self.stagedURL(in: directory, name: item.filename)
            let changed = try await files.installBook(stagedBook,
                                                      hash: item.hash, format: item.format, copy: true)
            if changed && !newIDs.contains(item.id) { repaired += 1 }
            // 新备份为 <bookID>.jpg；旧备份为 <hash>.jpg，两种都接受。
            let coverCandidates = ["\(item.id.uuidString).jpg", item.hash + ".jpg"]
            let coverName = coverCandidates.first {
                FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path)
            }
            if let coverName {
                let cover = try Self.stagedURL(in: directory, name: coverName)
                let info = try cover.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard info.isRegularFile == true, info.isSymbolicLink != true else { throw CocoaError(.fileReadCorruptFile) }
                let targetBookID = existingByID[item.id]?.id ?? existingByKey[item.key]?.id ?? item.id
                if !FileManager.default.fileExists(atPath: BookStorage.coverURL(for: targetBookID).path) {
                    guard files.addCover(try Data(contentsOf: cover), hash: item.hash, bookID: targetBookID) else { throw CocoaError(.fileWriteUnknown) }
                }
            }
        }
        for book in existing {
            book.hasCover = BookStorage.existingCoverURL(forHash: book.fileHash, bookID: book.id) != nil
        }
        // CR-417：重复 ID 的脏数据不应让恢复过程崩溃，保留先出现的条目。
        var folders = Dictionary(
            try context.fetch(FetchDescriptor<BookFolder>()).map { ($0.id, $0.contentKind) },
            uniquingKeysWith: { first, _ in first }
        )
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
                bangumiSubjectID: folder.bangumiSubjectID,
                bangumiMatchConfirmed: folder.bangumiMatchConfirmed,
                bangumiMatchSource: folder.bangumiMatchSource
            ))
        }
        var inserted: [UUID: Book] = [:]
        for item in newItems {
            let book = Book(id: item.id, fileHash: item.hash, title: item.title, author: item.author,
                            language: item.language, writingDirection: item.direction, layoutType: item.layout,
                            addedAt: item.added, lastOpenedAt: item.opened, locatorJSON: item.locator,
                            totalProgression: item.progress,
                            hasCover: FileManager.default.fileExists(atPath: BookStorage.coverURL(for: item.id).path),
                            finishedAt: item.finished, folderID: item.folder.flatMap { folders[$0] == item.kind ? $0 : nil },
                            fileFormat: item.format, contentKind: item.kind, currentPageIndex: item.page, pageCount: item.count,
                            series: item.series, seriesIndex: item.seriesIndex, publisher: item.publisher,
                            publishDate: item.publishDate, isbn: item.isbn, subjects: item.subjects,
                            summary: item.summary, wordCount: item.wordCount ?? 0,
                            bangumiSubjectID: item.bangumiSubjectID,
                            bangumiMatchConfirmed: item.bangumiMatchConfirmed,
                            bangumiMatchSource: item.bangumiMatchSource)
            book.bookmarkData = item.bookmarks
            book.readingPreferences = item.preferences
            context.insert(book)
            inserted[book.id] = book
        }
        // 备份里的阅读记录引用的是备份条目的 id：既有书按 id/内容键映射到本机实体，新书映射到刚插入的实体。
        var bookByEntryID: [UUID: Book] = [:]
        for item in backup.entries {
            if let book = inserted[item.id] ?? existingByID[item.id] ?? existingByKey[item.key] {
                bookByEntryID[item.id] = book
            }
        }
        let calendar = Calendar.current
        func dayStamp(_ date: Date) -> Int64 {
            Int64(calendar.startOfDay(for: date).timeIntervalSince1970)
        }
        let existingRecords = try context.fetch(FetchDescriptor<ReadingRecord>())
        var recordIDs = Set(existingRecords.map(\.id))
        var recordBySlot: [String: ReadingRecord] = [:]
        for record in existingRecords {
            let slot = "\(record.bookID.uuidString)|\(dayStamp(record.day))"
            if let current = recordBySlot[slot] {
                if record.duration > current.duration { recordBySlot[slot] = record }
            } else {
                recordBySlot[slot] = record
            }
        }
        var mergedRecords = 0
        for row in backup.records {
            guard let book = bookByEntryID[row.book] else { continue }
            let day = calendar.startOfDay(for: row.day)
            let slot = "\(book.id.uuidString)|\(dayStamp(day))"
            if let existingRecord = recordBySlot[slot] {
                // 同一本书同一天已有记录：取较大时长，不重复插入，重复恢复保持幂等。
                if row.seconds > existingRecord.duration + 0.5 {
                    existingRecord.duration = row.seconds
                    existingRecord.updatedAt = max(existingRecord.updatedAt, row.updated)
                    mergedRecords += 1
                }
            } else {
                let recordID = recordIDs.contains(row.id) ? UUID() : row.id
                recordIDs.insert(recordID)
                let record = ReadingRecord(id: recordID, bookID: book.id, bookTitle: book.title,
                                           bookAuthor: book.author, day: day, duration: row.seconds, updatedAt: row.updated)
                context.insert(record)
                recordBySlot[slot] = record
                mergedRecords += 1
            }
        }
        var restoredFonts = 0
        if let fonts = backup.fonts, !fonts.isEmpty {
            let fm = FileManager.default
            try fm.createDirectory(at: ImportedFont.directory, withIntermediateDirectories: true)
            let fontsDir = directory.appendingPathComponent("fonts", isDirectory: true)
            for font in fonts {
                let source = try Self.stagedURL(in: fontsDir, name: font.file)
                if try files.installFont(source, file: font.file) { restoredFonts += 1 }
            }
        }
        do { try commit(context) } catch { context.rollback(); throw error }
        files.commit()
        // 数据与文件提交之后只剩不可失败的收尾：偏好还原不能被字体安装失败跳过。
        if let prefs = backup.preferences {
            prefs.applyRestore(to: defaults)
            reloadDefaults()
        }
        var summary = "恢复 \(newItems.count) 本，修复 \(repaired) 本，跳过 \(backup.entries.count - newItems.count - repaired) 本"
        if mergedRecords > 0 {
            summary += "，合并 \(mergedRecords) 条阅读记录"
        }
        if restoredFonts > 0 {
            summary += "，恢复 \(restoredFonts) 个字体"
        }
        if backup.preferences != nil {
            summary += "，并已还原全局设置"
        }
        return summary + "。"
    }
}
