import Compression
import Foundation
import ImageIO
import InterLineCore

/// ZIP 容器无法解析的具体原因，用来把「无法解析」拆成可定位的说明。
public enum EPUBArchiveFailure {
    case fileTooSmall(byteCount: Int)
    case notZipContainer(byteCount: Int, signature: String, detectedFormat: String?)
    case missingEndRecord(byteCount: Int)
    case zip64Unsupported(byteCount: Int)
    case centralDirectoryOutOfRange(offset: Int, byteCount: Int)
    case centralDirectoryEntryInvalid(index: Int, expected: Int, offset: Int, byteCount: Int, reason: String)
    case entryCountMismatch(found: Int, expected: Int)

    /// 面向用户的可读原因。
    public var reason: String {
        switch self {
        case .fileTooSmall:
            return "文件过小，不是有效的 EPUB（ZIP）压缩包。"
        case .notZipContainer(_, _, let format):
            if let format {
                return "文件不是 EPUB（ZIP）压缩包，开头字节显示它实际是 \(format)。"
            }
            return "文件不是 EPUB（ZIP）压缩包。"
        case .missingEndRecord:
            return "找不到 ZIP 结尾记录，文件可能下载不完整或被截断。"
        case .zip64Unsupported:
            return "文件使用 ZIP64 扩展格式，当前解析器暂不支持。"
        case .centralDirectoryOutOfRange:
            return "ZIP 中央目录偏移超出文件范围，压缩包可能已损坏或带有前置数据。"
        case .centralDirectoryEntryInvalid:
            return "ZIP 中央目录中的文件清单损坏，无法读取。"
        case .entryCountMismatch:
            return "ZIP 中央目录的条目数与声明不一致，压缩包可能已损坏。"
        }
    }

    /// 技术明细：偏移、条目数等定位信息。
    public var detail: String {
        switch self {
        case .fileTooSmall(let byteCount):
            return "文件大小 \(byteCount) 字节，少于 ZIP 结尾记录所需的 22 字节。"
        case .notZipContainer(let byteCount, let signature, let format):
            var text = "文件大小 \(byteCount) 字节，开头字节为 \(signature)"
            if let format { text += "，识别为 \(format)" }
            return text + "。"
        case .missingEndRecord(let byteCount):
            return "文件大小 \(byteCount) 字节，开头是 ZIP 签名，但末尾 65557 字节内没有找到结尾记录（0x06054B50）。"
        case .zip64Unsupported(let byteCount):
            return "文件大小 \(byteCount) 字节，结尾记录中的条目数或中央目录偏移是 ZIP64 哨兵值（0xFFFF / 0xFFFFFFFF）。"
        case .centralDirectoryOutOfRange(let offset, let byteCount):
            return "中央目录偏移 \(offset) 超出文件大小 \(byteCount) 字节。"
        case .centralDirectoryEntryInvalid(let index, let expected, let offset, let byteCount, let reason):
            return "第 \(index + 1)/\(expected) 个中央目录条目（偏移 \(offset)，文件大小 \(byteCount) 字节）无法读取：\(reason)。"
        case .entryCountMismatch(let found, let expected):
            return "结尾记录声明 \(expected) 个条目，实际只解析出 \(found) 个。"
        }
    }
}

/// EPUB 内图片缺失或全部无法解码的具体原因。
public enum EPUBImageFailure {
    case noImageEntries(totalEntries: Int, sampleNames: [String])
    case imagesUnreadable(candidateCount: Int, samples: [String])
    case resourceLimitExceeded(reason: String)

    /// 面向用户的可读原因。
    public var reason: String {
        switch self {
        case .noImageEntries:
            return "未在 EPUB 文件中找到漫画图片。"
        case .imagesUnreadable:
            return "EPUB 内的图片全部无法解码。"
        case .resourceLimitExceeded(let reason):
            return "EPUB 内的图片超出安全限制：\(reason)"
        }
    }

