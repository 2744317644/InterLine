import Foundation
import WebKit

/// 图片页居中：插画页 / 彩页这类「正文只有图片、没有文字」的章节，
/// 把图片在页面内水平、垂直居中，而不是沿流式布局贴在顶部。
public enum ImageCentering {
    public static let styleId = "epub-reader-image-layout"
    public static let pageClass = "epub-reader-image-only"

    public static let css: String = """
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
        min-height: 100% !important;
    }
    html.\(pageClass) body > * {
        max-width: 100% !important;
        margin-left: auto !important;
        margin-right: auto !important;
    }
    /* SVG 内的 image 使用 viewBox 坐标，不能用网页的像素宽高约束。 */
    html.\(pageClass) body img,
    html.\(pageClass) body picture {
        display: block !important;
        max-width: 100% !important;
        max-height: 100% !important;
        width: auto !important;
        height: auto !important;
        object-fit: contain !important;
        margin: 0 auto !important;
    }
    html.\(pageClass) body svg {
        display: block !important;
        max-width: 100% !important;
        max-height: 100% !important;
        margin: 0 auto !important;
    }
    /* 竖排滚动时 Readium 给根元素设置了自动宽度和左右留白。用单个视口
       容纳整张图，避免图片按高度撑宽文档、横滑被页内滚动抢走。 */
    html.\(pageClass).interline-single-art {
        width: 100% !important;
        height: 100% !important;
        padding: 0 !important;
        columns: auto !important;
    }
    html.\(pageClass).interline-single-art body {
        position: relative !important;
        max-width: none !important;
        max-height: none !important;
        padding: 0 !important;
    }
    html.\(pageClass) body .interline-art-wrapper {
        display: contents !important;
    }
    html.\(pageClass) body .interline-art {
        /* 脱离原书用于居中的空白占位块，避免负边距把封面推出视口。 */
        position: absolute !important;
        inset: 0 !important;
        width: 100% !important;
        height: 100% !important;
        max-width: 100% !important;
        max-height: 100% !important;
        object-fit: contain !important;
        box-sizing: border-box !important;
        padding: 0 !important;
    }
    /* 跟随 Readium 实际使用的主题，包括不重新加载章节的主题切换。 */
    html.\(pageClass)[style*="readium-night-on"] body .interline-dark-ink {
        filter: url(#interline-lift-ink) !important;
    }
    """

    public static var installScript: String {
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
                        if (['script', 'style', 'title', 'desc'].includes(tag)) { skip = true; break; }
                        parent = parent.parentNode;
                    }
                    if (skip) continue;
                    if (hasVisibleText(node.nodeValue)) return true;
                }
                return false;
            }
            // 只处理透明留白占多数、含暗色笔画的图片，避免改变普通封面和插画。
            function checkInk(image) {
                image.classList.remove('interline-dark-ink');
                const size = 64;
                const canvas = document.createElement('canvas');
                canvas.width = canvas.height = size;
                const ctx = canvas.getContext('2d');
                if (!ctx) return;
                let pixels;
                try {
                    ctx.drawImage(image, 0, 0, size, size);
                    pixels = ctx.getImageData(0, 0, size, size).data;
                } catch {
                    // 无法解码或 WebKit 禁止读取像素时保留原图。
                    return;
                }
                let clear = 0, dark = 0;
                for (let i = 0; i < pixels.length; i += 4) {
                    if (pixels[i + 3] < 16) clear++;
                    if (pixels[i + 3] > 64) {
                        const maxC = Math.max(pixels[i], pixels[i+1], pixels[i+2]);
                        const minC = Math.min(pixels[i], pixels[i+1], pixels[i+2]);
                        // 只把低饱和的暗色笔画视为墨水；透明底彩插的深色描边不应被提亮。
                        if (maxC < 90 && maxC - minC <= 40) dark++;
                    }
                }
                if (clear < size * size / 2 || dark < size * size * 0.02) return;

                // 用 RGB 之和生成浅灰色蒙版，只提亮接近黑色的部分。
                // atop 保留原图透明度和抗锯齿边缘，不反转彩色字和白字。
                if (!document.getElementById('interline-lift-ink')) {
                    const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
                    svg.setAttribute('width', '0');
                    svg.setAttribute('height', '0');
                    svg.innerHTML = `
                        <filter id="interline-lift-ink" color-interpolation-filters="sRGB">
                            <feColorMatrix type="matrix" values="
                                0 0 0 0 0.88
                                0 0 0 0 0.90
                                0 0 0 0 0.93
                                -1.5 -1.5 -1.5 0 1.5"/>
                            <feComposite in2="SourceGraphic" operator="atop"/>
                        </filter>`;
                    // WebKit 需要可渲染的 SVG 定义才能对内嵌 <image> 应用滤镜。
                    svg.style.position = 'absolute';
                    svg.style.pointerEvents = 'none';
                    svg.setAttribute('aria-hidden', 'true');
                    document.body.appendChild(svg);
                }
                image.classList.add('interline-dark-ink');
            }
            installStyle();
            if (document.documentElement && document.body && hasImage() && !hasText()) {
                document.documentElement.classList.add(pageClass);
                const artwork = document.body.querySelectorAll('img, svg');
                if (artwork.length === 1 && artwork[0].matches('img, svg[viewBox]')) {
                    const art = artwork[0];
                    // 链接图片 / 图片热点图需要保留原生点击盒，跳过绝对定位与 display:contents 改造。
                    const linked = !!art.closest('a[href]') || !!art.getAttribute('usemap')
                        || !!document.body.querySelector('map, area');
                    if (!linked) {
                        document.documentElement.classList.add('interline-single-art');
                        art.classList.add('interline-art');
                        for (let parent = art.parentElement; parent && parent !== document.body; parent = parent.parentElement) {
                            parent.classList.add('interline-art-wrapper');
                        }
                    }
                }
                document.body.querySelectorAll('img, svg image').forEach(image => {
                    // 空 src 也可能报告 complete，后续延迟加载或换图时仍需重新判断。
                    image.addEventListener('load', () => checkInk(image));
                    if (image.naturalWidth || image.ownerSVGElement) checkInk(image);
                });
            }
        })();
        """
    }

    public static func userScript() -> WKUserScript {
        WKUserScript(source: installScript, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
    }
}
