import Foundation
import UIKit

/// Bangumi 搜索结果摘要（对应 POST /v0/search/subjects 返回的条目）。
struct BangumiSubjectSummary: Identifiable, Hashable, Sendable {
    let id: Int
    let name: String
    let nameCN: String
    let summary: String
    let date: String
    let platform: String
    let score: Double?
    let imageURL: URL?
    let largeImageURL: URL?

    var displayTitle: String {
        let cn = nameCN.trimmingCharacters(in: .whitespacesAndNewlines)
        return cn.isEmpty ? name : cn
    }

    var secondaryTitle: String? {
        let cn = nameCN.trimmingCharacters(in: .whitespacesAndNewlines)
        let orig = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cn.isEmpty, !orig.isEmpty, cn != orig else { return nil }
        return orig
    }
}

/// Bangumi 条目完整元数据（由 GET /v0/subjects/{id} 解析）。
struct BangumiSubjectDetail: Equatable, Sendable {
    let id: Int
    let title: String
    let originalTitle: String
    let author: String?
    let publisher: String?
    let publishDate: String?
    let isbn: String?
    let summary: String?
    let platform: String?
    let score: Double?
    let coverURL: URL?

    var displayTitle: String {
        let cn = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return cn.isEmpty ? originalTitle : cn
    }
}

enum BangumiError: LocalizedError {
    case emptyKeyword
    case invalidResponse
    case httpStatus(Int)
    case coverDownloadFailed

    var errorDescription: String? {
        switch self {
        case .emptyKeyword:
            return "请输入书名或关键词。"
        case .invalidResponse:
            return "Bangumi 返回的数据格式异常，请稍后重试。"
        case .httpStatus(429):
            return "请求过于频繁，请稍候片刻再试。"
        case .httpStatus(let code):
            return "Bangumi 服务响应异常（HTTP \(code)）。"
        case .coverDownloadFailed:
            return "封面图片下载失败，请稍后重试。"
        }
    }
}

/// 将本地电子书/漫画文件名清洗为更易命中 Bangumi 书籍条目的关键词。
enum BangumiQueryNormalizer {
    static func normalizedQuery(from raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }

        // 去掉常见括号标签，如 [轻之国度]、【台版】、(EPUB)
        let bracketPatterns = [
            #"^(\[[^\]]*\]|【[^】]*】|\([^)]*\)|（[^）]*）|\s)+"#,
            #"(\[[^\]]*\]|【[^】]*】|\([^)]*\)|（[^）]*）|\s)+$"#
        ]
        for pattern in bracketPatterns {
            text = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }

        // 把下划线替换为分隔空格，避免 "安可短篇集_01" 连成整体
        text = text.replacingOccurrences(of: "_", with: " ")

        // 去掉末尾卷号，如 "第01卷"、"Vol.2"、"v3"、" 01"
        let volumePatterns = [
            #"\s*第\s*[0-9一二三四五六七八九十百]+[卷册话回部]\s*$"#,
            #"\s*(?i)(vol\.?|volume|v)\s*\d+\s*$"#,
            #"\s+\d{1,3}\s*$"#
        ]
        for pattern in volumePatterns {
            let stripped = text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !stripped.isEmpty {
                text = stripped
            }
        }

        // 合并连续空格
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? raw.trimmingCharacters(in: .whitespacesAndNewlines) : text
    }
}

/// Bangumi v0 API 的 infobox 解析器（兼容字符串值与对象数组值）。
enum BangumiInfoboxParser {
    struct Entry: Decodable {
        let key: String
        let value: Value

        enum Value: Decodable {
            case string(String)
            case list([Pair])

            struct Pair: Decodable {
                let k: String?
                let v: String
            }

            init(from decoder: Decoder) throws {
                let container = try decoder.singleValueContainer()
                if let str = try? container.decode(String.self) {
                    self = .string(str)
                } else if let pairs = try? container.decode([Pair].self) {
                    self = .list(pairs)
                } else {
                    self = .string("")
                }
            }

            var joinedText: String {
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
    }

