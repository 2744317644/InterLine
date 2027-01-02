import Foundation
import SwiftData

/// 每次操作只撤销自身安装的文件。备份旧文件与目标同卷，提交后再清理。
public final class LibraryFiles {
    private let fm = FileManager.default
    private var changes: [(URL, URL?)] = []

    public func install(_ staged: URL, at target: URL) throws {
        let previous = target.deletingLastPathComponent().appendingPathComponent(".old-" + UUID().uuidString)
        let exists = fm.fileExists(atPath: target.path)
        if exists { try fm.moveItem(at: target, to: previous) }
        changes.append((target, exists ? previous : nil))
        try fm.moveItem(at: staged, to: target)
    }

    /// 默认复制源文件安装：公开调用方传入的原文件（含测试 fixture）不会被移走；
    /// 调用方已持有临时副本时可显式传 `copy: false` 走移动路径。
    public func installBook(_ source: URL, hash: String, format: String, copy: Bool = true) async throws -> Bool {
        try BookStorage.ensureDirectories()
        let target = BookStorage.fileURL(forHash: hash, fileFormat: format)
        if fm.fileExists(atPath: target.path), try await BookStorage.sha256(of: target) == hash { return false }
        if copy {
            let temp = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
            defer { try? fm.removeItem(at: temp) }
            try fm.copyItem(at: source, to: temp)
            guard try await BookStorage.sha256(of: temp) == hash else { throw CocoaError(.fileReadCorruptFile) }
            try install(temp, at: target)
        } else {
            try install(source, at: target)
        }
        return true
    }

    public func addCover(_ data: Data?, hash: String, bookID: UUID? = nil) -> Bool {
        let url = bookID.map { BookStorage.coverURL(for: $0) } ?? BookStorage.coverURL(forHash: hash)
        if fm.fileExists(atPath: url.path) { return true }
        guard let data, !data.isEmpty else { return false }
        do {
            try data.write(to: url, options: .atomic)
            CoverImages.invalidate(hash: hash)
            changes.append((url, nil))
            return true
        } catch { return false }
    }

