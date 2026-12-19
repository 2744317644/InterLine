import Foundation

/// 读取 container、OPF spine 和每章的 XHTML/SVG 引用，保留重复出现的页面。
struct EPUBPageOrder {
    var pages: [String] = []
    var cover: String?

    init(read: (String) -> Data?) {
        guard let container = read("META-INF/container.xml") else { return }
        var package: String?
        Elements.scan(container) { tag, attrs in
            if tag == "rootfile", package == nil { package = attrs["full-path"] }
        }
        guard let path = package, let opf = read(path) else { return }
        var items: [String: String] = [:]
        var spine: [String] = []
        var coverID: String?
        Elements.scan(opf) { tag, a in
            if tag == "item", let id = a["id"], let href = a["href"] {
                items[id] = Self.resolve(href, from: path)
                if a["properties"]?.split(separator: " ").contains("cover-image") == true { coverID = id }
            }
            if tag == "meta", a["name"] == "cover" { coverID = a["content"] }
            if tag == "itemref", a["linear"] != "no", let id = a["idref"] { spine.append(id) }
        }
        cover = coverID.flatMap { items[$0] }
        for id in spine {
            guard let chapter = items[id] else { continue }
            if ["jpg", "jpeg", "gif", "png", "webp"].contains((chapter as NSString).pathExtension.lowercased()) {
                pages.append(chapter)
                continue
            }
            guard let data = read(chapter) else { continue }
            var refs: [String] = []
            Elements.scan(data) { tag, a in
                guard tag == "img" || tag == "image", let ref = a["src"] ?? a["xlink:href"] ?? a["href"],
                      !ref.contains(":") else { return }
                refs.append(Self.resolve(ref, from: chapter))
            }
            pages += refs
        }
    }

    private static func resolve(_ ref: String, from path: String) -> String {
        let raw = String(ref.prefix { $0 != "#" && $0 != "?" })
        let decoded = raw.removingPercentEncoding ?? raw
        let base = URL(fileURLWithPath: "/" + path).deletingLastPathComponent()
        return String(URL(fileURLWithPath: decoded, relativeTo: base).standardizedFileURL.path.dropFirst())
    }

    private final class Elements: NSObject, XMLParserDelegate {
        var visit: ((String, [String: String]) -> Void)?
        static func scan(_ data: Data, visit: @escaping (String, [String: String]) -> Void) {
            let delegate = Elements()
            delegate.visit = visit
            let parser = XMLParser(data: data)
            parser.shouldResolveExternalEntities = false
            parser.delegate = delegate
            _ = parser.parse()
        }
        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes attributeDict: [String: String] = [:]) {
            visit?(String(name.split(separator: ":").last ?? ""), attributeDict)
        }
    }
}
