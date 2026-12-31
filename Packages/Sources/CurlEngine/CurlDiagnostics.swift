import Foundation
import InterLineCore

/// 卷页诊断日志薄封装：事件转发至全局 `DiagnosticsLog` 环形缓冲与导出系统。
public enum CurlLog {
    public static func log(_ message: String) {
        let category: DiagnosticCategory = message.hasPrefix("turn:") ? .turn : .curl
        DiagnosticsLog.log(category, message)
    }
}
