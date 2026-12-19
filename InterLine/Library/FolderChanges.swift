import Foundation
import SwiftData

@MainActor
enum FolderChanges {
    enum Failure: LocalizedError {
        case missing, wrongSection, emptyName
        var errorDescription: String? {
            switch self {
            case .missing: return "部分书籍或文件夹已不存在，请刷新后重试。"
            case .wrongSection: return "书库和漫画的文件夹不能混用。"
            case .emptyName: return "请输入文件夹名称。"
            }
        }
    }

    static func move(_ ids: Set<UUID>, into folderID: UUID?, in container: ModelContainer,
                     save: (ModelContext) throws -> Void = { try $0.save() }) throws {
        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let books = try selected(ids, in: context)
        if let folderID {
            guard let folder = try context.fetch(FetchDescriptor<BookFolder>()).first(where: { $0.id == folderID })
            else { throw Failure.missing }
            guard books.allSatisfy({ $0.contentKind == folder.contentKind }) else { throw Failure.wrongSection }
        }
        for book in books { book.folderID = folderID }
        do { try save(context) } catch { context.rollback(); throw error }
    }

    static func create(_ name: String, kind: String, moving ids: Set<UUID>, in container: ModelContainer,
                       save: (ModelContext) throws -> Void = { try $0.save() }) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.emptyName }
        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let books = try selected(ids, in: context)
        guard ["book", "comic"].contains(kind), books.allSatisfy({ $0.contentKind == kind })
        else { throw Failure.wrongSection }
        let folder = BookFolder(name: name, contentKind: kind)
        context.insert(folder)
        for book in books { book.folderID = folder.id }
        do { try save(context) } catch { context.rollback(); throw error }
    }

    static func rename(_ id: UUID, to name: String, in container: ModelContainer) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw Failure.emptyName }
        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        guard let folder = try context.fetch(FetchDescriptor<BookFolder>()).first(where: { $0.id == id })
        else { throw Failure.missing }
        folder.name = name
        do { try context.save() } catch { context.rollback(); throw error }
    }

    private static func selected(_ ids: Set<UUID>, in context: ModelContext) throws -> [Book] {
        let books = try context.fetch(FetchDescriptor<Book>()).filter { ids.contains($0.id) }
        guard books.count == ids.count else { throw Failure.missing }
        return books
    }
}
