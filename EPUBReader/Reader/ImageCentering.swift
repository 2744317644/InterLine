import Foundation
import WebKit

/// 图片页居中：插画页 / 彩页这类「正文只有图片、没有文字」的章节，
/// 把图片在页面内水平、垂直居中，而不是沿流式布局贴在顶部。
enum ImageCentering {
    static let styleId = "epub-reader-image-layout"
    static let pageClass = "epub-reader-image-only"

    static let css: String = """
    html.\(pageClass),
    html.\(pageClass) body {
        height: 100%;
    }
    html.\(pageClass) body {
        display: flex !important;
        flex-direction: column !important;
        align-items: center !important;
        justify-content: center !important;
        box-sizing: border-box !important;
        margin: 0 !important;
        width: 100% !important;
        min-height: 100vh !important;
    }
    html.\(pageClass) body > * {
        max-width: 100% !important;
        margin-left: auto !important;
        margin-right: auto !important;
    }
    html.\(pageClass) body img,
    html.\(pageClass) body picture,
    html.\(pageClass) body image {
        display: block !important;
        max-width: 100% !important;
        max-height: 100vh !important;
        width: auto !important;
        height: auto !important;
        object-fit: contain !important;
        margin: 0 auto !important;
    }
    html.\(pageClass) body svg {
        display: block !important;
        max-width: 100% !important;
        max-height: 100vh !important;
        margin: 0 auto !important;
    }
    """

    static var installScript: String {
        var cssLiteral = "\"\""
        if let data = try? JSONEncoder().encode([css]),
           let array = String(data: data, encoding: .utf8)
        {
            cssLiteral = String(array.dropFirst().dropLast())
        }
        return """
        (function() {
            var styleId = '\(styleId)';
            var pageClass = '\(pageClass)';
            function installStyle() {
                var style = document.getElementById(styleId);
                if (!style) {
                    style = document.createElement('style');
                    style.id = styleId;
                    (document.head || document.documentElement).appendChild(style);
                }
                style.textContent = \(cssLiteral);
            }
            function hasImage() {
                return !!document.querySelector('img, svg, image, picture');
            }
            function hasVisibleText(text) {
                if (!text) return false;
                for (var i = 0; i < text.length; i++) {
                    var code = text.charCodeAt(i);
                    if (code === 0x200B || code === 0x200C || code === 0x200D || code === 0xFEFF) continue;
                    if (text.charAt(i).trim() !== '') return true;
                }
                return false;
            }
            function hasText() {
                var body = document.body;
                if (!body) return false;
                var walker = document.createTreeWalker(body, NodeFilter.SHOW_TEXT, null);
                var node;
                while ((node = walker.nextNode())) {
                    var parent = node.parentNode;
                    var skip = false;
                    while (parent && parent !== body) {
                        var tag = parent.tagName ? parent.tagName.toLowerCase() : '';
                        if (tag === 'script' || tag === 'style') { skip = true; break; }
                        parent = parent.parentNode;
                    }
                    if (skip) continue;
                    if (hasVisibleText(node.nodeValue)) return true;
                }
                return false;
            }
            installStyle();
            if (document.documentElement && document.body && hasImage() && !hasText()) {
                document.documentElement.classList.add(pageClass);
            }
        })();
        """
    }

    static func userScript() -> WKUserScript {
        WKUserScript(source: installScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }
}
