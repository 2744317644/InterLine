import Foundation
import ImageIO
import InterLineCore

public enum MOBIError: LocalizedError {
    case invalidFile
    case drmProtected
    case noImages
    case tooLarge

    public var errorDescription: String? {
        switch self {
        case .invalidFile: return "无法解析该 MOBI 文件。"
        case .drmProtected: return "暂不支持 DRM 保护的 MOBI"
        case .noImages: return "未在 MOBI 文件中找到漫画图片。"
        case .tooLarge: return "MOBI 文件中的图片数量或总体积超出安全限制。"
        }
    }
}

public struct MOBIExtractionResult {
    public let title: String?
    public let author: String?
    public let publisher: String?
    public let summary: String?
    public let isbn: String?
    public let publishDate: String?
    public let language: String?
    public let coverData: Data?
    public let imageURLs: [URL]

    public init(
        title: String? = nil,
        author: String? = nil,
        publisher: String? = nil,
        summary: String? = nil,
        isbn: String? = nil,
        publishDate: String? = nil,
        language: String? = nil,
        coverData: Data? = nil,
        imageURLs: [URL]
    ) {
        self.title = title
        self.author = author
        self.publisher = publisher
        self.summary = summary
        self.isbn = isbn
        self.publishDate = publishDate
        self.language = language
        self.coverData = coverData
        self.imageURLs = imageURLs
    }
}

