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

    public func installBook(_ source: URL, hash: String, format: String, copy: Bool = false) async throws -> Bool {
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

    public func addCover(_ data: Data?, hash: String) -> Bool {
        let url = BookStorage.coverURL(forHash: hash)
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

    public static func begin() throws {
        guard !writing else { throw LibraryError.busy }
        writing = true
    }

    public static func end() { writing = false }

    public enum LibraryError: LocalizedError {
        case busy
        public var errorDescription: String? { "书架正在处理文件，请稍后重试。" }
    }

    public struct Asset: Hashable, Codable {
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
        defer {
            if BookStorage.testRoot == nil { defaults.set(try? JSONEncoder().encode(pending), forKey: key) }
        }
        guard let books = try? ModelContext(container).fetch(FetchDescriptor<Book>()) else { return }
        let used = Set(books.map { Asset(hash: $0.fileHash, format: $0.fileFormat) })
        let covers = Set(books.map(\.fileHash))
        let comics = Set(books.filter { $0.contentKind == "comic" }.map(\.fileHash))
        for asset in pending {
            let hash = asset.hash
            guard hash.count == 64, hash.allSatisfy(\.isHexDigit), ["epub", "pdf", "mobi"].contains(asset.format) else { continue }
            var urls: [URL] = []
            if !used.contains(asset) { urls.append(BookStorage.fileURL(forHash: hash, fileFormat: asset.format)) }
            if !covers.contains(hash) { urls.append(BookStorage.coverURL(forHash: hash)) }
            if !comics.contains(hash) { urls.append(BookStorage.comicPagesDirectory(forHash: hash)) }
            do {
                for url in urls where FileManager.default.fileExists(atPath: url.path) {
                    try FileManager.default.removeItem(at: url)
                }
                pending.remove(asset)
            } catch { continue }
        }
    }
}
