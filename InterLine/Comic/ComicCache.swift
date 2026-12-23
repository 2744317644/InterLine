import Foundation
import ImageIO
import UIKit

enum ComicCache {
    private struct Manifest: Codable {
        let version: Int
        let hash: String
        let pages: [String]
        let sizes: [Int]
    }

    struct Details {
        let count: Int
        let title: String?
        let author: String?
        let publisher: String?
        let summary: String?
        let isbn: String?
        let publishDate: String?
        let language: String?
        let cover: Data?
    }

    private static let version = 2

    static func valid(_ dir: URL, hash: String, count: Int) -> Bool {
        let fm = FileManager.default
        guard let data = try? Data(contentsOf: dir.appendingPathComponent("pages.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.version == version, manifest.hash == hash, !manifest.pages.isEmpty,
              count == 0 || manifest.pages.count == count, manifest.pages.count == manifest.sizes.count,
              let files = try? fm.contentsOfDirectory(atPath: dir.path),
              Set(files) == Set(manifest.pages + ["pages.json"]) else { return false }
        return zip(manifest.pages, manifest.sizes).allSatisfy { name, size in
            let values = try? dir.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey])
            return size > 0 && values?.fileSize == size
        }
    }

    static func rebuild(file: URL, hash: String, files: LibraryFiles) async throws -> Details {
        let fm = FileManager.default
        let target = BookStorage.comicPagesDirectory(forHash: hash)
        let temp = target.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: temp) }
        let pages: [URL]
        let title: String?
        let author: String?
        let publisher: String?
        let summary: String?
        let isbn: String?
        let publishDate: String?
        let language: String?
        let cover: Data?
        if file.pathExtension.lowercased() == "mobi" {
            let result = try MOBIImageExtractor.extract(from: file, cacheDirectory: temp)
            pages = result.imageURLs
            title = result.title
            author = result.author
            publisher = result.publisher
            summary = result.summary
            isbn = result.isbn
            publishDate = result.publishDate
            language = result.language
            cover = result.coverData
        } else {
            let result = try EPUBImageExtractor.extractImages(from: file, cacheDirectory: temp)
            pages = result.pages
            title = nil
            author = nil
            publisher = nil
            summary = nil
            isbn = nil
            publishDate = nil
            language = nil
            cover = result.cover
        }
        let manifest = Manifest(version: version, hash: hash, pages: pages.map(\.lastPathComponent),
                                sizes: try pages.map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 })
        try JSONEncoder().encode(manifest).write(to: temp.appendingPathComponent("pages.json"), options: .atomic)
        guard valid(temp, hash: hash, count: pages.count) else { throw CocoaError(.fileReadCorruptFile) }
        let thumbnail = cover.flatMap { CoverImages.thumbnail(data: $0) }
            ?? pages.first.flatMap { CoverImages.thumbnail(url: $0, pixels: 900) }
        try Task.checkCancellation()
        try files.install(temp, at: target)
        return Details(count: pages.count, title: title, author: author,
                       publisher: publisher, summary: summary, isbn: isbn,
                       publishDate: publishDate, language: language,
                       cover: thumbnail?.jpegData(compressionQuality: 0.85))
    }

    static func open(file: URL, hash: String, count: Int) async throws -> ImageDirectoryComicPageSource {
        try await MainActor.run { try LibraryChanges.begin() }
        do {
            let target = BookStorage.comicPagesDirectory(forHash: hash)
            if !valid(target, hash: hash, count: count) {
                let files = LibraryFiles()
                defer { files.rollback() }
                _ = try await rebuild(file: file, hash: hash, files: files)
                files.commit()
            }
            let source = ImageDirectoryComicPageSource(directory: target)
            guard source.pageCount > 0 else { throw EPUBComicError.noImages }
            await MainActor.run { LibraryChanges.end() }
            return source
        } catch {
            await MainActor.run { LibraryChanges.end() }
            throw error
        }
    }
}