/// 纯 Swift 解析 PDB / MOBI 头部与 EXTH 元数据，并按图片魔数（JPEG/PNG/GIF/WebP）
/// 提取记录到缓存目录。
public enum MOBIImageExtractor {
    public static func extract(from fileURL: URL, cacheDirectory: URL) throws -> MOBIExtractionResult {
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        guard data.count >= 78 else { throw MOBIError.invalidFile }

        let type = data.readASCII(at: 60, length: 4) ?? ""
        let creator = data.readASCII(at: 64, length: 4) ?? ""
        guard type == "BOOK", creator == "MOBI" else { throw MOBIError.invalidFile }

        let recordCount = Int(data.readUInt16BE(at: 76))
        guard recordCount > 0, 78 + recordCount * 8 <= data.count else { throw MOBIError.invalidFile }

        let tableEnd = 78 + recordCount * 8
        var offsets: [Int] = []
        offsets.reserveCapacity(recordCount)
        for i in 0 ..< recordCount {
            offsets.append(Int(data.readUInt32BE(at: 78 + i * 8)))
        }
        guard let firstOffset = offsets.first, firstOffset >= tableEnd, firstOffset <= data.count else {
            throw MOBIError.invalidFile
        }
        var ranges: [(start: Int, end: Int)] = []
        ranges.reserveCapacity(recordCount)
        for i in 0 ..< recordCount {
            let start = offsets[i]
            guard start >= tableEnd, start <= data.count else { throw MOBIError.invalidFile }
            let end = (i + 1 < recordCount) ? offsets[i + 1] : data.count
            guard end >= start, end <= data.count else { throw MOBIError.invalidFile }
            ranges.append((start, end))
        }

        let record0 = ranges[0]
        guard record0.end - record0.start >= 16 else { throw MOBIError.invalidFile }
        let r0 = record0.start

        // PalmDOC 头偏移 12：encryption type（0 = 未加密）。
        let encryptionType = data.readUInt16BE(at: r0 + 12)
        if encryptionType != 0 { throw MOBIError.drmProtected }

        var fullName: String?
        var author: String?
        var publisher: String?
        var summary: String?
        var isbn: String?
        var publishDate: String?
        var language: String?
        var exthTitle: String?
        var coverOffset: Int?
        var thumbOffset: Int?
        var firstImageIndex: Int?

        let mobiStart = r0 + 16
        guard mobiStart + 8 <= record0.end, data.readASCII(at: mobiStart, length: 4) == "MOBI" else {
            throw MOBIError.invalidFile
        }
        do {
            let headerLength = Int(data.readUInt32BE(at: mobiStart + 4))

            if mobiStart + 0x60 <= record0.end {
                let nameOffset = Int(data.readUInt32BE(at: mobiStart + 0x44))
                let nameLength = Int(data.readUInt32BE(at: mobiStart + 0x48))
                if nameOffset > 0, nameLength > 0,
                   let raw = data.slice(at: r0 + nameOffset, length: nameLength) {
                    fullName = decodeString(raw)
                }
                let firstImage = data.readUInt32BE(at: mobiStart + 0x5C)
                if firstImage != 0xFFFF_FFFF, firstImage < UInt32(recordCount) {
                    firstImageIndex = Int(firstImage)
                }
            }

            let exthStart = mobiStart + headerLength
            if headerLength >= 8, exthStart + 12 <= record0.end,
               data.readASCII(at: exthStart, length: 4) == "EXTH" {
                let exthCount = Int(data.readUInt32BE(at: exthStart + 8))
                var pos = exthStart + 12
                for _ in 0 ..< exthCount {
                    guard pos + 8 <= record0.end else { break }
                    let recordType = Int(data.readUInt32BE(at: pos))
                    let length = Int(data.readUInt32BE(at: pos + 4))
                    guard length >= 8, pos + length <= record0.end else { break }
                    if let payload = data.slice(at: pos + 8, length: length - 8) {
                        switch recordType {
                        case 100:
                            if author == nil, let text = decodeString(payload), !text.isEmpty {
                                author = text
                            }
                        case 101:
                            if publisher == nil, let text = decodeString(payload), !text.isEmpty {
                                publisher = text
                            }
                        case 103:
                            if summary == nil, let text = decodeString(payload), !text.isEmpty {
                                summary = text
                            }
                        case 104:
                            if isbn == nil, let text = decodeString(payload), !text.isEmpty {
                                isbn = text
                            }
                        case 106:
                            if publishDate == nil, let text = decodeString(payload), !text.isEmpty {
                                publishDate = normalizeDate(text)
                            }
                        case 503:
                            if let text = decodeString(payload), !text.isEmpty {
                                exthTitle = text
                            }
                        case 524:
                            if language == nil, let text = decodeString(payload), !text.isEmpty {
                                language = text
                            }
                        case 201:
                            if payload.count >= 4 {
                                coverOffset = Int(payload.readUInt32BE(at: 0))
                            }
                        case 202:
                            if payload.count >= 4 {
                                thumbOffset = Int(payload.readUInt32BE(at: 0))
                            }
                        default:
                            break
                        }
                    }
                    pos += length
                }
            }
        }

        // 检测 Joint MOBI6+KF8 的 BOUNDARY 分界记录，避免重复提取两套图片。
        var boundaryIndex: Int?
        if recordCount > 2 {
            for i in 1 ..< recordCount {
                let range = ranges[i]
                if range.end - range.start == 8, data.readASCII(at: range.start, length: 8) == "BOUNDARY" {
                    boundaryIndex = i
                    break
                }
            }
        }
        if let boundaryIndex, boundaryIndex + 1 < recordCount {
            let kf8Header = ranges[boundaryIndex + 1]
            guard kf8Header.end - kf8Header.start >= 16 else { throw MOBIError.invalidFile }
            if data.readUInt16BE(at: kf8Header.start + 12) != 0 {
                throw MOBIError.drmProtected
            }
        }

        let thumbRecordIndex: Int? = {
            guard let first = firstImageIndex, let thumbOffset, thumbOffset >= 0,
                  thumbOffset != coverOffset else { return nil }
            return first + thumbOffset
        }()

        let maxPageCount = 5000
        let maxExtractedBytes = 512 * 1024 * 1024
        var extractedBytes = 0
        var seenRanges = Set<String>()
        func scanImages(in recordRange: Range<Int>, skipThumb: Bool) throws -> [(data: Data, ext: String)] {
            var collected: [(data: Data, ext: String)] = []
            for i in recordRange {
                if skipThumb, let thumbRecordIndex, i == thumbRecordIndex { continue }
                let range = ranges[i]
                guard range.end > range.start else { continue }
                let key = "\(range.start)-\(range.end)"
                guard seenRanges.insert(key).inserted else { continue }
                guard let slice = data.slice(at: range.start, length: range.end - range.start),
                      let ext = imageType(of: slice) else { continue }
                guard collected.count < maxPageCount,
                      extractedBytes + slice.count <= maxExtractedBytes else {
                    throw MOBIError.tooLarge
                }
                extractedBytes += slice.count
                collected.append((slice, ext))
            }
            return collected
        }

        // 按图片魔数扫描记录：若 Joint MOBI 的 KF8 段自带独立高清图则优先使用 KF8 段，否则使用前段。
        let searchStart = firstImageIndex ?? 1
        var images: [(data: Data, ext: String)] = []
        if let boundaryIndex {
            let kf8Images = (boundaryIndex + 1 < recordCount)
                ? try scanImages(in: (boundaryIndex + 1) ..< recordCount, skipThumb: false)
                : []
            if !kf8Images.isEmpty {
                images = kf8Images
            } else if searchStart >= 1 && searchStart < boundaryIndex {
                images = try scanImages(in: searchStart ..< boundaryIndex, skipThumb: true)
            }
        } else if searchStart >= 1 && searchStart < recordCount {
            images = try scanImages(in: searchStart ..< recordCount, skipThumb: true)
        }
        guard !images.isEmpty else { throw MOBIError.noImages }

        var coverData: Data?
        if let coverOffset, let first = firstImageIndex, coverOffset >= 0,
           first + coverOffset < recordCount {
            let range = ranges[first + coverOffset]
            if range.end > range.start,
               let slice = data.slice(at: range.start, length: range.end - range.start),
               imageType(of: slice) != nil {
                coverData = slice
            }
        }
        if coverData == nil {
            coverData = images.first?.data
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: cacheDirectory.path) {
            try? fm.removeItem(at: cacheDirectory)
        }
        try fm.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)

