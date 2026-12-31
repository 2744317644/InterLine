import Foundation
import SwiftData
import SwiftUI
import UIKit
import InterLineCore
import CurlEngine

/// WebDAV 下载队列条目（供 ShelfModel 统一排队流式下载入库）。
struct WebDAVDownloadItem: Hashable, Sendable {
    let serverID: UUID
    let entry: WebDAVEntry
}

/// WebDAV 全局状态与同步引擎：
/// - 管理多台 WebDAV 服务器配置（密码严格存入 iOS Keychain，绝不进 UserDefaults / 备份 / 日志）；
/// - 提供轻量阅读进度/书签/阅读时长双向同步（支持退出阅读时后台静默自动同步）；
/// - 提供复用 `LibraryBackup` 的 WebDAV 增量整库备份与恢复。
@MainActor
final class WebDAVStore: ObservableObject {
    static let serversKey = "webdav.servers.v1"
    static let syncConfigKey = "webdav.sync.v1"
    static let syncFilename = "InterLine-sync.json"
    static let backupManifestFilename = "InterLine.json"

    @Published private(set) var servers: [WebDAVServer] = []
    @Published var syncConfig: WebDAVSyncConfig = WebDAVSyncConfig() {
        didSet {
            guard !isReloading else { return }
            persistSyncConfig()
        }
    }
    @Published private(set) var isSyncing = false
    @Published private(set) var lastSyncError: String?

    private let defaults: UserDefaults
    private let secrets: CloudSecretStore
    private let transportFactory: ((WebDAVServer, String) -> WebDAVHTTPTransport)?
    private var isReloading = false
    private var autoSyncTask: Task<Void, Never>?
    private var pendingAutoSync = false
    private var lastBackgroundSyncAt: Date = .distantPast
    private var lastForegroundSyncAt: Date = .distantPast
    private var activeBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid

    init(
        defaults: UserDefaults = .standard,
        secrets: CloudSecretStore = KeychainSecretStore(service: "com.interline.webdav"),
        transportFactory: ((WebDAVServer, String) -> WebDAVHTTPTransport)? = nil
    ) {
        self.defaults = defaults
        self.secrets = secrets
        self.transportFactory = transportFactory
        reload()
    }

    func reload() {
        isReloading = true
        defer { isReloading = false }
        if let data = defaults.data(forKey: Self.serversKey),
           let decoded = try? JSONDecoder().decode([WebDAVServer].self, from: data) {
            servers = decoded
        } else {
            servers = []
        }
        if let data = defaults.data(forKey: Self.syncConfigKey),
           let decoded = try? JSONDecoder().decode(WebDAVSyncConfig.self, from: data) {
            syncConfig = decoded
        } else {
            syncConfig = WebDAVSyncConfig()
        }
        if let selected = syncConfig.serverID, !servers.contains(where: { $0.id == selected }) {
            syncConfig.serverID = servers.first?.id
            persistSyncConfig()
        }
    }

    private func persistServers() {
        if let data = try? JSONEncoder().encode(servers) {
            defaults.set(data, forKey: Self.serversKey)
        }
    }

    private func persistSyncConfig() {
        if let data = try? JSONEncoder().encode(syncConfig) {
            defaults.set(data, forKey: Self.syncConfigKey)
        }
    }

    private func passwordKey(for id: UUID) -> String {
        "pwd.\(id.uuidString)"
    }

    func password(for serverID: UUID) -> String {
        guard let data = secrets.data(forKey: passwordKey(for: serverID)),
              let value = String(data: data, encoding: .utf8) else {
            return ""
        }
        return value
    }

    func saveServer(_ raw: WebDAVServer, password: String) {
        let server = raw.trimmed
        if let idx = servers.firstIndex(where: { $0.id == server.id }) {
            servers[idx] = server
        } else {
            servers.append(server)
        }
        secrets.set(Data(password.utf8), forKey: passwordKey(for: server.id))
        persistServers()
        if syncConfig.serverID == nil {
            syncConfig.serverID = server.id
        }
    }

