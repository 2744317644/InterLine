import Foundation

/// 卷页诊断日志：设置 → 关于行间 → 诊断 中可选开启，导出文件供真机问题排查。
enum CurlLog {
    private static let enabledKey = "reading.curl.log.enabled"
    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var fileURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("curl-diag.log")
    }

    static func log(_ message: String) {
        guard isEnabled else { return }
        append("[\(timestamp())] \(message)\n")
    }

    /// 导出入口：文件不存在时先创建，保证分享始终有文件可发。
    static func exportURL() -> URL {
        let url = fileURL
        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: Data("[\(timestamp())] log created\n".utf8))
        }
        return url
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private static func timestamp() -> String {
        formatter.string(from: Date())
    }

    private static func append(_ line: String) {
        let url = fileURL
        let data = Data(line.utf8)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
        }
        // 超过 2MB 轮转一份旧日志，避免无限增长
        if let size = try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int, size > 2_000_000 {
            let old = url.deletingLastPathComponent().appendingPathComponent("curl-diag.1.log")
            try? FileManager.default.removeItem(at: old)
            try? FileManager.default.moveItem(at: url, to: old)
        }
    }
}
