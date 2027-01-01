import Compression
import Foundation
import InterLineCore

/// 导入时统计 EPUB 正文字数：按 OPF spine 顺序读取章节，剥离标签后统计
/// CJK 字符数与非 CJK 词数之和。图片包几乎没有文字，结果接近 0；解析失败返回 0，不影响导入。
public enum EPUBWordCounter {
    private struct ZipEntry {
        let name: String
        let method: UInt16
        let crc32: UInt32
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    private static let maxSingleEntryBytes = 32 * 1024 * 1024
    private static let maxTotalChapterBytes = 128 * 1024 * 1024
    private static let maxCompressionRatio = 200

    public static func count(fileURL: URL) -> Int {
        guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
              let entries = readCentralDirectory(data) else { return 0 }
        let lookup = Dictionary(
            entries.map { (EPUBPageOrder.normalizePath($0.name), $0) },
            uniquingKeysWith: { a, _ in a }
        )
        guard let container = read(normalizeArchivePath("META-INF/container.xml"), lookup: lookup, data: data),
              let rawPackage = firstAttribute("full-path", ofTag: "rootfile", in: container) else { return 0 }
        let package = normalizeArchivePath(rawPackage)
        guard let opf = read(package, lookup: lookup, data: data) else { return 0 }

        var itemPath: [String: String] = [:]
        var itemType: [String: String] = [:]
        var spine: [String] = []
        Elements.scan(opf) { tag, attributes in
            if tag == "item", let id = attributes["id"], let href = attributes["href"] {
                itemPath[id] = resolve(href, from: package)
                itemType[id] = attributes["media-type"] ?? ""
            }
            if tag == "itemref", attributes["linear"]?.lowercased() != "no", let idref = attributes["idref"] {
                spine.append(idref)
            }
        }

        var total = 0
        var seenIDs = Set<String>()
        var spentBytes = 0
        for id in spine {
            guard seenIDs.insert(id).inserted else { continue }
            if Task.isCancelled { break }
            guard let path = itemPath[id] else { continue }
            let type = itemType[id] ?? ""
            let ext = (path as NSString).pathExtension.lowercased()
            guard type.contains("html") || ["xhtml", "html", "htm"].contains(ext) else { continue }
            guard let bytes = read(path, lookup: lookup, data: data) else { continue }
            guard spentBytes + bytes.count <= maxTotalChapterBytes else { break }
            spentBytes += bytes.count
            guard let text = decodeText(bytes) else { continue }
            total += countText(stripMarkup(text))
        }
        return total
    }

    // MARK: - ZIP

    private static func readCentralDirectory(_ data: Data) -> [ZipEntry]? {
        guard data.count >= 22 else { return nil }
        let minPos = max(0, data.count - 22 - 65535)
        var eocd = -1
        var fallback = -1
        var pos = data.count - 22
        while pos >= minPos {
            if data.readUInt32LE(at: pos) == 0x0605_4B50 {
                let commentLen = Int(data.readUInt16LE(at: pos + 20))
                if pos + 22 + commentLen == data.count {
                    eocd = pos
                    break
                }
                if fallback < 0 { fallback = pos }
            }
            pos -= 1
        }
        if eocd < 0 { eocd = fallback }
        guard eocd >= 0 else { return nil }

        let totalEntries = Int(data.readUInt16LE(at: eocd + 10))
        let centralOffset = Int(data.readUInt32LE(at: eocd + 16))
        guard totalEntries != 0xFFFF, centralOffset != 0xFFFF_FFFF,
              centralOffset >= 0, centralOffset < data.count else { return nil }

        var entries: [ZipEntry] = []
        var p = centralOffset
        for _ in 0 ..< totalEntries {
            guard p + 46 <= data.count, data.readUInt32LE(at: p) == 0x0201_4B50 else { break }
            let method = data.readUInt16LE(at: p + 10)
            let crc = data.readUInt32LE(at: p + 16)
            let compressedRaw = data.readUInt32LE(at: p + 20)
            let uncompressedRaw = data.readUInt32LE(at: p + 24)
            let nameLen = Int(data.readUInt16LE(at: p + 28))
            let extraLen = Int(data.readUInt16LE(at: p + 30))
            let commentLen = Int(data.readUInt16LE(at: p + 32))
            let localOffsetRaw = data.readUInt32LE(at: p + 42)
            guard p + 46 + nameLen <= data.count,
                  let nameData = data.slice(at: p + 46, length: nameLen) else { break }
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""
            p += 46 + nameLen + extraLen + commentLen
            // ZIP64 条目（哨兵 0xFFFFFFFF）暂不支持，跳过而不是静默当成小文件读取。
            if compressedRaw == 0xFFFF_FFFF || uncompressedRaw == 0xFFFF_FFFF || localOffsetRaw == 0xFFFF_FFFF {
                continue
            }
            entries.append(ZipEntry(
                name: name,
                method: method,
                crc32: crc,
                compressedSize: Int(compressedRaw),
                uncompressedSize: Int(uncompressedRaw),
                localHeaderOffset: Int(localOffsetRaw)
            ))
        }
        return entries.isEmpty ? nil : entries
    }