    func deleteServer(id: UUID) {
        servers.removeAll { $0.id == id }
        secrets.set(nil, forKey: passwordKey(for: id))
        persistServers()
        if syncConfig.serverID == id {
            syncConfig.serverID = servers.first?.id
        }
    }

    func server(for id: UUID) -> WebDAVServer? {
        servers.first { $0.id == id }
    }

    var selectedSyncServer: WebDAVServer? {
        guard let id = syncConfig.serverID else { return nil }
        return server(for: id)
    }

    func makeClient(for server: WebDAVServer, passwordOverride: String? = nil) throws -> WebDAVClient {
        let pwd = passwordOverride ?? password(for: server.id)
        let customTransport = transportFactory?(server.trimmed, pwd)
        return try WebDAVClient(server: server, password: pwd, transport: customTransport)
    }

    func makeClient(serverID: UUID) throws -> WebDAVClient {
        guard let server = server(for: serverID) else {
            throw WebDAVError.serverNotFound
        }
        return try makeClient(for: server)
    }

    // MARK: - 自动静默同步（退出阅读 / 退后台抢同步 / 启动与回前台兜底）

    private func endActiveBackgroundTask() {
        guard activeBackgroundTaskID != .invalid else { return }
        let id = activeBackgroundTaskID
        activeBackgroundTaskID = .invalid
        UIApplication.shared.endBackgroundTask(id)
    }

    /// 退出书籍/漫画阅读器时触发（轻防抖 350ms，等退出保存与动画收尾后静默同步）。
    @discardableResult
    func triggerAutoSyncOnExit(
        container: ModelContainer,
        readerStore: ReaderSettingsStore? = nil,
        comicStore: ComicSettingsStore? = nil,
        interactionStore: ReaderInteractionStore? = nil,
        highRefreshManager: HighRefreshManager? = nil
    ) -> Bool {
        guard syncConfig.autoSyncOnExit, selectedSyncServer != nil else { return false }
        if isSyncing {
            pendingAutoSync = true
            return true
        }
        autoSyncTask?.cancel()
        endActiveBackgroundTask()
        autoSyncTask = Task { @MainActor [weak self] in
            // 轻微防抖 350ms，等退出保存与动画完全收尾后再发网络请求。
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, !Task.isCancelled else { return }
            await self.runSilentSync(
                container: container,
                readerStore: readerStore,
                comicStore: comicStore,
                interactionStore: interactionStore,
                highRefreshManager: highRefreshManager
            )
        }
        return true
    }

