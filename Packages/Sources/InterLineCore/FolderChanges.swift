import Foundation
import SwiftData

/// 文件夹（系列）元数据草稿，用于写入或更新 Bangumi 刮削到的系列主条目信息。
public struct FolderMetadataDraft: Equatable {
    public var name: String
    public var author: String = ""
    public var publisher: String = ""
    public var platform: String = ""
    public var summary: String = ""
    public var bangumiScore: Double?
    public var bangumiSubjectID: Int?

    public init(folder: BookFolder) {
        self.name = folder.name
        self.author = folder.author ?? ""
        self.publisher = folder.publisher ?? ""
        self.platform = folder.platform ?? ""
        self.summary = folder.summary ?? ""
        self.bangumiScore = folder.bangumiScore
        self.bangumiSubjectID = folder.bangumiSubjectID
    }

    public init(
        name: String,
        author: String = "",
        publisher: String = "",
        platform: String = "",
        summary: String = "",
        bangumiScore: Double? = nil,
        bangumiSubjectID: Int? = nil
    ) {
        self.name = name
        self.author = author
        self.publisher = publisher
        self.platform = platform
        self.summary = summary
        self.bangumiScore = bangumiScore
        self.bangumiSubjectID = bangumiSubjectID
    }

    public var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
}

@MainActor
public enum FolderChanges {
    public enum Failure: LocalizedError {
        case missing, wrongSection, emptyName
        public var errorDescription: String? {
            switch self {
            case .missing: return "部分书籍或系列已不存在，请刷新后重试。"
            case .wrongSection: return "书库和漫画的系列不能混用。"
            case .emptyName: return "请输入系列名称。"
            }
        }
    }

    public static func move(_ ids: Set<UUID>, into folderID: UUID?, in container: ModelContainer,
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

    public static func create(_ name: String, kind: String, moving ids: Set<UUID>, in container: ModelContainer,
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

    public static func rename(_ id: UUID, to name: String, in container: ModelContainer) throws {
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

    public static func updateMetadata(
        _ id: UUID,
        draft: FolderMetadataDraft,
        in container: ModelContainer,
        save: (ModelContext) throws -> Void = { try $0.save() },
        bangumiMatchConfirmed: Bool? = nil,
        bangumiMatchSource: String? = nil
    ) throws {
        let name = draft.trimmedName
        guard !name.isEmpty else { throw Failure.emptyName }
        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        guard let folder = try context.fetch(FetchDescriptor<BookFolder>()).first(where: { $0.id == id })
        else { throw Failure.missing }
        folder.name = name
        folder.author = BookMetadataDraft.clean(draft.author)
        folder.publisher = BookMetadataDraft.clean(draft.publisher)
        folder.platform = BookMetadataDraft.clean(draft.platform)
        folder.summary = BookMetadataDraft.clean(draft.summary)
        folder.bangumiScore = draft.bangumiScore
        let previousSubjectID = folder.bangumiSubjectID
        folder.bangumiSubjectID = draft.bangumiSubjectID
        if let bangumiMatchConfirmed {
            folder.bangumiMatchConfirmed = bangumiMatchConfirmed
            folder.bangumiMatchSource = bangumiMatchSource
        } else if let currentSubjectID = folder.bangumiSubjectID,
                  currentSubjectID != previousSubjectID || folder.bangumiMatchConfirmed == false {
            folder.bangumiMatchConfirmed = true
            folder.bangumiMatchSource = bangumiMatchSource ?? "manual"
        }
        do { try save(context) } catch { context.rollback(); throw error }
    }

    public static func clearMetadata(
        _ id: UUID,
        in container: ModelContainer,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        guard let folder = try context.fetch(FetchDescriptor<BookFolder>()).first(where: { $0.id == id })
        else { throw Failure.missing }
        folder.author = nil
        folder.publisher = nil
        folder.platform = nil
        folder.summary = nil
        folder.bangumiScore = nil
        folder.bangumiSubjectID = nil
        do { try save(context) } catch { context.rollback(); throw error }
    }

    private static func selected(_ ids: Set<UUID>, in context: ModelContext) throws -> [Book] {
        let books = try context.fetch(FetchDescriptor<Book>()).filter { ids.contains($0.id) }
        guard books.count == ids.count else { throw Failure.missing }
        return books
    }
}
