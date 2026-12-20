import Foundation
import SwiftData
import UIKit

/// 书籍元数据（书名、作者、封面）的保存回写。
@MainActor
enum BookMetadataChanges {
    enum Failure: LocalizedError {
        case missing
        case emptyTitle

        var errorDescription: String? {
            switch self {
            case .missing: return "书籍已不存在，请刷新后重试。"
            case .emptyTitle: return "书名不能为空。"
            }
        }
    }

    static func save(
        bookID: UUID,
        title: String,
        author: String,
        coverData: Data?,
        in container: ModelContainer,
        save: (ModelContext) throws -> Void = { try $0.save() }
    ) throws {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let author = author.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw Failure.emptyTitle }

        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let id = bookID
        guard let book = try context.fetch(
            FetchDescriptor<Book>(predicate: #Predicate { $0.id == id })
        ).first else { throw Failure.missing }

        var coverChange: (url: URL, previous: Data?)?
        if let coverData, !coverData.isEmpty {
            try BookStorage.ensureDirectories()
            let url = BookStorage.coverURL(forHash: book.fileHash)
            let fm = FileManager.default
            let previous = fm.fileExists(atPath: url.path) ? try Data(contentsOf: url) : nil
            try coverData.write(to: url, options: .atomic)
            coverChange = (url, previous)
            book.hasCover = true
        }

        do {
            book.title = title
            book.author = author
            let records = try context.fetch(
                FetchDescriptor<ReadingRecord>(predicate: #Predicate { $0.bookID == id })
            )
            for record in records {
                record.bookTitle = title
                record.bookAuthor = author
            }
            try save(context)
            if coverChange != nil { CoverImages.invalidate() }
        } catch {
            context.rollback()
            if let coverChange {
                if let previous = coverChange.previous {
                    try? previous.write(to: coverChange.url, options: .atomic)
                } else {
                    try? FileManager.default.removeItem(at: coverChange.url)
                }
            }
            throw error
        }
    }

    /// 将相册图片缩放并编码为封面 JPEG（最长边限制在 600×900 内）。
    static func encodeCover(_ image: UIImage, maxSize: CGSize = CGSize(width: 600, height: 900)) -> Data? {
        let width = image.size.width
        let height = image.size.height
        guard width > 0, height > 0 else { return nil }
        let scale = min(maxSize.width / width, maxSize.height / height, 1)
        let target = CGSize(width: max(1, (width * scale).rounded()),
                            height: max(1, (height * scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let resized = renderer.image { _ in
            UIColor.white.setFill()
            UIBezierPath(rect: CGRect(origin: .zero, size: target)).fill()
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }
}