        var imageURLs: [URL] = []
        imageURLs.reserveCapacity(images.count)
        do {
            for (idx, image) in images.enumerated() {
                try Task.checkCancellation()
                let name = String(format: "%06d.%@", idx + 1, image.ext)
                let url = cacheDirectory.appendingPathComponent(name)
                try image.data.write(to: url)
                imageURLs.append(url)
            }
        } catch {
            try? fm.removeItem(at: cacheDirectory)
            throw error
        }

        let titleCandidate = (exthTitle ?? fullName)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return MOBIExtractionResult(
            title: (titleCandidate?.isEmpty == false) ? titleCandidate : nil,
            author: author,
            publisher: publisher,
            summary: summary,
            isbn: isbn,
            publishDate: publishDate,
            language: language,
            coverData: coverData,
            imageURLs: imageURLs
        )
    }

    /// EXTH 出版日期常见格式为 `2008-01-01T00:00:00+00:00`，只保留日期部分。
    private static func normalizeDate(_ text: String) -> String {
        let head = String(text.prefix(10))
        let chars = Array(head)
        if chars.count == 10, chars[4] == "-", chars[7] == "-" {
            return head
        }
        return text
    }

    private static func decodeString(_ data: Data) -> String? {
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        return text?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func imageType(of data: Data) -> String? {
        guard let ext = magicImageType(of: data), isDecodableImage(data) else { return nil }
        return ext
    }

    private static func magicImageType(of data: Data) -> String? {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF {
            return "jpg"
        }
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47,
           bytes[4] == 0x0D, bytes[5] == 0x0A, bytes[6] == 0x1A, bytes[7] == 0x0A {
            return "png"
        }
        if bytes.count >= 6,
           bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38,
           (bytes[4] == 0x37 || bytes[4] == 0x39), bytes[5] == 0x61 {
            return "gif"
        }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 {
            return "webp"
        }
        return nil
    }

    /// 除魔数外还验证可解码性与像素面积上限，防止「合法头 + 垃圾体」或像素炸弹进入缓存。
    private static func isDecodableImage(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let pixelHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              pixelWidth.isFinite, pixelHeight.isFinite, pixelWidth > 0, pixelHeight > 0,
              pixelWidth * pixelHeight <= 64_000_000 else { return false }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil
    }
}