    private static func read(_ path: String, lookup: [String: ZipEntry], data: Data) -> Data? {
        guard let entry = lookup[path],
              entry.uncompressedSize >= 0, entry.uncompressedSize <= maxSingleEntryBytes else { return nil }
        let off = entry.localHeaderOffset
        guard off >= 0, off + 30 <= data.count, data.readUInt32LE(at: off) == 0x0403_4B50 else { return nil }
        let nameLen = Int(data.readUInt16LE(at: off + 26))
        let extraLen = Int(data.readUInt16LE(at: off + 28))
        let start = off + 30 + nameLen + extraLen
        guard start >= 0, entry.compressedSize >= 0, start + entry.compressedSize <= data.count,
              let payload = data.slice(at: start, length: entry.compressedSize) else { return nil }

        if entry.method == 0 {
            guard payload.count == entry.uncompressedSize, crc32(payload) == entry.crc32 else { return nil }
            return payload
        }
        guard entry.method == 8 else { return nil }
        if entry.uncompressedSize > 4096 {
            let compressedSize = max(entry.compressedSize, 1)
            guard entry.uncompressedSize / compressedSize <= maxCompressionRatio else { return nil }
        }
        let capacity = entry.uncompressedSize + 1
        var out = [UInt8](repeating: 0, count: capacity)
        let decoded: Int = payload.withUnsafeBytes { (src: UnsafeRawBufferPointer) -> Int in
            out.withUnsafeMutableBytes { (dst: UnsafeMutableRawBufferPointer) -> Int in
                guard let srcPtr = src.bindMemory(to: UInt8.self).baseAddress,
                      let dstPtr = dst.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                return compression_decode_buffer(dstPtr, capacity, srcPtr, payload.count, nil, COMPRESSION_ZLIB)
            }
        }
        guard decoded == entry.uncompressedSize else { return nil }
        let result = Data(out.prefix(decoded))
        guard crc32(result) == entry.crc32 else { return nil }
        return result
    }

    private static func normalizeArchivePath(_ raw: String) -> String {
        let decoded = raw.removingPercentEncoding ?? raw
        return EPUBPageOrder.normalizePath(decoded)
    }

    private static func resolve(_ ref: String, from path: String) -> String {
        let raw = String(ref.prefix { $0 != "#" && $0 != "?" })
        let decoded = raw.removingPercentEncoding ?? raw
        let base = URL(fileURLWithPath: "/" + EPUBPageOrder.normalizePath(path)).deletingLastPathComponent()
        let resolved = String(URL(fileURLWithPath: decoded, relativeTo: base).standardizedFileURL.path.dropFirst())
        return EPUBPageOrder.normalizePath(resolved)
    }

    // MARK: - 文本

    private static func firstAttribute(_ name: String, ofTag target: String, in data: Data) -> String? {
        var result: String?
        Elements.scan(data) { tag, attributes in
            if tag == target, result == nil { result = attributes[name] }
        }
        return result
    }