    /// 阅读中切进多任务卡片 / 退到后台 / 锁屏时立即抢同步（无延迟 + 申请系统后台任务续命，
    /// 尽量在用户划掉卡片前把几 KB 的进度清单发出）。
    @discardableResult
    func triggerAutoSyncOnBackground(
        container: ModelContainer,
        readerStore: ReaderSettingsStore? = nil,
        comicStore: ComicSettingsStore? = nil,
        interactionStore: ReaderInteractionStore? = nil,
        highRefreshManager: HighRefreshManager? = nil,
        minimumInterval: TimeInterval = 5,
        now: Date = Date()
    ) -> Bool {
        guard syncConfig.autoSyncOnExit, selectedSyncServer != nil else { return false }
        guard now.timeIntervalSince(lastBackgroundSyncAt) >= minimumInterval else { return false }
        lastBackgroundSyncAt = now
        if isSyncing {
            pendingAutoSync = true
            return true
        }
        autoSyncTask?.cancel()
        endActiveBackgroundTask()
        activeBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "InterLine.WebDAVSync") { [weak self] in
            Task { @MainActor [weak self] in
                self?.autoSyncTask?.cancel()
                self?.endActiveBackgroundTask()
            }
        }
        autoSyncTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.endActiveBackgroundTask() }
            guard !Task.isCancelled else { return }
            await self.runSilentSync(
                container: container,
                readerStore: readerStore,
                comicStore: comicStore,
                interactionStore: interactionStore,
                highRefreshManager: highRefreshManager
            )
        }
        return true
    }

    /// 冷启动或从后台切回前台时兜底同步（默认 60 秒冷却防抖）：
    /// 补传上次极速划掉或断网时未发出的本地进度，同时拉取其他设备最新进度。
    @discardableResult
    func triggerAutoSyncOnForeground(
        container: ModelContainer,
        readerStore: ReaderSettingsStore? = nil,
        comicStore: ComicSettingsStore? = nil,
        interactionStore: ReaderInteractionStore? = nil,
        highRefreshManager: HighRefreshManager? = nil,
        minimumInterval: TimeInterval = 60,
        now: Date = Date()
    ) -> Bool {
        guard syncConfig.autoSyncOnExit, selectedSyncServer != nil, !isSyncing else { return false }
        if now.timeIntervalSince(lastForegroundSyncAt) < minimumInterval { return false }
        if let lastSyncedAt = syncConfig.lastSyncedAt, now.timeIntervalSince(lastSyncedAt) < minimumInterval {
            return false
        }
        lastForegroundSyncAt = now
        autoSyncTask?.cancel()
        endActiveBackgroundTask()
        autoSyncTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.runSilentSync(
                container: container,
                readerStore: readerStore,
                comicStore: comicStore,
                interactionStore: interactionStore,
                highRefreshManager: highRefreshManager
            )
        }
        return true
    }

    private func runSilentSync(
        container: ModelContainer,
        readerStore: ReaderSettingsStore?,
        comicStore: ComicSettingsStore?,
        interactionStore: ReaderInteractionStore?,
        highRefreshManager: HighRefreshManager?
    ) async {
        do {
            _ = try await syncProgressNow(
                container: container,
                readerStore: readerStore,
                comicStore: comicStore,
                interactionStore: interactionStore,
                highRefreshManager: highRefreshManager
            )
        } catch {
            if case WebDAVError.cancelled = error { return }
            lastSyncError = error.localizedDescription
        }
        if pendingAutoSync {
            pendingAutoSync = false
            triggerAutoSyncOnExit(
                container: container,
                readerStore: readerStore,
                comicStore: comicStore,
                interactionStore: interactionStore,
                highRefreshManager: highRefreshManager
            )
        }
    }

    // MARK: - 轻量双向同步（阅读进度、书签、阅读时长与可选全局设置）

    @discardableResult
    func syncProgressNow(
        container: ModelContainer,
        readerStore: ReaderSettingsStore? = nil,
        comicStore: ComicSettingsStore? = nil,
        interactionStore: ReaderInteractionStore? = nil,
        highRefreshManager: HighRefreshManager? = nil
    ) async throws -> String {
        guard let server = selectedSyncServer else {
            throw WebDAVError.serverNotFound
        }
        guard !isSyncing else { return "同步进行中…" }
        isSyncing = true
        lastSyncError = nil
        defer { isSyncing = false }

        let client = try makeClient(for: server)
        let syncDir = server.normalizedSyncPath
        let syncFilePath = WebDAVServer.joinPath(syncDir, child: Self.syncFilename)

        try await client.ensureDirectory(at: syncDir)

        // 1. 拉取远端轻量清单（首次同步 404 时为 nil）
        let remoteData = try await client.downloadDataIfPresent(at: syncFilePath)
        let remoteSnapshot: WebDAVSyncSnapshot?
        if let remoteData {
            do {
                remoteSnapshot = try JSONDecoder().decode(WebDAVSyncSnapshot.self, from: remoteData)
            } catch {
                throw WebDAVError.invalidBackup("无法解析远端进度清单 \(Self.syncFilename)。")
            }
        } else {
            remoteSnapshot = nil
        }

        // 2. 采集本机书籍进度与阅读记录
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let localBooks = try context.fetch(FetchDescriptor<Book>())
        let bookByID = Dictionary(localBooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let bookByKey = Dictionary(localBooks.map { ("\($0.contentKind):\($0.fileHash)", $0) }, uniquingKeysWith: { first, _ in first })
        let localRecords = try context.fetch(FetchDescriptor<ReadingRecord>())

        let syncBooks = localBooks.map { WebDAVSyncSnapshot.BookProgress($0) }
        let syncRecords: [WebDAVSyncSnapshot.ReadingDayRecord] = localRecords.compactMap { record in
            guard let book = bookByID[record.bookID] else { return nil }
            return WebDAVSyncSnapshot.ReadingDayRecord(
                id: record.id,
                bookKey: "\(book.contentKind):\(book.fileHash)",
                bookTitle: record.bookTitle,
                bookAuthor: record.bookAuthor,
                day: record.day,
                updatedAt: record.updatedAt,
                duration: record.duration
            )
        }
        let localSnapshot = WebDAVSyncSnapshot(
            version: 1,
            updatedAt: syncConfig.lastSyncedAt ?? Date(),
            books: syncBooks,
            records: syncRecords,
            preferences: syncConfig.syncPreferences ? LibraryBackup.PreferencesSnapshot.capture(from: defaults) : nil
        )

        // 3. 纯函数双向合并（最新 lastOpenedAt 胜出；阅读时长同日取较大值；不丢其他设备书籍）
        let merged = WebDAVSyncMerger.merge(
            local: localSnapshot,
            remote: remoteSnapshot,
            syncPreferences: syncConfig.syncPreferences
        )

        // 4. 将远端更新写回本机数据库
        var updatedBooksCount = 0
        for item in merged.localBookUpdates {
            guard let book = bookByKey[item.key] else { continue }
            book.totalProgression = item.progress
            book.currentPageIndex = item.page
            book.pageCount = max(book.pageCount, item.count)
            book.lastOpenedAt = item.openedAt
            book.finishedAt = item.finishedAt
            book.locatorJSON = item.locatorJSON
            book.bookmarkData = item.bookmarkData
            book.readingPreferences = item.readingPreferences
            updatedBooksCount += 1
        }

        let gregorian = Calendar(identifier: .gregorian)
        var localRecordBySlot: [String: ReadingRecord] = [:]
        for record in localRecords {
            guard let book = bookByID[record.bookID] else { continue }
            let dayStamp = Int64(gregorian.startOfDay(for: record.day).timeIntervalSince1970)
            let slot = "\(book.contentKind):\(book.fileHash)|\(dayStamp)"
            if let existing = localRecordBySlot[slot] {
                if record.duration > existing.duration { localRecordBySlot[slot] = record }
            } else {
                localRecordBySlot[slot] = record
            }
        }
        var updatedRecordsCount = 0
        for item in merged.localRecordUpdates {
            guard let book = bookByKey[item.bookKey] else { continue }
            let dayStamp = Int64(gregorian.startOfDay(for: item.day).timeIntervalSince1970)
            let slot = "\(item.bookKey)|\(dayStamp)"
            if let existing = localRecordBySlot[slot] {
                if item.duration > existing.duration + 0.5 {
                    existing.duration = item.duration
                    existing.updatedAt = max(existing.updatedAt, item.updatedAt)
                    updatedRecordsCount += 1
                }
            } else {
                let inserted = ReadingRecord(
                    id: item.id,
                    bookID: book.id,
                    bookTitle: book.title,
                    bookAuthor: book.author,
                    day: item.day,
                    duration: item.duration,
                    updatedAt: item.updatedAt
                )
                context.insert(inserted)
                localRecordBySlot[slot] = inserted
                updatedRecordsCount += 1
            }
        }

        if updatedBooksCount > 0 || updatedRecordsCount > 0 {
            try context.save()
        }

        if merged.applyRemotePreferences, let remotePrefs = merged.mergedSnapshot.preferences {
            remotePrefs.apply(to: defaults)
            readerStore?.reloadFromDefaults()
            comicStore?.reloadFromDefaults()
            interactionStore?.reloadFromDefaults()
            highRefreshManager?.reloadFromDefaults()
        }

        // 5. 若合并结果相对远端有新内容，回传至 WebDAV
        if merged.shouldUpload {
            let encoded = try JSONEncoder().encode(merged.mergedSnapshot)
            try await client.uploadData(encoded, to: syncFilePath)
        }

        var parts: [String] = []
        if updatedBooksCount > 0 { parts.append("更新本机 \(updatedBooksCount) 本进度") }
        if updatedRecordsCount > 0 { parts.append("合并 \(updatedRecordsCount) 条阅读记录") }
        if merged.applyRemotePreferences { parts.append("已同步全局设置") }
        if merged.shouldUpload { parts.append("已上传云端") }
        let summary = parts.isEmpty ? "已与云端保持一致" : parts.joined(separator: "，")
        syncConfig.lastSyncedAt = Date()
        syncConfig.lastSyncSummary = summary
        return summary
    }

    // MARK: - WebDAV 增量整库备份与恢复（复用 LibraryBackup，按 SHA-256 跳过已存在原书）

    func backupLibraryToWebDAV(
        container: ModelContainer,
        onStatus: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        guard let server = selectedSyncServer else {
            throw WebDAVError.serverNotFound
        }
        guard !isSyncing else { return "同步进行中…" }
        isSyncing = true
        lastSyncError = nil
        defer { isSyncing = false }

        let client = try makeClient(for: server)
        let syncDir = server.normalizedSyncPath
        let booksDir = WebDAVServer.joinPath(syncDir, child: "books")
        let coversDir = WebDAVServer.joinPath(syncDir, child: "covers")
        let fontsDir = WebDAVServer.joinPath(syncDir, child: "fonts")

        onStatus("正在准备远端备份目录…")
        try await client.ensureDirectory(at: syncDir)
        try await client.ensureDirectory(at: booksDir)
        try await client.ensureDirectory(at: coversDir)
        try await client.ensureDirectory(at: fontsDir)

        onStatus("正在比对云端已有文件…")
        let existingBooks = Set((try await client.listDirectory(at: booksDir)).filter { !$0.isDirectory }.map(\.name))
        let existingCovers = Set((try await client.listDirectory(at: coversDir)).filter { !$0.isDirectory }.map(\.name))
        let existingFonts = Set((try await client.listDirectory(at: fontsDir)).filter { !$0.isDirectory }.map(\.name))

        let context = ModelContext(container)
        var backup = try LibraryBackup(context: context, defaults: defaults)
        let fm = FileManager.default

        var uploadedBooks = 0
        var skippedBooks = 0
        for (idx, item) in backup.entries.enumerated() {
            try Task.checkCancellation()
            let bookURL = BookStorage.fileURL(forHash: item.hash, fileFormat: item.format)
            if existingBooks.contains(item.filename) {
                skippedBooks += 1
            } else if fm.fileExists(atPath: bookURL.path) {
                onStatus("正在上传原书（\(idx + 1)/\(backup.entries.count)）…")
                try await client.uploadFile(
                    from: bookURL,
                    to: WebDAVServer.joinPath(booksDir, child: item.filename)
                )
                uploadedBooks += 1
            }

            let coverURL = BookStorage.coverURL(forHash: item.hash)
            let coverName = coverURL.lastPathComponent
            if !existingCovers.contains(coverName), fm.fileExists(atPath: coverURL.path) {
                try await client.uploadFile(
                    from: coverURL,
                    to: WebDAVServer.joinPath(coversDir, child: coverName),
                    contentType: "image/jpeg"
                )
            }
        }

        let installedFonts = ImportedFont.installed()
        var fontManifest: [LibraryBackup.FontFile] = []
        for font in installedFonts {
            guard let source = font.url, fm.fileExists(atPath: source.path) else { continue }
            let hash = try await BookStorage.sha256(of: source)
            fontManifest.append(LibraryBackup.FontFile(file: font.file, hash: hash))
            if !existingFonts.contains(font.file) {
                onStatus("正在上传导入字体 \(font.file)…")
                try await client.uploadFile(
                    from: source,
                    to: WebDAVServer.joinPath(fontsDir, child: font.file)
                )
            }
        }
        if !fontManifest.isEmpty {
            backup.fonts = fontManifest
        }

        onStatus("正在上传书库清单…")
        let manifestData = try JSONEncoder().encode(backup)
        try await client.uploadData(
            manifestData,
            to: WebDAVServer.joinPath(syncDir, child: Self.backupManifestFilename)
        )

        let summary = "备份完成：新上传 \(uploadedBooks) 本，跳过云端已有 \(skippedBooks) 本。"
        syncConfig.lastSyncedAt = Date()
        syncConfig.lastSyncSummary = summary
        return summary
    }

    func restoreLibraryFromWebDAV(
        container: ModelContainer,
        readerStore: ReaderSettingsStore? = nil,
        comicStore: ComicSettingsStore? = nil,
        interactionStore: ReaderInteractionStore? = nil,
        highRefreshManager: HighRefreshManager? = nil,
        onStatus: @escaping @MainActor (String) -> Void
    ) async throws -> String {
        guard let server = selectedSyncServer else {
            throw WebDAVError.serverNotFound
        }
        guard !isSyncing else { return "同步进行中…" }
        isSyncing = true
        lastSyncError = nil
        defer { isSyncing = false }

        let client = try makeClient(for: server)
        let syncDir = server.normalizedSyncPath
        let manifestPath = WebDAVServer.joinPath(syncDir, child: Self.backupManifestFilename)

        onStatus("正在下载云端书库清单…")
        guard let manifestData = try await client.downloadDataIfPresent(at: manifestPath) else {
            throw WebDAVError.notFound(manifestPath)
        }
        let backup: LibraryBackup
        do {
            backup = try JSONDecoder().decode(LibraryBackup.self, from: manifestData)
        } catch {
            throw WebDAVError.invalidBackup("无法解码云端清单 \(Self.backupManifestFilename)。")
        }

        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("webdav-restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        try manifestData.write(to: stagingDir.appendingPathComponent(Self.backupManifestFilename), options: .atomic)

        let booksDir = WebDAVServer.joinPath(syncDir, child: "books")
        let coversDir = WebDAVServer.joinPath(syncDir, child: "covers")
        let fontsDir = WebDAVServer.joinPath(syncDir, child: "fonts")

        for (idx, item) in backup.entries.enumerated() {
            try Task.checkCancellation()
            let stagedBook = stagingDir.appendingPathComponent(item.filename)
            let localExisting = BookStorage.fileURL(forHash: item.hash, fileFormat: item.format)
            // 本机已有相同 SHA-256 的原书直接复用，免去重复下载流量。
            if fm.fileExists(atPath: localExisting.path),
               (try? await BookStorage.sha256(of: localExisting)) == item.hash {
                if !fm.fileExists(atPath: stagedBook.path) {
                    try fm.copyItem(at: localExisting, to: stagedBook)
                }
            } else {
                onStatus("正在下载原书（\(idx + 1)/\(backup.entries.count)）…")
                try await client.downloadFile(
                    at: WebDAVServer.joinPath(booksDir, child: item.filename),
                    to: stagedBook
                )
            }

            let coverName = "\(item.hash).jpg"
            let stagedCover = stagingDir.appendingPathComponent(coverName)
            let localCover = BookStorage.coverURL(forHash: item.hash)
            if fm.fileExists(atPath: localCover.path) {
                if !fm.fileExists(atPath: stagedCover.path) {
                    try? fm.copyItem(at: localCover, to: stagedCover)
                }
            } else {
                try? await client.downloadFile(
                    at: WebDAVServer.joinPath(coversDir, child: coverName),
                    to: stagedCover
                )
            }
        }

        if let fonts = backup.fonts, !fonts.isEmpty {
            let stagedFontsDir = stagingDir.appendingPathComponent("fonts", isDirectory: true)
            try fm.createDirectory(at: stagedFontsDir, withIntermediateDirectories: true)
            for font in fonts {
                try Task.checkCancellation()
                onStatus("正在下载字体 \(font.file)…")
                try await client.downloadFile(
                    at: WebDAVServer.joinPath(fontsDir, child: font.file),
                    to: stagedFontsDir.appendingPathComponent(font.file)
                )
            }
        }

        onStatus("正在校验并写入本机书库…")
        let summary = try await LibraryBackup.restore(
            from: stagingDir,
            container: container,
            defaults: defaults,
            reloadDefaults: {
                readerStore?.reloadFromDefaults()
                comicStore?.reloadFromDefaults()
                interactionStore?.reloadFromDefaults()
                highRefreshManager?.reloadFromDefaults()
            }
        )
        syncConfig.lastSyncedAt = Date()
        syncConfig.lastSyncSummary = summary
        return summary
    }
}
