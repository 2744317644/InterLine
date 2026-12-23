import Compression
import Foundation

enum EPUBComicError: LocalizedError {
    case invalidArchive
    case noImages

    var errorDescription: String? {
        switch self {
        case .invalidArchive: return "无法解析该 EPUB 文件。"
        case .noImages: return "未在 EPUB 文件中找到漫画图片。"
        }
    }
}

/// 纯 Swift ZIP 解析（仅系统 Compression 框架），把 EPUB 内的图片按书内顺序解压到缓存目录。
enum EPUBImageExtractor {
    private struct ZipEntry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    static func extractImages(from fileURL: URL, cacheDirectory: URL) throws -> (pages: [URL], cover: Data?) {
        let data = try Data(contentsOf: fileURL, options: .mappedIfSafe)
        let entries = try readCentralDirectory(data)
        let lookup = Dictionary(
            entries.map { (EPUBPageOrder.normalizePath($0.name), $0) },
            uniquingKeysWith: { a, _ in a }
        )
        let order = EPUBPageOrder { name in
            let normalized = EPUBPageOrder.normalizePath(name)
            guard let entry = lookup[normalized], entry.uncompressedSize <= 8 * 1024 * 1024 else { return nil }
            return extract(entry: entry, from: data)
        }
        var images = order.pages
            .map(EPUBPageOrder.normalizePath)
            .filter { isImageEntry($0) && lookup[$0] != nil }
        if images.isEmpty {
            images = lookup.keys.filter(isImageEntry).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        }
        guard !images.isEmpty else { throw EPUBComicError.noImages }
        try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
        var urls: [URL] = []
        var pageNumber = 0
        for name in images {
            try Task.checkCancellation()
            try autoreleasepool {
                guard let entry = lookup[name], let bytes = extract(entry: entry, from: data),
                      isImageBytes(bytes) else { return }
                pageNumber += 1
                let ext = (name as NSString).pathExtension.lowercased()
                let url = cacheDirectory.appendingPathComponent(String(format: "%06d.%@", pageNumber, ext))
                try bytes.write(to: url)
                urls.append(url)
            }
        }
        guard !urls.isEmpty else { throw EPUBComicError.noImages }
        let cover = order.cover
            .map(EPUBPageOrder.normalizePath)
            .flatMap { lookup[$0] }
            .flatMap { extract(entry: $0, from: data) }
            .flatMap { isImageBytes($0) ? $0 : nil }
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

    private static func readCentralDirectory(_ data: Data) throws -> [ZipEntry] {
        guard data.count >= 22 else { throw EPUBComicError.invalidArchive }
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
        guard eocd >= 0 else { throw EPUBComicError.invalidArchive }

        let totalEntries = Int(data.readUInt16LE(at: eocd + 10))
        let centralOffset = Int(data.readUInt32LE(at: eocd + 16))
        guard centralOffset >= 0, centralOffset < data.count else { throw EPUBComicError.invalidArchive }

        var entries: [ZipEntry] = []
        var p = centralOffset
        for _ in 0 ..< totalEntries {
            guard p + 46 <= data.count, data.readUInt32LE(at: p) == 0x0201_4B50 else { break }
            let method = data.readUInt16LE(at: p + 10)
            let compressed = Int(data.readUInt32LE(at: p + 20))
            let uncompressed = Int(data.readUInt32LE(at: p + 24))
            let nameLen = Int(data.readUInt16LE(at: p + 28))
            let extraLen = Int(data.readUInt16LE(at: p + 30))
            let commentLen = Int(data.readUInt16LE(at: p + 32))
            let localOffset = Int(data.readUInt32LE(at: p + 42))
            guard p + 46 + nameLen <= data.count else { break }
            guard let nameData = data.slice(at: p + 46, length: nameLen) else { break }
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
        guard entries.count == totalEntries else { throw EPUBComicError.invalidArchive }
        return entries
    }

    private static func extract(entry: ZipEntry, from data: Data) -> Data? {
        guard entry.uncompressedSize <= 128 * 1024 * 1024 else { return nil }
        let off = entry.localHeaderOffset
        guard off >= 0, off + 30 <= data.count, data.readUInt32LE(at: off) == 0x0403_4B50 else { return nil }
        let nameLen = Int(data.readUInt16LE(at: off + 26))
        let extraLen = Int(data.readUInt16LE(at: off + 28))
        let start = off + 30 + nameLen + extraLen
        let size = entry.compressedSize
        guard size >= 0, start >= 0, start + size <= data.count else { return nil }
        guard let payload = data.slice(at: start, length: size) else { return nil }

        if entry.method == 0 {
            return payload.count == entry.uncompressedSize ? payload : nil
        }
        if entry.method == 8 {
            // 多预留 1 字节哨兵，防止解压输出超出声明大小却返回恰好相等而被静默截断。
            let capacity = entry.uncompressedSize + 1
            var out = [UInt8](repeating: 0, count: capacity)
            let decoded: Int = payload.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
                out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
                    guard let srcPtr = src.bindMemory(to: UInt8.self).baseAddress,
                          let dstPtr = dst.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(dstPtr, capacity, srcPtr, payload.count, nil, COMPRESSION_ZLIB)
                }
            }
            if decoded != entry.uncompressedSize { return nil }
            return Data(out.prefix(decoded))
        }
        return nil
    }
}