    /// 按 XML 声明/BOM 与常见中文编码识别章节字节。GB18030 能解码任意字节，因此必须先看声明。
    private static func decodeText(_ bytes: Data) -> String? {
        if bytes.count >= 3, bytes[bytes.startIndex] == 0xEF,
           bytes[bytes.index(bytes.startIndex, offsetBy: 1)] == 0xBB,
           bytes[bytes.index(bytes.startIndex, offsetBy: 2)] == 0xBF,
           let utf8 = String(data: bytes.dropFirst(3), encoding: .utf8) {
            return utf8
        }
        if let utf8 = String(data: bytes, encoding: .utf8) { return utf8 }
        if bytes.count >= 2 {
            let b0 = bytes[bytes.startIndex]
            let b1 = bytes[bytes.index(after: bytes.startIndex)]
            if b0 == 0xFF, b1 == 0xFE, let utf16 = String(data: bytes.dropFirst(2), encoding: .utf16LittleEndian) { return utf16 }
            if b0 == 0xFE, b1 == 0xFF, let utf16 = String(data: bytes.dropFirst(2), encoding: .utf16BigEndian) { return utf16 }
        }
        if let declared = declaredEncoding(in: bytes) {
            switch declared {
            case "gbk", "gb2312", "gb18030", "x-gbk":
                if let s = decode(bytes, gbEncodings) { return s }
            case "big5", "big5-hkscs", "x-x-big5":
                if let s = decode(bytes, big5Encoding) { return s }
            case "utf-16", "utf-16le":
                if let s = String(data: bytes, encoding: .utf16LittleEndian) { return s }
            case "utf-16be":
                if let s = String(data: bytes, encoding: .utf16BigEndian) { return s }
            default:
                break
            }
        }
        // 无声明（或声明无法解码）时按常见中文编码回退。
        if let s = decode(bytes, gbEncodings) { return s }
        if let s = decode(bytes, big5Encoding) { return s }
        return String(data: bytes, encoding: .isoLatin1)
    }

