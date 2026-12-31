import Foundation
import WebKit
import InterLineCore
import CurlEngine

/// 章尾空白页防护：
/// 轻小说等流式 EPUB 章节末尾常残留 `<p><br/></p>`、`&nbsp;` / 全角空格空段、尾部 `margin-block-end` / `padding-block-end`
/// 或多余的 `break-after: page`。字号偏大时这些不可见占位块会被 WebKit CSS 多列分页推入一整页空白列。
/// 本脚本在确认章节已有正文内容的前提下，仅收口章尾不可见占位节点与末块逻辑尾距（兼容横排与竖排），不触碰正文段间空行、图片或刻意留白的独立页。
public enum TrailingBlankPageGuard {
    public static let messageName = "interlineTrailingBlankGuard"

    public static let installScript = """
    (() => {
        const root = document.documentElement, body = document.body;
        if (!root || !body) return;
        if (root.classList.contains('epub-reader-image-only')) return;

        const MEDIA_SELECTOR = 'img,svg,image,picture,video,audio,canvas,iframe,object,table,hr,input,button,math';
        const SKIP_TAGS = new Set(['SCRIPT', 'STYLE', 'LINK', 'META', 'TITLE', 'NOSCRIPT']);
        const WRAPPER_SELECTOR = 'div,section,article,main';

        function hasVisibleText(text) {
            if (!text) return false;
            for (let i = 0; i < text.length; i++) {
                const c = text.charCodeAt(i);
                // 跳过 ASCII 空白、NBSP、全角空格、零宽字符与 BOM
                if (c <= 0x20 || c === 0x00A0 || c === 0x3000 || c === 0xFEFF || (c >= 0x200B && c <= 0x200D)) continue;
                return true;
            }
            return false;
        }

        function hasNonTextContent(el) {
            return el.matches(MEDIA_SELECTOR) || !!el.querySelector(MEDIA_SELECTOR);
        }

        function hasVisualDecoration(el) {
            const s = getComputedStyle(el);
            const bg = s.backgroundColor;
            if (bg && bg !== 'transparent' && bg !== 'rgba(0, 0, 0, 0)') return true;
            if (s.backgroundImage && s.backgroundImage !== 'none') return true;
            for (const edge of ['top', 'bottom', 'left', 'right']) {
                if (s.getPropertyValue('border-' + edge + '-style') !== 'none' &&
                    parseFloat(s.getPropertyValue('border-' + edge + '-width')) > 0) {
                    return true;
                }
            }
            return false;
        }

        function isInvisibleFiller(el) {
            if (el.tagName === 'BR') return true;
            if (hasNonTextContent(el)) return false;
            if (hasVisibleText(el.textContent)) return false;
            if (hasVisualDecoration(el)) return false;
            return true;
        }

        function trimTrailing() {
            // 整页本身无可见内容（刻意留白页）时不做裁剪。
            if (!hasVisibleText(body.textContent) && !hasNonTextContent(body)) return;

            public let trimmed = 0;
            function walkContainer(container) {
                public let node = container.lastChild;
                while (node) {
                    const prev = node.previousSibling;
                    if (node.nodeType === 8) {
                        node = prev;
                        continue;
                    }
                    if (node.nodeType === 3) {
                        if (!hasVisibleText(node.nodeValue)) {
                            node = prev;
                            continue;
                        }
                        return container;
                    }
                    if (node.nodeType === 1) {
                        if (SKIP_TAGS.has(node.tagName)) {
                            node = prev;
                            continue;
                        }
                        const style = getComputedStyle(node);
                        if (style.display === 'none') {
                            node = prev;
                            continue;
                        }
                        if (isInvisibleFiller(node)) {
                            node.style.setProperty('display', 'none', 'important');
                            trimmed++;
                            node = prev;
                            continue;
                        }
                        if (node.matches(WRAPPER_SELECTOR)) {
                            return walkContainer(node);
                        }
                        return node;
                    }
                    break;
                }
                return container;
            }

            const lastVisible = walkContainer(body);
            const isScrollMode = getComputedStyle(root).getPropertyValue('--USER__view').trim() === 'readium-scroll-on';

            // 消除末块及其尾部包装容器上可能顶出空白新列的强制换页与逻辑块尾间距。
            public let cur = lastVisible;
            while (cur && cur !== root) {
                if (cur instanceof HTMLElement) {
                    cur.style.setProperty('break-after', 'auto', 'important');
                    cur.style.setProperty('page-break-after', 'auto', 'important');
                    cur.style.setProperty('-webkit-column-break-after', 'auto', 'important');
                    if (cur !== body || !isScrollMode) {
                        if (!hasVisualDecoration(cur)) {
                            cur.style.setProperty('margin-block-end', '0', 'important');
                            cur.style.setProperty('padding-block-end', '0', 'important');
                        }
                    }
                }
                cur = cur.parentElement;
            }

            if (trimmed > 0) {
                const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(messageName);
                if (handler) {
                    handler.postMessage({ trimmed, href: location.pathname });
                }
            }
        }

        if (document.readyState === 'complete') trimTrailing();
        else {
            trimTrailing();
            window.addEventListener('load', trimTrailing, { once: true });
        }
    })();
    """

    public static func userScript() -> WKUserScript {
        WKUserScript(source: installScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }
}
