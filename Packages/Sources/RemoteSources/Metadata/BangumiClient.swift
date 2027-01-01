import Foundation
import UIKit
import InterLineCore

/// Bangumi 搜索结果摘要（对应 POST /v0/search/subjects、GET /v0/subjects/{id}/subjects 或直接按 ID 检索返回的条目）。
public struct BangumiSubjectSummary: Identifiable, Hashable, Sendable {
    public let id: Int
    public let name: String
    public let nameCN: String
    public let summary: String
    public let date: String
    public let platform: String
    public let score: Double?
    public let imageURL: URL?
    public let largeImageURL: URL?
    public let isSeries: Bool
    public let volumeCount: Int?
    public let relationLabel: String?

    public init(
        id: Int,
        name: String,
        nameCN: String,
        summary: String,
        date: String,
        platform: String,
        score: Double?,
        imageURL: URL?,
        largeImageURL: URL?,
        isSeries: Bool = false,
        volumeCount: Int? = nil,
        relationLabel: String? = nil
    ) {
        self.id = id
        self.name = name
        self.nameCN = nameCN
        self.summary = summary
        self.date = date
        self.platform = platform
        self.score = score
        self.imageURL = imageURL
        self.largeImageURL = largeImageURL
        self.isSeries = isSeries
        self.volumeCount = volumeCount
        self.relationLabel = relationLabel
    }

    public var displayTitle: String {
        let cn = nameCN.trimmingCharacters(in: .whitespacesAndNewlines)
        return cn.isEmpty ? name : cn
    }

    public var secondaryTitle: String? {
        let cn = nameCN.trimmingCharacters(in: .whitespacesAndNewlines)
        let orig = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cn.isEmpty, !orig.isEmpty, cn != orig else { return nil }
        return orig
    }

    /// 从中文名或原名中解析出的单行本卷号（如 `(2)`、`第2卷`、` 2`）。
    public var volumeNumber: Int? {
        BangumiQueryNormalizer.extractVolumeNumber(from: nameCN)
            ?? BangumiQueryNormalizer.extractVolumeNumber(from: name)
    }
}

/// Bangumi 条目完整元数据（由 GET /v0/subjects/{id} 解析）。
public struct BangumiSubjectDetail: Equatable, Sendable {
    public let id: Int
    public let title: String
    public let originalTitle: String
    public let author: String?
    public let publisher: String?
    public let publishDate: String?
    public let isbn: String?
    public let summary: String?
    public let platform: String?
    public let score: Double?
    public let coverURL: URL?
    public let isSeries: Bool
    public let volumeCount: Int?
    public let tags: [String]

    public init(
        id: Int,
        title: String,
        originalTitle: String,
        author: String?,
        publisher: String?,
        publishDate: String?,
        isbn: String?,
        summary: String?,
        platform: String?,
        score: Double?,
        coverURL: URL?,
        isSeries: Bool = false,
        volumeCount: Int? = nil,
        tags: [String] = []
    ) {
        self.id = id
        self.title = title
        self.originalTitle = originalTitle
        self.author = author
        self.publisher = publisher
        self.publishDate = publishDate
        self.isbn = isbn
        self.summary = summary
        self.platform = platform
        self.score = score
        self.coverURL = coverURL
        self.isSeries = isSeries
        self.volumeCount = volumeCount
        self.tags = tags
    }

    public var displayTitle: String {
        let cn = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return cn.isEmpty ? originalTitle : cn
    }

    /// 从条目中文名或原名中提取出的卷号字符串（如 `"2"`），系列主条目返回 nil。
    public var volumeIndexText: String? {
        guard !isSeries else { return nil }
        if let vol = BangumiQueryNormalizer.extractVolumeNumber(from: title)
            ?? BangumiQueryNormalizer.extractVolumeNumber(from: originalTitle) {
            return String(vol)
        }
        return nil
    }

    /// 合并后的标签文本（以逗号分隔，便于展示与写入 `Book.subjects`）。
    public var subjectsText: String? {
        guard !tags.isEmpty else { return nil }
        return tags.joined(separator: ", ")
    }

    public var asSummary: BangumiSubjectSummary {
        BangumiSubjectSummary(
            id: id,
            name: originalTitle,
            nameCN: title,
            summary: summary ?? "",
            date: publishDate ?? "",
            platform: platform ?? "",
            score: score,
            imageURL: coverURL,
            largeImageURL: coverURL,
            isSeries: isSeries,
            volumeCount: volumeCount,
            relationLabel: isSeries ? "系列" : nil
        )
    }
}

/// 由 GET /v0/subjects/{id}/subjects 解析出的关联单行本与所属系列信息。
public struct BangumiSubjectRelations: Equatable, Sendable {
    public let volumes: [BangumiSubjectSummary]
    public let parentSeriesID: Int?

    public init(
        volumes: [BangumiSubjectSummary],
        parentSeriesID: Int? = nil
    ) {
        self.volumes = volumes
        self.parentSeriesID = parentSeriesID
    }
}

/// 分页搜索结果：记录当前页条目、Bangumi 返回总数及下一页 offset。
public struct BangumiSearchPage: Equatable, Sendable {
    public let items: [BangumiSubjectSummary]
    public let total: Int
    public let nextOffset: Int
    public let hasMore: Bool

    public init(
        items: [BangumiSubjectSummary],
        total: Int,
        nextOffset: Int,
        hasMore: Bool
    ) {
        self.items = items
        self.total = total
        self.nextOffset = nextOffset
        self.hasMore = hasMore
    }
}

public enum BangumiError: LocalizedError {
    case emptyKeyword
    case invalidResponse
    case httpStatus(Int)
    case coverDownloadFailed

