import Foundation
import PDFKit
import SwiftData
import UIKit

enum ComicImportError: LocalizedError {
    case unsupportedFormat
    case invalidPDF

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat: return "只支持导入 .epub、.pdf、.mobi 文件。"
        case .invalidPDF: return "无法解析该 PDF 文件。"
        }
    }
}

/// 漫画导入管线（与书架导入互不相通）：
/// 安全作用域访问 → SHA-256 去重 → 按扩展名拷贝原文件 → 解析元数据 / 抽帧到缓存目录 → SwiftData 入库。
@MainActor
struct ComicImporter {
    let context: ModelContext

    func importComic(from sourceURL: URL) async throws -> BookImportOutcome {
        let scoped = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if scoped { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let ext = sourceURL.pathExtension.lowercased()
        guard ["epub", "pdf", "mobi"].contains(ext) else {
            throw ComicImportError.unsupportedFormat
        }

        let hash = try await BookStorage.sha256(of: sourceURL)

        // 秒传：漫画区已存在相同哈希直接复用（不影响书架）。
        let descriptor = FetchDescriptor<Book>(
            predicate: #Predicate { $0.fileHash == hash && $0.contentKind == "comic" }
        )
        if let existing = try context.fetch(descriptor).first {
            cleanupTemporaryCopy(at: sourceURL)
            return .alreadyInLibrary(existing)
        }

        let destination = BookStorage.fileURL(forHash: hash, fileFormat: ext)
        let didCopy = try await BookStorage.copyIfNeeded(from: sourceURL, to: destination)
        cleanupTemporaryCopy(at: sourceURL)

        let fallbackTitle = sourceURL.deletingPathExtension().lastPathComponent
        let cacheDir = try BookStorage.ensureComicPagesDirectory(forHash: hash)

        var title = fallbackTitle
        var author = ""
        var coverData: Data?
        var pageCount = 0

        do {
            switch ext {
            case "pdf":
                guard let document = PDFDocument(url: destination), document.pageCount > 0 else {
                    throw ComicImportError.invalidPDF
                }
                pageCount = document.pageCount
                if let source = PDFComicPageSource(fileURL: destination),
                   let image = await source.image(at: 0, targetSize: CGSize(width: 600, height: 900)) {
                    coverData = image.jpegData(compressionQuality: 0.85)
                }
            case "mobi":
                let result = try await Task.detached(priority: .userInitiated) {
                    try MOBIImageExtractor.extract(from: destination, cacheDirectory: cacheDir)
                }.value
                if let extractedTitle = result.title, !extractedTitle.isEmpty {
                    title = extractedTitle
                }
                author = result.author ?? ""
                coverData = Self.coverJPEG(from: result.coverData)
                pageCount = result.imageURLs.count
            case "epub":
                let urls = try await Task.detached(priority: .userInitiated) {
                    try EPUBImageExtractor.extractImages(from: destination, cacheDirectory: cacheDir)
                }.value
                pageCount = urls.count
                if let first = urls.first, let data = try? Data(contentsOf: first) {
                    coverData = Self.coverJPEG(from: data)
                }
            default:
                throw ComicImportError.unsupportedFormat
            }
        } catch {
            if didCopy {
                try? FileManager.default.removeItem(at: destination)
            }
            try? FileManager.default.removeItem(at: cacheDir)
            throw error
        }

        var hasCover = false
        if let coverData {
            try? coverData.write(to: BookStorage.coverURL(forHash: hash), options: .atomic)
            hasCover = true
        }

        let book = Book(
            fileHash: hash,
            title: title,
            author: author,
            language: nil,
            writingDirection: "ltr",
            layoutType: "fixed",
            hasCover: hasCover,
            fileFormat: ext,
            contentKind: "comic",
            currentPageIndex: 0,
            pageCount: pageCount
        )
        context.insert(book)
        try context.save()
        return .imported(book)
    }

    /// 把封面图缩到最长边 900 并压缩为 JPEG。
    private static func coverJPEG(from data: Data?) -> Data? {
        guard let data, let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else {
            return nil
        }
        let maxSide: CGFloat = 900
        let longest = max(image.size.width, image.size.height)
        let scale = min(1, maxSide / longest)
        let target = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: target, format: format)
        let resized = renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return resized.jpegData(compressionQuality: 0.85)
    }

    private func cleanupTemporaryCopy(at url: URL) {
        let path = url.standardizedFileURL.path
        let tmpPath = FileManager.default.temporaryDirectory.standardizedFileURL.path
        guard path.contains("/Documents/Inbox/") || path.hasPrefix(tmpPath) else { return }
        try? FileManager.default.removeItem(at: url)
    }
}
