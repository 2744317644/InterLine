import Foundation
import SwiftData

/// 备份目录可直接用「文件」浏览。仅有数据和书籍，漫画页缓存按需重建。
struct LibraryBackup: Codable, Sendable {
    struct Entry: Codable, Sendable {
        let id: UUID
        let hash, format, kind, title, author, direction, layout: String
        let language: String?
        let added: Date
        let opened, finished: Date?
        let folder: UUID?
        let page, count: Int
        let progress: Double
        let locator, bookmarks, preferences: Data?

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
        }
    }

    struct Folder: Codable, Sendable {
        let id: UUID
        let name: String
        let created: Date
    }

    struct Record: Codable, Sendable {
        let id, book: UUID
        let day, updated: Date
        let seconds: Double
    }

    let version: Int
    let entries: [Entry]
    let folders: [Folder]
    let records: [Record]

    @MainActor init(context: ModelContext) throws {
        version = 1
        entries = try context.fetch(FetchDescriptor<Book>()).map { Entry($0) }
        folders = try context.fetch(FetchDescriptor<BookFolder>()).map {
            Folder(id: $0.id, name: $0.name, created: $0.createdAt)
        }
        records = try context.fetch(FetchDescriptor<ReadingRecord>()).map {
            Record(id: $0.id, book: $0.bookID, day: $0.day, updated: $0.updatedAt, seconds: $0.duration)
        }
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
            try JSONEncoder().encode(self).write(to: root.appendingPathComponent("InterLine.json"), options: .atomic)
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
        return bundle
    }

    private func installFiles(from directory: URL, items: [Entry]) async throws {
        let fm = FileManager.default
        try BookStorage.ensureDirectories()
        for item in items {
            let book = BookStorage.fileURL(forHash: item.hash, fileFormat: item.format)
            let cover = BookStorage.coverURL(forHash: item.hash)
            for target in [book, cover] where !fm.fileExists(atPath: target.path) {
                let source = directory.appendingPathComponent(target.lastPathComponent)
                if source.pathExtension == "jpg" && !fm.fileExists(atPath: source.path) { continue }
                guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                try fm.copyItem(at: source, to: target)
            }
        }
    }

    @MainActor static func restore(from directory: URL, container: ModelContainer) async throws -> String {
        let scoped = directory.startAccessingSecurityScopedResource()
        defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
        let backup = try await read(directory)
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let existing = try context.fetch(FetchDescriptor<Book>())
        let keys = Set(existing.map { "\($0.contentKind):\($0.fileHash)" })
        let ids = Set(existing.map(\.id))
        let newItems = backup.entries.filter { !keys.contains($0.key) && !ids.contains($0.id) }
        try await backup.installFiles(from: directory, items: newItems)
        var folders = Set(try context.fetch(FetchDescriptor<BookFolder>()).map(\.id))
        for folder in backup.folders where folders.insert(folder.id).inserted {
            context.insert(BookFolder(id: folder.id, name: folder.name, createdAt: folder.created))
        }
        var inserted: [UUID: Book] = [:]
        for item in newItems {
            let book = Book(id: item.id, fileHash: item.hash, title: item.title, author: item.author,
                            language: item.language, writingDirection: item.direction, layoutType: item.layout,
                            addedAt: item.added, lastOpenedAt: item.opened, locatorJSON: item.locator,
                            totalProgression: item.progress,
                            hasCover: FileManager.default.fileExists(atPath: BookStorage.coverURL(forHash: item.hash).path),
                            finishedAt: item.finished, folderID: item.folder.flatMap { folders.contains($0) ? $0 : nil },
                            fileFormat: item.format, contentKind: item.kind, currentPageIndex: item.page, pageCount: item.count)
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
        try context.save()
        return "恢复 \(newItems.count) 本，跳过 \(backup.entries.count - newItems.count) 本已存在的书。"
    }
}