    public var errorDescription: String? {
        switch self {
        case .emptyKeyword:
            return "请输入书名、卷号或 Bangumi 链接。"
        case .invalidResponse:
            return "Bangumi 返回的数据格式异常，请稍后重试。"
        case .httpStatus(404):
            return "未在 Bangumi 找到对应条目，请检查链接或条目 ID。"
        case .httpStatus(429):
            return "请求过于频繁，请稍候片刻再试。"
        case .httpStatus(let code):
            return "Bangumi 服务响应异常（HTTP \(code)）。"
        case .coverDownloadFailed:
            return "封面图片下载失败，请稍后重试。"
        }
    }
}

/// 将本地电子书/漫画文件名清洗为更易命中 Bangumi 书籍条目的关键词，并提取卷号或条目 ID。
public enum BangumiQueryNormalizer {
    private static let maxPlausibleVolume = 500

    /// 识别用户直接粘贴的 Bangumi 链接或条目 ID（支持 bgm.tv / bangumi.tv / chii.in、#353000、subject/353000 及 5 位以上纯数字 ID）。
    public static func extractSubjectID(from input: String) -> Int? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let urlPattern = #"(?:https?://)?(?:www\.)?(?:bgm\.tv|bangumi\.tv|chii\.in)/subject/(\d+)(?:[/?#].*)?$"#
        if let id = firstCapturedInt(in: trimmed, pattern: urlPattern, options: [.caseInsensitive]), id > 0 {
            return id
        }

        let prefixedPattern = #"^(?:#|id[:：]\s*|subject/)(\d+)$"#
        if let id = firstCapturedInt(in: trimmed, pattern: prefixedPattern, options: [.caseInsensitive]), id > 0 {
            return id
        }

        // 仅将 5 位以上纯数字视为条目 ID，避免误伤《86》《1984》等纯数字书名。
        if trimmed.range(of: #"^\d{5,9}$"#, options: .regularExpression) != nil,
           let id = Int(trimmed), id > 0 {
            return id
        }

        return nil
    }

    /// 提取标题末尾携带的卷号（支持 第2卷 / 01卷 / 卷01 / 第二本 / Vol.2 / v02 / (2) / （２） / _02 / 空格+数字）。
    public static func extractVolumeNumber(from raw: String) -> Int? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        // 转为半角以便统一处理全角数字与括号（如 （２）、Ｖｏｌ．２）
        if let halfwidth = text.applyingTransform(.fullwidthToHalfwidth, reverse: false) {
            text = halfwidth
        }

        // 分离前导括号标签与主体文本，避免 [Kmoe][戰略情人][01] 或 [Kmoe][戰略情人]卷01 把有效信息全部剥空
        let (leadingBrackets, rawRemainder) = splitLeadingBrackets(from: text)
        var remainder = stripTrailingNonNumericBrackets(from: rawRemainder)
        remainder = remainder.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 若前导括号后已无文本（如 "[Kmoe][戰略情人][01]" 或 "[Kmoe][戰略情人][卷01]"），检查最后一个括号是否为卷号
        if remainder.isEmpty {
            if let lastBracket = leadingBrackets.last {
                return extractVolumeFromStandaloneToken(lastBracket)
            }
            return nil
        }

        // 若前导括号后直接紧跟纯数字（如 "[Kmoe][戰略情人]01"），直接解析为卷号（不会误伤无括号的 "1984"/"86"）
        if !leadingBrackets.isEmpty,
           let token = firstCapturedString(in: remainder, pattern: #"^0*([1-9]\d{0,2})$"#),
           let vol = parsePositiveVolume(token) {
            return vol
        }

        // 1) 显式中文卷/册/本/话/回/部/集（如 "第2卷"、"第02册"、"第二本"、"01卷"、"卷01"、"卷一"）
        if let token = firstCapturedString(
            in: remainder,
            pattern: #"第\s*([0-9一二两三四五六七八九十百]+)\s*[卷册本话回部集]\s*$"#
        ), let vol = parsePositiveVolume(token) {
            return vol
        }
        if let token = firstCapturedString(
            in: remainder,
            pattern: #"(?<![0-9.])0*([1-9]\d{0,2})\s*[卷册本话回部集]\s*$"#
        ), let vol = parsePositiveVolume(token) {
            return vol
        }
        if let token = firstCapturedString(
            in: remainder,
            pattern: #"(?<![0-9])[卷册本话回部集]\s*0*([1-9]\d{0,2})\s*$"#
        ), let vol = parsePositiveVolume(token) {
            return vol
        }
        if let token = firstCapturedString(
            in: remainder,
            pattern: #"(?:^|[\s\-–—·!！?？])[卷册本话回部集]\s*([一二两三四五六七八九十百]+)\s*$"#
        ), let vol = parsePositiveVolume(token) {
            return vol
        }

        // 2) 显式 Vol / Volume / v 标记（如 "Vol.2"、"v03"）
        if let token = firstCapturedString(
            in: remainder,
            pattern: #"(?:^|[\s\-–—·!！?？])(?:vol\.?|volume|v)\s*(\d{1,3})\s*$"#,
            options: [.caseInsensitive]
        ), let vol = parsePositiveVolume(token) {
            return vol
        }

        // 3) 括号包裹的末尾卷号（Bangumi 轻小说/漫画单行本最常见格式，如 "負けヒロインが多すぎる! (2)"）
        if let token = firstCapturedString(
            in: remainder,
            pattern: #"\S\s*[\(\[【〈《]\s*(\d{1,3})\s*[\)\]】〉》]\s*$"#
        ), let vol = parsePositiveVolume(token) {
            return vol
        }

        // 4) 空格或标点后的末尾数字（如 "败犬女主太多了！ 2"、"負けヒロインが多すぎる!2"，排除 "8.5" 与纯数字书名）
        if let token = firstCapturedString(
            in: remainder,
            pattern: #"^.+?(?:[\s\-–—·!！?？:~～]|[^\x00-\x7F])(?<![0-9.])(\d{1,3})\s*$"#
        ), let vol = parsePositiveVolume(token) {
            return vol
        }

        return nil
    }