    /// 技术明细：条目规模与失败样例。
    public var detail: String {
        switch self {
        case .noImageEntries(let totalEntries, let sampleNames):
            var text = "压缩包内共 \(totalEntries) 个条目，没有 jpg/jpeg/png/gif/webp 图片条目"
            if !sampleNames.isEmpty {
                text += "；条目示例：\(sampleNames.joined(separator: "、"))"
            }
            return text + "。"
        case .imagesUnreadable(let candidateCount, let samples):
            var text = "共 \(candidateCount) 个图片条目，没有一个成功解码"
            if !samples.isEmpty {
                text += "；失败示例：\(samples.joined(separator: "；"))"
            }
            return text + "。"
        case .resourceLimitExceeded(let reason):
            return "提取预算保护：\(reason)。"
        }
    }
}

public enum EPUBComicError: ImportDiagnosticError {
    case invalidArchive(EPUBArchiveFailure)
    case noImages(EPUBImageFailure)

    public var errorDescription: String? {
        switch self {
        case .invalidArchive(let failure):
            return "无法解析该 EPUB 文件：\(failure.reason)"
        case .noImages(let failure):
            return failure.reason
        }
    }

    public var diagnosticDetail: String {
        switch self {
        case .invalidArchive(let failure): return failure.detail
        case .noImages(let failure): return failure.detail
        }
    }
}

/// 纯 Swift ZIP 解析（仅系统 Compression 框架），把 EPUB 内的图片按书内顺序解压到缓存目录。
public enum EPUBImageExtractor {
    /// 解析与提取的资源上限：防止重复引用/重复落盘把几百 KB 的 EPUB 放大成 TB 级缓存。
    /// 默认值用于生产；测试可通过 `extractImages(from:cacheDirectory:budget:)` 注入更小的上限验证累计预算分支。
    struct Budget {
        var maxSingleEntryBytes = 32 * 1024 * 1024
        var maxExtractedPages = 3000
        var maxTotalWrittenBytes = 1 * 1024 * 1024 * 1024
        static let `default` = Budget()
    }

    private static let maxDecodablePixelArea: Double = 64_000_000

    private struct ZipEntry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    /// 单个条目无法解压的原因。
    private enum EntryFailure: Error {
        case tooLarge(declaredSize: Int)
        case localHeaderOutOfRange(offset: Int, byteCount: Int)
        case badLocalHeaderSignature(offset: Int)
        case localHeaderMismatch(reason: String)
        case encryptedEntry
        case payloadOutOfRange(start: Int, size: Int, byteCount: Int)
        case unsupportedMethod(UInt16)
        case storedSizeMismatch(payload: Int, declared: Int)
        case inflateSizeMismatch(decoded: Int, declared: Int)
        case notImageData

        var reason: String {
            switch self {
            case .tooLarge(let declaredSize):
                return "声明大小 \(declaredSize) 字节超过单页上限"
            case .localHeaderOutOfRange(let offset, let byteCount):
                return "本地文件头偏移 \(offset) 超出文件大小 \(byteCount) 字节"
            case .badLocalHeaderSignature(let offset):
                return "偏移 \(offset) 处不是本地文件头（0x04034B50）"
            case .localHeaderMismatch(let reason):
                return "本地文件头与中央目录不一致：\(reason)"
            case .encryptedEntry:
                return "条目已加密，当前解析器不支持"
            case .payloadOutOfRange(let start, let size, let byteCount):
                return "压缩数据（起点 \(start)，长度 \(size)）超出文件大小 \(byteCount) 字节"
            case .unsupportedMethod(let method):
                return "不支持的压缩方式（方法 \(method)：\(Self.methodName(method))）"
            case .storedSizeMismatch(let payload, let declared):
                return "存储方式的数据长度 \(payload) 与声明的 \(declared) 不一致"
            case .inflateSizeMismatch(let decoded, let declared):
                return "解压得到 \(decoded) 字节，与声明的 \(declared) 不一致"
            case .notImageData:
                return "内容不是 jpg/png/gif/webp 图片"
            }
        }

