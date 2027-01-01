import Foundation

/// RFC 4918 WebDAV `PROPFIND` 多状态 XML 解析器（基于系统 Foundation `XMLParser`，零第三方依赖）。
/// 自动忽略不同服务端的命名空间前缀（`D:` / `d:` / `lp1:` / 无前缀），并过滤当前目录自身避免无限套娃。
public enum WebDAVXMLParser {
    public static func parseEntries(
        from data: Data,
        baseURL: URL,
        requestedDirectoryPath: String
    ) throws -> [WebDAVEntry] {
        let delegate = ParserDelegate(baseURL: baseURL, requestedDirectoryPath: requestedDirectoryPath)
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldReportNamespacePrefixes = false
        parser.shouldResolveExternalEntities = false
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
    public static func relativePath(fromHref rawHref: String, baseURL: URL) -> String {
        let trimmed = rawHref.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/" }
        // 先剥离 fragment 与 query，避免把文件名里的 ? / # 当分隔符。
        let withoutFragment = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? trimmed
        let withoutQuery = withoutFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? withoutFragment

        let extractedPath: String
        if let parsed = URL(string: trimmed), parsed.scheme != nil {
            // 使用 percentEncodedPath：URL.path 已解码一次，再整体解码会导致 % 字面量被重复解码。
            extractedPath = URLComponents(url: parsed, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? parsed.path
        } else {
            extractedPath = withoutQuery
        }

        // 先做一次标准百分号解码；对部分服务端对多字节字符的二次编码（如 %25E6%25BC%25AB）
        // 做受限兼容解码，而文件名中的字面量 %（%2520 / %252F 等）保持不解码。
        let decodedPath = Self.decodeHrefPath(extractedPath)
        let basePath = baseURL.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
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

    private final class ParserDelegate: NSObject, XMLParserDelegate {
        let baseURL: URL
        let normalizedRequestedPath: String
        var entries: [WebDAVEntry] = []
        private var seenPaths = Set<String>()

        private var inResponse = false
        private var inPropStat = false
        private var inResourceType = false
        private var textStack: [String] = []
        private var davDepthStack: [Bool] = []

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
            // 无命名空间前缀的元素在部分平台上 namespaceURI 为 nil、部分为空串，二者都按无命名空间处理。
            let isDAV = namespaceURI == nil || namespaceURI == "DAV:" || namespaceURI?.isEmpty == true
            davDepthStack.append(isDAV)
            textStack.append("")
            guard isDAV else { return }
            let local = elementName.lowercased()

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
            guard davDepthStack.last != false, !textStack.isEmpty else { return }
            textStack[textStack.count - 1].append(string)
        }

        func parser(
            _ parser: XMLParser,
            didEndElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?
        ) {
            let isDAV = davDepthStack.popLast() ?? true
            let buffered = textStack.popLast() ?? ""
            guard isDAV else { return }
            let local = elementName.lowercased()
            let text = buffered.trimmingCharacters(in: .whitespacesAndNewlines)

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
                    // 仅采纳 HTTP 200 的属性块，忽略 404 Not Found 属性块；
                    // 部分极简服务端省略 <status>（RFC 4918 允许的兼容写法）时按成功处理。
                    let trimmedStatus = propStatStatus.trimmingCharacters(in: .whitespacesAndNewlines)
                    let isOK = trimmedStatus.isEmpty
                        || trimmedStatus.contains(" 200 ")
                        || trimmedStatus.hasSuffix(" 200")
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
        }

        private func commitResponse() {
            guard hasValidPropStat else { return }
            guard let rawHref = href else { return }
            let relPath = WebDAVXMLParser.relativePath(fromHref: rawHref, baseURL: baseURL)
            // 过滤当前被列举的目录自身，防止出现无限套娃子目录。
            if relPath == normalizedRequestedPath {
                return
            }
            guard seenPaths.insert(relPath).inserted else { return }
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
            entries.append(entry)
        }

    private func parseDate(_ raw: String) -> Date? {
        if let d = rfc1123Formatter.date(from: raw) { return d }
        if let d = isoFormatter.date(from: raw) { return d }
        if let d = isoPlainFormatter.date(from: raw) { return d }
        return nil
    }
}
}

private extension WebDAVXMLParser {
    /// 对 href 路径做百分号解码。先解一次；若结果仍全部由非 ASCII 字节的 `%XX` 转义组成，
    /// 则再解一次以兼容多字节字符被二次编码的服务端。
    static func decodeHrefPath(_ encoded: String) -> String {
        var current = encoded.removingPercentEncoding ?? encoded
        while let next = decodeNonASCIISequencesOnce(current), next != current {
            current = next
        }
        return current
    }

    /// 仅当字符串中所有 `%XX` 转义都解出 >= 0x80 的字节且整体是合法 UTF-8 时返回解码结果；
    /// 出现可打印 ASCII 转义（如 `%20`、`%2F`、`%25`）时返回 nil，避免把字面量 `%` 误当转义继续解码。
    static func decodeNonASCIISequencesOnce(_ value: String) -> String? {
        let bytes = Array(value.utf8)
        var output: [UInt8] = []
        output.reserveCapacity(bytes.count)
        var index = 0
        var sawPercent = false
        while index < bytes.count {
            if bytes[index] == 0x25 {
                guard index + 2 < bytes.count,
                      let high = hexValue(bytes[index + 1]),
                      let low = hexValue(bytes[index + 2]) else { return nil }
                let byte = high << 4 | low
                guard byte >= 0x80 else { return nil }
                sawPercent = true
                output.append(byte)
                index += 3
            } else {
                output.append(bytes[index])
                index += 1
            }
        }
        guard sawPercent, let decoded = String(bytes: output, encoding: .utf8), decoded != value else {
            return nil
        }
        return decoded
    }

    static func hexValue(_ ascii: UInt8) -> UInt8? {
        switch ascii {
        case 0x30...0x39: return ascii - 0x30
        case 0x41...0x46: return ascii - 0x41 + 10
        case 0x61...0x66: return ascii - 0x61 + 10
        default: return nil
        }
    }
}
