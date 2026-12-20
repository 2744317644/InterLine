import WebKit

/// 独立的图文设计页使用书内的色块、字形和字号层级，正文仍由 Readium 排版。
enum PublisherPanel {
    static let installScript = """
    (() => {
        const root = document.documentElement, body = document.body;
        if (!body || root.classList.contains('epub-reader-image-only')) return;
        const blocks = Array.from(body.children).filter(e => !e.matches('script, style, link, [hidden]'));
        if (blocks.length !== 1 || Array.from(body.childNodes).some(n => n.nodeType === 3 && n.data.trim())) return;
        const panel = blocks[0];
        if (!panel.matches('div, section, article, aside, main') ||
            !panel.querySelector('p, h1, h2, h3') || panel.textContent.length > 1200 ||
            panel.childElementCount > 40) return;

        function protect() {
            // 仅识别独立的装帧版面，避免把同名的普通正文容器当成制作页。
            const role = panel.getAttribute('epub:type') || panel.getAttribute('role') || '';
            const credits = /^(doc-)?(colophon|credits|titlepage|copyright-page)$/.test(role);
            const composed = ['flex', 'grid'].includes(getComputedStyle(panel).display) &&
                Array.from(panel.children).some(e => getComputedStyle(e).transform !== 'none');
            if (!credits && !composed) return;
            const nodes = [panel, ...panel.querySelectorAll('*')];
            if (nodes.length > 180) return;

            // 同步读取原书的级联结果，不访问跨域样式表，也不改写 Readium 的分页和主题设置。
            const original = root.getAttribute('style');
            const cjk = document.getElementById('epub-reader-cjk')?.sheet;
            const wasDisabled = cjk?.disabled;
            let styles;
            try {
                if (cjk) cjk.disabled = true;
                for (const key of ['appearance', 'textColor', 'backgroundColor', 'fontOverride',
                                   'advancedSettings', 'fontSize']) {
                    root.style.removeProperty('--USER__' + key);
                }
                const painted = e => !['transparent', 'rgba(0, 0, 0, 0)'].includes(getComputedStyle(e).backgroundColor);
                if (!painted(panel) || !nodes.slice(1).some(painted)) return;
                styles = nodes.map(e => {
                    const s = getComputedStyle(e);
                    const size = parseFloat(s.fontSize);
                    const parent = parseFloat(getComputedStyle(e.parentElement).fontSize);
                    const values = {
                        'color': s.color, 'background-color': s.backgroundColor,
                        'font-family': s.fontFamily,
                        'font-size': e === panel ? size + 'px' : (parent ? size / parent + 'em' : size + 'px'),
                        'line-height': s.lineHeight === 'normal' || !size ? s.lineHeight : String(parseFloat(s.lineHeight) / size)
                    };
                    for (const edge of ['top', 'bottom', 'left', 'right']) {
                        if (s.getPropertyValue('border-' + edge + '-style') !== 'none')
                            values['border-' + edge + '-color'] = s.getPropertyValue('border-' + edge + '-color');
                    }
                    if (e === panel && size > 0) {
                        // 带 em 最小高度的装帧页在小屏上也应尽量保持单页。
                        const minimum = parseFloat(s.minHeight);
                        if (minimum > size * 12 && s.minHeight.endsWith('px')) {
                            values['font-size'] = 'clamp(11px, ' + (96 * size / minimum) + 'vh, ' + size + 'px)';
                        }
                    }
                    return values;
                });
            } finally {
                if (original === null) root.removeAttribute('style');
                else root.setAttribute('style', original);
                if (cjk && !styles) cjk.disabled = wasDisabled;
            }
            nodes.forEach((e, index) => {
                for (const [property, value] of Object.entries(styles[index])) {
                    e.style.setProperty(property, value, 'important');
                }
            });
            return true;
        }
        // 外部 CSS 的 @import 可能晚于文档解析完成，再等一次资源加载。
        if (!protect() && document.readyState !== 'complete') {
            window.addEventListener('load', protect, { once: true });
        }
    })();
    """

    static func userScript() -> WKUserScript {
        WKUserScript(source: installScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }
}
