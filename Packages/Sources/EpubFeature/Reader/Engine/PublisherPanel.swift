import UIKit
import WebKit
import InterLineCore
import CurlEngine

/// 书内单页声明的整页底色（如简介红底、扉页黑底），用于把底色延伸到安全区与上下 HUD 区域。
public struct PageCanvasBackground: Equatable {
    public let red: Int
    public let green: Int
    public let blue: Int

    public init?(red: Int, green: Int, blue: Int) {
        guard (0...255).contains(red), (0...255).contains(green), (0...255).contains(blue) else { return nil }
        self.red = red
        self.green = green
        self.blue = blue
    }

    public init?(messageBody: Any) {
        guard let dict = messageBody as? [String: Any],
              let r = (dict["r"] as? NSNumber)?.intValue,
              let g = (dict["g"] as? NSNumber)?.intValue,
              let b = (dict["b"] as? NSNumber)?.intValue
        else { return nil }
        self.init(red: r, green: g, blue: b)
    }

    public var uiColor: UIColor {
        UIColor(red: CGFloat(red) / 255, green: CGFloat(green) / 255, blue: CGFloat(blue) / 255, alpha: 1)
    }

    public var isDark: Bool {
        (0.2126 * Double(red) + 0.7152 * Double(green) + 0.0722 * Double(blue)) / 255 < 0.5
    }
}

/// 弱引用桥接器，避免 WKUserContentController 强持有 ReaderViewModel 造成循环引用。
@MainActor
public final class PublisherPanelMessageBridge: NSObject, WKScriptMessageHandler {
    private let handler: @MainActor (WKScriptMessage) -> Void

    public init(handler: @escaping @MainActor (WKScriptMessage) -> Void) {
        self.handler = handler
    }

    public func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        handler(message)
    }
}

/// 保留书内装帧和章节标题的层级。只在独立色块页固定画布，其余文字仍跟随阅读字号。
public enum PublisherPanel {
    public static let backgroundMessageName = "interlinePageBackground"

