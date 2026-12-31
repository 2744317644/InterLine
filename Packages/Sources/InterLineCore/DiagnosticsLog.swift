import CoreTransferable
import Foundation
import UIKit
import UniformTypeIdentifiers

/// 诊断日志分类：用于结构化记录翻页、卷页引擎、画布底色、版面空页与生命周期事件。
public enum DiagnosticCategory: String, CaseIterable, Sendable {
    case turn = "TURN"
    case curl = "CURL"
    case canvas = "CANVAS"
    case layout = "LAYOUT"
    case comic = "COMIC"
    case lifecycle = "LIFE"
}

/// 单条诊断日志分析检出的异常记录（供开发者快速从用户导出的日志定位根因）。
public struct DiagnosticFinding: Equatable, Sendable {
    public let code: String
    public let count: Int
    public let sample: String

    public init(
        code: String,
        count: Int,
        sample: String
    ) {
        self.code = code
        self.count = count
        self.sample = sample
    }
}

/// 离线日志检测器：扫描原始日志行，自动汇总翻页丢动画、画布底色错配、章尾空页与卷页看门狗等异常。
public enum DiagnosticLogAnalyzer {
    public struct Summary: Equatable, Sendable {
        public let totalLines: Int
        public let turnCount: Int
        public let findings: [DiagnosticFinding]

        public var formattedReport: String {
            var lines: [String] = []
            lines.append("# Diagnostic Auto-Analysis")
            lines.append("# TotalLogLines: \(totalLines), RecordedTurns: \(turnCount)")
            if findings.isEmpty {
                lines.append("# Anomalies: NONE")
            } else {
                lines.append("# Anomalies (\(findings.count) types):")
                for finding in findings {
                    lines.append("#   [\(finding.code)] x\(finding.count)  sample: \(finding.sample)")
                }
            }
            return lines.joined(separator: "\n")
        }

    public init(
        totalLines: Int,
        turnCount: Int,
        findings: [DiagnosticFinding]
    ) {
        self.totalLines = totalLines
        self.turnCount = turnCount
        self.findings = findings
    }
    }

    public static func analyze(_ rawLog: String) -> Summary {
        let rawLines = rawLog.split(whereSeparator: \.isNewline).map(String.init)
        var turnCount = 0

        var buckets: [String: (count: Int, sample: String)] = [:]
        func record(_ code: String, line: String) {
            if var existing = buckets[code] {
                existing.count += 1
                buckets[code] = existing
            } else {
                buckets[code] = (1, line)
            }
        }

        for line in rawLines {
            if line.hasPrefix("#") { continue }
            if line.contains("[TURN]") || line.contains("turn:") || line.contains("comicTurn:") {
                turnCount += 1
            }
            // 1. 连续翻页动画缺失 / 降级无动画直跳
            if line.contains("curl no-snapshot direct")
                || line.contains("curlBurst:")
                || line.contains("burst:")
                || (line.contains("animated=false") && !line.contains("style=none") && !line.contains("expectedNoAnim=true"))
                || line.contains("comicTurn: fallback-no-anim")
            {
                record("ANIMATION_DROPPED", line: line)
            }
            // 2. 画布底色与可见页不匹配
            if line.contains("canvasMismatch=true")
                || line.contains("ANOMALY:canvas")
            {
                record("CANVAS_MISMATCH", line: line)
            }
            // 3. 空白帧/章尾空页
            if line.contains("blank image rejected")
                || line.contains("trailingGuard: trimmed=")
                || line.contains("ANOMALY:blank")
            {
                record("BLANK_PAGE_OR_FRAME", line: line)
            }
            // 4. 卷页引擎拒绝/看门狗/自愈失败
            if line.contains("animateTurn: refused")
                || line.contains("animateTurn: watchdog fired")
                || line.contains("refresh: heal gave up")
                || line.contains("shader compile FAILED")
            {
                record("CURL_ENGINE_STALL", line: line)
            }
            // 5. 卷页动画掉帧（单次动画丢帧 ≥ 3 或最大帧间隔 ≥ 30ms）
            if line.contains("curlStats:") {
                let dropped = Self.extractInt(after: "dropped=", in: line) ?? 0
                let maxMs = Self.extractInt(after: "maxMs=", in: line) ?? 0
                if dropped >= 3 || maxMs >= 30 {
                    record("FRAME_DROPPED", line: line)
                }
            }
        }

        let orderedCodes = [
            "ANIMATION_DROPPED",
            "FRAME_DROPPED",
            "CANVAS_MISMATCH",
            "BLANK_PAGE_OR_FRAME",
            "CURL_ENGINE_STALL"
        ]
        let findings = orderedCodes.compactMap { code -> DiagnosticFinding? in
            guard let item = buckets[code] else { return nil }
            return DiagnosticFinding(code: code, count: item.count, sample: item.sample)
        }
        return Summary(totalLines: rawLines.count, turnCount: turnCount, findings: findings)
    }

    private static func extractInt(after prefix: String, in line: String) -> Int? {
        guard let range = line.range(of: prefix) else { return nil }
        let suffix = line[range.upperBound...]
        let digits = suffix.prefix { $0.isNumber }
        return Int(digits)
    }
}

/// 统一轻量诊断日志中心：
/// - 始终保留最近 1500 条内存环形缓冲，用户无需提前开开关，遇到问题即可直接导出完整现场日志；
/// - 开启「详细诊断日志」后同步持久化落盘（2MB 自动轮转），便于长会话追踪；
/// - 导出文件顶部自动附带环境快照与 `DiagnosticLogAnalyzer` 异常检测摘要，用户只需一键分享日志即可。
public enum DiagnosticsLog {
    private static let enabledKey = "reading.curl.log.enabled"
    private static let maxRingLines = 1500
    private static let maxFileBytes = 2_000_000
    private static let lock = NSLock()
    private static var ringBuffer: [String] = []

