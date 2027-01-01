import Foundation
import ReadiumShared

public enum ReaderContentsIndex {
    /// 同一 XHTML 可以包含多个章节，优先匹配锚点与标题，避免整页同时高亮。
    /// CR-410：`positions`（条目 ID → 起始 position）用于同一 XHTML 多锚点条目在
    /// fragment 与 title 都未命中时的回退——取「不超过当前位置的最后一个起始点」，
    /// 避免无论读到后半哪一节都高亮并滚回第一节。
    public static func currentEntry(
        in entries: [TOCEntry],
        locator: Locator?,
        positions: [UUID: Int] = [:]
    ) -> TOCEntry? {
        guard let locator else { return nil }
        let candidates = entries.filter { resource($0.link.url().string) == resource(locator.href.string) }
        let fragments = Set(locator.locations.fragments + (fragment(locator.href.string).map { [$0] } ?? []))
        if let exact = candidates.last(where: {
            fragment($0.link.url().string).map { fragments.contains($0) } ?? false
        }) { return exact }
        if let title = locator.title, let exact = candidates.last(where: { $0.title == title }) { return exact }
        if let current = locator.locations.position {
            let positioned = candidates.compactMap { entry in
                positions[entry.id].map { (entry: entry, start: $0) }
            }
            if !positioned.isEmpty {
                if let passed = positioned.filter({ $0.start <= current }).max(by: { $0.start < $1.start }) {
                    return passed.entry
                }
                return positioned.min(by: { $0.start < $1.start })?.entry
            }
        }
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

    /// 拥有子级目录的条目 ID（按 depth 判断，entries 为先序平铺）。
    public static func parentIDs(in entries: [TOCEntry]) -> Set<UUID> {
        var ids: Set<UUID> = []
        for (index, entry) in entries.enumerated()
        where index + 1 < entries.count && entries[index + 1].depth > entry.depth {
            ids.insert(entry.id)
        }
        return ids
    }

    /// 折叠父级后隐藏其子层级；未折叠条目照常显示。
    public static func displayEntries(_ entries: [TOCEntry], collapsed: Set<UUID>) -> [TOCEntry] {
        var result: [TOCEntry] = []
        var skipUntilDepth: Int?
        for entry in entries {
            if let limit = skipUntilDepth {
                if entry.depth > limit { continue }
                skipUntilDepth = nil
            }
            result.append(entry)
            if collapsed.contains(entry.id) {
                skipUntilDepth = entry.depth
            }
        }
        return result
    }

    /// 某条目的全部上级 ID，用于定位当前章节前展开折叠。
    public static func ancestors(of id: UUID, in entries: [TOCEntry]) -> [UUID] {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return [] }
        var result: [UUID] = []
        var depth = entries[index].depth
        var cursor = index - 1
        while cursor >= 0, depth > 0 {
            if entries[cursor].depth < depth {
                result.append(entries[cursor].id)
                depth = entries[cursor].depth
            }
            cursor -= 1
        }
        return result
    }
}