    public static func normalizedHref(_ raw: String) -> String {
        let withoutFragment = raw.split(separator: "#", maxSplits: 1).first.map(String.init) ?? raw
        let withoutQuery = withoutFragment.split(separator: "?", maxSplits: 1).first.map(String.init) ?? withoutFragment
        let decoded = withoutQuery.removingPercentEncoding ?? withoutQuery
        return decoded.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// 把本地服务路径（如 `/<id>/OEBPS/Text/introduction.xhtml`）匹配回阅读顺序里的资源路径。
    public static func sortedNormalizedHrefs(_ readingOrderHrefs: [String]) -> [String] {
        readingOrderHrefs
            .map(normalizedHref)
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
    }

    public static func matchedHref(forWebViewPath path: String, sortedNormalizedHrefs candidates: [String]) -> String? {
        let normalizedPath = normalizedHref(path)
        guard !normalizedPath.isEmpty else { return nil }
        for candidate in candidates {
            if normalizedPath == candidate || normalizedPath.hasSuffix("/" + candidate) {
                return candidate
            }
        }
        return nil
    }

    public static func matchedHref(forWebViewPath path: String, readingOrderHrefs: [String]) -> String? {
        matchedHref(forWebViewPath: path, sortedNormalizedHrefs: sortedNormalizedHrefs(readingOrderHrefs))
    }

    public static let installScript = """
    (() => {
        const root = document.documentElement, body = document.body;
        if (!body) return;
        const imageOnly = root.classList.contains('epub-reader-image-only');
        const heading = 'h1,h2,h3,h4,h5,h6,[role="heading"],p.chapter,p.subtitle,p.pius1,p.pius2,p.cut,p.ph4,p.biaoti1,p.biaoti2';
        const note = 'note aside p, .duokan-footnote-item p, aside[role="doc-footnote"] p, p.postil-od';
        const blocks = Array.from(body.children).filter(e => !e.matches('script,style,link,[hidden]') && getComputedStyle(e).display !== 'none');
        const panel = blocks.length === 1 && blocks[0].matches('div,section,article,aside,main') &&
            !Array.from(body.childNodes).some(n => n.nodeType === 3 && n.data.trim()) ? blocks[0] : null;

        // EPUB 2 的扉页、简介与目录常没有语义标记，结合资源名、标题和内容结构判断。
        const file = location.pathname.split('/').pop().split('.')[0];
        const role = [body, ...blocks.slice(0, 3)].map(e =>
            (e.getAttribute('epub:type') || '') + ' ' + (e.getAttribute('role') || '')).join(' ');
        const semantic = /(^| )(doc-)?(colophon|credits|titlepage|copyright-page|toc|abstract)( |$)/.test(role);
        const contents = /^(book-)?(toc|contents)[0-9-]*$/i.test(file) ||
            /^(目录|目錄|contents|table of contents)$/i.test(document.title.trim()) ||
            body.querySelector('.toc a,p.contents,nav[role="doc-toc"]');
        // 独立章首页与小剧场也会使用普通章节的文件名，只在短小的单容器页面匹配其结构。
        const insert = panel && panel.textContent.length <= 1200 && (
            (panel.matches('.cont1,.cont2,.set1') && panel.querySelector(':scope > p.zin.lh')) ||
            (panel.matches('.illus2') && panel.querySelector('img.jp') && panel.querySelector('[class*="jbox"]')));
        const front = (semantic || contents || insert ||
            /^(book-)?(title(page)?|summary|message|intro(duction)?|author|credits|flyleaf|toc|contents|illus(tration)?|theatre|quotation)[0-9-]*$/i.test(file) ||
            /^(扉页|标题|书名页|制作信息|製作信息|版权页|目录|目錄|简介|簡介|彩页|插图)[0-9]*$/.test(document.title.trim()) ||
            body.querySelector('.meg + .message,.title-main,.summary > h3')) &&
            body.getElementsByTagName('*').length <= 450 && body.textContent.length <= 4500;
        const artwork = /^(title(page)?|flyleaf|illus(tration)?)[0-9-]*$/i.test(file) ||
            /^(扉页|标题|书名页|彩页|插图)[0-9]*$/.test(document.title.trim());

        function composedPage() {
            return panel && panel.childElementCount <= 40 && panel.textContent.length <= 1200 &&
                panel.querySelector('p,h1,h2,h3') && (semantic ||
                (['flex','grid'].includes(getComputedStyle(panel).display) &&
                    Array.from(panel.children).some(e => getComputedStyle(e).transform !== 'none')));
        }

        function parseRGB(color) {
            const match = color && color.match(/^rgba?[(]\\s*([0-9.]+)\\s*,\\s*([0-9.]+)\\s*,\\s*([0-9.]+)(?:\\s*,\\s*([0-9.]+))?\\s*[)]$/);
            if (!match) return null;
            const alpha = match[4] === undefined ? 1 : parseFloat(match[4]);
            if (!Number.isFinite(alpha) || alpha < 0.95) return null;
            return [Math.round(parseFloat(match[1])), Math.round(parseFloat(match[2])), Math.round(parseFloat(match[3]))];
        }

        function isPaperWhite(rgb) {
            return rgb[0] >= 245 && rgb[1] >= 245 && rgb[2] >= 245 &&
                (Math.max(...rgb) - Math.min(...rgb)) <= 8;
        }

        // 过滤普通书全局样式里常见的纯白/极浅灰重置，仅保留书内有意设计的彩色或深色整页底色。
        function distinctCanvas(element, allowLight) {
            const rgb = parseRGB(getComputedStyle(element).backgroundColor);
            if (!rgb || isPaperWhite(rgb)) return null;
            if (!allowLight) {
                const luma = (0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]) / 255;
                const chroma = Math.max(...rgb) - Math.min(...rgb);
                if (luma >= 0.85 && chroma <= 24) return null;
            }
            return { color: 'rgb(' + rgb[0] + ', ' + rgb[1] + ', ' + rgb[2] + ')', rgb };
        }

        function isBorderlessFullBleed(element) {
            const s = getComputedStyle(element);
            if (['top','bottom','left','right'].some(edge => s.getPropertyValue('border-' + edge + '-style') !== 'none')) return false;
            if (['top-left','top-right','bottom-left','bottom-right'].some(c => parseFloat(s.getPropertyValue('border-' + c + '-radius')) > 0)) return false;
            return (parseFloat(s.marginLeft) || 0) <= 2 && (parseFloat(s.marginRight) || 0) <= 2;
        }

        public let lastNotifiedKey = undefined;
        function notifyCanvas(canvas) {
            const key = canvas ? canvas.rgb.join(',') : 'none';
            if (key === lastNotifiedKey) return;
            lastNotifiedKey = key;
            const handler = window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(backgroundMessageName);
            if (!handler) return;
            handler.postMessage(canvas
                ? { r: canvas.rgb[0], g: canvas.rgb[1], b: canvas.rgb[2], href: location.pathname }
                : { href: location.pathname });
        }

        // 透明画布上保留强调色的色相，按纸张明暗调整过浅或过深的字。普通文字继承阅读主题。
        const tones = new Map();
        function ink(color) {
            const match = color.match(/^rgb[(]([0-9]+), *([0-9]+), *([0-9]+)[)]$/);
            if (!match) return 'inherit';
            const rgb = match.slice(1).map(Number);
            if (Math.max(...rgb) - Math.min(...rgb) < 8) return 'inherit';
            if (!tones.has(color)) {
                const lightness = (rgb[0] * 0.21 + rgb[1] * 0.72 + rgb[2] * 0.07);
                const day = rgb.map(v => Math.round(v * Math.min(1, 124 / lightness)));
                const night = rgb.map(v => 255 - Math.round((255 - v) * Math.min(1, 104 / (255 - lightness))));
                tones.set(color, { key: '--interline-ink-' + tones.size, day, night });
            }
            return 'var(' + tones.get(color).key + ', inherit)';
        }

        function installTones() {
            if (!tones.size) return;
            const rules = mode => Array.from(tones.values(), t => t.key + ':rgb(' + t[mode].join(',') + ')').join(';');
            const style = document.createElement('style');
            style.textContent = ':root{' + rules('day') + '}:root[style*="readium-night-on"]{' + rules('night') + '}';
            document.head.appendChild(style);
        }

        const painted = e => !['transparent','rgba(0, 0, 0, 0)'].includes(getComputedStyle(e).backgroundColor);
        function capture(nodes, framed, bodyPainted, preserveFontSet) {
            const base = parseFloat(getComputedStyle(root).fontSize) || 16;
            const solid = new Set();
            return nodes.map(e => {
                const s = getComputedStyle(e);
                const size = parseFloat(s.fontSize);
                const parent = parseFloat(getComputedStyle(e.parentElement).fontSize);
                const ratio = parent ? size / parent : 1;
                const values = {};
                // 注释和单独标注字号的强调段落只恢复相对大小，正文的字体与行距仍交给读者。
                if (!framed && !front && e.matches('p') && !e.matches(heading)) {
                    if (!bodyPainted || preserveFontSet.has(e)) {
                        values['font-size'] = size / base + 'rem';
                        if (e.matches(note) && size && s.textIndent.endsWith('px') && parseFloat(s.textIndent) < 0) {
                            values['text-indent'] = parseFloat(s.textIndent) / size + 'em';
                        }
                    }
                    if (bodyPainted) {
                        if (painted(e)) values['background-color'] = s.backgroundColor;
                        values.color = s.color;
                        for (const edge of ['top','bottom','left','right']) {
                            const key = 'border-' + edge;
                            if (s.getPropertyValue(key + '-style') !== 'none')
                                values[key + '-color'] = s.getPropertyValue(key + '-color');
                        }
                    }
                    return [e, values];
                }
                if (framed || painted(e)) values['background-color'] = s.backgroundColor;
                if (framed || s.backgroundColor.startsWith('rgb(') || solid.has(e.parentElement)) solid.add(e);
                const onCanvas = bodyPainted || solid.has(e);
                values.color = onCanvas ? s.color : ink(s.color);
                if (s.textShadow !== 'none' && !onCanvas) values['text-shadow'] = 'none';
                if (onCanvas && e.matches('img')) values['mix-blend-mode'] = s.mixBlendMode;
                if (e.matches(heading) && !framed) {
                    values['text-wrap'] = 'balance';
                    values['break-after'] = 'avoid';
                }
                if (e.matches('p.message,p.meg,p.contents,p.mulu') && s.textIndent === '0px') {
                    values['text-indent'] = '0';
                }
                if (framed || e.matches(heading) || front || solid.has(e)) {
                    values['font-family'] = s.fontFamily;
                    values['line-height'] = s.lineHeight === 'normal' || !size ? s.lineHeight : String(parseFloat(s.lineHeight) / size);
                    // 标题相对根字号缩放，嵌套 span、注音等仍用原有的相对单位。
                    if (framed && e === panel) {
                        const minimum = parseFloat(s.minHeight);
                        values['font-size'] = minimum > size * 12 && s.minHeight.endsWith('px')
                            ? 'clamp(11px,' + (96 * size / minimum) + 'vh,' + size + 'px)' : size + 'px';
                    } else if (framed || e.matches('h1,h2,h3,h4,h5,h6,p,li,div,dd,pre,small,sub,sup,[role="heading"]')) {
                        const scaled = size / base + 'rem';
                        if (framed) values['font-size'] = ratio + 'em';
                        else if (front && artwork) values['font-size'] = 'min(' + size + 'px,' + scaled + ')';
                        else if (front && contents && e.matches(heading) && size > 1.5 * base)
                            values['font-size'] = 'min(' + scaled + ', 8.5vw)';
                        else values['font-size'] = scaled;
                    }
                }
                if (framed || onCanvas) {
                    for (const edge of ['top','bottom','left','right']) {
                        const key = 'border-' + edge;
                        if (s.getPropertyValue(key + '-style') !== 'none')
                            values[key + '-color'] = s.getPropertyValue(key + '-color');
                    }
                }
                return [e, values];
            });
        }

        function protect() {
            const composed = !imageOnly && composedPage();
            const nodes = !imageOnly && (front || (composed && body.getElementsByTagName('*').length <= 180))
                ? Array.from(body.querySelectorAll('*')) : [];
            const titles = imageOnly || front ? [] : Array.from(body.querySelectorAll(heading));
            const notes = imageOnly || front ? [] : Array.from(body.querySelectorAll(note));
            const emphasis = imageOnly || front ? [] : Array.from(body.querySelectorAll('p[class],p[style*="font-size"]'))
                .filter(e => e.style.fontSize || Array.from(e.classList).some(c => /^(em|font)[0-9]+$/.test(c)));
            const preserveFontSet = new Set([...notes, ...emphasis]);
            const original = root.getAttribute('style');
            const cjk = document.getElementById('epub-reader-cjk')?.sheet;
            const wasDisabled = cjk?.disabled;
            public let styles = [], framed = false, canvas = null, bodyColor = null;
            try {
                if (cjk) cjk.disabled = true;
                for (const key of ['appearance','textColor','backgroundColor','fontOverride','advancedSettings','fontSize']) {
                    root.style.removeProperty('--USER__' + key);
                }
                const shortPage = body.getElementsByTagName('*').length <= 450 && body.textContent.length <= 4500;
                const bodyCanvas = shortPage
                    ? (distinctCanvas(body, front) || distinctCanvas(root, false))
                    : null;
                const bodyPainted = !!bodyCanvas;
                framed = !imageOnly && composed && nodes.length <= 180 && painted(panel) && nodes.some(e => e !== panel && painted(e));
                const titlePanel = !imageOnly && !bodyCanvas && panel && shortPage &&
                    panel.childElementCount <= 40 && panel.textContent.length <= 1200 && isBorderlessFullBleed(panel);
                const panelCanvas = !imageOnly && !bodyCanvas && panel && (front || framed || titlePanel) && isBorderlessFullBleed(panel)
                    ? distinctCanvas(panel, front || framed) : null;
                canvas = bodyCanvas || panelCanvas;
                if (canvas) bodyColor = getComputedStyle(body).color;
                if (!imageOnly) {
                    const selected = framed || front || bodyPainted || !!panelCanvas
                        ? Array.from(body.querySelectorAll('*'))
                        : [...new Set([...titles.flatMap(e => [e, ...e.querySelectorAll('*')]), ...notes, ...emphasis])];
                    if (selected.length) {
                        styles = capture(selected.filter(e => e instanceof HTMLElement && !e.matches('script,style,link,br')),
                            framed, bodyPainted || !!panelCanvas, preserveFontSet);
                    }
                }
            } finally {
                if (original === null) root.removeAttribute('style');
                else root.setAttribute('style', original);
                if (cjk && !(framed && styles.length)) cjk.disabled = wasDisabled;
            }
            if (canvas) {
                root.style.setProperty('background-color', canvas.color, 'important');
                body.style.setProperty('background-color', canvas.color, 'important');
                if (bodyColor) body.style.setProperty('color', bodyColor, 'important');
            }
            installTones();
            for (const [e, values] of styles) {
                for (const [property, value] of Object.entries(values)) e.style.setProperty(property, value, 'important');
            }
            notifyCanvas(canvas);
        }
        // 在 documentEnd 先行探测并上报一次整页底色（避免卷页预捕获早于 window.load 拿到旧底色），
        // @import 字体和样式晚到时再在 load 完成最终样式保护。
        function detectCanvasEarly() {
            const shortPage = body.getElementsByTagName('*').length <= 450 && body.textContent.length <= 4500;
            const original = root.getAttribute('style');
            public let earlyCanvas = null;
            try {
                for (const key of ['appearance','textColor','backgroundColor','fontOverride','advancedSettings','fontSize']) {
                    root.style.removeProperty('--USER__' + key);
                }
                const bodyCanvas = shortPage ? (distinctCanvas(body, front) || distinctCanvas(root, false)) : null;
                const titlePanel = !imageOnly && !bodyCanvas && panel && shortPage &&
                    panel.childElementCount <= 40 && panel.textContent.length <= 1200 && isBorderlessFullBleed(panel);
                const panelCanvas = !imageOnly && !bodyCanvas && panel && (front || titlePanel) && isBorderlessFullBleed(panel)
                    ? distinctCanvas(panel, front) : null;
                earlyCanvas = bodyCanvas || panelCanvas;
            } finally {
                if (original === null) root.removeAttribute('style');
                else root.setAttribute('style', original);
            }
            // 仅在 documentEnd 已明确探测到特殊整页底色时提前上报；
            // 尚未加载完或普通页面留待 load 统一上报一次，避免每章触发「先报 none、4ms 后再报 rgb」双连发。
            if (earlyCanvas) notifyCanvas(earlyCanvas);
        }
        // @import 的字体和样式可能晚于 HTML 解析完成。
        if (document.readyState === 'complete') protect();
        else {
            detectCanvasEarly();
            window.addEventListener('load', protect, { once: true });
        }
    })();
    """

    public static func userScript() -> WKUserScript {
        WKUserScript(source: installScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }
}
