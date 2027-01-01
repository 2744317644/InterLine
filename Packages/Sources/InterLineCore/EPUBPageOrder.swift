import Foundation

/// 读取 container、OPF spine 和每章的 XHTML/SVG 引用，保留重复出现的页面。
public struct EPUBPageOrder {
    /// 页面与引用数量上限：防止恶意 EPUB 用海量 spine/itemref/img 把内存与后续缓存撑爆。
    private static let maxSpineItems = 2000
    private static let maxRefsPerChapter = 1000
    private static let maxResolvedPages = 20_000

    public var pages: [String] = []
    public var cover: String?

    public init(read: (String) -> Data?) {
        guard let container = read("META-INF/container.xml") else { return }
        var package: String?
        _ = Elements.scan(container) { tag, attrs in
            if tag == "rootfile", package == nil { package = attrs["full-path"] }
        }
        guard let path = package, let opf = read(path) else { return }
        var items: [String: String] = [:]
        var spine: [String] = []
        var coverImageID: String?
        var metaCoverID: String?
        _ = Elements.scan(opf) { tag, a in
            if tag == "item", let id = a["id"], let href = a["href"] {
                items[id] = Self.resolve(href, from: path)
                if a["properties"]?.split(separator: " ").contains("cover-image") == true { coverImageID = id }
            }
            if tag == "meta", a["name"] == "cover", metaCoverID == nil { metaCoverID = a["content"] }
            if tag == "itemref", a["linear"] != "no", let id = a["idref"] { spine.append(id) }
        }
        cover = (coverImageID ?? metaCoverID).flatMap { items[$0] }
        for id in spine.prefix(Self.maxSpineItems) {
            if Task.isCancelled || pages.count >= Self.maxResolvedPages { break }
            guard let chapter = items[id] else { continue }
            if ["jpg", "jpeg", "gif", "png", "webp"].contains((chapter as NSString).pathExtension.lowercased()) {
                pages.append(chapter)
                if pages.count >= Self.maxResolvedPages { break }
                continue
            }
            guard let data = read(chapter) else { continue }
            var refs: [String] = []
            let parsed = Elements.scan(data) { tag, a in
                guard refs.count < Self.maxRefsPerChapter else { return }
                guard tag == "img" || tag == "image",
                      let ref = a["src"] ?? a["xlink:href"] ?? a["href"],
                      !ref.contains(":") else { return }
                refs.append(Self.resolve(ref, from: chapter))
            }
            // HTML5 未闭合标签或 &nbsp; 等未声明实体会导致严格 XMLParser 中途报错；
            // 始终用带引号状态的扫描器补齐，按文档顺序合并去重，避免中途失败只剩前半部分引用。
            let scanned = Self.scanImageRefs(in: data, chapterPath: chapter, limit: Self.maxRefsPerChapter)
            var merged = refs
            var seen = Set(refs)
            for ref in scanned where merged.count < Self.maxRefsPerChapter && seen.insert(ref).inserted {
                merged.append(ref)
            }
            _ = parsed
            let remaining = Self.maxResolvedPages - pages.count
            pages += merged.prefix(max(0, remaining))
        }
    }

    public static func normalizePath(_ raw: String) -> String {
        let unified = raw.replacingOccurrences(of: "\\", with: "/")
        var trimmed = unified
        while trimmed.hasPrefix("./") { trimmed.removeFirst(2) }
        while trimmed.hasPrefix("/") { trimmed.removeFirst() }
        return trimmed.precomposedStringWithCanonicalMapping
    }

    private static func resolve(_ ref: String, from path: String) -> String {
        let raw = String(ref.prefix { $0 != "#" && $0 != "?" })
        let decoded = raw.removingPercentEncoding ?? raw
        let base = URL(fileURLWithPath: "/" + normalizePath(path)).deletingLastPathComponent()
        let resolved = String(URL(fileURLWithPath: decoded, relativeTo: base).standardizedFileURL.path.dropFirst())
        return normalizePath(resolved)
    }

