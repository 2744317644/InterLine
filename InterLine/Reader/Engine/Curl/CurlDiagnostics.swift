import Foundation

/// 卷页诊断日志兼容薄封装：全部事件转发至全局 `DiagnosticsLog` 环形缓冲与导出系统。
enum CurlLog {
    static var isEnabled: Bool {
        get { DiagnosticsLog.isFileLoggingEnabled }
        set { DiagnosticsLog.isFileLoggingEnabled = newValue }
    }

    static var fileURL: URL { DiagnosticsLog.fileURL }

    static func log(_ message: String) {
        let category: DiagnosticCategory
        if message.hasPrefix("turn:") || message.hasPrefix("burst:") || message.hasPrefix("curlBurst:") {
            category = .turn
        } else {
            category = .curl
        }
        DiagnosticsLog.log(category, message)
    }

    static func exportURL() -> URL {
        DiagnosticsLog.exportReportURL()
    }
}
