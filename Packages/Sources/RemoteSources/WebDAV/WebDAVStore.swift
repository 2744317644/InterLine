import Foundation
import SwiftData
import SwiftUI
import UIKit
import InterLineCore

/// WebDAV 下载队列条目（供 ShelfModel 统一排队流式下载入库）。
public struct WebDAVDownloadItem: Hashable, Sendable {
    public let serverID: UUID
    public let entry: WebDAVEntry

    public init(
        serverID: UUID,
        entry: WebDAVEntry
    ) {
        self.serverID = serverID
        self.entry = entry
    }
}

/// WebDAV 全局状态与同步引擎：
/// - 管理多台 WebDAV 服务器配置（密码严格存入 iOS Keychain，绝不进 UserDefaults / 备份 / 日志）；
/// - 提供轻量阅读进度/书签/阅读时长双向同步（支持退出阅读时后台静默自动同步）；
/// - 提供复用 `LibraryBackup` 的 WebDAV 增量整库备份与恢复。
@MainActor
public final class WebDAVStore: ObservableObject, ReadingSyncTriggering {
    public static let serversKey = "webdav.servers.v1"
    public static let syncConfigKey = "webdav.sync.v1"
    public static let syncFilename = "InterLine-sync.json"
    public static let backupManifestFilename = "InterLine.json"

    @Published public private(set) var servers: [WebDAVServer] = []
    @Published public var syncConfig: WebDAVSyncConfig = WebDAVSyncConfig() {
        didSet {
            guard !isReloading else { return }
            persistSyncConfig()
        }
    }
    @Published public private(set) var isSyncing = false
    @Published public private(set) var lastSyncError: String?

    private let defaults: UserDefaults
    private let secrets: CloudSecretStore
    private let transportFactory: ((WebDAVServer, String) -> WebDAVHTTPTransport)?
    private var isReloading = false
    private var autoSyncTask: Task<Void, Never>?
    private var pendingAutoSync = false
    private var lastBackgroundSyncAt: Date = .distantPast
    private var lastForegroundSyncAt: Date = .distantPast
    private var activeBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var autoSyncRunID = UUID()
    private var progressSyncTask: Task<String, Error>?
    private var progressSyncToken: UUID?
    /// 正在阅读的书籍 ID：进度同步时不回写其进度，避免覆盖阅读器当前定位。
    private var activeReadingBookIDs: Set<UUID> = []
    /// 远端偏好写回 UserDefaults 后需要重新加载的仓库集合（由 App 壳层强制注入，避免反向依赖特性模块；禁止默认空实现静默漏刷新）。
    public var reloadDefaults: @MainActor () -> Void

    public init(
        defaults: UserDefaults = .standard,
        secrets: CloudSecretStore = KeychainSecretStore(service: "com.interline.webdav"),
        transportFactory: ((WebDAVServer, String) -> WebDAVHTTPTransport)? = nil,
        reloadDefaults: @escaping @MainActor () -> Void
    ) {
        self.defaults = defaults
        self.secrets = secrets
        self.transportFactory = transportFactory
        self.reloadDefaults = reloadDefaults
        reload()
    }