    /// 为弹窗搜索框准备初始查询词：清理汉化组/格式标签，但保留识别出的卷号提示以便用户直观感知与修改。
    public static func initialSearchQuery(from raw: String) -> String {
        let base = normalizedQuery(from: raw)
        guard !base.isEmpty else { return "" }
        if let volume = extractVolumeNumber(from: raw) {
            return "\(base) \(volume)"
        }
        return base
    }

    /// 清洗为不含卷号与标签的基础系列书名，便于在 Bangumi 检索系列主条目。
    /// 兼容 `[Kmoe][戰略情人]卷01`、`[Vol.moe][青之箱]卷02` 等书名被包裹在括号内的常见漫画/轻小说命名。
    public static func normalizedQuery(from raw: String) -> String {
        let trimmedRaw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedRaw.isEmpty else { return "" }

        let (leadingBrackets, rawRemainder) = splitLeadingBrackets(from: trimmedRaw)

        // 去掉末尾括号标签，如 (EPUB)、【台版】、(2)
        var remainder = rawRemainder.replacingOccurrences(
            of: #"(\[[^\]]*\]|【[^】]*】|\([^)]*\)|（[^）]*）|\s)+$"#,
            with: "",
            options: .regularExpression
        )
        remainder = remainder.replacingOccurrences(of: "_", with: " ")
        remainder = stripTrailingVolumeMarker(
            from: remainder,
            allowEmptyResult: !leadingBrackets.isEmpty
        )
        remainder = remainder.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // 常规命名（如 "[轻之国度]败犬女主太多了！_01"）：前导括号之后仍有书名主体
        if !remainder.isEmpty {
            return remainder
        }

        // 括号书名命名（如 "[Kmoe][戰略情人]卷01"）：书名位于前导括号之中，过滤站点/汉化组/格式/卷号标签后提取真正书名
        if let bracketTitle = pickTitle(fromLeadingBrackets: leadingBrackets) {
            let cleaned = stripTrailingVolumeMarker(from: bracketTitle, allowEmptyResult: false)
                .replacingOccurrences(of: "_", with: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty {
                return cleaned
            }
        }

        return trimmedRaw
    }

    private static let knownReleaseTags: Set<String> = [
        "kmoe", "vol.moe", "mox.moe", "kox.moe", "komiic", "dmzj", "copymanga", "manhuagui",
        "epub", "mobi", "azw3", "cbz", "cbr", "pdf", "zip", "raw", "dl", "rip", "scan", "hq", "hd",
        "完结", "完", "全", "连载", "单行本", "台版", "港版", "日版", "生肉", "熟肉", "自扫", "扫图",
        "无修", "去码", "精校", "轻之国度", "輕之國度", "轻国", "lk", "天使动漫", "真白萌", "哔哩轻小说",
        "文库", "汉化", "漢化", "汉化组", "漢化組", "字幕组", "字幕組", "制作", "壓制", "压制",
        "搬运", "搬運", "转载", "轉載", "中文", "简体", "簡體", "繁体", "繁體", "简中", "繁中",
        "正版", "电子版", "電子版", "官方"
    ]

    private static func splitLeadingBrackets(from text: String) -> ([String], String) {
        var tokens: [String] = []
        var remainder = text
        let pattern = #"^\s*(?:\[([^\]]+)\]|【([^】]+)】|\(([^)]+)\)|（([^）]+)）)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return ([], text)
        }
        while true {
            let ns = remainder as NSString
            let range = NSRange(location: 0, length: ns.length)
            guard let match = regex.firstMatch(in: remainder, range: range) else { break }
            for group in 1..<match.numberOfRanges {
                let captureRange = match.range(at: group)
                if captureRange.location != NSNotFound {
                    let token = ns.substring(with: captureRange).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !token.isEmpty {
                        tokens.append(token)
                    }
                    break
                }
            }
            remainder = ns.substring(from: match.range.upperBound)
        }
        return (tokens, remainder)
    }