    /// 是否同步持久落盘（兼容旧版 `CurlLog.isEnabled` 开关）。
    public static var isFileLoggingEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    public static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("interline-diag.log")
    }

    public static var legacyFileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("curl-diag.log")
    }

    public static func log(_ category: DiagnosticCategory, _ message: String) {
        let line = "[\(timestamp())] [\(category.rawValue)] \(message)"
        lock.lock()
        ringBuffer.append(line)
        if ringBuffer.count > maxRingLines {
            ringBuffer.removeFirst(ringBuffer.count - maxRingLines)
        }
        let persist = UserDefaults.standard.bool(forKey: enabledKey)
        lock.unlock()

        if persist {
            appendToDisk(line + "\n")
        }
    }

    public static func clear() {
        lock.lock()
        ringBuffer.removeAll(keepingCapacity: false)
        lock.unlock()
        let fm = FileManager.default
        try? fm.removeItem(at: fileURL)
        try? fm.removeItem(at: fileURL.deletingLastPathComponent().appendingPathComponent("interline-diag.1.log"))
        try? fm.removeItem(at: legacyFileURL)
        try? fm.removeItem(at: legacyFileURL.deletingLastPathComponent().appendingPathComponent("curl-diag.1.log"))
    }

    /// 导出可分享的完整诊断报告文件（临时目录下带时间戳文件名，含环境摘要 + 自动异常分析 + 原始事件流）。
    public static func exportReportURL(extraContext: [String: String] = [:]) -> URL {
        let body = buildReportText(extraContext: extraContext)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("interline-diag-export", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = exportStampFormatter.string(from: Date())
        let url = dir.appendingPathComponent("InterLine-diag-\(stamp).log")
        try? Data(body.utf8).write(to: url, options: .atomic)
        return url
    }

    public static func buildReportText(extraContext: [String: String] = [:]) -> String {
        let events = collectRecentEvents()
        let rawEventsText = events.joined(separator: "\n")
        let summary = DiagnosticLogAnalyzer.analyze(rawEventsText)

        var header: [String] = []
        header.append("# InterLine Diagnostic Log")
        header.append("# ExportedAt: \(ISO8601DateFormatter().string(from: Date()))")
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        header.append("# AppVersion: \(version) (\(build))")
        header.append("# OS: iOS \(ProcessInfo.processInfo.operatingSystemVersionString)")
        header.append("# FileLoggingEnabled: \(isFileLoggingEnabled)")

        let defaults = UserDefaults.standard
        let style = defaults.string(forKey: "reading.pageTurnStyle") ?? "default"
        let theme = defaults.string(forKey: "reading.theme") ?? "default"
        let scroll = defaults.bool(forKey: "reading.scroll")
        let cjk = defaults.object(forKey: "reading.cjk") as? Bool ?? true
        let pubStyle = defaults.bool(forKey: "reading.publisherStyles")
        let fontSize = defaults.double(forKey: "reading.fontSize")
        let comicStyle = defaults.string(forKey: "comic.pageTurnStyle") ?? "default"
        header.append("# ReaderDefaults: style=\(style) theme=\(theme) scroll=\(scroll) fontSize=\(fontSize) cjk=\(cjk) publisherStyles=\(pubStyle) comicStyle=\(comicStyle)")

        for key in extraContext.keys.sorted() {
            if let value = extraContext[key] {
                header.append("# \(key): \(value)")
            }
        }
        header.append(summary.formattedReport)
        header.append("# --- EVENTS ---")
        if rawEventsText.isEmpty {
            header.append("[\(timestamp())] [LIFE] no events recorded yet")
        } else {
            header.append(rawEventsText)
        }
        return header.joined(separator: "\n") + "\n"
    }

    public static func collectRecentEvents() -> [String] {
        var diskLines: [String] = []
        let fm = FileManager.default
        let rotated = fileURL.deletingLastPathComponent().appendingPathComponent("interline-diag.1.log")
        for candidate in [rotated, legacyFileURL, fileURL] where fm.fileExists(atPath: candidate.path) {
            if let text = try? String(contentsOf: candidate, encoding: .utf8) {
                diskLines.append(contentsOf: text.split(whereSeparator: \.isNewline).map(String.init))
            }
        }
        lock.lock()
        let memLines = ringBuffer
        lock.unlock()

        if diskLines.isEmpty {
            return memLines
        }
        // 合并磁盘与内存尾部，避免持久化关闭期间丢失最新内存事件，同时去重连续重复行。
        var merged = Array(diskLines.suffix(maxRingLines))
        let tailSet = Set(merged.suffix(200))
        for line in memLines where !tailSet.contains(line) {
            merged.append(line)
        }
        return Array(merged.suffix(maxRingLines * 2))
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static let exportStampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyyMMdd-HHmmss"
        return f
    }()

    private static func timestamp() -> String {
        lock.lock()
        defer { lock.unlock() }
        return formatter.string(from: Date())
    }

    private static func appendToDisk(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        let url = fileURL
        let data = Data(line.utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int,
           size > maxFileBytes {
            let old = url.deletingLastPathComponent().appendingPathComponent("interline-diag.1.log")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
    }
}

/// 惰性生成的诊断日志分享载体：每次点击系统 ShareLink 时才现取最新内存+磁盘日志并附上自动分析摘要。
public struct DiagnosticReportFile: Transferable {
    public static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .plainText) { _ in
            SentTransferredFile(DiagnosticsLog.exportReportURL())
        }
    }

    public init() {
    }
}
