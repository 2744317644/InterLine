import Foundation

/// 位置表中的单个位置点（Sendable 轻量值），供目录/进度索引在后台线程预处理。
public struct ReadingPositionPoint: Sendable, Equatable {
    public let resourcePath: String
    public let fragments: [String]
    public let position: Int?
    public let totalProgression: Double?

    public init(resourcePath: String, fragments: [String], position: Int?, totalProgression: Double?) {
        self.resourcePath = resourcePath
        self.fragments = fragments
        self.position = position
        self.totalProgression = totalProgression
    }
}

/// 目录条目索引输入。
public struct ReadingTOCReference: Sendable, Equatable {
    public let key: String
    public let title: String
    public let href: String

    public init(key: String, title: String, href: String) {
        self.key = key
        self.title = title
        self.href = href
    }
}

public struct ReadingChapterStart: Sendable, Equatable {
    public let key: String
    public let title: String
    public let start: Double

    public init(key: String, title: String, start: Double) {
        self.key = key
        self.title = title
        self.start = start
    }
}

/// 目录/位置表索引：
/// - 统一规范化资源路径（percent-decode、`./`/`\`/重复斜杠）与锚点（percent-decode），
///   解决 `locator.fragments` 未解码而 TOC 锚点已解码导致的匹配失败；
/// - 子目录锚点在位置表无对应 fragment 时按同资源内目录顺序就近估算位置，避免所有子条目挤在同一页；
/// - 所有查询用二分查找/预建索引，避免大书每次拖动预览 O(n) 扫描。
public enum ReadingPositionIndex {
    /// 规范化资源路径：去 query/fragment、percent-decode、合并斜杠、去掉 `.` 与首尾 `/`、按顺序处理 `..`。
    public static func resourcePath(_ href: String) -> String {
        let base = href.components(separatedBy: CharacterSet(charactersIn: "?#")).first ?? ""
        let decoded = base.removingPercentEncoding ?? base
        return normalize(decoded)
    }

    /// 规范化锚点：percent-decode（同一锚点在不同来源的编码可能不同）。
    public static func normalizedFragment(_ fragment: String) -> String {
        fragment.removingPercentEncoding ?? fragment
    }

    /// 提取并解码 `#anchor`。
    public static func fragment(of href: String) -> String? {
        guard let index = href.firstIndex(of: "#") else { return nil }
        let raw = String(href[href.index(after: index)...])
        return normalizedFragment(raw)
    }

    private static func normalize(_ path: String) -> String {
        var components: [String] = []
        for part in path.replacingOccurrences(of: "\\", with: "/").split(separator: "/", omittingEmptySubsequences: true) {
            let piece = String(part)
            if piece == "." { continue }
            if piece == ".." {
                if !components.isEmpty, components.last != ".." {
                    components.removeLast()
                }
                continue
            }
            components.append(piece)
        }
        return components.joined(separator: "/")
    }

    /// 预建「资源路径 → 位置下标列表」。
    public static func positionsByResource(_ points: [ReadingPositionPoint]) -> [String: [Int]] {
        var result: [String: [Int]] = [:]
        for (index, point) in points.enumerated() {
            result[point.resourcePath, default: []].append(index)
        }
        return result
    }

    /// 目录条目在位置表中的下标。
    /// - 有锚点：优先在该资源的第一个位置命中相同锚点；
    /// - 有锚点但位置表无 fragment（Readium 未上报锚点）：按该条目在同资源目录项中的顺序在资源跨度内插值。
    /// - 无锚点：该资源首个位置。
    public static func pointIndex(
        forHref href: String,
        points: [ReadingPositionPoint],
        byResource: [String: [Int]]? = nil,
        resourceTOC: [String: [String]]? = nil
    ) -> Int? {
        guard !points.isEmpty else { return nil }
        let index = byResource ?? positionsByResource(points)
        let resource = resourcePath(href)
        guard let indices = index[resource], let first = indices.first else { return nil }
        guard let anchor = fragment(of: href) else { return first }
        for i in indices {
            if points[i].fragments.contains(anchor) { return i }
        }
        // 位置表里该资源所有位置都没有可匹配的 fragment（或锚点只存在于目录）：
        // 用目录顺序在同资源跨度内就近估算，避免该资源下所有子条目落到同一页。
        guard let toc = resourceTOC, let siblings = toc[resource] else { return first }
        let normalizedAnchor = anchor
        let entriesWithAnchor = siblings.filter { fragment(of: $0) == normalizedAnchor }
        let ordinal: Int
        if let exact = entriesWithAnchor.firstIndex(of: href) ?? siblings.firstIndex(of: href) {
            ordinal = exact
        } else {
            ordinal = 0
        }
        let total = siblings.count
        if total <= 1 || indices.count == 1 { return first }
        let fraction = Double(ordinal) / Double(total - 1)
        let positionIndex = min(indices.count - 1, max(0, Int((fraction * Double(indices.count - 1)).rounded())))
        return indices[positionIndex]
    }

    public static func startingPositions(
        points: [ReadingPositionPoint],
        toc: [ReadingTOCReference]
    ) -> [String: Int] {
        let index = positionsByResource(points)
        var resourceTOC: [String: [String]] = [:]
        for entry in toc {
            resourceTOC[resourcePath(entry.href), default: []].append(entry.href)
        }
        var result: [String: Int] = [:]
        for entry in toc {
            guard let i = pointIndex(forHref: entry.href, points: points, byResource: index, resourceTOC: resourceTOC) else { continue }
            result[entry.key] = points[i].position ?? (i + 1)
        }
        return result
    }

    public static func chapterIndex(
        points: [ReadingPositionPoint],
        toc: [ReadingTOCReference]
    ) -> [ReadingChapterStart] {
        let index = positionsByResource(points)
        var resourceTOC: [String: [String]] = [:]
        for entry in toc {
            resourceTOC[resourcePath(entry.href), default: []].append(entry.href)
        }
        var result: [ReadingChapterStart] = []
        for entry in toc {
            let title = entry.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            guard let i = pointIndex(forHref: entry.href, points: points, byResource: index, resourceTOC: resourceTOC),
                  let total = points[i].totalProgression else { continue }
            result.append(ReadingChapterStart(key: entry.key, title: title, start: total))
        }
        return result.sorted { $0.start < $1.start }
    }

    /// 在非降序进度数组里找最后一个 ≤ value 的下标（nil / 负数视为无效跳过）。
    public static func lastIndex(atOrBefore value: Double, in sortedProgressions: [Double]) -> Int? {
        var low = 0
        var high = sortedProgressions.count - 1
        var answer: Int?
        while low <= high {
            let mid = (low + high) / 2
            let total = sortedProgressions[mid]
            if total >= 0, total <= value {
                answer = mid
                low = mid + 1
            } else {
                high = mid - 1
            }
        }
        return answer
    }

    /// 在按 start 升序的章节起点数组中找最后一个 ≤ value 的下标。
    public static func lastChapterIndex(atOrBefore value: Double, in starts: [Double]) -> Int? {
        lastIndex(atOrBefore: value, in: starts)
    }
}
