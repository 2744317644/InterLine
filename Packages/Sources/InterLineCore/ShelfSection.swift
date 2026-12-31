import UniformTypeIdentifiers

extension UTType {
    public static let mobiComic = UTType(importedAs: "com.interline.mobi")
}

/// 书架分区：书库（EPUB）与漫画（PDF / MOBI / EPUB 图片包）。
public enum ShelfSection: String, Identifiable {
    case books = "书库"
    case comics = "漫画"

    public var id: Self { self }
    public var contentKind: String { self == .books ? "book" : "comic" }
    public var folderLabel: String { "系列" }
    public var contentTypes: [UTType] { self == .books ? [.epub, .data] : [.epub, .pdf, .mobiComic, .data] }
}