        private static func methodName(_ method: UInt16) -> String {
            switch method {
            case 1: return "Shrink"
            case 6: return "Implode"
            case 9: return "Deflate64"
            case 12: return "BZip2"
            case 14: return "LZMA"
            case 93: return "Zstandard"
            case 95: return "XZ"
            case 99: return "AES 加密"
            default: return "未知"
            }
        }
    }

    public static func extractImages(from fileURL: URL, cacheDirectory: URL) throws -> (pages: [URL], cover: Data?) {
        try extractImages(from: fileURL, cacheDirectory: cacheDirectory, budget: .default)
    }

    static func extractImages(
        from fileURL: URL,
        cacheDirectory: URL,
        budget: Budget
    ) throws -> (pages: [URL], cover: Data?) {
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        let entries = try readCentralDirectory(data)
        let lookup = Dictionary(
            entries.map { (EPUBPageOrder.normalizePath($0.name), $0) },
            uniquingKeysWith: { a, _ in a }
        )
        // 缓存已解压的章节文档（总预算 32MB），避免重复 itemref 反复 inflate + XMLParser。
        var chapterCache: [String: Data] = [:]
        var chapterCacheBytes = 0
        let maxChapterCacheBytes = 32 * 1024 * 1024
        let order = EPUBPageOrder { name in
            let normalized = EPUBPageOrder.normalizePath(name)
            guard let entry = lookup[normalized], entry.uncompressedSize <= 8 * 1024 * 1024 else { return nil }
            if let cached = chapterCache[normalized] { return cached }
            guard let extracted = extract(entry: entry, from: data) else { return nil }
            if chapterCacheBytes + extracted.count <= maxChapterCacheBytes {
                chapterCache[normalized] = extracted
                chapterCacheBytes += extracted.count
            }
            return extracted
        }
        var images = order.pages
            .map(EPUBPageOrder.normalizePath)
            .filter { isImageEntry($0) && lookup[$0] != nil }
        if images.isEmpty {
            images = lookup.keys.filter(isImageEntry).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        guard !images.isEmpty else {
            throw EPUBComicError.noImages(.noImageEntries(
                totalEntries: entries.count,
                sampleNames: Array(lookup.keys.sorted().prefix(5))
                ))
        }
        guard images.count <= budget.maxExtractedPages else {
            throw EPUBComicError.noImages(.resourceLimitExceeded(reason: "图片页数超过上限 \(budget.maxExtractedPages)"))
        }
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        var urls: [URL] = []
        var pageNumber = 0
        var failures: [String] = []
        var writtenBytes = 0
        do {
            for name in images {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let entry = lookup[name] else { return }
                    switch extractEntry(entry, from: data, maxSingleEntryBytes: budget.maxSingleEntryBytes) {
                    case .success(let bytes) where isDecodableImage(bytes):
                        guard urls.count < budget.maxExtractedPages,
                              writtenBytes + bytes.count <= budget.maxTotalWrittenBytes else {
                            throw EPUBComicError.noImages(.resourceLimitExceeded(
                                reason: "累计写出超过上限 \(budget.maxTotalWrittenBytes / (1024 * 1024)) MB 或页数超过 \(budget.maxExtractedPages)"
                            ))
                        }
                        pageNumber += 1
                        let ext = (name as NSString).pathExtension.lowercased()
                        let url = cacheDirectory.appendingPathComponent(String(format: "%06d.%@", pageNumber, ext))
                        try bytes.write(to: url)
                        writtenBytes += bytes.count
                        urls.append(url)
                    case .success:
                        failures.append("\(name)：\(EntryFailure.notImageData.reason)")
                    case .failure(let failure):
                        failures.append("\(name)：\(failure.reason)")
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: cacheDirectory)
            throw error
        }
        guard !urls.isEmpty else {
            throw EPUBComicError.noImages(.imagesUnreadable(
                candidateCount: images.count,
                samples: Array(failures.prefix(5))
            ))
        }
        let cover = order.cover
            .map(EPUBPageOrder.normalizePath)
            .flatMap { lookup[$0] }
            .flatMap { entry -> Data? in
                autoreleasepool {
                    guard entry.uncompressedSize <= budget.maxSingleEntryBytes,
                          let bytes = extract(entry: entry, from: data, maxSingleEntryBytes: budget.maxSingleEntryBytes),
                          isDecodableImage(bytes) else { return nil }
                    return bytes
                }
            }
        return (urls, cover)
    }

    private static func isImageEntry(_ name: String) -> Bool {
        let lower = name.lowercased()
        if lower.hasPrefix("__macosx/") || lower.contains("/__macosx/") { return false }
        if (name as NSString).lastPathComponent.hasPrefix(".") { return false }
        let ext = (name as NSString).pathExtension.lowercased()
        return ["jpg", "jpeg", "png", "gif", "webp"].contains(ext)
    }

    private static func isImageBytes(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(12))
        if bytes.count >= 3, bytes[0] == 0xFF, bytes[1] == 0xD8, bytes[2] == 0xFF { return true }
        if bytes.count >= 8,
           bytes[0] == 0x89, bytes[1] == 0x50, bytes[2] == 0x4E, bytes[3] == 0x47,
           bytes[4] == 0x0D, bytes[5] == 0x0A, bytes[6] == 0x1A, bytes[7] == 0x0A { return true }
        if bytes.count >= 6,
           bytes[0] == 0x47, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x38,
           (bytes[4] == 0x37 || bytes[4] == 0x39), bytes[5] == 0x61 { return true }
        if bytes.count >= 12,
           bytes[0] == 0x52, bytes[1] == 0x49, bytes[2] == 0x46, bytes[3] == 0x46,
           bytes[8] == 0x57, bytes[9] == 0x45, bytes[10] == 0x42, bytes[11] == 0x50 { return true }
        return false
    }

    /// 除魔数外还验证可解码性、像素面积上限，并抽验缩略图解码（防像素炸弹与「头合法、体垃圾」的假图片）。
    private static func isDecodableImage(_ data: Data) -> Bool {
        guard isImageBytes(data),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let pixelWidth = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let pixelHeight = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              pixelWidth.isFinite, pixelHeight.isFinite, pixelWidth > 0, pixelHeight > 0,
              pixelWidth * pixelHeight <= maxDecodablePixelArea else { return false }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 64,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil
    }

    private static func readCentralDirectory(_ data: Data) throws -> [ZipEntry] {
        guard data.count >= 22 else {
            if let mismatch = containerMismatch(data) { throw EPUBComicError.invalidArchive(mismatch) }
            throw EPUBComicError.invalidArchive(.fileTooSmall(byteCount: data.count))
        }
        let minPos = max(0, data.count - 22 - 65535)
        var eocd = -1
        var fallbackEocd = -1
        var pos = data.count - 22
        while pos >= minPos {
            if data.readUInt32LE(at: pos) == 0x0605_4B50 {
                let commentLen = Int(data.readUInt16LE(at: pos + 20))
                if pos + 22 + commentLen == data.count {
                    eocd = pos
                    break
                }
                if fallbackEocd < 0 { fallbackEocd = pos }
            }
            pos -= 1
        }
        if eocd < 0 { eocd = fallbackEocd }
        guard eocd >= 0 else {
            if let mismatch = containerMismatch(data) { throw EPUBComicError.invalidArchive(mismatch) }
            throw EPUBComicError.invalidArchive(.missingEndRecord(byteCount: data.count))
        }

        let totalEntries = Int(data.readUInt16LE(at: eocd + 10))
        let centralOffset = Int(data.readUInt32LE(at: eocd + 16))
        // ZIP64 会把条目数与中央目录偏移写成哨兵值，真实值放在 ZIP64 结尾记录里。
        if totalEntries == 0xFFFF || centralOffset == 0xFFFF_FFFF {
            throw EPUBComicError.invalidArchive(.zip64Unsupported(byteCount: data.count))
        }
        guard centralOffset >= 0, centralOffset < data.count else {
            throw EPUBComicError.invalidArchive(.centralDirectoryOutOfRange(offset: centralOffset, byteCount: data.count))
        }

        var entries: [ZipEntry] = []
        var p = centralOffset
        for index in 0 ..< totalEntries {
            guard p + 46 <= data.count else {
                throw EPUBComicError.invalidArchive(.centralDirectoryEntryInvalid(
                    index: index, expected: totalEntries, offset: p, byteCount: data.count,
                    reason: "条目头超出文件末尾"))
            }
            guard data.readUInt32LE(at: p) == 0x0201_4B50 else {
                throw EPUBComicError.invalidArchive(.centralDirectoryEntryInvalid(
                    index: index, expected: totalEntries, offset: p, byteCount: data.count,
                    reason: "条目签名不是 0x02014B50"))
            }
            let method = data.readUInt16LE(at: p + 10)
            let compressed = Int(data.readUInt32LE(at: p + 20))
            let uncompressed = Int(data.readUInt32LE(at: p + 24))
            let nameLen = Int(data.readUInt16LE(at: p + 28))
            let extraLen = Int(data.readUInt16LE(at: p + 30))
            let commentLen = Int(data.readUInt16LE(at: p + 32))
            let localOffset = Int(data.readUInt32LE(at: p + 42))
            guard p + 46 + nameLen <= data.count else {
                throw EPUBComicError.invalidArchive(.centralDirectoryEntryInvalid(
                    index: index, expected: totalEntries, offset: p, byteCount: data.count,
                    reason: "文件名长度 \(nameLen) 超出文件末尾"))
            }
            guard let nameData = data.slice(at: p + 46, length: nameLen) else {
                throw EPUBComicError.invalidArchive(.centralDirectoryEntryInvalid(
                    index: index, expected: totalEntries, offset: p, byteCount: data.count,
                    reason: "文件名数据无法读取"))
            }
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""
            entries.append(ZipEntry(
                name: name,
                method: method,
                compressedSize: compressed,
                uncompressedSize: uncompressed,
                localHeaderOffset: localOffset
            ))
            p += 46 + nameLen + extraLen + commentLen
        }
        guard entries.count == totalEntries else {
            throw EPUBComicError.invalidArchive(.entryCountMismatch(found: entries.count, expected: totalEntries))
        }
        return entries
    }

    /// 开头不是 ZIP 签名时给出「不是 EPUB 容器」的判断；无法判断时返回 nil。
    private static func containerMismatch(_ data: Data) -> EPUBArchiveFailure? {
        guard data.count >= 2, !startsWithZipSignature(data) else { return nil }
        return .notZipContainer(
            byteCount: data.count,
            signature: hexString(data.prefix(8)),
            detectedFormat: detectedFormat(data)
        )
    }

    private static func startsWithZipSignature(_ data: Data) -> Bool {
        guard data.count >= 4 else { return false }
        switch data.readUInt32LE(at: 0) {
        case 0x0403_4B50, 0x0201_4B50, 0x0605_4B50, 0x0807_4B50: return true
        default: return false
        }
    }

    /// 常见非 ZIP 容器的魔数，用来把「不是 EPUB」说清楚。
    private static func detectedFormat(_ data: Data) -> String? {
        let head = [UInt8](data.prefix(8))
        func matches(_ signature: [UInt8]) -> Bool {
            head.count >= signature.count && Array(head.prefix(signature.count)) == signature
        }
        if matches([0x52, 0x61, 0x72, 0x21, 0x1A, 0x07]) { return "RAR 压缩包" }
        if matches([0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C]) { return "7-Zip 压缩包" }
        if matches([0x1F, 0x8B]) { return "GZIP 压缩文件" }
        if matches([0x25, 0x50, 0x44, 0x46]) { return "PDF 文档" }
        if matches([0x42, 0x5A, 0x68]) { return "BZip2 压缩文件" }
        if matches([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]) { return "XZ 压缩文件" }
        if data.count >= 68, data.readASCII(at: 60, length: 4) == "BOOK" { return "MOBI 电子书" }
        return nil
    }

    private static func hexString(_ data: Data) -> String {
        data.map { String(format: "%02X", Int($0)) }.joined(separator: " ")
    }

    private static func extract(
        entry: ZipEntry,
        from data: Data,
        maxSingleEntryBytes: Int = Budget.default.maxSingleEntryBytes
    ) -> Data? {
        if case .success(let bytes) = extractEntry(entry, from: data, maxSingleEntryBytes: maxSingleEntryBytes) { return bytes }
        return nil
    }

    private static func extractEntry(
        _ entry: ZipEntry,
        from data: Data,
        maxSingleEntryBytes: Int
    ) -> Result<Data, EntryFailure> {
        guard entry.uncompressedSize <= maxSingleEntryBytes else {
            return .failure(.tooLarge(declaredSize: entry.uncompressedSize))
        }
        let off = entry.localHeaderOffset
        guard off >= 0, off + 30 <= data.count else {
            return .failure(.localHeaderOutOfRange(offset: off, byteCount: data.count))
        }
        guard data.readUInt32LE(at: off) == 0x0403_4B50 else {
            return .failure(.badLocalHeaderSignature(offset: off))
        }
        let flags = data.readUInt16LE(at: off + 6)
        guard flags & 0x0001 == 0 else { return .failure(.encryptedEntry) }
        let localMethod = data.readUInt16LE(at: off + 8)
        guard localMethod == entry.method else {
            return .failure(.localHeaderMismatch(reason: "压缩方式 本地 \(localMethod) / 中央目录 \(entry.method)"))
        }
        let nameLen = Int(data.readUInt16LE(at: off + 26))
        let extraLen = Int(data.readUInt16LE(at: off + 28))
        guard let localNameData = data.slice(at: off + 30, length: nameLen) else {
            return .failure(.localHeaderOutOfRange(offset: off, byteCount: data.count))
        }
        let localName = String(data: localNameData, encoding: .utf8)
            ?? String(data: localNameData, encoding: .isoLatin1)
            ?? ""
        guard localName == entry.name else {
            return .failure(.localHeaderMismatch(reason: "文件名 本地 \(localName) / 中央目录 \(entry.name)"))
        }
        let start = off + 30 + nameLen + extraLen
        let size = entry.compressedSize
        guard size >= 0, start >= 0, start + size <= data.count else {
            return .failure(.payloadOutOfRange(start: start, size: size, byteCount: data.count))
        }
        guard let payload = data.slice(at: start, length: size) else {
            return .failure(.payloadOutOfRange(start: start, size: size, byteCount: data.count))
        }

        if entry.method == 0 {
            return payload.count == entry.uncompressedSize
                ? .success(payload)
                : .failure(.storedSizeMismatch(payload: payload.count, declared: entry.uncompressedSize))
        }
        if entry.method == 8 {
            // 多预留 1 字节哨兵，防止解压输出超出声明大小却返回恰好相等而被静默截断。
            let capacity = entry.uncompressedSize + 1
            var out = Data(count: capacity)
            let decoded: Int = payload.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
                    guard let srcPtr = src.bindMemory(to: UInt8.self).baseAddress,
                          let dstPtr = dst.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(dstPtr, capacity, srcPtr, payload.count, nil, COMPRESSION_ZLIB)
                }
            }
            guard decoded == entry.uncompressedSize else {
                return .failure(.inflateSizeMismatch(decoded: decoded, declared: entry.uncompressedSize))
            }
            if decoded < capacity { out.removeSubrange(decoded ..< capacity) }
            return .success(out)
        }
        return .failure(.unsupportedMethod(entry.method))
    }
}