    private static func isNoiseBracketTag(_ rawToken: String) -> Bool {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return true }
        let lower = token.lowercased()
        if knownReleaseTags.contains(lower) { return true }
        let noiseSuffixes = [
            "汉化组", "漢化組", "汉化", "漢化", "字幕组", "字幕組",
            "制作组", "製作組", "扫图", "掃圖", "搬运", "搬運",
            ".moe", ".com", ".net", ".org", ".cc", ".tv"
        ]
        if noiseSuffixes.contains(where: { lower.hasSuffix($0) }) {
            return true
        }
        if extractVolumeFromStandaloneToken(token) != nil {
            return true
        }
        return false
    }

    private static func pickTitle(fromLeadingBrackets tokens: [String]) -> String? {
        guard !tokens.isEmpty else { return nil }
        var strippedKnownTag = false
        var candidates: [String] = []
        for token in tokens {
            if isNoiseBracketTag(token) {
                strippedKnownTag = true
            } else {
                candidates.append(token)
            }
        }
        guard !candidates.isEmpty else { return tokens.last }
        if candidates.count == 1 {
            return candidates[0]
        }
        // 已过滤掉站点/汉化组前缀（如 [Kmoe][青春之箱][三浦糀]卷01）时，紧随其后的首个标签通常是书名
        if strippedKnownTag {
            return candidates[0]
        }
        // 未命中已知标签表时（如 [未知ASCII组][戰略情人]卷01），优先含非 ASCII 字符的标签，否则取最后一个
        if let firstNonASCII = candidates.first(where: { $0.unicodeScalars.contains { !$0.isASCII } }) {
            return firstNonASCII
        }
        return candidates.last
    }

    private static func extractVolumeFromStandaloneToken(_ rawToken: String) -> Int? {
        var token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else { return nil }
        if let half = token.applyingTransform(.fullwidthToHalfwidth, reverse: false) {
            token = half
        }
        if let captured = firstCapturedString(in: token, pattern: #"^0*([1-9]\d{0,2})$"#) {
            return parsePositiveVolume(captured)
        }
        if let captured = firstCapturedString(in: token, pattern: #"^(?:第\s*)?([0-9一二两三四五六七八九十百]+)\s*[卷册本话回部集]$"#) {
            return parsePositiveVolume(captured)
        }
        if let captured = firstCapturedString(in: token, pattern: #"^[卷册本话回部集]\s*([0-9一二两三四五六七八九十百]+)$"#) {
            return parsePositiveVolume(captured)
        }
        if let captured = firstCapturedString(in: token, pattern: #"^(?:vol\.?|volume|v)\s*(\d{1,3})$"#, options: [.caseInsensitive]) {
            return parsePositiveVolume(captured)
        }
        return nil
    }

    private static func stripTrailingVolumeMarker(from raw: String, allowEmptyResult: Bool) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        if allowEmptyResult,
           text.range(of: #"^0*[1-9]\d{0,2}$"#, options: .regularExpression) != nil {
            return ""
        }

        // 去掉末尾卷号，如 "第01卷"、"01卷"、"卷01"、"卷一"、"第二本"、"Vol.2"、"v3"、" 01"、"书名2"
        let volumePatterns = [
            #"\s*第\s*[0-9一二两三四五六七八九十百]+[卷册本话回部集]\s*$"#,
            #"\s*(?<![0-9.])0*[1-9]\d{0,2}\s*[卷册本话回部集]\s*$"#,
            #"\s*[卷册本话回部集]\s*0*[1-9]\d{0,2}\s*$"#,
            #"(?:^|\s)[卷册本话回部集]\s*[一二两三四五六七八九十百]+\s*$"#,
            #"\s*(?i)(?:vol\.?|volume|v)\s*\d+\s*$"#,
            #"\s+\d{1,3}\s*$"#,
            #"(?<=[!！?？·\-–—])0*[1-9]\d{0,2}\s*$"#,
            #"(?<=[^\x00-\x7F])0*[1-9]\d{0,2}\s*$"#
        ]
        for pattern in volumePatterns {
            let stripped = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if allowEmptyResult || !stripped.isEmpty {
                text = stripped
            }
            if text.isEmpty {
                break
            }
        }
        return text
    }

    private static func stripTrailingNonNumericBrackets(from text: String) -> String {
        var result = text
        let pattern = #"\s*(?:\[(?!\s*\d{1,3}\s*\])[^\]]*\]|【(?!\s*\d{1,3}\s*】)[^】]*】|\((?!\s*\d{1,3}\s*\))[^)]*\))\s*$"#
        while true {
            let next = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            if next == result || next.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                break
            }
            result = next
        }
        return result
    }

    private static func parsePositiveVolume(_ token: String) -> Int? {
        let cleaned = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value = Int(cleaned) {
            return (1...maxPlausibleVolume).contains(value) ? value : nil
        }
        guard let value = parseChineseNumber(cleaned) else { return nil }
        return (1...maxPlausibleVolume).contains(value) ? value : nil
    }

    public static func parseChineseNumber(_ raw: String) -> Int? {
        let digits: [Character: Int] = [
            "零": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4,
            "五": 5, "六": 6, "七": 7, "八": 8, "九": 9
        ]
        var total = 0
        var current = 0
        var hasValidChar = false

        for ch in raw {
            if let value = digits[ch] {
                current = value
                hasValidChar = true
            } else if ch == "十" {
                total += (current == 0 ? 1 : current) * 10
                current = 0
                hasValidChar = true
            } else if ch == "百" {
                total += (current == 0 ? 1 : current) * 100
                current = 0
                hasValidChar = true
            } else {
                return nil
            }
        }
        guard hasValidChar else { return nil }
        return total + current
    }

    private static func firstCapturedInt(
        in text: String,
        pattern: String,
        options: NSRegularExpression.Options = []
    ) -> Int? {
        guard let raw = firstCapturedString(in: text, pattern: pattern, options: options) else { return nil }
        return Int(raw)
    }

    private static func firstCapturedString(
        in text: String,
        pattern: String,
        options: NSRegularExpression.Options = []
    ) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let nsText = text as NSString
        let range = NSRange(location: 0, length: nsText.length)
        guard let match = regex.firstMatch(in: text, options: [], range: range),
              match.numberOfRanges > 1 else { return nil }
        let capture = match.range(at: 1)
        guard capture.location != NSNotFound else { return nil }
        return nsText.substring(with: capture)
    }
}

/// Bangumi v0 API 的 infobox 解析器（兼容字符串值与对象数组值）。
public enum BangumiInfoboxParser {
    public struct Entry: Decodable {
        public let key: String
        public let value: Value

        public enum Value: Decodable {
            case string(String)
            case list([Pair])

            public struct Pair: Decodable {
                public let k: String?
                public let v: String

    public init(
        k: String? = nil,
        v: String
    ) {
        self.k = k
        self.v = v
    }
            }

            public init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let str = try? container.decode(String.self) {
                    self = .string(str)
                } else if let pairs = try? container.decode([Pair].self) {
                    self = .list(pairs)
                } else {
                    self = .string("")
                }
            }

            public var joinedText: String {
                switch self {
                case .string(let text):
                    return text.trimmingCharacters(in: .whitespacesAndNewlines)
                case .list(let pairs):
                    let parts = pairs
                        .map { $0.v.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                    return parts.joined(separator: " / ")
                }
            }
        }

    public init(
        key: String,
        value: Value
    ) {
        self.key = key
        self.value = value
    }
    }

    public static func firstValue(forKeys keys: [String], in entries: [Entry]) -> String? {
        for key in keys {
            if let match = entries.first(where: { $0.key == key }) {
                let value = match.value.joinedText
                if !value.isEmpty { return value }
            }
        }
        return nil
    }
}

