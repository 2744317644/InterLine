import Foundation
import InterLineCore
import CurlEngine
import ComicFeature
import EpubFeature

/// RFC 4918 WebDAV `PROPFIND` 多状态 XML 解析器（基于系统 Foundation `XMLParser`，零第三方依赖）。
/// 自动忽略不同服务端的命名空间前缀（`D:` / `d:` / `lp1:` / 无前缀），并过滤当前目录自身避免无限套娃。
enum WebDAVXMLParser {
    static func parseEntries(
        from data: Data,
        baseURL: URL,
        requestedDirectoryPath: String
    ) throws -> [WebDAVEntry] {
        let delegate = ParserDelegate(baseURL: baseURL, requestedDirectoryPath: requestedDirectoryPath)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.delegate = delegate
        guard parser.parse() else {
            throw WebDAVError.invalidXML
        }
        return delegate.entries.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory {
                return lhs.isDirectory && !rhs.isDirectory
            }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    /// 把服务端返回的 `href`（可能带完整域名、基础路径前缀、尾随 `/` 或多重百分号编码）转为相对 `baseURL` 的规范化路径。
    static func relativePath(fromHref rawHref: String, baseURL: URL) -> String {
        let trimmed = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/" }

        let extractedPath: String
        if let parsed = URL(string: trimmed), parsed.scheme != nil {
            extractedPath = parsed.path
        } else {
            let noQuery = trimmed.split(separator: "?", maxSplits: 1).first.map(String.init) ?? trimmed
            extractedPath = noQuery
        }

        let decodedPath = fullyDecodePercent(extractedPath)
        let basePath = fullyDecodePercent(baseURL.path).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let cleanFull = WebDAVServer.normalizePath(decodedPath, defaultPath: "/")

        guard !basePath.isEmpty else { return cleanFull }
        let prefix = "/" + basePath
        if cleanFull == prefix {
            return "/"
        }
        if cleanFull.hasPrefix(prefix + "/") {
            let suffix = String(cleanFull.dropFirst(prefix.count))
            return WebDAVServer.normalizePath(suffix, defaultPath: "/")
        }
        return cleanFull
    }

    private static func fullyDecodePercent(_ raw: String) -> String {
        var current = raw
        // 部分服务端（如部分旧版 NAS / 反向代理）会对中文路径做两次编码，最多解码 2 次避免死循环。
        for _ in 0..<2 {
            guard let decoded = current.removingPercentEncoding, decoded != current else { break }
            current = decoded
        }
        return current
    }

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        let baseURL: URL
        let normalizedRequestedPath: String
        var entries: [WebDAVEntry] = []

        private var inResponse = false
        private var inPropStat = false
        private var inResourceType = false
        private var currentElement = ""
        private var textBuffer = ""

        private var href: String?
        private var displayName: String?
        private var contentLength: Int64 = 0
        private var lastModified: Date?
        private var etag: String?
        private var isCollection = false
        private var propStatStatus = ""
        private var hasValidPropStat = false

        // 当前 propstat 暂存字段（同一个 response 可能有多个 propstat，200 OK 的才采用）
        private var psDisplayName: String?
        private var psContentLength: Int64?
        private var psLastModified: Date?
        private var psEtag: String?
        private var psIsCollection = false

        private let rfc1123Formatter: DateFormatter = {
            let f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = TimeZone(secondsFromGMT: 0)
            f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            return f
        }()

        private let isoFormatter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f
        }()

        private let isoPlainFormatter: ISO8601DateFormatter = {
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime]
            return f
        }()

        init(baseURL: URL, requestedDirectoryPath: String) {
            self.baseURL = baseURL
            self.normalizedRequestedPath = WebDAVServer.normalizePath(requestedDirectoryPath, defaultPath: "/")
        }

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            let local = elementName.lowercased()
            currentElement = local
            textBuffer = ""

            switch local {
            case "response":
                inResponse = true
                href = nil
                displayName = nil
                contentLength = 0
                lastModified = nil
                etag = nil
                isCollection = false
                hasValidPropStat = false
            case "propstat":
                inPropStat = true
                propStatStatus = ""
                psDisplayName = nil
                psContentLength = nil
                psLastModified = nil
                psEtag = nil
                psIsCollection = false
            case "resourcetype":
                inResourceType = true
            case "collection":
                if inResourceType {
                    psIsCollection = true
                }
            default:
                break
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            textBuffer.append(string)
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let local = elementName.lowercased()
            let text = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)

            if inResponse {
                switch local {
                case "href":
                    if !inPropStat && !text.isEmpty {
                        href = text
                    }
                case "status":
                    if inPropStat {
                        propStatStatus = text
                    }
                case "displayname":
                    if inPropStat && !text.isEmpty {
                        psDisplayName = text
                    }
                case "getcontentlength":
                    if inPropStat, let size = Int64(text) {
                        psContentLength = size
                    }
                case "getlastmodified":
                    if inPropStat, !text.isEmpty {
                        psLastModified = parseDate(text)
                    }
                case "getetag":
                    if inPropStat, !text.isEmpty {
                        psEtag = text.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                    }
                case "resourcetype":
                    inResourceType = false
                case "propstat":
                    // 仅采纳 HTTP 200 的属性块，忽略 404 Not Found 属性块。
                    let isOK = propStatStatus.isEmpty || propStatStatus.contains(" 200 ") || propStatStatus.hasSuffix(" 200")
                    if isOK {
                        hasValidPropStat = true
                        if let name = psDisplayName { displayName = name }
                        if let size = psContentLength { contentLength = size }
                        if let date = psLastModified { lastModified = date }
                        if let tag = psEtag { etag = tag }
                        if psIsCollection { isCollection = true }
                    }
                    inPropStat = false
                case "response":
                    commitResponse()
                    inResponse = false
                default:
                    break
                }
            }
            textBuffer = ""
            currentElement = ""
        }

        private func commitResponse() {
            guard let rawHref = href else { return }
            let relPath = WebDAVXMLParser.relativePath(fromHref: rawHref, baseURL: baseURL)
            // 过滤当前被列举的目录自身，防止出现无限套娃子目录。
            if relPath == normalizedRequestedPath {
                return
            }
            // 部分服务端用 href 尾随 "/" 标识目录但未返回 <collection/>。
            let inferredDir = isCollection || rawHref.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("/")
            let fallbackName = (relPath as NSString).lastPathComponent
            let resolvedName: String
            if let dn = displayName?.trimmingCharacters(in: .whitespacesAndNewlines),
               !dn.isEmpty,
               !dn.contains("/") {
                resolvedName = dn
            } else {
                resolvedName = fallbackName
            }
            guard !resolvedName.isEmpty, resolvedName != "/" else { return }
            let entry = WebDAVEntry(
                path: relPath,
                name: resolvedName,
                isDirectory: inferredDir,
                size: inferredDir ? 0 : max(0, contentLength),
                modifiedAt: lastModified,
                etag: etag
            )
            if hasValidPropStat || !entries.contains(where: { $0.path == entry.path }) {
                entries.append(entry)
            }
        }

        private func parseDate(_ raw: String) -> Date? {
            if let d = rfc1123Formatter.date(from: raw) { return d }
            if let d = isoFormatter.date(from: raw) { return d }
            if let d = isoPlainFormatter.date(from: raw) { return d }
            return nil
        }
    }
}
