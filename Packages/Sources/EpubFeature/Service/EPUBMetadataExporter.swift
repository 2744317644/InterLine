import Compression
import Foundation
import SwiftData
import UIKit
import InterLineCore

/// 写入 EPUB `.opf` 的元数据快照（线程安全，供后台导出任务使用）。
public struct EPUBExportMetadata: Equatable, Sendable {
    public let title: String
    public let author: String?
    public let series: String?
    public let seriesIndex: String?
    public let publisher: String?
    public let publishDate: String?
    public let language: String?
    public let isbn: String?
    public let subjects: [String]
    public let summary: String?
    public let coverJPEGData: Data?

    @MainActor
    public init(book: Book, folderName: String?, includeCover: Bool) {
        self.title = book.title.trimmingCharacters(in: .whitespacesAndNewlines)
        self.author = BookMetadataDraft.clean(book.author)
        self.series = BookMetadataDraft.clean(book.series ?? "") ?? BookMetadataDraft.clean(folderName ?? "")
        self.seriesIndex = BookMetadataDraft.clean(book.seriesIndex ?? "")
        self.publisher = BookMetadataDraft.clean(book.publisher ?? "")
        self.publishDate = BookMetadataDraft.clean(book.publishDate ?? "")
        self.language = BookMetadataDraft.clean(book.language ?? "")
        self.isbn = BookMetadataDraft.clean(book.isbn ?? "")
        self.subjects = book.subjectList
        self.summary = BookMetadataDraft.clean(book.summary ?? "")
        if includeCover, book.hasCover,
           let coverURL = BookStorage.existingCoverURL(forHash: book.fileHash, bookID: book.id) {
            self.coverJPEGData = try? Data(contentsOf: coverURL)
        } else {
            self.coverJPEGData = nil
        }
    }

    public init(
        title: String,
        author: String? = nil,
        series: String? = nil,
        seriesIndex: String? = nil,
        publisher: String? = nil,
        publishDate: String? = nil,
        language: String? = nil,
        isbn: String? = nil,
        subjects: [String] = [],
        summary: String? = nil,
        coverJPEGData: Data? = nil
    ) {
        self.title = title
        self.author = author
        self.series = series
        self.seriesIndex = seriesIndex
        self.publisher = publisher
        self.publishDate = publishDate
        self.language = language
        self.isbn = isbn
        self.subjects = subjects
        self.summary = summary
        self.coverJPEGData = coverJPEGData
    }
}

public enum EPUBExportError: LocalizedError {
    case unsupportedFormat
    case sourceMissing
    case invalidArchive(String)
    case containerNotFound
    case opfNotFound

    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat:
            return "当前仅支持将元数据写入 EPUB 文件。"
        case .sourceMissing:
            return "找不到原书文件，无法导出。"
        case .invalidArchive(let detail):
            return "EPUB 压缩包解析失败：\(detail)"
        case .containerNotFound:
            return "EPUB 中缺少 META-INF/container.xml。"
        case .opfNotFound:
            return "未能定位 EPUB 的 OPF 元数据文件。"
        }
    }
}