/// CR-347：所有 Bangumi 请求共用的节流闸门——同一时刻只放行一个请求，且前后间隔不少于 `minInterval`。
actor BangumiRequestGate {
    private var busy = false
    private var lastFinished: Date = .distantPast
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func waitForTurn(minInterval: TimeInterval) async {
        if busy {
            await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }
        busy = true
        let elapsed = Date().timeIntervalSince(lastFinished)
        if elapsed < minInterval {
            let nanoseconds = UInt64((minInterval - elapsed) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
        }
    }

    func release() {
        busy = false
        lastFinished = Date()
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        }
    }
}

/// Bangumi 公开 v0 API 客户端（无需登录即可检索书籍条目、展开系列单行本与拉取简介/出版信息）。
/// CR-504：抽象为协议以便批量刮削控制器注入 mock，覆盖 429 退避、缓存不污染与取消不落库等场景。
public protocol BangumiClientProtocol: Sendable {
    func searchBooks(keyword: String, preferSeries: Bool, limit: Int) async throws -> [BangumiSubjectSummary]
    func fetchRelatedSubjects(subjectID: Int, inheritedPlatform: String) async throws -> BangumiSubjectRelations
    func fetchDetail(id: Int) async throws -> BangumiSubjectDetail
    func downloadCover(from url: URL) async throws -> Data
}