    static func firstValue(forKeys keys: [String], in entries: [Entry]) -> String? {
        for key in keys {
            if let match = entries.first(where: { $0.key == key }) {
                let value = match.value.joinedText
                if !value.isEmpty { return value }
            }
        }
        return nil
    }
}

/// Bangumi 公开 v0 API 客户端（无需登录即可检索书籍条目与拉取简介/出版信息）。
actor BangumiClient {
    static let shared = BangumiClient()
    static let baseURL = URL(string: "https://api.bgm.tv")!
    static let userAgent = "2744317644/InterLine (https://github.com/2744317644/InterLine)"

    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    /// 搜索书籍类条目（type = 1，涵盖轻小说、小说与漫画）。
    func searchBooks(keyword: String, limit: Int = 15) async throws -> [BangumiSubjectSummary] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw BangumiError.emptyKeyword }

        var components = URLComponents(url: Self.baseURL.appendingPathComponent("/v0/search/subjects"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "limit", value: String(min(max(limit, 1), 25))),
            URLQueryItem(name: "offset", value: "0")
        ]
        guard let url = components?.url else { throw BangumiError.invalidResponse }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let payload = SearchRequestBody(keyword: trimmed, filter: .init(type: [1]))
        request.httpBody = try JSONEncoder().encode(payload)

        let (data, response) = try await session.data(for: request)
        try validate(response: response)
        return try Self.decodeSearchResponse(data)
    }

    /// 获取单个条目的完整详情（含完整简介与 infobox 出版元数据）。
    func fetchDetail(id: Int) async throws -> BangumiSubjectDetail {
        let url = Self.baseURL.appendingPathComponent("/v0/subjects/\(id)")
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let (data, response) = try await session.data(for: request)
        try validate(response: response)
        return try Self.decodeDetailResponse(data)
    }

    /// 下载并编码条目封面为应用标准 JPEG 数据。
    func downloadCover(from url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: request)
        try validate(response: response)
        guard let image = UIImage(data: data),
              let encoded = await MainActor.run(body: { BookMetadataChanges.encodeCover(image) }) else {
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

    // MARK: - 独立解码方法（便于单元测试）

    static func decodeSearchResponse(_ data: Data) throws -> [BangumiSubjectSummary] {
        let decoded = try JSONDecoder().decode(SearchResponseDTO.self, from: data)
        return decoded.data.map { dto in
            BangumiSubjectSummary(
                id: dto.id,
                name: dto.name ?? "",
                nameCN: dto.nameCN ?? "",
                summary: (dto.summary ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                date: dto.date ?? "",
                platform: dto.platform ?? "",
                score: dto.rating?.score,
                imageURL: dto.images?.preferredSmallURL,
                largeImageURL: dto.images?.preferredLargeURL
            )
        }
    }

    static func decodeDetailResponse(_ data: Data) throws -> BangumiSubjectDetail {
        let dto = try JSONDecoder().decode(SubjectDTO.self, from: data)
        let entries = dto.infobox ?? []
        let author = BangumiInfoboxParser.firstValue(forKeys: ["作者", "原作", "作画", "文"], in: entries)
        let publisher = BangumiInfoboxParser.firstValue(forKeys: ["出版社", "文库", "连载杂志"], in: entries)
        let publishDate = Self.nonEmpty(dto.date)
            ?? BangumiInfoboxParser.firstValue(forKeys: ["发售日", "开始", "出版日期"], in: entries)
        let isbn = BangumiInfoboxParser.firstValue(forKeys: ["ISBN", "ISBN-13", "ISBN-10"], in: entries)
        let summary = Self.nonEmpty(dto.summary)
        let platform = Self.nonEmpty(dto.platform)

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
            coverURL: dto.images?.preferredLargeURL
        )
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
        let data: [SubjectDTO]
    }

    private struct SubjectDTO: Decodable {
        let id: Int
        let name: String?
        let nameCN: String?
        let summary: String?
        let date: String?
        let platform: String?
        let rating: RatingDTO?
        let images: ImagesDTO?
        let infobox: [BangumiInfoboxParser.Entry]?

        enum CodingKeys: String, CodingKey {
            case id, name, summary, date, platform, rating, images, infobox
            case nameCN = "name_cn"
        }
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