    /// 导入字体的安装也登记到同一个事务，失败或取消时由 rollback 还原。
    public func installFont(_ source: URL, file: String) throws -> Bool {
        let target = ImportedFont.directory.appendingPathComponent(file)
        if fm.fileExists(atPath: target.path) { return false }
        try fm.createDirectory(at: ImportedFont.directory, withIntermediateDirectories: true)
        let temp = target.deletingLastPathComponent().appendingPathComponent(".font-" + UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        try fm.copyItem(at: source, to: temp)
        try install(temp, at: target)
        return true
    }

    public func commit() {
        for (_, old) in changes { if let old { try? fm.removeItem(at: old) } }
        changes.removeAll()
    }

    public func rollback() {
        for (url, old) in changes.reversed() {
            try? fm.removeItem(at: url)
            if let old { try? fm.moveItem(at: old, to: url) }
        }
        changes.removeAll()
    }

    public init() {
    }
}

@MainActor
public enum LibraryChanges {
    private static var writing = false
    private static var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Never>)] = []
    /// 书库文件/模型提交完成通知（数据与存储页据此刷新占用统计）。
    public static let didChange = Notification.Name("LibraryChanges.didChange")

    /// 书库写锁当前是否被占用（供后台静默同步在写入 SwiftData 前礼貌退避等待）。
    public static var isBusy: Bool { writing }

    public static func begin() throws {
        guard !writing else { throw LibraryError.busy }
        writing = true
    }

    /// CR-402：挂起等待当前书库写入完成（不阻塞主线程），随后由调用方重新尝试取得写入权。
    public static func waitUntilIdle() async {
        guard writing else { return }
        let id = UUID()
        await withTaskCancellationHandler(operation: {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                if writing {
                    waiters.append((id, continuation))
                } else {
                    continuation.resume()
                }
            }
        }, onCancel: {
            Task { @MainActor in
                if let index = waiters.firstIndex(where: { $0.id == id }) {
                    let continuation = waiters.remove(at: index).continuation
                    continuation.resume()
                }
            }
        })
    }

    /// CR-402：写入临界区的可挂起版本；遇到正在进行的写入时排队等待而不是直接抛 `.busy`。
    public static func beginWaiting() async throws {
        while true {
            try Task.checkCancellation()
            if !writing {
                writing = true
                return
            }
            await waitUntilIdle()
        }
    }

    public static func end() {
        guard writing else { return }
        writing = false
        let pending = waiters
        waiters.removeAll()
        for entry in pending { entry.continuation.resume() }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    public enum LibraryError: LocalizedError {
        case busy
        public var errorDescription: String? { "书架正在处理文件，请稍后重试。" }
    }

    public struct Asset: Hashable, Codable, Sendable {
        public let hash: String
        public let format: String

    public init(
        hash: String,
        format: String
    ) {
        self.hash = hash
        self.format = format
    }
    }

    public static func delete(books: Set<UUID>, folders: Set<UUID> = [], in container: ModelContainer,
                       save: (ModelContext) throws -> Void = { try $0.save() }) throws {
        try begin()
        defer { end() }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        var assets = Set<Asset>()
        for book in try context.fetch(FetchDescriptor<Book>()) {
            if books.contains(book.id) {
                assets.insert(Asset(hash: book.fileHash, format: book.fileFormat))
                context.delete(book)
            } else if let folder = book.folderID, folders.contains(folder) {
                book.folderID = nil
            }
        }
        if !books.isEmpty {
            let ids = Array(books)
            let records = FetchDescriptor<ReadingRecord>(predicate: #Predicate { ids.contains($0.bookID) })
            for record in try context.fetch(records) { context.delete(record) }
        }
        if !folders.isEmpty {
            for folder in try context.fetch(FetchDescriptor<BookFolder>()) where folders.contains(folder.id) {
                context.delete(folder)
            }
        }
        do { try save(context) } catch { context.rollback(); throw error }
        collect(assets, in: container)
    }

    /// 清理失败的路径留待下次启动重查引用后再处理。
    public static func collect(_ assets: Set<Asset> = [], in container: ModelContainer) {
        if writing && assets.isEmpty { return }
        let key = "library.pendingCleanup"
        let defaults = UserDefaults.standard
        var pending = assets
        if BookStorage.testRoot == nil, let bytes = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode(Set<Asset>.self, from: bytes) { pending.formUnion(saved) }
        guard !pending.isEmpty else { return }
        CoverImages.invalidate()
        guard let books = try? ModelContext(container).fetch(FetchDescriptor<Book>()) else {
            if BookStorage.testRoot == nil { defaults.set(try? JSONEncoder().encode(pending), forKey: key) }
            return
        }
        let used = Set(books.map { Asset(hash: $0.fileHash, format: $0.fileFormat) })
        let usedHashes = Set(books.map(\.fileHash))
        let covers = Set(books.map(\.fileHash))
        let comics = Set(books.filter { $0.contentKind == "comic" }.map(\.fileHash))
        var plan: [(Asset, [URL])] = []
        for asset in pending {
            let hash = asset.hash
            guard hash.count == 64, hash.allSatisfy(\.isHexDigit), ["epub", "pdf", "mobi"].contains(asset.format) else { continue }
            var urls: [URL] = []
            // 同一内容哈希只要仍有任意书籍引用，就保留该哈希对应的全部物理文件（含不同格式副本）。
            if !used.contains(asset) && !usedHashes.contains(hash) {
                urls.append(BookStorage.fileURL(forHash: hash, fileFormat: asset.format))
            }
            if !covers.contains(hash) { urls.append(BookStorage.coverURL(forHash: hash)) }
            if !comics.contains(hash) { urls.append(BookStorage.comicPagesDirectory(forHash: hash)) }
            plan.append((asset, urls))
        }
        // CR-351：按书籍 ID 命名的封面由引用它的 Book 决定；已不存在的 bookID 封面直接清理，
        // 旧版按 hash 命名的封面沿用上面基于资产引用的判定。
        let liveBookIDs = Set(books.map(\.id.uuidString))
        var orphanCoverURLs: [URL] = []
        if let names = try? FileManager.default.contentsOfDirectory(atPath: BookStorage.coversDirectory.path) {
            for name in names where (name as NSString).pathExtension.lowercased() == "jpg" {
                let stem = (name as NSString).deletingPathExtension
                if UUID(uuidString: stem) != nil {
                    if !liveBookIDs.contains(stem) {
                        orphanCoverURLs.append(BookStorage.coversDirectory.appendingPathComponent(name))
                    }
                } else if !covers.contains(stem) {
                    orphanCoverURLs.append(BookStorage.coversDirectory.appendingPathComponent(name))
                }
            }
        }
        // CR-350：测试根下保持同步清理（断言确定性）；生产路径把磁盘删除移到后台线程，主线程只做引用快照与清理计划。
        if BookStorage.testRoot != nil {
            var remaining = pending
            for (asset, urls) in plan {
                do {
                    for url in urls where FileManager.default.fileExists(atPath: url.path) {
                        try FileManager.default.removeItem(at: url)
                    }
                    remaining.remove(asset)
                } catch { continue }
            }
            for url in orphanCoverURLs where FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
            return
        }
        if plan.isEmpty && orphanCoverURLs.isEmpty {
            defaults.set(try? JSONEncoder().encode(pending), forKey: key)
            return
        }
        if plan.isEmpty { defaults.set(try? JSONEncoder().encode(pending), forKey: key) }
        Task.detached(priority: .utility) {
            var removed = Set<Asset>()
            for (asset, urls) in plan {
                do {
                    for url in urls where FileManager.default.fileExists(atPath: url.path) {
                        try FileManager.default.removeItem(at: url)
                    }
                    removed.insert(asset)
                } catch { continue }
            }
            for url in orphanCoverURLs where FileManager.default.fileExists(atPath: url.path) {
                try? FileManager.default.removeItem(at: url)
            }
            let removedSnapshot = removed
            guard !removedSnapshot.isEmpty else { return }
            await MainActor.run {
                var current = assets
                if let bytes = defaults.data(forKey: key),
                   let saved = try? JSONDecoder().decode(Set<Asset>.self, from: bytes) {
                    current.formUnion(saved)
                }
                current.subtract(removedSnapshot)
                if current.isEmpty {
                    defaults.removeObject(forKey: key)
                } else {
                    defaults.set(try? JSONEncoder().encode(current), forKey: key)
                }
            }
        }
    }
}