/// 纯 Swift OPF `<metadata>` XML 改写器：完整保留 `<manifest>`、`<spine>` 与自定义扩展标签，写入标准 EPUB 2/3 与 Calibre 兼容元数据。
public enum EPUBOPFMetadataRewriter {
    public static func rewrite(
        opfXML: String,
        metadata: EPUBExportMetadata,
        modifiedDate: Date = .now
    ) throws -> String {
        guard let openTagRange = firstMatchRange(
            in: opfXML,
            pattern: #"<(?:[A-Za-z_][\w.-]*:)?metadata\b[^>]*>"#,
            options: [.caseInsensitive]
        ) else {
            return opfXML
        }
        let rawOpenTag = String(opfXML[openTagRange])
        let isSelfClosing = rawOpenTag.hasSuffix("/>")
        let elementName = rawOpenTag.dropFirst().prefix { !$0.isWhitespace && $0 != ">" && $0 != "/" }
        let metaRange: Range<String.Index>
        let closeTagRange: Range<String.Index>?
        if isSelfClosing {
            metaRange = openTagRange
            closeTagRange = nil
        } else {
            guard let closeRange = lastMatchRange(
                in: opfXML,
                pattern: #"</(?:[A-Za-z_][\w.-]*:)?metadata\s*>"#,
                options: [.caseInsensitive],
                in: openTagRange.upperBound..<opfXML.endIndex
            ) else {
                return opfXML
            }
            metaRange = openTagRange.lowerBound..<closeRange.upperBound
            closeTagRange = closeRange
        }

        let isEPUB3 = opfXML.range(of: #"<package\b[^>]*\bversion\s*=\s*["']3\."#, options: [.regularExpression, .caseInsensitive]) != nil
        var openTag = rawOpenTag
        if isSelfClosing {
            openTag.removeLast(2)
            openTag.append(">")
        }
        if !hasXMLNamespaceDC(in: opfXML) {
            openTag.insert(contentsOf: #" xmlns:dc="http://purl.org/dc/elements/1.1/""#, at: openTag.index(before: openTag.endIndex))
        }

        var inner = isSelfClosing ? "" : String(opfXML[openTagRange.upperBound..<closeTagRange!.lowerBound])

        // 清理将要重写的已有标签（保留原有 primary identifier、cover meta、rendition 属性等）
        if !metadata.title.isEmpty {
            inner = stripElements(named: "dc:title", from: inner)
        }
        if metadata.author != nil {
            inner = stripElements(named: "dc:creator", from: inner)
        }
        if metadata.language != nil {
            inner = stripElements(named: "dc:language", from: inner)
        }
        if metadata.publisher != nil {
            inner = stripElements(named: "dc:publisher", from: inner)
        }
        if metadata.publishDate != nil {
            inner = stripElements(named: "dc:date", from: inner)
        }
        if metadata.summary != nil {
            inner = stripElements(named: "dc:description", from: inner)
        }
        if !metadata.subjects.isEmpty {
            inner = stripElements(named: "dc:subject", from: inner)
        }
        if metadata.isbn != nil {
            inner = stripRegex(#"<dc:identifier\b[^>]*id\s*=\s*["']interline-isbn["'][^>]*>[\s\S]*?</dc:identifier>\s*"#, from: inner)
        }
        if metadata.series != nil || metadata.seriesIndex != nil {
            inner = stripRegex(#"<meta\b[^>]*name\s*=\s*["']calibre:series(?:_index)?["'][^>]*/?>(?:</meta>)?\s*"#, from: inner)
            inner = stripRegex(#"<meta\b[^>]*id\s*=\s*["']interline-collection["'][^>]*>[\s\S]*?</meta>\s*"#, from: inner)
            inner = stripRegex(#"<meta\b[^>]*refines\s*=\s*["']#interline-collection["'][^>]*>[\s\S]*?</meta>\s*"#, from: inner)
        }
        if isEPUB3 {
            inner = stripRegex(#"<meta\b[^>]*property\s*=\s*["']dcterms:modified["'][^>]*>[\s\S]*?</meta>\s*"#, from: inner)
        }

        var additions: [String] = []
        if !metadata.title.isEmpty {
            additions.append("<dc:title>\(escapeXML(metadata.title))</dc:title>")
        }
        if let author = metadata.author {
            additions.append("<dc:creator>\(escapeXML(author))</dc:creator>")
        }
        if let language = metadata.language {
            additions.append("<dc:language>\(escapeXML(language))</dc:language>")
        }
        if let publisher = metadata.publisher {
            additions.append("<dc:publisher>\(escapeXML(publisher))</dc:publisher>")
        }
        if let publishDate = metadata.publishDate {
            additions.append("<dc:date>\(escapeXML(publishDate))</dc:date>")
        }
        if let isbn = metadata.isbn {
            let normalizedISBN = isbn.lowercased().hasPrefix("urn:isbn:") ? isbn : "urn:isbn:\(isbn)"
            if !inner.localizedCaseInsensitiveContains(isbn) {
                additions.append(#"<dc:identifier id="interline-isbn">\#(escapeXML(normalizedISBN))</dc:identifier>"#)
            }
        }
        for subject in metadata.subjects {
            additions.append("<dc:subject>\(escapeXML(subject))</dc:subject>")
        }
        if let summary = metadata.summary {
            additions.append("<dc:description>\(escapeXML(summary))</dc:description>")
        }
        if let series = metadata.series {
            if isEPUB3 {
                additions.append(#"<meta property="belongs-to-collection" id="interline-collection">\#(escapeXML(series))</meta>"#)
                additions.append(##"<meta refines="#interline-collection" property="collection-type">series</meta>"##)
                if let index = metadata.seriesIndex {
                    additions.append(##"<meta refines="#interline-collection" property="group-position">\##(escapeXML(index))</meta>"##)
                }
            }
            additions.append(#"<meta name="calibre:series" content="\#(escapeXMLAttribute(series))"/>"#)
            if let index = metadata.seriesIndex {
                additions.append(#"<meta name="calibre:series_index" content="\#(escapeXMLAttribute(index))"/>"#)
            }
        } else if let index = metadata.seriesIndex {
            additions.append(#"<meta name="calibre:series_index" content="\#(escapeXMLAttribute(index))"/>"#)
        }
        if isEPUB3 {
            let iso = Self.iso8601UTC(modifiedDate)
            additions.append(#"<meta property="dcterms:modified">\#(iso)</meta>"#)
        }

        let trimmedInner = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        let joinedAdditions = additions.map { "    \($0)" }.joined(separator: "\n")
        let rebuiltBody: String
        if trimmedInner.isEmpty {
            rebuiltBody = "\n\(joinedAdditions)\n  "
        } else {
            rebuiltBody = "\n    \(trimmedInner)\n\(joinedAdditions)\n  "
        }

        var result = opfXML
        result.replaceSubrange(metaRange, with: "\(openTag)\(rebuiltBody)</\(elementName)>")
        guard isValidXML(result) else {
            throw EPUBExportError.invalidArchive("元数据改写失败：生成的 OPF 不是合法 XML")
        }
        return result
    }

    /// 从 OPF 中定位封面图片相对于 OPF 目录的 href（兼容 EPUB 3 `properties="cover-image"` 与 EPUB 2 `<meta name="cover">`）。
    public static func findCoverImageHref(in opfXML: String) -> String? {
        let itemTags = allMatches(in: opfXML, pattern: #"<item\b[^>]*/?>"#, options: [.caseInsensitive])
        // 1) EPUB 3 properties="cover-image"
        for tag in itemTags {
            if let props = attributeValue(named: "properties", in: tag),
               props.split(whereSeparator: \.isWhitespace).contains("cover-image"),
               let href = attributeValue(named: "href", in: tag) {
                return href
            }
        }
        // 2) EPUB 2 <meta name="cover" content="item-id"/>
        let metaTags = allMatches(in: opfXML, pattern: #"<meta\b[^>]*/?>"#, options: [.caseInsensitive])
        var coverID: String?
        for tag in metaTags {
            if attributeValue(named: "name", in: tag)?.lowercased() == "cover",
               let content = attributeValue(named: "content", in: tag), !content.isEmpty {
                coverID = content
                break
            }
        }
        if let coverID {
            for tag in itemTags where attributeValue(named: "id", in: tag) == coverID {
                if let href = attributeValue(named: "href", in: tag) {
                    return href
                }
            }
        }
        return nil
    }

    public static func extractOPFPath(from containerXML: String) -> String? {
        let tags = allMatches(in: containerXML, pattern: #"<rootfile\b[^>]*/?>"#, options: [.caseInsensitive])
        for tag in tags {
            if let path = attributeValue(named: "full-path", in: tag), !path.isEmpty {
                return path
            }
        }
        return nil
    }

    public static func escapeXML(_ text: String) -> String {
        let sanitized = String(String.UnicodeScalarView(text.unicodeScalars.filter { scalar in
            let value = scalar.value
            return value == 0x9 || value == 0xA || value == 0xD
                || (0x20...0xD7FF).contains(value)
                || (0xE000...0xFFFD).contains(value)
                || (0x10000...0x10FFFF).contains(value)
        }))
        return sanitized
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    public static func escapeXMLAttribute(_ text: String) -> String {
        escapeXML(text)
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func stripElements(named name: String, from xml: String) -> String {
        let escaped = NSRegularExpression.escapedPattern(for: name)
        return stripRegex(#"<\#(escaped)\b[^>]*>[\s\S]*?</\#(escaped)>\s*"#, from: xml)
    }

    private static func stripRegex(_ pattern: String, from text: String) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return text }
        let range = NSRange(location: 0, length: (text as NSString).length)
        return regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
    }

    private static func firstMatchRange(
        in text: String,
        pattern: String,
        options: NSRegularExpression.Options = [],
        in subrange: Range<String.Index>? = nil
    ) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let nsRange = subrange.map { NSRange($0, in: text) } ?? NSRange(location: 0, length: (text as NSString).length)
        guard let match = regex.firstMatch(in: text, options: [], range: nsRange) else { return nil }
        return Range(match.range, in: text)
    }

    private static func lastMatchRange(
        in text: String,
        pattern: String,
        options: NSRegularExpression.Options = [],
        in subrange: Range<String.Index>
    ) -> Range<String.Index>? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let nsRange = NSRange(subrange, in: text)
        guard let match = regex.matches(in: text, options: [], range: nsRange).last else { return nil }
        return Range(match.range, in: text)
    }

    private static func hasXMLNamespaceDC(in xml: String) -> Bool {
        firstMatchRange(in: xml, pattern: #"xmlns:dc\s*="#, options: [.caseInsensitive]) != nil
    }

    private static func isValidXML(_ xml: String) -> Bool {
        let parser = XMLParser(data: Data(xml.utf8))
        return parser.parse()
    }

    private static func allMatches(
        in text: String,
        pattern: String,
        options: NSRegularExpression.Options = []
    ) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        return regex.matches(in: text, options: [], range: range).map { nsText.substring(with: $0.range) }
    }

    private static func attributeValue(named attr: String, in tag: String) -> String? {
        let escaped = NSRegularExpression.escapedPattern(for: attr)
        let pattern = #"\b\#(escaped)\s*=\s*(?:"([^"]*)"|'([^']*)')"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let nsTag = tag as NSString
        guard let match = regex.firstMatch(in: tag, options: [], range: NSRange(location: 0, length: nsTag.length)) else {
            return nil
        }
        if match.range(at: 1).location != NSNotFound {
            return nsTag.substring(with: match.range(at: 1))
        }
        if match.range(at: 2).location != NSNotFound {
            return nsTag.substring(with: match.range(at: 2))
        }
        return nil
    }

    private static func iso8601UTC(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}

/// 纯 Swift EPUB 副本导出器：无损透传未改动条目，只重写 `.opf`（及可选封面图片）并保持 `mimetype` 不压缩置首。
public enum EPUBMetadataExporter {
    public struct ExportTaskItem: Sendable {
        public let sourceURL: URL
        public let metadata: EPUBExportMetadata
        public let folderName: String?

    public init(
        sourceURL: URL,
        metadata: EPUBExportMetadata,
        folderName: String? = nil
    ) {
        self.sourceURL = sourceURL
        self.metadata = metadata
        self.folderName = folderName
    }
    }

    /// 导出单本已写入元数据的 EPUB 副本。
    public static func exportEPUB(
        from sourceURL: URL,
        to destinationURL: URL,
        metadata: EPUBExportMetadata
    ) throws {
        guard FileManager.default.fileExists(atPath: sourceURL.path) else {
            throw EPUBExportError.sourceMissing
        }
        let sourceData = try Data(contentsOf: sourceURL, options: .mappedIfSafe)
        let entries = try parseCentralDirectory(sourceData)

        guard let containerEntry = entries.first(where: { $0.name.lowercased() == "meta-inf/container.xml" }) else {
            throw EPUBExportError.containerNotFound
        }
        let containerData = try readDecompressed(entry: containerEntry, from: sourceData)
        guard let containerXML = String(data: containerData, encoding: .utf8),
              let rawOPFPath = EPUBOPFMetadataRewriter.extractOPFPath(from: containerXML) else {
            throw EPUBExportError.opfNotFound
        }
        let normalizedOPFPath = normalizeZipPath(rawOPFPath)
        guard let opfEntry = entries.first(where: { normalizeZipPath($0.name) == normalizedOPFPath }) else {
            throw EPUBExportError.opfNotFound
        }

        let opfData = try readDecompressed(entry: opfEntry, from: sourceData)
        guard let opfXML = String(data: opfData, encoding: .utf8) else {
            throw EPUBExportError.opfNotFound
        }
        let updatedOPFXML = try EPUBOPFMetadataRewriter.rewrite(opfXML: opfXML, metadata: metadata)
        let updatedOPFData = Data(updatedOPFXML.utf8)

        var replacements: [String: Data] = [
            opfEntry.name: updatedOPFData
        ]

        // 如开启写入封面且原 EPUB 存在可识别的封面图片条目，按原扩展名匹配编码后替换；
        // 非 JPG/PNG 的封面（gif/webp/svg 等）保留原文件不替换，避免清单 media-type 与字节不一致。
        if let coverJPEG = metadata.coverJPEGData,
           let coverHref = EPUBOPFMetadataRewriter.findCoverImageHref(in: opfXML) {
            let decodedHref = coverHref.removingPercentEncoding ?? coverHref
            let coverPath = resolveRelativePath(decodedHref, relativeTo: opfEntry.name)
            if let coverEntry = entries.first(where: { normalizeZipPath($0.name) == coverPath }) {
                let ext = (coverEntry.name as NSString).pathExtension.lowercased()
                if ext == "jpg" || ext == "jpeg" {
                    replacements[coverEntry.name] = coverJPEG
                } else if ext == "png" {
                    if let image = UIImage(data: coverJPEG), let png = image.pngData() {
                        replacements[coverEntry.name] = png
                    }
                }
            }
        }

        try writeUpdatedZip(
            sourceData: sourceData,
            entries: entries,
            replacements: replacements,
            to: destinationURL
        )
    }

    /// 批量导出多本 EPUB（单本直接返回 `.epub` 文件 URL；多本返回整洁目录 URL，可按系列建子文件夹）。
    public static func exportBatch(
        items: [ExportTaskItem],
        groupByFolder: Bool,
        onProgress: @Sendable (Int, Int, String) -> Void
    ) throws -> URL {
        let fm = FileManager.default
        try Task.checkCancellation()
        cleanupStaleExportDirectories()
        let stagingRoot = fm.temporaryDirectory.appendingPathComponent("InterLineExport-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)

        do {
            if items.count == 1, let single = items.first {
                try Task.checkCancellation()
                onProgress(0, 1, single.metadata.title)
                let fileName = sanitizedFilename(for: single.metadata.title) + ".epub"
                let dest = stagingRoot.appendingPathComponent(fileName)
                try exportEPUB(from: single.sourceURL, to: dest, metadata: single.metadata)
                try Task.checkCancellation()
                onProgress(1, 1, single.metadata.title)
                return dest
            }

            let dateStamp = Self.exportDateStamp()
            let bundleFolder = stagingRoot.appendingPathComponent("行间书本导出-\(dateStamp)", isDirectory: true)
            try fm.createDirectory(at: bundleFolder, withIntermediateDirectories: true)

            var usedPaths: Set<String> = []
            var usedFolderNames: Set<String> = []
            var folderDirectories: [String: URL] = [:]
            for (index, item) in items.enumerated() {
                try Task.checkCancellation()
                onProgress(index, items.count, item.metadata.title)

                let targetDir: URL
                if groupByFolder, let folder = item.folderName, !folder.isEmpty {
                    if let existing = folderDirectories[folder] {
                        targetDir = existing
                    } else {
                        let dir = uniqueDirectoryURL(in: bundleFolder, baseName: sanitizedFilename(for: folder), used: &usedFolderNames)
                        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                        folderDirectories[folder] = dir
                        targetDir = dir
                    }
                } else {
                    targetDir = bundleFolder
                }

                let baseName = sanitizedFilename(for: item.metadata.title)
                let destination = uniqueURL(in: targetDir, baseName: baseName, ext: "epub", used: &usedPaths)
                try exportEPUB(from: item.sourceURL, to: destination, metadata: item.metadata)
                try Task.checkCancellation()
                onProgress(index + 1, items.count, item.metadata.title)
            }
            return bundleFolder
        } catch {
            try? fm.removeItem(at: stagingRoot)
            throw error
        }
    }

    /// 清理临时目录中陈旧的导出中间目录，避免取消/崩溃后长期堆积。
    public static func cleanupStaleExportDirectories(olderThan age: TimeInterval = 24 * 3600) {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory
        guard let contents = try? fm.contentsOfDirectory(
            at: tmp,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-age)
        for url in contents where url.lastPathComponent.hasPrefix("InterLineExport-") {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    public static func sanitizedFilename(for raw: String) -> String {
        let illegal = CharacterSet(charactersIn: #"/\:*?"<>|"#).union(.controlCharacters)
        let cleaned = raw
            .components(separatedBy: illegal)
            .joined(separator: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return cleaned.isEmpty ? "未命名书籍" : String(cleaned.prefix(120))
    }

    private static func uniqueURL(in dir: URL, baseName: String, ext: String, used: inout Set<String>) -> URL {
        var candidate = dir.appendingPathComponent("\(baseName).\(ext)")
        var suffix = 2
        while used.contains(candidate.path.lowercased()) || FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName) (\(suffix)).\(ext)")
            suffix += 1
        }
        used.insert(candidate.path.lowercased())
        return candidate
    }

    private static func uniqueDirectoryURL(in dir: URL, baseName: String, used: inout Set<String>) -> URL {
        var candidate = dir.appendingPathComponent(baseName, isDirectory: true)
        var suffix = 2
        while used.contains(candidate.path.lowercased()) || FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent("\(baseName) (\(suffix))", isDirectory: true)
            suffix += 1
        }
        used.insert(candidate.path.lowercased())
        return candidate
    }

    private static func exportDateStamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd"
        return formatter.string(from: .now)
    }

    // MARK: - 零重压缩 ZIP 读写实现

    private struct ZipEntry {
        let name: String
        let nameData: Data
        let versionMadeBy: UInt16
        let flags: UInt16
        let method: UInt16
        let modTime: UInt16
        let modDate: UInt16
        let crc32: UInt32
        let compressedSize: Int
        let uncompressedSize: Int
        let internalAttributes: UInt16
        let externalAttributes: UInt32
        let localHeaderOffset: Int
    }

    private static func parseCentralDirectory(_ data: Data) throws -> [ZipEntry] {
        guard data.count >= 22 else {
            throw EPUBExportError.invalidArchive("文件过小")
        }
        let minPos = max(0, data.count - 22 - 65535)
        var eocd = -1
        var pos = data.count - 22
        while pos >= minPos {
            if readUInt32LE(data, at: pos) == 0x0605_4B50 {
                let commentLen = Int(readUInt16LE(data, at: pos + 20))
                if pos + 22 + commentLen == data.count {
                    eocd = pos
                    break
                }
            }
            pos -= 1
        }
        guard eocd >= 0 else {
            throw EPUBExportError.invalidArchive("未找到 ZIP 结尾目录")
        }

        let totalEntries = Int(readUInt16LE(data, at: eocd + 10))
        let centralOffset = Int(readUInt32LE(data, at: eocd + 16))
        if totalEntries == 0xFFFF || centralOffset == 0xFFFF_FFFF {
            throw EPUBExportError.invalidArchive("暂不支持 ZIP64 格式")
        }
        guard centralOffset >= 0, centralOffset < data.count else {
            throw EPUBExportError.invalidArchive("中央目录偏移异常")
        }

        var entries: [ZipEntry] = []
        var p = centralOffset
        for _ in 0..<totalEntries {
            guard p + 46 <= data.count, readUInt32LE(data, at: p) == 0x0201_4B50 else {
                throw EPUBExportError.invalidArchive("中央目录条目损坏")
            }
            let versionMadeBy = readUInt16LE(data, at: p + 4)
            let flags = readUInt16LE(data, at: p + 8)
            let method = readUInt16LE(data, at: p + 10)
            let modTime = readUInt16LE(data, at: p + 12)
            let modDate = readUInt16LE(data, at: p + 14)
            let crc = readUInt32LE(data, at: p + 16)
            let compressedRaw = readUInt32LE(data, at: p + 20)
            let uncompressedRaw = readUInt32LE(data, at: p + 24)
            let nameLen = Int(readUInt16LE(data, at: p + 28))
            let extraLen = Int(readUInt16LE(data, at: p + 30))
            let commentLen = Int(readUInt16LE(data, at: p + 32))
            let internalAttributes = readUInt16LE(data, at: p + 36)
            let externalAttributes = readUInt32LE(data, at: p + 38)
            let localOffsetRaw = readUInt32LE(data, at: p + 42)
            guard p + 46 + nameLen <= data.count else {
                throw EPUBExportError.invalidArchive("文件名超出边界")
            }
            let nameData = data.subdata(in: (p + 46)..<(p + 46 + nameLen))
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""
            if compressedRaw == 0xFFFF_FFFF || uncompressedRaw == 0xFFFF_FFFF || localOffsetRaw == 0xFFFF_FFFF {
                throw EPUBExportError.invalidArchive("暂不支持 ZIP64 格式（\(name)）")
            }
            entries.append(ZipEntry(
                name: name,
                nameData: nameData,
                versionMadeBy: versionMadeBy,
                flags: flags,
                method: method,
                modTime: modTime,
                modDate: modDate,
                crc32: crc,
                compressedSize: Int(compressedRaw),
                uncompressedSize: Int(uncompressedRaw),
                internalAttributes: internalAttributes,
                externalAttributes: externalAttributes,
                localHeaderOffset: Int(localOffsetRaw)
            ))
            p += 46 + nameLen + extraLen + commentLen
        }
        return entries
    }

    private static func payloadRange(for entry: ZipEntry, in data: Data) throws -> Range<Int> {
        let base = entry.localHeaderOffset
        guard base >= 0, base + 30 <= data.count, readUInt32LE(data, at: base) == 0x0403_4B50 else {
            throw EPUBExportError.invalidArchive("本地文件头损坏（\(entry.name)）")
        }
        let localNameLen = Int(readUInt16LE(data, at: base + 26))
        let localExtraLen = Int(readUInt16LE(data, at: base + 28))
        let start = base + 30 + localNameLen + localExtraLen
        let end = start + entry.compressedSize
        guard start >= 0, end <= data.count else {
            throw EPUBExportError.invalidArchive("条目数据越界（\(entry.name)）")
        }
        return start..<end
    }

    private static func readDecompressed(entry: ZipEntry, from data: Data) throws -> Data {
        let maxMetadataEntryBytes = 32 * 1024 * 1024
        let maxCompressionRatio = 200
        guard entry.uncompressedSize >= 0, entry.uncompressedSize <= maxMetadataEntryBytes else {
            throw EPUBExportError.invalidArchive("条目解压后大小异常（\(entry.name)）")
        }
        let range = try payloadRange(for: entry, in: data)
        let rawSlice = data.subdata(in: range)
        if entry.method == 0 {
            guard rawSlice.count == entry.uncompressedSize else {
                throw EPUBExportError.invalidArchive("未压缩条目长度不一致（\(entry.name)）")
            }
            return rawSlice
        }
        guard entry.method == 8 else {
            throw EPUBExportError.invalidArchive("不支持的压缩方式 \(entry.method)")
        }
        guard entry.uncompressedSize > 0 else { return Data() }
        if entry.uncompressedSize > 4096 {
            let compressedSize = max(entry.compressedSize, 1)
            guard entry.uncompressedSize / compressedSize <= maxCompressionRatio else {
                throw EPUBExportError.invalidArchive("条目压缩比异常（\(entry.name)）")
            }
        }
        var output = Data(count: entry.uncompressedSize)
        let decodedCount = rawSlice.withUnsafeBytes { src in
            output.withUnsafeMutableBytes { dst in
                compression_decode_buffer(
                    dst.bindMemory(to: UInt8.self).baseAddress!,
                    entry.uncompressedSize,
                    src.bindMemory(to: UInt8.self).baseAddress!,
                    rawSlice.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        guard decodedCount == entry.uncompressedSize else {
            throw EPUBExportError.invalidArchive("解压失败（\(entry.name)）")
        }
        return output
    }

    private static func writeUpdatedZip(
        sourceData: Data,
        entries: [ZipEntry],
        replacements: [String: Data],
        to destinationURL: URL
    ) throws {
        var archive = Data()
        archive.reserveCapacity(sourceData.count + 4096)
        var centralDir = Data()
        var writtenCount: UInt16 = 0

        let max32 = Int(UInt32.max)
        let maxEntryCount = Int(UInt16.max)

        func appendRecord(
            nameData: Data,
            versionMadeBy: UInt16,
            flags: UInt16,
            method: UInt16,
            modTime: UInt16,
            modDate: UInt16,
            crc: UInt32,
            compressed: Data,
            uncompressedSize: Int,
            internalAttributes: UInt16,
            externalAttributes: UInt32
        ) throws {
            guard writtenCount < maxEntryCount else {
                throw EPUBExportError.invalidArchive("条目数量超出 ZIP 经典格式上限（65535）")
            }
            guard nameData.count <= Int(UInt16.max) else {
                throw EPUBExportError.invalidArchive("条目文件名过长")
            }
            guard compressed.count <= max32, uncompressedSize >= 0, uncompressedSize <= max32 else {
                throw EPUBExportError.invalidArchive("条目大小超出 ZIP 经典格式的 4GB 上限")
            }
            guard archive.count <= max32, centralDir.count <= max32 - 46 - nameData.count else {
                throw EPUBExportError.invalidArchive("导出文件超出 ZIP 经典格式的 4GB 上限")
            }
            guard centralDir.count + 46 + nameData.count <= max32 else {
                throw EPUBExportError.invalidArchive("中央目录超出 ZIP 经典格式的 4GB 上限")
            }
            let offset = UInt32(archive.count)
            // Local file header
            appendUInt32LE(0x0403_4B50, to: &archive)
            appendUInt16LE(20, to: &archive)
            appendUInt16LE(flags, to: &archive)
            appendUInt16LE(method, to: &archive)
            appendUInt16LE(modTime, to: &archive)
            appendUInt16LE(modDate, to: &archive)
            appendUInt32LE(crc, to: &archive)
            appendUInt32LE(UInt32(compressed.count), to: &archive)
            appendUInt32LE(UInt32(uncompressedSize), to: &archive)
            appendUInt16LE(UInt16(nameData.count), to: &archive)
            appendUInt16LE(0, to: &archive)
            archive.append(nameData)
            archive.append(compressed)

            // Central directory header
            appendUInt32LE(0x0201_4B50, to: &centralDir)
            appendUInt16LE(versionMadeBy, to: &centralDir)
            appendUInt16LE(20, to: &centralDir)
            appendUInt16LE(flags, to: &centralDir)
            appendUInt16LE(method, to: &centralDir)
            appendUInt16LE(modTime, to: &centralDir)
            appendUInt16LE(modDate, to: &centralDir)
            appendUInt32LE(crc, to: &centralDir)
            appendUInt32LE(UInt32(compressed.count), to: &centralDir)
            appendUInt32LE(UInt32(uncompressedSize), to: &centralDir)
            appendUInt16LE(UInt16(nameData.count), to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(0, to: &centralDir)
            appendUInt16LE(internalAttributes, to: &centralDir)
            appendUInt32LE(externalAttributes, to: &centralDir)
            appendUInt32LE(offset, to: &centralDir)
            centralDir.append(nameData)
            writtenCount += 1
        }

        // 1) EPUB 规范要求 mimetype 必须位于第一个条目且不压缩（method = 0, extra = 0）
        let mimetypeBytes = Data("application/epub+zip".utf8)
        try appendRecord(
            nameData: Data("mimetype".utf8),
            versionMadeBy: 20,
            flags: 0,
            method: 0,
            modTime: 0,
            modDate: 0,
            crc: crc32(mimetypeBytes),
            compressed: mimetypeBytes,
            uncompressedSize: mimetypeBytes.count,
            internalAttributes: 0,
            externalAttributes: 0
        )

        // 2) 其余条目：改动项重新压缩，未改动项直接零重压缩透传
        for entry in entries {
            if entry.name == "mimetype" { continue }

            if let newBytes = replacements[entry.name] {
                let (method, payload) = deflateIfSmaller(newBytes)
                let flags: UInt16 = (entry.flags & ~0x0008) | 0x0800
                try appendRecord(
                    nameData: entry.nameData,
                    versionMadeBy: entry.versionMadeBy,
                    flags: flags,
                    method: method,
                    modTime: entry.modTime,
                    modDate: entry.modDate,
                    crc: crc32(newBytes),
                    compressed: payload,
                    uncompressedSize: newBytes.count,
                    internalAttributes: entry.internalAttributes,
                    externalAttributes: entry.externalAttributes
                )
            } else {
                let range = try payloadRange(for: entry, in: sourceData)
                let rawPayload = sourceData.subdata(in: range)
                // 清除 data descriptor 标记位（bit 3），尺寸与 CRC 已直接写在本地文件头
                let flags: UInt16 = entry.flags & ~0x0008
                try appendRecord(
                    nameData: entry.nameData,
                    versionMadeBy: entry.versionMadeBy,
                    flags: flags,
                    method: entry.method,
                    modTime: entry.modTime,
                    modDate: entry.modDate,
                    crc: entry.crc32,
                    compressed: rawPayload,
                    uncompressedSize: entry.uncompressedSize,
                    internalAttributes: entry.internalAttributes,
                    externalAttributes: entry.externalAttributes
                )
            }
        }

        // 3) Central directory + EOCD
        guard archive.count <= max32, centralDir.count <= max32, writtenCount <= UInt16.max else {
            throw EPUBExportError.invalidArchive("导出文件超出 ZIP 经典格式上限")
        }
        let centralOffset = UInt32(archive.count)
        archive.append(centralDir)
        appendUInt32LE(0x0605_4B50, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(0, to: &archive)
        appendUInt16LE(writtenCount, to: &archive)
        appendUInt16LE(writtenCount, to: &archive)
        appendUInt32LE(UInt32(centralDir.count), to: &archive)
        appendUInt32LE(centralOffset, to: &archive)
        appendUInt16LE(0, to: &archive)

        try archive.write(to: destinationURL, options: .atomic)
    }

    private static func deflateIfSmaller(_ raw: Data) -> (UInt16, Data) {
        guard !raw.isEmpty else { return (0, raw) }
        let capacity = raw.count + 512
        var output = [UInt8](repeating: 0, count: capacity)
        let size = raw.withUnsafeBytes { src in
            output.withUnsafeMutableBytes { dst in
                compression_encode_buffer(
                    dst.bindMemory(to: UInt8.self).baseAddress!,
                    capacity,
                    src.bindMemory(to: UInt8.self).baseAddress!,
                    raw.count,
                    nil,
                    COMPRESSION_ZLIB
                )
            }
        }
        if size > 0, size < raw.count {
            return (8, Data(output.prefix(size)))
        }
        return (0, raw)
    }

    private static let crcTable: [UInt32] = (0..<256).map { i -> UInt32 in
        var c = UInt32(i)
        for _ in 0..<8 {
            c = (c & 1) != 0 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
        }
        return c
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            let idx = Int((crc ^ UInt32(byte)) & 0xFF)
            crc = crcTable[idx] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func normalizeZipPath(_ path: String) -> String {
        let components = path
            .replacingOccurrences(of: "\\", with: "/")
            .split(separator: "/")
        var stack: [Substring] = []
        for comp in components {
            if comp == "." || comp.isEmpty { continue }
            if comp == ".." {
                if !stack.isEmpty { stack.removeLast() }
            } else {
                stack.append(comp)
            }
        }
        return stack.joined(separator: "/")
    }

    private static func resolveRelativePath(_ href: String, relativeTo opfPath: String) -> String {
        let dir = (opfPath as NSString).deletingLastPathComponent
        let joined = dir.isEmpty ? href : "\(dir)/\(href)"
        return normalizeZipPath(joined)
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func appendUInt16LE(_ value: UInt16, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: value))
        data.append(UInt8(truncatingIfNeeded: value >> 8))
    }

    private static func appendUInt32LE(_ value: UInt32, to data: inout Data) {
        appendUInt16LE(UInt16(truncatingIfNeeded: value), to: &data)
        appendUInt16LE(UInt16(truncatingIfNeeded: value >> 16), to: &data)
    }
}
