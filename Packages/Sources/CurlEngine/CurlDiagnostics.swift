import Foundation
import InterLineCore

/// 卷页诊断日志薄封装：事件转发至全局 `DiagnosticsLog` 环形缓冲与导出系统。
public enum CurlLog {
    /// CR-419：`@autoclosure` 保证关闭日志时不会为高频翻页路径拼接字符串。
    public static func log(_ message: @autoclosure () -> String) {
        guard DiagnosticsLog.isFileLoggingEnabled else { return }
        let text = message()
        let category: DiagnosticCategory = text.hasPrefix("turn:") ? .turn : .curl
        DiagnosticsLog.log(category, text)
    }
}
