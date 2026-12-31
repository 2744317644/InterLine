import Foundation

/// 除可读原因外还带技术明细的错误，用于导入失败明细的展示与复制反馈。
public protocol ImportDiagnosticError: LocalizedError {
    /// 技术明细（偏移、条目数、底层错误域与代码等），不含用户可读原因。
    var diagnosticDetail: String { get }
}

/// 汇总任意导入错误的可读原因与技术明细，避免只显示一句笼统文案。
public enum ImportDiagnostics {
    /// 用户可读的原因：优先取错误自身的本地化描述。
    public static func reason(for error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription,
           !description.isEmpty {
            return description
        }
        let description = error.localizedDescription
        return description.isEmpty ? String(describing: error) : description
    }

    /// 技术明细：多行文本，供失败明细页展示与「拷贝诊断信息」使用。
    public static func detail(for error: Error) -> String? {
        var lines: [String] = []
        if let diagnostic = error as? ImportDiagnosticError {
            let text = diagnostic.diagnosticDetail.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { lines.append(text) }
        }
        let ns = error as NSError
        lines.append("错误域 \(ns.domain)，代码 \(ns.code)")
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError {
            lines.append("底层错误 \(underlying.domain)，代码 \(underlying.code)：\(underlying.localizedDescription)")
        }
        if let suggestion = ns.localizedRecoverySuggestion, !suggestion.isEmpty {
            lines.append("系统建议：\(suggestion)")
        }
        let text = lines.joined(separator: "\n")
        return text.isEmpty ? nil : text
    }
}