    public func reload() {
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

    public func password(for serverID: UUID) -> String {
        guard let data = secrets.data(forKey: passwordKey(for: serverID)),
              let value = String(data: data, encoding: .utf8) else {
            return ""
        }
        return value
    }

    @discardableResult
    public func saveServer(_ raw: WebDAVServer, password: String) -> Bool {
        let server = raw.trimmed
        secrets.set(Data(password.utf8), forKey: passwordKey(for: server.id))
        if let error = secrets.error(forKey: passwordKey(for: server.id)) {
            lastSyncError = "保存服务器密码失败：\(error.localizedDescription)"
            return false
        }
        if let idx = servers.firstIndex(where: { $0.id == server.id }) {
            servers[idx] = server
        } else {
            servers.append(server)
        }
        persistServers()
        if syncConfig.serverID == nil {
            syncConfig.serverID = server.id
        }
        return true
    }

    public func deleteServer(id: UUID) {
        servers.removeAll { $0.id == id }
        secrets.set(nil, forKey: passwordKey(for: id))
        if let error = secrets.error(forKey: passwordKey(for: id)) {
            lastSyncError = "删除服务器密码失败：\(error.localizedDescription)"
        }
        persistServers()
        if syncConfig.serverID == id {
            syncConfig.serverID = servers.first?.id
        }
    }

    public func server(for id: UUID) -> WebDAVServer? {
        servers.first { $0.id == id }
    }

    public var selectedSyncServer: WebDAVServer? {
        guard let id = syncConfig.serverID else { return nil }
        return server(for: id)
    }

    public func makeClient(for server: WebDAVServer, passwordOverride: String? = nil) throws -> WebDAVClient {
        let pwd = passwordOverride ?? password(for: server.id)
        let customTransport = transportFactory?(server.trimmed, pwd)
        return try WebDAVClient(server: server, password: pwd, transport: customTransport)
    }

    public func makeClient(serverID: UUID) throws -> WebDAVClient {
        guard let server = server(for: serverID) else {
            throw WebDAVError.serverNotFound
        }
        return try makeClient(for: server)
    }

    // MARK: - 在读保护

    public func beginReading(book: Book) {
        activeReadingBookIDs.insert(book.id)
    }

    public func endReading(book: Book) {
        activeReadingBookIDs.remove(book.id)
    }

    /// 供测试/调用方显式标记某本书是否处于阅读中。
    public func setReadingActive(bookID: UUID, active: Bool) {
        if active {
            activeReadingBookIDs.insert(bookID)
        } else {
            activeReadingBookIDs.remove(bookID)
        }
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
    public func triggerAutoSyncOnExit(
        container: ModelContainer
    ) -> Bool {
        guard syncConfig.autoSyncOnExit, selectedSyncServer != nil else { return false }
        if isSyncing || autoSyncTask != nil {
            pendingAutoSync = true
            return true
        }
        endActiveBackgroundTask()
        scheduleAutoSync(container: container, delayMilliseconds: 350, needsBackgroundTask: false)
        return true
    }

    /// 阅读中切进多任务卡片 / 退到后台 / 锁屏时立即抢同步（无延迟 + 申请系统后台任务续命，
    /// 尽量在用户划掉卡片前把几 KB 的进度清单发出）。
    @discardableResult
    public func triggerAutoSyncOnBackground(
        container: ModelContainer,
        minimumInterval: TimeInterval = 5,
        now: Date = Date()
    ) -> Bool {
        guard syncConfig.autoSyncOnExit, selectedSyncServer != nil else { return false }
        guard now.timeIntervalSince(lastBackgroundSyncAt) >= minimumInterval else { return false }
        lastBackgroundSyncAt = now
        if isSyncing || autoSyncTask != nil {
            pendingAutoSync = true
            return true
        }
        scheduleAutoSync(container: container, delayMilliseconds: 0, needsBackgroundTask: true)
        return true
    }

    /// 冷启动或从后台切回前台时兜底同步（默认 60 秒冷却防抖）：
    /// 补传上次极速划掉或断网时未发出的本地进度，同时拉取其他设备最新进度。
    @discardableResult
    public func triggerAutoSyncOnForeground(
        container: ModelContainer,
        minimumInterval: TimeInterval = 60,
        now: Date = Date()
    ) -> Bool {
        guard syncConfig.autoSyncOnExit, selectedSyncServer != nil else { return false }
        if now.timeIntervalSince(lastForegroundSyncAt) < minimumInterval { return false }
        if let lastSyncedAt = syncConfig.lastSyncedAt, now.timeIntervalSince(lastSyncedAt) < minimumInterval {
            return false
        }
        lastForegroundSyncAt = now
        if isSyncing || autoSyncTask != nil {
            pendingAutoSync = true
            return true
        }
        scheduleAutoSync(container: container, delayMilliseconds: 0, needsBackgroundTask: false)
        return true
    }

    /// 自动同步串行调度：已有任务在飞时不再取消，而是由 `pendingAutoSync` 在收尾后接续执行。
    private func scheduleAutoSync(
        container: ModelContainer,
        delayMilliseconds: Int,
        needsBackgroundTask: Bool
    ) {
        let runID = UUID()
        autoSyncRunID = runID
        if needsBackgroundTask {
            endActiveBackgroundTask()
            activeBackgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "InterLine.WebDAVSync") { [weak self] in
                Task { @MainActor [weak self] in
                    self?.autoSyncTask?.cancel()
                    self?.endActiveBackgroundTask()
                }
            }
        }
        autoSyncTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if delayMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(delayMilliseconds))
            }
            guard !Task.isCancelled else { return }
            await self.runSilentSync(container: container, runID: runID)
        }
    }

    private func runSilentSync(container: ModelContainer, runID: UUID) async {
        defer {
            if autoSyncRunID == runID {
                autoSyncTask = nil
                endActiveBackgroundTask()
            }
        }
        repeat {
            pendingAutoSync = false
            do {
                _ = try await syncProgressNow(container: container)
            } catch {
                if case WebDAVError.cancelled = error { return }
                if Task.isCancelled { return }
                lastSyncError = error.localizedDescription
            }
        } while pendingAutoSync && !Task.isCancelled
        pendingAutoSync = false
    }

    // MARK: - 轻量双向同步（阅读进度、书签、阅读时长与可选全局设置）

    @discardableResult
    public func syncProgressNow(
        container: ModelContainer
    ) async throws -> String {
        // 已有同步在飞时等待其结束，再执行一次新的合并（手动同步返回真实结果而非伪“进行中”）。
        // 注意只用一次等待而非 while 自旋：旧任务的清理发生在它自己的调用方恢复之后，
        // 若这里反复检查已完成但尚未清理的旧任务，会忙等饿死主线程。
        if let existing = progressSyncTask {
            _ = try? await existing.value
        }
        let token = UUID()
        progressSyncToken = token
        let task = Task { @MainActor [weak self] () throws -> String in
            guard let self else { throw WebDAVError.cancelled }
            return try await self.performProgressSync(container: container)
        }
        progressSyncTask = task
        defer {
            if progressSyncToken == token {
                progressSyncTask = nil
                progressSyncToken = nil
            }
        }
        return try await task.value
    }

    private func performProgressSync(container: ModelContainer) async throws -> String {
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

        // 1. 拉取远端轻量清单与 ETag（首次同步 404 时为 nil）
        let downloaded = try await client.downloadDataWithETagIfPresent(at: syncFilePath)
        var remoteETag = downloaded?.etag
        var createdRemote = downloaded == nil
        var mutableRemoteSnapshot: WebDAVSyncSnapshot?
        var corruptBackupPath: String?
        if let remoteData = downloaded?.data {
            do {
                mutableRemoteSnapshot = try JSONDecoder().decode(WebDAVSyncSnapshot.self, from: remoteData)
            } catch {
                // 损坏自愈：把坏清单改名备份，再按“云端无清单”用本机重建。
                let stamp = Int(Date().timeIntervalSince1970)
                let backupPath = WebDAVServer.joinPath(syncDir, child: "InterLine-sync.corrupt-\(stamp).json")
                try? await client.move(from: syncFilePath, to: backupPath, overwrite: false)
                corruptBackupPath = backupPath
                mutableRemoteSnapshot = nil
                remoteETag = nil
                createdRemote = true
            }
        } else {
            mutableRemoteSnapshot = nil
        }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let gregorian = Calendar(identifier: .gregorian)
        var updatedBooksCount = 0
        var updatedRecordsCount = 0
        var uploaded = false
        var appliedRemotePreferences = false

        // 遇到 412（其他设备并发修改）时重新拉取并重新合并，最多 3 轮。
        for attempt in 0...2 {
            // 2. 采集本机书籍进度与阅读记录
            let localBooks = try context.fetch(FetchDescriptor<Book>())
            let localRecords = try context.fetch(FetchDescriptor<ReadingRecord>())
            let bookByID = Dictionary(localBooks.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let bookByKey = Dictionary(localBooks.map { ("\($0.contentKind):\($0.fileHash)", $0) }, uniquingKeysWith: { first, _ in first })
            let localSnapshot = WebDAVSyncSnapshot(
                version: 2,
                updatedAt: syncConfig.lastSyncedAt ?? Date(),
                books: localBooks.map { WebDAVSyncSnapshot.BookProgress($0) },
                records: localRecords.compactMap { record in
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
                },
                preferences: syncConfig.syncPreferences ? LibraryBackup.PreferencesSnapshot.capture(from: defaults) : nil
            )

            // 3. 纯函数双向合并（最新进度时间胜出；阅读时长同日取较大值；书签并集+墓碑）
            let merged = WebDAVSyncMerger.merge(
                local: localSnapshot,
                remote: mutableRemoteSnapshot,
                syncPreferences: syncConfig.syncPreferences
            )

            // 4. 将远端更新写回本机数据库；正在阅读的书跳过远端回写，避免覆盖阅读器当前定位。
            // 若书架正在删除/导入/恢复备份，先礼貌等待锁释放，再用 LibraryChanges 互斥写库。
            var waited = 0
            while LibraryChanges.isBusy && waited < 60 {
                try? await Task.sleep(for: .milliseconds(50))
                waited += 1
            }
            if !merged.localBookUpdates.isEmpty || !merged.localRecordUpdates.isEmpty {
                try LibraryChanges.begin()
                defer { LibraryChanges.end() }
                for item in merged.localBookUpdates {
                    guard let book = bookByKey[item.key],
                          !activeReadingBookIDs.contains(book.id) else { continue }
                    book.totalProgression = item.progress
                    book.currentPageIndex = item.page
                    book.pageCount = max(book.pageCount, item.count)
                    book.lastOpenedAt = item.openedAt
                    book.finishedAt = item.finishedAt
                    book.locatorJSON = item.locatorJSON
                    book.bookmarkData = item.bookmarkData
                    book.bookmarkTombstones = BookmarkSync.encodeTombstones(item.bookmarkTombstones ?? [:])
                    book.readingPreferences = item.readingPreferences
                    // 远端回写本机时保留远端进度时间，不刷新为当前时间。
                    book.progressUpdatedAt = item.progressUpdatedAt
                    updatedBooksCount += 1
                }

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
            }

            if merged.applyRemotePreferences, let mergedPrefs = merged.mergedSnapshot.preferences {
                mergedPrefs.applyMerge(to: defaults)
                appliedRemotePreferences = true
                reloadDefaults()
            }

            // 5. 若合并结果相对远端有新内容，带条件头回传至 WebDAV
            if !merged.shouldUpload { break }

            let encoded = try JSONEncoder().encode(merged.mergedSnapshot)
            do {
                try await client.uploadData(
                    encoded,
                    to: syncFilePath,
                    ifMatch: remoteETag,
                    createOnly: createdRemote
                )
                uploaded = true
                break
            } catch WebDAVError.preconditionFailed where attempt < 2 {
                let latest = try await client.downloadDataWithETagIfPresent(at: syncFilePath)
                remoteETag = latest?.etag
                createdRemote = latest == nil
                if let data = latest?.data {
                    do {
                        mutableRemoteSnapshot = try JSONDecoder().decode(WebDAVSyncSnapshot.self, from: data)
                    } catch {
                        mutableRemoteSnapshot = nil
                        remoteETag = nil
                        createdRemote = true
                    }
                } else {
                    mutableRemoteSnapshot = nil
                }
            }
        }

        var parts: [String] = []
        if updatedBooksCount > 0 { parts.append("更新本机 \(updatedBooksCount) 本进度") }
        if updatedRecordsCount > 0 { parts.append("合并 \(updatedRecordsCount) 条阅读记录") }
        if appliedRemotePreferences { parts.append("已同步全局设置") }
        if uploaded { parts.append("已上传云端") }
        if corruptBackupPath != nil { parts.append("已将损坏的远端清单备份并重建") }
        let summary = parts.isEmpty ? "已与云端保持一致" : parts.joined(separator: "，")
        syncConfig.lastSyncedAt = Date()
        syncConfig.lastSyncSummary = summary
        return summary
    }

    // MARK: - WebDAV 增量整库备份与恢复（复用 LibraryBackup，按 SHA-256 跳过已存在原书）

    public func backupLibraryToWebDAV(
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
        // 远端同名文件仅当大小与本地一致时才视为“已存在”；半截文件会重新上传。
        let existingBooks = Dictionary((try await client.listDirectory(at: booksDir)).filter { !$0.isDirectory }.map { ($0.name, $0.size) }, uniquingKeysWith: { _, last in last })
        let existingCovers = Dictionary((try await client.listDirectory(at: coversDir)).filter { !$0.isDirectory }.map { ($0.name, $0.size) }, uniquingKeysWith: { _, last in last })
        let existingFonts = Dictionary((try await client.listDirectory(at: fontsDir)).filter { !$0.isDirectory }.map { ($0.name, $0.size) }, uniquingKeysWith: { _, last in last })

        let context = ModelContext(container)
        var backup = try LibraryBackup(context: context, defaults: defaults)
        let fm = FileManager.default

        var uploadedBooks = 0
        var skippedBooks = 0
        for (idx, item) in backup.entries.enumerated() {
            try Task.checkCancellation()
            let bookURL = BookStorage.fileURL(forHash: item.hash, fileFormat: item.format)
            let localBookSize = Self.fileSize(of: bookURL, fm: fm)
            if let remoteSize = existingBooks[item.filename], remoteSize == localBookSize {
                skippedBooks += 1
            } else if fm.fileExists(atPath: bookURL.path) {
                onStatus("正在上传原书（\(idx + 1)/\(backup.entries.count)）…")
                try await uploadVerified(
                    client: client,
                    fileURL: bookURL,
                    to: WebDAVServer.joinPath(booksDir, child: item.filename),
                    localSize: localBookSize,
                    parentDir: booksDir
                )
                uploadedBooks += 1
            }

            // CR-351：云端封面名使用书籍 ID，旧版 hash 命名仍然保留在清单之外，恢复时兼容回退。
            if let coverURL = BookStorage.existingCoverURL(forHash: item.hash, bookID: item.id) {
                let coverName = "\(item.id.uuidString).jpg"
                let localCoverSize = Self.fileSize(of: coverURL, fm: fm)
                if existingCovers[coverName] != localCoverSize {
                    try await uploadVerified(
                        client: client,
                        fileURL: coverURL,
                        to: WebDAVServer.joinPath(coversDir, child: coverName),
                        localSize: localCoverSize,
                        parentDir: coversDir,
                        contentType: "image/jpeg"
                    )
                }
            }
        }

        let installedFonts = ImportedFont.installed()
        var fontManifest: [LibraryBackup.FontFile] = []
        for font in installedFonts {
            guard let source = font.url, fm.fileExists(atPath: source.path) else { continue }
            let hash = try await BookStorage.sha256(of: source)
            fontManifest.append(LibraryBackup.FontFile(file: font.file, hash: hash))
            let localFontSize = Self.fileSize(of: source, fm: fm)
            if existingFonts[font.file] != localFontSize {
                onStatus("正在上传导入字体 \(font.file)…")
                try await uploadVerified(
                    client: client,
                    fileURL: source,
                    to: WebDAVServer.joinPath(fontsDir, child: font.file),
                    localSize: localFontSize,
                    parentDir: fontsDir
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

    private static func fileSize(of url: URL, fm: FileManager) -> Int64 {
        guard let attrs = try? fm.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }

    /// 原子上传（.part → MOVE）后用远端目录列表校验文件大小。
    @discardableResult
    private func uploadVerified(
        client: WebDAVClient,
        fileURL: URL,
        to remotePath: String,
        localSize: Int64,
        parentDir: String,
        contentType: String = "application/octet-stream"
    ) async throws -> Bool {
        try await client.uploadFileAtomically(from: fileURL, to: remotePath, contentType: contentType)
        let fileName = remotePath.split(separator: "/").last.map(String.init) ?? fileURL.lastPathComponent
        let listed = try await client.listDirectory(at: parentDir)
        guard listed.contains(where: { !$0.isDirectory && $0.name == fileName && $0.size == localSize }) else {
            throw WebDAVError.network("云端文件大小校验失败（\(fileName)），已重新上传失败，请重试。")
        }
        return true
    }

    public func restoreLibraryFromWebDAV(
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
        do {
            try backup.validateManifest()
        } catch {
            throw WebDAVError.invalidBackup("云端清单校验失败，已取消恢复：\(Self.backupManifestFilename)。")
        }

        let fm = FileManager.default
        let stagingDir = fm.temporaryDirectory.appendingPathComponent("webdav-restore-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let booksDir = WebDAVServer.joinPath(syncDir, child: "books")
        let coversDir = WebDAVServer.joinPath(syncDir, child: "covers")
        let fontsDir = WebDAVServer.joinPath(syncDir, child: "fonts")

        var stagedEntryIDs = Set<UUID>()
        var stagedFontFiles = Set<String>()
        var failedTitles: [String] = []

        for (idx, item) in backup.entries.enumerated() {
            try Task.checkCancellation()
            let stagedBook = try LibraryBackup.stagedURL(in: stagingDir, name: item.filename)
            let localExisting = BookStorage.fileURL(forHash: item.hash, fileFormat: item.format)
            // 本机已有相同 SHA-256 的原书直接复用，免去重复下载流量。
            var bookStaged = false
            if fm.fileExists(atPath: localExisting.path),
               (try? await BookStorage.sha256(of: localExisting)) == item.hash {
                if !fm.fileExists(atPath: stagedBook.path) {
                    try fm.copyItem(at: localExisting, to: stagedBook)
                }
                bookStaged = (try? await BookStorage.sha256(of: stagedBook)) == item.hash
            } else {
                let remoteBookPath = WebDAVServer.joinPath(booksDir, child: item.filename)
                // 单本下载/校验失败重试一次；仍失败则跳过该本，不拖垮整次恢复。
                for attempt in 0..<2 {
                    if attempt > 0 { try? fm.removeItem(at: stagedBook) }
                    do {
                        onStatus("正在下载原书（\(idx + 1)/\(backup.entries.count)）…")
                        try await client.downloadFile(at: remoteBookPath, to: stagedBook)
                        if (try? await BookStorage.sha256(of: stagedBook)) == item.hash {
                            bookStaged = true
                            break
                        }
                    } catch {
                        if Task.isCancelled { throw CancellationError() }
                    }
                }
            }
            guard bookStaged else {
                try? fm.removeItem(at: stagedBook)
                failedTitles.append(item.title)
                continue
            }
            stagedEntryIDs.insert(item.id)

            let primaryCoverName = "\(item.id.uuidString).jpg"
            let legacyCoverName = "\(item.hash).jpg"
            let stagedCover = try LibraryBackup.stagedURL(in: stagingDir, name: primaryCoverName)
            if let localCover = BookStorage.existingCoverURL(forHash: item.hash, bookID: item.id) {
                if !fm.fileExists(atPath: stagedCover.path) {
                    try? fm.copyItem(at: localCover, to: stagedCover)
                }
            } else {
                do {
                    try await client.downloadFile(
                        at: WebDAVServer.joinPath(coversDir, child: primaryCoverName),
                        to: stagedCover
                    )
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    let stagedLegacy = try LibraryBackup.stagedURL(in: stagingDir, name: legacyCoverName)
                    try? await client.downloadFile(
                        at: WebDAVServer.joinPath(coversDir, child: legacyCoverName),
                        to: stagedLegacy
                    )
                }
            }
        }

        if let fonts = backup.fonts, !fonts.isEmpty {
            let stagedFontsDir = stagingDir.appendingPathComponent("fonts", isDirectory: true)
            try fm.createDirectory(at: stagedFontsDir, withIntermediateDirectories: true)
            for font in fonts {
                try Task.checkCancellation()
                onStatus("正在下载字体 \(font.file)…")
                let stagedFont = try LibraryBackup.stagedURL(in: stagedFontsDir, name: font.file)
                do {
                    try await client.downloadFile(
                        at: WebDAVServer.joinPath(fontsDir, child: font.file),
                        to: stagedFont
                    )
                    if (try? await BookStorage.sha256(of: stagedFont)) == font.hash {
                        stagedFontFiles.insert(font.file)
                    } else {
                        try? fm.removeItem(at: stagedFont)
                    }
                } catch {
                    if Task.isCancelled { throw CancellationError() }
                    try? fm.removeItem(at: stagedFont)
                }
            }
        }

        // 只把成功落盘的原书/字体写进暂存清单，避免校验失败的文件阻断整库恢复。
        let trimmedManifest = Self.manifestData(
            from: manifestData,
            keepingEntryIDs: stagedEntryIDs,
            keepingFontFiles: stagedFontFiles
        )
        try trimmedManifest.write(to: stagingDir.appendingPathComponent(Self.backupManifestFilename), options: .atomic)

        onStatus("正在校验并写入本机书库…")
        var summary = try await LibraryBackup.restore(
            from: stagingDir,
            container: container,
            defaults: defaults,
            reloadDefaults: reloadDefaults
        )
        if !failedTitles.isEmpty {
            let preview = failedTitles.prefix(3).joined(separator: "、")
            let more = failedTitles.count > 3 ? " 等" : ""
            summary += "；\(failedTitles.count) 本下载校验失败已跳过：\(preview)\(more)"
        }
        syncConfig.lastSyncedAt = Date()
        syncConfig.lastSyncSummary = summary
        return summary
    }

    private static func manifestData(
        from original: Data,
        keepingEntryIDs: Set<UUID>,
        keepingFontFiles: Set<String>
    ) -> Data {
        guard var object = (try? JSONSerialization.jsonObject(with: original)) as? [String: Any] else {
            return original
        }
        if let entries = object["entries"] as? [[String: Any]] {
            object["entries"] = entries.filter { entry in
                guard let idString = entry["id"] as? String, let id = UUID(uuidString: idString) else { return false }
                return keepingEntryIDs.contains(id)
            }
        }
        if let fonts = object["fonts"] as? [[String: Any]] {
            object["fonts"] = fonts.filter { font in
                guard let file = font["file"] as? String else { return false }
                return keepingFontFiles.contains(file)
            }
        }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? original
    }
}
