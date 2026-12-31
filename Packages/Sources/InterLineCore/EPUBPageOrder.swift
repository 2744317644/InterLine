import Foundation

/// 读取 container、OPF spine 和每章的 XHTML/SVG 引用，保留重复出现的页面。
public struct EPUBPageOrder {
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
        for id in spine {
            guard let chapter = items[id] else { continue }
            if ["jpg", "jpeg", "gif", "png", "webp"].contains((chapter as NSString).pathExtension.lowercased()) {
                pages.append(chapter)
                continue
            }
            guard let data = read(chapter) else { continue }
            var refs: [String] = []
            let parsed = Elements.scan(data) { tag, a in
                guard tag == "img" || tag == "image",
                      let ref = a["src"] ?? a["xlink:href"] ?? a["href"],
                      !ref.contains(":") else { return }
                refs.append(Self.resolve(ref, from: chapter))
            }
            // HTML5 未闭合标签或 &nbsp; 等未声明实体会导致严格 XMLParser 中途报错，回退正则扫描以防静默丢页。
            if !parsed {
                let fallback = Self.scanImageRefsFallback(in: data, chapterPath: chapter)
                if fallback.count > refs.count {
                    refs = fallback
                }
            }
            pages += refs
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

    private static let tagRegex = try? NSRegularExpression(
        pattern: #"<(?:[a-zA-Z0-9_-]+:)?(?:img|image)\b([^>]*)/?>"#,
        options: [.caseInsensitive, .dotMatchesLineSeparators]
    )
    private static let attrRegex = try? NSRegularExpression(
        pattern: #"\b(?:src|xlink:href|href)\s*=\s*(?:"([^"]+)"|'([^']+)')"#,
        options: [.caseInsensitive]
    )

    private static func scanImageRefsFallback(in data: Data, chapterPath: String) -> [String] {
        guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1),
              let tagRegex, let attrRegex else { return [] }
        let nsText = text as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var refs: [String] = []
        for tagMatch in tagRegex.matches(in: text, range: fullRange) {
            guard tagMatch.numberOfRanges >= 2 else { continue }
            let attrsRange = tagMatch.range(at: 1)
            guard attrsRange.location != NSNotFound else { continue }
            if let attrMatch = attrRegex.firstMatch(in: text, range: attrsRange) {
                let valueRange = attrMatch.range(at: 1).location != NSNotFound
                    ? attrMatch.range(at: 1)
                    : attrMatch.range(at: 2)
                guard valueRange.location != NSNotFound else { continue }
                let ref = nsText.substring(with: valueRange).trimmingCharacters(in: .whitespacesAndNewlines)
                guard !ref.isEmpty, !ref.contains(":") else { continue }
                refs.append(resolve(ref, from: chapterPath))
            }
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
