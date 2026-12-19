import Foundation
import ReadiumShared

enum ReaderContentsIndex {
    /// 同一 XHTML 可以包含多个章节，优先匹配锚点与标题，避免整页同时高亮。
    static func currentEntry(in entries: [TOCEntry], locator: Locator?) -> TOCEntry? {
        guard let locator else { return nil }
        let candidates = entries.filter { resource($0.link.url().string) == resource(locator.href.string) }
        let fragments = Set(locator.locations.fragments + (fragment(locator.href.string).map { [$0] } ?? []))
        if let exact = candidates.last(where: {
            fragment($0.link.url().string).map { fragments.contains($0) } ?? false
        }) { return exact }
        if let title = locator.title, let exact = candidates.last(where: { $0.title == title }) { return exact }
        return candidates.first
    }

    private static func resource(_ href: String) -> String {
        let value = href.components(separatedBy: "#").first ?? ""
        return value.removingPercentEncoding ?? value
    }

    private static func fragment(_ href: String) -> String? {
        guard let index = href.firstIndex(of: "#") else { return nil }
        let value = String(href[href.index(after: index)...])
        return value.removingPercentEncoding ?? value
    }
}