    private static let gbEncodings: String.Encoding = {
        let gb18030 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue))
        return String.Encoding(rawValue: gb18030)
    }()

    private static let big5Encoding: String.Encoding = {
        let big5 = CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(CFStringEncodings.big5.rawValue))
        return String.Encoding(rawValue: big5)
    }()

    private static func decode(_ data: Data, _ encoding: String.Encoding) -> String? {
        String(data: data, encoding: encoding)
    }

    private static func declaredEncoding(in bytes: Data) -> String? {
        let head = bytes.prefix(512)
        let ascii = String(decoding: head, as: UTF8.self)
        guard let range = ascii.range(of: "encoding", options: .caseInsensitive) else { return nil }
        let rest = ascii[range.upperBound...]
        guard let eq = rest.firstIndex(of: "=") else { return nil }
        let after = rest[rest.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        guard let quote = after.first, quote == "\"" || quote == "'" else { return nil }
        let body = after.dropFirst()
        guard let end = body.firstIndex(of: quote) else { return nil }
        return String(body[..<end]).lowercased()
    }

    /// 引号感知的标记剥离：跳过注释、script/style/head/title 整体块，正确跳过属性内含 `>` 的标签，
    /// 并解码命名实体与数字字符引用。避免旧实现用 `<[^>]+>` 正则时在属性 `>` 处截断。
    private static func stripMarkup(_ text: String) -> String {
        let chars = Array(text)
        let n = chars.count
        var out = String()
        out.reserveCapacity(n / 2)
        var i = 0
        while i < n {
            let c = chars[i]
            if c == "<" {
                // 注释
                if i + 3 < n, chars[i + 1] == "!", chars[i + 2] == "-", chars[i + 3] == "-" {
                    i += 4
                    while i + 2 < n, !(chars[i] == "-" && chars[i + 1] == "-" && chars[i + 2] == ">") { i += 1 }
                    i = min(n, i + 3)
                    out.append(" ")
                    continue
                }
                // 找到本标签的结束 `>`（忽略引号内的 `>`）
                var j = i + 1
                var quote: Character?
                while j < n {
                    let ch = chars[j]
                    if let q = quote {
                        if ch == q { quote = nil }
                    } else if ch == "\"" || ch == "'" {
                        quote = ch
                    } else if ch == ">" {
                        break
                    }
                    j += 1
                }
                let tagBody = String(chars[(i + 1)..<min(j, n)])
                let lower = tagBody.lowercased()
                let isClosing = lower.hasPrefix("/")
                let isDeclaration = lower.hasPrefix("!") || lower.hasPrefix("?")
                let selfClosing = lower.hasSuffix("/")
                let nameEnd = lower.firstIndex { !($0.isLetter || $0.isNumber || $0 == ":" || $0 == "-" || $0 == "_" || $0 == "/") } ?? lower.endIndex
                let name = String(lower[lower.startIndex..<nameEnd]).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                let local = name.split(separator: ":").last.map(String.init) ?? name
                i = j + 1
                if !isClosing, !isDeclaration, !selfClosing, ["script", "style", "head", "title"].contains(local) {
                    let closePrefix = "</" + local
                    while i < n {
                        if chars[i] == "<" {
                            let probeEnd = min(n, i + closePrefix.count + 2)
                            let probe = String(chars[i..<probeEnd]).lowercased()
                            if probe.hasPrefix(closePrefix) {
                                var k = i + closePrefix.count
                                while k < n, chars[k] != ">" { k += 1 }
                                i = min(n, k + 1)
                                break
                            }
                        }
                        i += 1
                    }
                    out.append(" ")
                    continue
                }
                out.append(" ")
                continue
            }
            out.append(c)
            i += 1
        }
        return decodeEntities(out)
    }

    private static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let chars = Array(text)
        var out = String()
        out.reserveCapacity(chars.count)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "&" {
                var j = i + 1
                while j < chars.count, j - i <= 10, chars[j] != ";" { j += 1 }
                if j < chars.count, chars[j] == ";" {
                    let entity = String(chars[(i + 1)..<j])
                    if let replacement = entityReplacement(entity) {
                        out.append(replacement)
                        i = j + 1
                        continue
                    }
                }
            }
            out.append(c)
            i += 1
        }
        return out
    }

    private static func entityReplacement(_ entity: String) -> String? {
        if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
            guard let value = UInt32(entity.dropFirst(2), radix: 16), let scalar = Unicode.Scalar(value) else { return nil }
            return String(Character(scalar))
        }
        if entity.hasPrefix("#") {
            guard let value = UInt32(entity.dropFirst()), let scalar = Unicode.Scalar(value) else { return nil }
            return String(Character(scalar))
        }
        switch entity.lowercased() {
        case "nbsp": return " "
        case "amp": return "&"
        case "lt": return "<"
        case "gt": return ">"
        case "quot": return "\""
        case "apos": return "'"
        default: return nil
        }
    }

    /// CJK 字符逐字计数，其余按字母数字连续段计词。
    private static func countText(_ text: String) -> Int {
        var count = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if isCJK(scalar) {
                count += 1
                inWord = false
            } else if CharacterSet.alphanumerics.contains(scalar) {
                if !inWord {
                    count += 1
                    inWord = true
                }
            } else {
                inWord = false
            }
        }
        return count
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF,  // 平假名、片假名
             0x31F0...0x31FF,  // 片假名扩展
             0x3400...0x4DBF,  // CJK 扩展 A
             0x4E00...0x9FFF,  // CJK 统一表意文字
             0xAC00...0xD7AF,  // 谚文
             0xF900...0xFAFF,  // CJK 兼容表意文字
             0x20000...0x2A6DF,  // CJK 扩展 B
             0x2A700...0x2B73F,  // CJK 扩展 C
             0x2B740...0x2B81F,  // CJK 扩展 D
             0x2B820...0x2CEAF,  // CJK 扩展 E/F
             0x2CEB0...0x2EBEF,  // CJK 扩展 F
             0x2F800...0x2FA1F:  // CJK 兼容补充
            return true
        default:
            return false
        }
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

    private final class Elements: NSObject, XMLParserDelegate {
        var visit: ((String, [String: String]) -> Void)?
        static func scan(_ data: Data, visit: @escaping (String, [String: String]) -> Void) {
            let delegate = Elements()
            delegate.visit = visit
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = delegate
            parser.parse()
        }
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes attributeDict: [String: String] = [:]) {
            visit?(String(name.split(separator: ":").last ?? "").lowercased(), attributeDict)
        }
    }
}