    /// 带引号状态机的轻量标签扫描器：属性值里的 `>` 不会截断标签，
    /// 属性优先级与 XMLParser 主路径一致（src ?? xlink:href ?? href）。
    private static func scanImageRefs(in data: Data, chapterPath: String, limit: Int) -> [String] {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return [] }
        let chars = Array(text)
        let count = chars.count
        func isSpace(_ c: Character) -> Bool { c == " " || c == "\t" || c == "\n" || c == "\r" || c == "\u{0C}" }
        func isNameChar(_ c: Character) -> Bool {
            c.isLetter || c.isNumber || c == ":" || c == "_" || c == "-" || c == "."
        }
        var refs: [String] = []
        refs.reserveCapacity(min(limit, 64))
        var i = 0
        while i < count, refs.count < limit {
            guard chars[i] == "<" else { i += 1; continue }
            if i + 3 < count, chars[i + 1] == "!", chars[i + 2] == "-", chars[i + 3] == "-" {
                i += 4
                while i + 2 < count, !(chars[i] == "-" && chars[i + 1] == "-" && chars[i + 2] == ">") { i += 1 }
                i = min(i + 3, count)
                continue
            }
            if i + 8 < count, String(chars[i ..< min(count, i + 9)]) == "<![CDATA[" {
                i += 9
                while i + 2 < count, !(chars[i] == "]" && chars[i + 1] == "]" && chars[i + 2] == ">") { i += 1 }
                i = min(i + 3, count)
                continue
            }
            var j = i + 1
            guard j < count else { break }
            if chars[j] == "/" || chars[j] == "!" || chars[j] == "?" {
                while j < count, chars[j] != ">" { j += 1 }
                i = j + 1
                continue
            }
            var name = ""
            while j < count, isNameChar(chars[j]) { name.append(chars[j]); j += 1 }
            let localName = name.split(separator: ":").last.map(String.init)?.lowercased() ?? ""
            var attrs: [String: String] = [:]
            while j < count {
                while j < count, isSpace(chars[j]) { j += 1 }
                if j >= count { break }
                if chars[j] == ">" { j += 1; break }
                if chars[j] == "/" { j += 1; continue }
                var attrName = ""
                while j < count {
                    let c = chars[j]
                    if c == "=" || c == ">" || c == "/" || isSpace(c) { break }
                    attrName.append(c); j += 1
                }
                while j < count, isSpace(chars[j]) { j += 1 }
                var value = ""
                if j < count, chars[j] == "=" {
                    j += 1
                    while j < count, isSpace(chars[j]) { j += 1 }
                    if j < count {
                        let quote = chars[j]
                        if quote == "\"" || quote == "'" {
                            j += 1
                            let start = j
                            while j < count, chars[j] != quote { j += 1 }
                            value = String(chars[start ..< j])
                            if j < count { j += 1 }
                        } else {
                            let start = j
                            while j < count, !isSpace(chars[j]), chars[j] != ">" { j += 1 }
                            value = String(chars[start ..< j])
                        }
                    }
                }
                if !attrName.isEmpty { attrs[attrName.lowercased()] = value }
                if j < count, chars[j] == ">" { j += 1; break }
            }
            i = j
            guard localName == "img" || localName == "image" else { continue }
            let rawRef = (attrs["src"] ?? attrs["xlink:href"] ?? attrs["href"])?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !rawRef.isEmpty, !rawRef.contains(":") else { continue }
            refs.append(resolve(rawRef, from: chapterPath))
        }
        return refs
    }

    private final class Elements: NSObject, XMLParserDelegate {
        var visit: ((String, [String: String]) -> Void)?
        static func scan(_ data: Data, visit: @escaping (String, [String: String]) -> Void) -> Bool {
            let delegate = Elements()
            delegate.visit = visit
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = delegate
            return parser.parse()
        }
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes attributeDict: [String: String] = [:]) {
            visit?(String(name.split(separator: ":").last ?? "").lowercased(), attributeDict)
        }
    }
}
