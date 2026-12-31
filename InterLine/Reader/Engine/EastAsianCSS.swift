import Foundation
import WebKit
import InterLineCore
import CurlEngine
import ComicFeature

/// 东亚排版增强：把 Resources/cjk.css 注入到每个 EPUB 资源 WebView。
/// 仅在「原始排版」关闭且用户开启该选项时生效。
enum EastAsianCSS {
    static let styleElementId = "epub-reader-cjk"

    static let css: String = {
        guard let url = Bundle.main.url(forResource: "cjk", withExtension: "css"),
              let text = try? String(contentsOf: url, encoding: .utf8)
        else { return "" }
        return text
    }()

    /// 追加（或替换）style 元素的 JS。
    static var installScript: String {
        // 用 JSON 数组编码再剥掉方括号，得到安全的 JS 字符串字面量。
        var cssJSON = "\"\""
        if let data = try? JSONEncoder().encode([css]),
           let array = String(data: data, encoding: .utf8)
        {
            cssJSON = String(array.dropFirst().dropLast())
        }
        return """
        (function() {
            var id = '\(styleElementId)';
            var style = document.getElementById(id);
            if (!style) {
                style = document.createElement('style');
                style.id = id;
                (document.head || document.documentElement).appendChild(style);
            }
            style.textContent = \(cssJSON);
        })();
        """
    }

    static func userScript() -> WKUserScript {
        WKUserScript(source: installScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }
}