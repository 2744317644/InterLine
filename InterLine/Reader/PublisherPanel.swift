import WebKit

/// 保留书内装帧和章节标题的层级。只在独立色块页固定画布，其余文字仍跟随阅读字号。
enum PublisherPanel {
    static let installScript = """
    (() => {
        const root = document.documentElement, body = document.body;
        if (!body || root.classList.contains('epub-reader-image-only')) return;
        const heading = 'h1,h2,h3,h4,h5,h6,[role="heading"],p.chapter,p.subtitle,p.pius1,p.pius2,p.cut,p.ph4,p.biaoti1,p.biaoti2';
        const note = 'note aside p, .duokan-footnote-item p, aside[role="doc-footnote"] p, p.postil-od';
        const blocks = Array.from(body.children).filter(e => !e.matches('script,style,link,[hidden]'));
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
        function capture(nodes, framed) {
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
                    values['font-size'] = size / base + 'rem';
                    if (e.matches(note) && size && s.textIndent.endsWith('px') && parseFloat(s.textIndent) < 0) {
                        values['text-indent'] = parseFloat(s.textIndent) / size + 'em';
                    }
                    return [e, values];
                }
                if (framed || painted(e)) values['background-color'] = s.backgroundColor;
                if (framed || s.backgroundColor.startsWith('rgb(') || solid.has(e.parentElement)) solid.add(e);
                values.color = solid.has(e) ? s.color : ink(s.color);
                if (s.textShadow !== 'none' && !solid.has(e)) values['text-shadow'] = 'none';
                if (solid.has(e) && e.matches('img')) values['mix-blend-mode'] = s.mixBlendMode;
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
                if (framed || solid.has(e)) {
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
            const composed = composedPage();
            const nodes = front || (composed && body.getElementsByTagName('*').length <= 180)
                ? Array.from(body.querySelectorAll('*')) : [];
            const titles = front ? [] : Array.from(body.querySelectorAll(heading));
            const notes = front ? [] : Array.from(body.querySelectorAll(note));
            const emphasis = front ? [] : Array.from(body.querySelectorAll('p[class],p[style*="font-size"]'))
                .filter(e => e.style.fontSize || Array.from(e.classList).some(c => /^(em|font)[0-9]+$/.test(c)));
            if (!nodes.length && !titles.length && !notes.length && !emphasis.length) return;
            const original = root.getAttribute('style');
            const cjk = document.getElementById('epub-reader-cjk')?.sheet;
            const wasDisabled = cjk?.disabled;
            let styles, framed = false;
            try {
                if (cjk) cjk.disabled = true;
                for (const key of ['appearance','textColor','backgroundColor','fontOverride','advancedSettings','fontSize']) {
                    root.style.removeProperty('--USER__' + key);
                }
                framed = composed && nodes.length <= 180 && painted(panel) && nodes.some(e => e !== panel && painted(e));
                const selected = framed || front ? nodes :
                    [...new Set([...titles.flatMap(e => [e, ...e.querySelectorAll('*')]), ...notes, ...emphasis])];
                styles = capture(selected.filter(e => e instanceof HTMLElement && !e.matches('script,style,link,br')), framed);
            } finally {
                if (original === null) root.removeAttribute('style');
                else root.setAttribute('style', original);
                if (cjk && !(framed && styles)) cjk.disabled = wasDisabled;
            }
            installTones();
            for (const [e, values] of styles) {
                for (const [property, value] of Object.entries(values)) e.style.setProperty(property, value, 'important');
            }
        }
        // @import 的字体和样式可能晚于 HTML 解析完成。
        if (document.readyState === 'complete') protect();
        else window.addEventListener('load', protect, { once: true });
    })();
    """

    static func userScript() -> WKUserScript {
        WKUserScript(source: installScript, injectionTime: .atDocumentEnd, forMainFrameOnly: false)
    }
}