public actor BangumiClient: BangumiClientProtocol {
    public static let shared = BangumiClient()
    public static let baseURL = URL(string: "https://api.bgm.tv")!
    public static let userAgent = "2744317644/InterLine (https://github.com/2744317644/InterLine)"

    private let session: URLSession
    private let gate = BangumiRequestGate()
    /// CR-347：统一节流间隔 ≥600ms，429 最多重试 3 次。
    private let minRequestInterval: TimeInterval = 0.62
    private let maxRetries = 3

    public init(session: URLSession = .shared) {
        self.session = session
    }

    /// 所有网络请求的唯一出口：排队节流 + 429/Retry-After 退避重试。
    private func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            await gate.waitForTurn(minInterval: minRequestInterval)
            let result: (Data, URLResponse)
            do {
                result = try await session.data(for: request)
            } catch {
                await gate.release()
                throw error
            }
            await gate.release()

            if let http = result.1 as? HTTPURLResponse,
               http.statusCode == 429 || http.statusCode == 503,
               attempt < maxRetries {
                let delay = Self.retryDelay(response: http, attempt: attempt)
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                attempt += 1
                continue
            }
            return result
        }
    }

    /// 解析 Retry-After（秒数或 HTTP 日期），缺失时按 1s、2s、4s 指数退避，单次上限 30s。
    public static func retryDelay(response: HTTPURLResponse, attempt: Int) -> TimeInterval {
        if let raw = response.value(forHTTPHeaderField: "Retry-After")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !raw.isEmpty {
            if let seconds = Double(raw), seconds >= 0 {
                return min(seconds, 30)
            }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "GMT")
            formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let date = formatter.date(from: raw) {
                return min(max(date.timeIntervalSinceNow, 0), 30)
            }
        }
        return min(pow(2, Double(attempt)), 30)
    }

    /// 搜索书籍类条目（type = 1，涵盖轻小说、小说与漫画）。
    public func searchBooks(
        keyword: String,
        preferSeries: Bool = false,
        limit: Int = 25
    ) async throws -> [BangumiSubjectSummary] {
        try await searchBooksPage(keyword: keyword, preferSeries: preferSeries, offset: 0, limit: limit).items
    }

    /// 分页搜索书籍类条目（支持加载更多，突破单页 20/25 条限制）。
    /// - 若输入为 Bangumi 链接（如 `https://chii.in/subject/353000`）或条目 ID，则直接拉取该条目。
    /// - 若 `preferSeries` 为 `true`（文件夹/系列刮削），跳过单行本展开并将系列主条目排至首位。
    /// - 若 `offset == 0` 且输入携带卷号（如 `败犬女主太多了！ 2`、`第2卷`），自动以系列名搜索并展开系列关联的「单行本」，将对应卷号排至首位。
    public func searchBooksPage(
        keyword: String,
        preferSeries: Bool = false,
        offset: Int = 0,
        limit: Int = 25
    ) async throws -> BangumiSearchPage {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BangumiError.emptyKeyword }

        // 1) 直接支持粘贴 Bangumi 条目 URL 或条目 ID
        if let directID = BangumiQueryNormalizer.extractSubjectID(from: trimmed) {
            let detail = try await fetchDetail(id: directID)
            return BangumiSearchPage(items: [detail.asSummary], total: 1, nextOffset: 1, hasMore: false)
        }

        let preferredVolume = preferSeries ? nil : BangumiQueryNormalizer.extractVolumeNumber(from: trimmed)
        let baseKeyword = BangumiQueryNormalizer.normalizedQuery(from: trimmed)
        let effectiveQuery = baseKeyword.isEmpty ? trimmed : baseKeyword

        // 2) 翻页请求（offset > 0）直接向 Bangumi 请求下一页，避免重复展开系列
        if offset > 0 {
            let page = try await performSubjectSearch(keyword: effectiveQuery, offset: offset, limit: limit)
            let items = preferSeries ? Self.rankSeriesFirst(page.items) : page.items
            return BangumiSearchPage(items: items, total: page.total, nextOffset: page.nextOffset, hasMore: page.hasMore)
        }

        // 3) 首页主检索（优先用去掉卷号的系列书名命中主条目，避免 Meilisearch 漏掉单行本）
        let firstPage = try await performSubjectSearch(keyword: effectiveQuery, offset: 0, limit: limit)
        var primaryResults = firstPage.items

        if preferSeries {
            return BangumiSearchPage(
                items: Self.rankSeriesFirst(primaryResults),
                total: firstPage.total,
                nextOffset: firstPage.nextOffset,
                hasMore: firstPage.hasMore
            )
        }

        guard let targetVolume = preferredVolume else {
            return firstPage
        }

        // 4) 若带卷号，展开前几个候选系列条目的「单行本」列表（Bangumi 单行本常只挂在系列关联下）
        let seriesCandidates = Self.selectSeriesCandidates(from: primaryResults, maxCount: 3)
        var expandedVolumes: [BangumiSubjectSummary] = []

        if !seriesCandidates.isEmpty {
            // CR-347：系列展开也走 actor 节流通道，并且每组最多并发 2 个。
            var collected: [(Int, [BangumiSubjectSummary])] = []
            var start = 0
            while start < seriesCandidates.count {
                let end = min(start + 2, seriesCandidates.count)
                let slice = Array(seriesCandidates[start..<end])
                let pairs = await withTaskGroup(of: (Int, [BangumiSubjectSummary]).self) { group in
                    for (offset, candidate) in slice.enumerated() {
                        let index = start + offset
                        group.addTask {
                            let relations = (try? await self.fetchRelatedSubjects(
                                subjectID: candidate.id,
                                inheritedPlatform: candidate.platform
                            )) ?? BangumiSubjectRelations(volumes: [], parentSeriesID: nil)
                            return (index, relations.volumes)
                        }
                    }
                    var out: [(Int, [BangumiSubjectSummary])] = []
                    for await pair in group {
                        out.append(pair)
                    }
                    return out
                }
                collected.append(contentsOf: pairs)
                start = end
            }
            expandedVolumes = collected.sorted { $0.0 < $1.0 }.flatMap { $0.1 }
        }

        var merged = Self.mergeAndRankResults(
            searchResults: primaryResults,
            expandedVolumes: expandedVolumes,
            preferredVolume: targetVolume
        )

        // 5) 若未命中对应卷号且原词与清洗词不同（如无系列主条目的独立卷），再以原词兜底检索一次
        let hasExactMatch = merged.contains { $0.volumeNumber == targetVolume }
        if !hasExactMatch, effectiveQuery != trimmed {
            if let rawPage = try? await performSubjectSearch(keyword: trimmed, offset: 0, limit: limit),
               !rawPage.items.isEmpty {
                primaryResults = rawPage.items + primaryResults
                merged = Self.mergeAndRankResults(
                    searchResults: primaryResults,
                    expandedVolumes: expandedVolumes,
                    preferredVolume: targetVolume
                )
            }
        }

        return BangumiSearchPage(
            items: merged,
            total: max(firstPage.total, merged.count),
            nextOffset: firstPage.nextOffset,
            hasMore: firstPage.hasMore
        )
    }

    private func performSubjectSearch(keyword: String, offset: Int, limit: Int) async throws -> BangumiSearchPage {
        var components = URLComponents(url: Self.baseURL.appendingPathComponent("/v0/search/subjects"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), 25))),
            URLQueryItem(name: "offset", value: String(max(offset, 0)))
        ]
        guard let url = components?.url else { throw BangumiError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let payload = SearchRequestBody(keyword: keyword, filter: .init(type: [1]))
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await send(request)
        try validate(response: response)
        return try Self.decodeSearchPageResponse(data, offset: offset)
    }

    /// 获取某个条目的关联书籍条目：返回其下属「单行本」列表及所属「系列」主条目 ID。
    public func fetchRelatedSubjects(subjectID: Int, inheritedPlatform: String = "") async throws -> BangumiSubjectRelations {
        let url = Self.baseURL.appendingPathComponent("/v0/subjects/\(subjectID)/subjects")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await send(request)
        try validate(response: response)
        return try Self.decodeRelatedSubjectsResponse(data, inheritedPlatform: inheritedPlatform)
    }

    /// 获取与当前条目关联的全部单行本（若当前条目是单行本，则自动回溯所属系列拉取同系列其他卷）。
    public func fetchAvailableVolumes(for subjectID: Int, inheritedPlatform: String = "") async -> [BangumiSubjectSummary] {
        guard let direct = try? await fetchRelatedSubjects(subjectID: subjectID, inheritedPlatform: inheritedPlatform) else {
            return []
        }
        if !direct.volumes.isEmpty {
            return direct.volumes
        }
        if let parentID = direct.parentSeriesID, parentID != subjectID,
           let parentRelations = try? await fetchRelatedSubjects(subjectID: parentID, inheritedPlatform: inheritedPlatform) {
            return parentRelations.volumes.filter { $0.id != subjectID }
        }
        return []
    }

    /// 直接拉取已知系列主条目的全部单行本；若指定了目标卷号，自动把匹配该卷的单行本置顶。
    public func fetchSeriesVolumes(
        seriesID: Int,
        inheritedPlatform: String = "",
        preferredVolume: Int? = nil
    ) async throws -> [BangumiSubjectSummary] {
        let relations = try await fetchRelatedSubjects(subjectID: seriesID, inheritedPlatform: inheritedPlatform)
        var volumes = relations.volumes
        if volumes.isEmpty, let parentID = relations.parentSeriesID, parentID != seriesID {
            let parentRelations = try await fetchRelatedSubjects(subjectID: parentID, inheritedPlatform: inheritedPlatform)
            volumes = parentRelations.volumes
        }
        guard let preferredVolume, !volumes.isEmpty else { return volumes }
        let matched = volumes.filter { $0.volumeNumber == preferredVolume }
        let rest = volumes.filter { $0.volumeNumber != preferredVolume }
        if !matched.isEmpty {
            return matched + rest
        }
        // 第 1 卷若未在标题中标注 "(1)"，复用卷号映射表置顶第 1 卷
        if preferredVolume == 1,
           let first = BangumiVolumeMatcher.resolveVolumeMap(from: volumes)[1] {
            return [first] + volumes.filter { $0.id != first.id }
        }
        return volumes
    }

    /// 获取单个条目的完整详情（含完整简介与 infobox 出版元数据）。
    public func fetchDetail(id: Int) async throws -> BangumiSubjectDetail {
        let url = Self.baseURL.appendingPathComponent("/v0/subjects/\(id)")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await send(request)
        try validate(response: response)
        return try Self.decodeDetailResponse(data)
    }

    /// 下载并编码条目封面为应用标准 JPEG 数据。
    public func downloadCover(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await send(request)
        try validate(response: response)
        // CR-347：封面缩放与 JPEG 编码在后台用 ImageIO 完成，不再阻塞主线程。
        guard let encoded = await Task.detached(priority: .utility, operation: {
            BookMetadataChanges.encodeCover(data: data, maxPixelSize: 900)
        }).value else {
            throw BangumiError.coverDownloadFailed
        }
        return encoded
    }

    private func validate(response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else {
            throw BangumiError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw BangumiError.httpStatus(http.statusCode)
        }
    }

    // MARK: - 独立解码与排序方法（便于单元测试）

    public static func decodeSearchResponse(_ data: Data) throws -> [BangumiSubjectSummary] {
        try decodeSearchPageResponse(data, offset: 0).items
    }

    public static func decodeSearchPageResponse(_ data: Data, offset: Int) throws -> BangumiSearchPage {
        let decoded = try JSONDecoder().decode(SearchResponseDTO.self, from: data)
        let items = decoded.data.map { dto in
            let isSeries = dto.series ?? false
            let volumeCount = (dto.volumes ?? 0) > 0 ? dto.volumes : nil
            return BangumiSubjectSummary(
                id: dto.id,
                name: dto.name ?? "",
                nameCN: dto.nameCN ?? "",
                summary: (dto.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                date: dto.date ?? "",
                platform: dto.platform ?? "",
                score: dto.rating?.score,
                imageURL: dto.images?.preferredSmallURL,
                largeImageURL: dto.images?.preferredLargeURL,
                isSeries: isSeries,
                volumeCount: volumeCount,
                relationLabel: isSeries ? "系列" : nil
            )
        }
        let nextOffset = max(offset, 0) + items.count
        let reportedTotal = decoded.total ?? nextOffset
        let hasMore = !items.isEmpty && nextOffset < reportedTotal
        return BangumiSearchPage(
            items: items,
            total: max(reportedTotal, nextOffset),
            nextOffset: nextOffset,
            hasMore: hasMore
        )
    }

    public static func decodeRelatedSubjectsResponse(
        _ data: Data,
        inheritedPlatform: String = ""
    ) throws -> BangumiSubjectRelations {
        let items = try JSONDecoder().decode([SubjectRelationDTO].self, from: data)
        let parentSeriesID = items.first { $0.type == 1 && $0.relation == "系列" }?.id

        let volumes = items
            .filter { $0.type == 1 && $0.relation == "单行本" }
            .map { dto in
                BangumiSubjectSummary(
                    id: dto.id,
                    name: dto.name ?? "",
                    nameCN: dto.nameCN ?? "",
                    summary: "",
                    date: "",
                    platform: inheritedPlatform,
                    score: nil,
                    imageURL: dto.images?.preferredSmallURL,
                    largeImageURL: dto.images?.preferredLargeURL,
                    isSeries: false,
                    volumeCount: nil,
                    relationLabel: "单行本"
                )
            }
            .sorted { lhs, rhs in
                switch (lhs.volumeNumber, rhs.volumeNumber) {
                case let (l?, r?) where l != r:
                    return l < r
                case (_?, nil):
                    return true
                case (nil, _?):
                    return false
                default:
                    return lhs.id < rhs.id
                }
            }

        return BangumiSubjectRelations(volumes: volumes, parentSeriesID: parentSeriesID)
    }

    /// 系列刮削优先排序：将 `series == true`（或带册数的系列主条目）排在单行本之前，同时保持各自原有相关度顺序。
    public static func rankSeriesFirst(_ results: [BangumiSubjectSummary]) -> [BangumiSubjectSummary] {
        let seriesItems = results.filter { $0.isSeries || ($0.volumeCount ?? 0) > 0 }
        let otherItems = results.filter { !($0.isSeries || ($0.volumeCount ?? 0) > 0) }
        return seriesItems + otherItems
    }

    public static func selectSeriesCandidates(
        from results: [BangumiSubjectSummary],
        maxCount: Int
    ) -> [BangumiSubjectSummary] {
        let flagged = results.filter { $0.isSeries || ($0.volumeCount ?? 0) > 0 }
        if !flagged.isEmpty {
            return Array(flagged.prefix(maxCount))
        }
        return Array(results.prefix(min(2, maxCount)))
    }

    public static func mergeAndRankResults(
        searchResults: [BangumiSubjectSummary],
        expandedVolumes: [BangumiSubjectSummary],
        preferredVolume: Int?
    ) -> [BangumiSubjectSummary] {
        var byID: [Int: BangumiSubjectSummary] = [:]
        var orderedIDs: [Int] = []

        func insert(_ item: BangumiSubjectSummary, preferRichExisting: Bool) {
            if let existing = byID[item.id] {
                if preferRichExisting {
                    // 保留搜索结果中的评分、日期、简介，同时补齐单行本标签与平台信息
                    let merged = BangumiSubjectSummary(
                        id: existing.id,
                        name: existing.name.isEmpty ? item.name : existing.name,
                        nameCN: existing.nameCN.isEmpty ? item.nameCN : existing.nameCN,
                        summary: existing.summary.isEmpty ? item.summary : existing.summary,
                        date: existing.date.isEmpty ? item.date : existing.date,
                        platform: existing.platform.isEmpty ? item.platform : existing.platform,
                        score: existing.score ?? item.score,
                        imageURL: existing.imageURL ?? item.imageURL,
                        largeImageURL: existing.largeImageURL ?? item.largeImageURL,
                        isSeries: existing.isSeries,
                        volumeCount: existing.volumeCount ?? item.volumeCount,
                        relationLabel: item.relationLabel ?? existing.relationLabel
                    )
                    byID[item.id] = merged
                }
            } else {
                byID[item.id] = item
                orderedIDs.append(item.id)
            }
        }

        for item in searchResults {
            insert(item, preferRichExisting: true)
        }
        for volume in expandedVolumes {
            insert(volume, preferRichExisting: true)
        }

        let allItems = orderedIDs.compactMap { byID[$0] }
        guard let targetVolume = preferredVolume else {
            return allItems
        }

        let expandedIDSet = Set(expandedVolumes.map(\.id))
        let exactMatches = allItems.filter { !$0.isSeries && $0.volumeNumber == targetVolume }
        let exactIDSet = Set(exactMatches.map(\.id))

        let otherVolumes = expandedVolumes
            .compactMap { byID[$0.id] }
            .filter { !exactIDSet.contains($0.id) }
        var seen = exactIDSet
        var uniqueOtherVolumes: [BangumiSubjectSummary] = []
        for item in otherVolumes where seen.insert(item.id).inserted {
            uniqueOtherVolumes.append(item)
        }

        let remaining = allItems.filter { !seen.contains($0.id) && !expandedIDSet.contains($0.id) }
        return exactMatches + uniqueOtherVolumes + remaining
    }

    public static func decodeDetailResponse(_ data: Data) throws -> BangumiSubjectDetail {
        let dto = try JSONDecoder().decode(SubjectDTO.self, from: data)
        let entries = dto.infobox ?? []
        let author = BangumiInfoboxParser.firstValue(forKeys: ["作者", "原作", "作画", "文"], in: entries)
        let publisher = BangumiInfoboxParser.firstValue(forKeys: ["出版社", "文库", "连载杂志"], in: entries)
        let publishDate = Self.nonEmpty(dto.date)
            ?? BangumiInfoboxParser.firstValue(forKeys: ["发售日", "开始", "出版日期"], in: entries)
        let isbn = BangumiInfoboxParser.firstValue(forKeys: ["ISBN", "ISBN-13", "ISBN-10"], in: entries)
        let summary = Self.nonEmpty(dto.summary)
        let platform = Self.nonEmpty(dto.platform)
        let isSeries = dto.series ?? false
        let volumeCount = (dto.volumes ?? 0) > 0 ? dto.volumes : nil
        let tags = Self.extractTopTags(metaTags: dto.metaTags, userTags: dto.tags, platform: platform, limit: 6)

        return BangumiSubjectDetail(
            id: dto.id,
            title: (dto.nameCN ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            originalTitle: (dto.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
            author: author,
            publisher: publisher,
            publishDate: publishDate,
            isbn: isbn,
            summary: summary,
            platform: platform,
            score: dto.rating?.score,
            coverURL: dto.images?.preferredLargeURL,
            isSeries: isSeries,
            volumeCount: volumeCount,
            tags: tags
        )
    }

    private static func extractTopTags(
        metaTags: [String]?,
        userTags: [TagDTO]?,
        platform: String?,
        limit: Int
    ) -> [String] {
        var seen: Set<String> = []
        var result: [String] = []

        func appendTag(_ raw: String?) {
            guard result.count < limit,
                  let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty,
                  trimmed.count <= 16 else { return }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                result.append(trimmed)
            }
        }

        appendTag(platform)
        for tag in metaTags ?? [] {
            appendTag(tag)
        }
        let sortedUserTags = (userTags ?? []).sorted { ($0.count ?? 0) > ($1.count ?? 0) }
        for tag in sortedUserTags {
            appendTag(tag.name)
        }
        return result
    }

    private static func nonEmpty(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    // MARK: - DTO

    private struct SearchRequestBody: Encodable {
        let keyword: String
        let filter: Filter

        struct Filter: Encodable {
            let type: [Int]
        }
    }

    private struct SearchResponseDTO: Decodable {
        let total: Int?
        let data: [SubjectDTO]
    }

    private struct SubjectRelationDTO: Decodable {
        let id: Int
        let type: Int
        let name: String?
        let nameCN: String?
        let images: ImagesDTO?
        let relation: String?

        enum CodingKeys: String, CodingKey {
            case id, type, name, images, relation
            case nameCN = "name_cn"
        }
    }

    private struct SubjectDTO: Decodable {
        let id: Int
        let name: String?
        let nameCN: String?
        let summary: String?
        let date: String?
        let platform: String?
        let series: Bool?
        let volumes: Int?
        let rating: RatingDTO?
        let images: ImagesDTO?
        let infobox: [BangumiInfoboxParser.Entry]?
        let metaTags: [String]?
        let tags: [TagDTO]?

        enum CodingKeys: String, CodingKey {
            case id, name, summary, date, platform, series, volumes, rating, images, infobox, tags
            case nameCN = "name_cn"
            case metaTags = "meta_tags"
        }
    }

    private struct TagDTO: Decodable {
        let name: String
        let count: Int?
    }

    private struct RatingDTO: Decodable {
        let score: Double?
    }

    private struct ImagesDTO: Decodable {
        let large: String?
        let common: String?
        let medium: String?
        let small: String?

        var preferredSmallURL: URL? {
            [medium, common, small, large].compactMap { Self.validURL($0) }.first
        }

        var preferredLargeURL: URL? {
            [large, common, medium].compactMap { Self.validURL($0) }.first
        }

        private static func validURL(_ raw: String?) -> URL? {
            guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
            let https = raw.hasPrefix("http://") ? "https://" + raw.dropFirst("http://".count) : raw
            return URL(string: https)
        }
    }
}
