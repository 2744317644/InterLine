import Compression
import Foundation
import InterLineCore
import CurlEngine
import ComicFeature

/// 导入时统计 EPUB 正文字数：按 OPF spine 顺序读取章节，剥离标签后统计
/// CJK 字符数与非 CJK 词数之和。图片包几乎没有文字，结果接近 0；解析失败返回 0，不影响导入。
enum EPUBWordCounter {
    private struct ZipEntry {
        let name: String
        let method: UInt16
        let compressedSize: Int
        let uncompressedSize: Int
        let localHeaderOffset: Int
    }

    static func count(fileURL: URL) -> Int {
        guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
              let entries = readCentralDirectory(data) else { return 0 }
        let lookup = Dictionary(
            entries.map { (EPUBPageOrder.normalizePath($0.name), $0) },
            uniquingKeysWith: { a, _ in a }
        )
        guard let container = read("META-INF/container.xml", lookup: lookup, data: data),
              let package = firstAttribute("full-path", ofTag: "rootfile", in: container),
              let opf = read(package, lookup: lookup, data: data) else { return 0 }

        var itemPath: [String: String] = [:]
        var itemType: [String: String] = [:]
        var spine: [String] = []
        Elements.scan(opf) { tag, attributes in
            if tag == "item", let id = attributes["id"], let href = attributes["href"] {
                itemPath[id] = resolve(href, from: package)
                itemType[id] = attributes["media-type"] ?? ""
            }
            if tag == "itemref", attributes["linear"] != "no", let idref = attributes["idref"] {
                spine.append(idref)
            }
        }

        var total = 0
        for id in spine {
            guard let path = itemPath[id] else { continue }
            let type = itemType[id] ?? ""
            let ext = (path as NSString).pathExtension.lowercased()
            guard type.contains("html") || ["xhtml", "html", "htm"].contains(ext) else { continue }
            guard let bytes = read(path, lookup: lookup, data: data),
                  let text = String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1)
            else { continue }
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
            let compressed = Int(data.readUInt32LE(at: p + 20))
            let uncompressed = Int(data.readUInt32LE(at: p + 24))
            let nameLen = Int(data.readUInt16LE(at: p + 28))
            let extraLen = Int(data.readUInt16LE(at: p + 30))
            let commentLen = Int(data.readUInt16LE(at: p + 32))
            let localOffset = Int(data.readUInt32LE(at: p + 42))
            guard p + 46 + nameLen <= data.count,
                  let nameData = data.slice(at: p + 46, length: nameLen) else { break }
            let name = String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1)
                ?? ""
            entries.append(ZipEntry(name: name, method: method, compressedSize: compressed,
                                    uncompressedSize: uncompressed, localHeaderOffset: localOffset))
            p += 46 + nameLen + extraLen + commentLen
        }
        return entries.isEmpty ? nil : entries
    }

    private static func read(_ path: String, lookup: [String: ZipEntry], data: Data) -> Data? {
        guard let entry = lookup[path], entry.uncompressedSize <= 32 * 1024 * 1024 else { return nil }
        let off = entry.localHeaderOffset
        guard off >= 0, off + 30 <= data.count, data.readUInt32LE(at: off) == 0x0403_4B50 else { return nil }
        let nameLen = Int(data.readUInt16LE(at: off + 26))
        let extraLen = Int(data.readUInt16LE(at: off + 28))
        let start = off + 30 + nameLen + extraLen
        guard start >= 0, entry.compressedSize >= 0, start + entry.compressedSize <= data.count,
              let payload = data.slice(at: start, length: entry.compressedSize) else { return nil }

        if entry.method == 0 {
            return payload.count == entry.uncompressedSize ? payload : nil
        }
        guard entry.method == 8 else { return nil }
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
        return Data(out.prefix(decoded))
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

    private static let blockRegex = try? NSRegularExpression(
        pattern: "<(script|style)\\b[^>]*>[\\s\\S]*?</\\1>",
        options: [.caseInsensitive]
    )
    private static let tagRegex = try? NSRegularExpression(pattern: "<[^>]+>", options: [])

    private static func stripMarkup(_ text: String) -> String {
        var result = text
        if let blockRegex {
            result = blockRegex.stringByReplacingMatches(
                in: result,
                range: NSRange(location: 0, length: (result as NSString).length),
                withTemplate: " "
            )
        }
        if let tagRegex {
            result = tagRegex.stringByReplacingMatches(
                in: result,
                range: NSRange(location: 0, length: (result as NSString).length),
                withTemplate: " "
            )
        }
        return result
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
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
             0x3400...0x4DBF,  // CJK 扩展 A
             0x4E00...0x9FFF,  // CJK 统一表意文字
             0xAC00...0xD7AF,  // 谚文
             0xF900...0xFAFF:  // CJK 兼容表意文字
            return true
        default:
            return false
        }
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
