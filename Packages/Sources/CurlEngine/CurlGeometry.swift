import UIKit
import simd
import InterLineCore

/// 传给 Metal 卷页着色器的统一参数块（与 Metal `CurlUniforms` 内存布局 1:1 对齐，总长 80 字节）。
public struct CurlUniforms {
    public var viewport: SIMD2<Float>
    public var progress: Float
    public var radius: Float
    public var origin: SIMD2<Float>
    public var nDir: SIMD2<Float>
    public var paper: SIMD4<Float>
    /// 真实卷曲抬升系数（0...1）：底层页与卷曲页共用，保证三层阴影在起卷与收尾都平滑渐入渐出。
    public var lift: Float
    /// 0 = 正在卷曲的纸页，1 = 静止平铺的底层页。
    public var isUnderlying: Float
    /// 滑动推叠模式下 > 0.5 标记边界橡皮筋微拉；卷页模式下（0...1）控制快翻过渡页正面淡为洁净纯纸面（对齐 Apple Books）。
    public var taper: Float
    /// 渲染模式：0 = 3D 圆锥纸张卷页，1 = Apple Books 卡片推叠滑动。
    public var mode: Float = 0
    /// 3D 圆锥顶点在像素空间的坐标（位于折痕延长线上、严格在视口四角之外）。
    public var apex: SIMD2<Float> = .zero
    /// 3D 圆锥半顶角正弦 sin(theta)（0 = 退化为纯圆柱，0.01...0.16 = 真实可展圆锥面）。
    public var sinTheta: Float = 0
    /// 纸背镜像透墨强度：单页慢拖与常规点击翻页为 ~0.16，快速甩页/连续翻页/退场叠页自动归 0 呈洁净纯纸背。
    public var backBleed: Float = 0.16

    public init(
        viewport: SIMD2<Float>,
        progress: Float,
        radius: Float,
        origin: SIMD2<Float>,
        nDir: SIMD2<Float>,
        paper: SIMD4<Float>,
        lift: Float,
        isUnderlying: Float,
        taper: Float,
        mode: Float = 0,
        apex: SIMD2<Float> = .zero,
        sinTheta: Float = 0,
        backBleed: Float = 0.16
    ) {
        self.viewport = viewport
        self.progress = progress
        self.radius = radius
        self.origin = origin
        self.nDir = nDir
        self.paper = paper
        self.lift = lift
        self.isUnderlying = isUnderlying
        self.taper = taper
        self.mode = mode
        self.apex = apex
        self.sinTheta = sinTheta
        self.backBleed = backBleed
    }
}

/// 卷页引擎的纯几何、坐标换算与 Metal Shader 定义（无状态，便于单测直接验证）。
public enum CurlGeometry {
    /// 将 MetalView 逻辑点坐标（pt）换算为 Drawable 物理像素坐标（px）。
    public static func pixelPoint(_ point: CGPoint, bounds: CGSize, drawableSize: SIMD2<Float>) -> SIMD2<Float> {
        let scaleX = bounds.width > 0 ? drawableSize.x / Float(bounds.width) : 1
        let scaleY = bounds.height > 0 ? drawableSize.y / Float(bounds.height) : 1
        return SIMD2(Float(point.x) * scaleX, Float(point.y) * scaleY)
    }

    /// 计算沿卷曲法向的归一化甩页速度（屏宽/秒），在 1x/2x/3x 屏下保持一致。
    public static func normalizedSwipeVelocity(
        _ velocity: CGPoint,
        normal: SIMD2<Float>,
        bounds: CGSize,
        drawableSize: SIMD2<Float>
    ) -> Float {
        guard drawableSize.x > 1 else { return 0 }
        let scaleX = bounds.width > 0 ? drawableSize.x / Float(bounds.width) : 1
        let scaleY = bounds.height > 0 ? drawableSize.y / Float(bounds.height) : 1
        let vxPx = Float(velocity.x) * scaleX
        let vyPx = Float(velocity.y) * scaleY
        return -(vxPx * normal.x + vyPx * normal.y) / drawableSize.x
    }

    /// 统一提取 sRGB RGBA，兼容灰度色（UIColor.white/black）与 Display P3。
    public static func rgbaComponents(of color: UIColor) -> SIMD4<Float> {
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        if color.getRed(&r, green: &g, blue: &b, alpha: &a) {
            return SIMD4(Float(r), Float(g), Float(b), Float(a))
        }
        var white: CGFloat = 1
        if color.getWhite(&white, alpha: &a) {
            let w = Float(white)
            return SIMD4(w, w, w, Float(a))
        }
        return SIMD4(1, 1, 1, 1)
    }

    /// 纤薄真纸卷筒半径（对标 Apple Books）：收紧至 0.050×屏宽，起止柔和收紧，中段纤薄精致立体。
    public static func curlRadius(progress: Float, width: Float) -> Float {
        let p = min(max(progress, 0), 1)
        let base = max(width * 0.050, 1)
        return base * (0.48 + 0.52 * sin(p * .pi * 0.88))
    }

    /// Apple Books 风格真纸惯性程序化卷页曲线（cubic-bezier(0.34, 0.12, 0.54, 1.00)）：
    /// 前段带真实纸张掀角起手惯性（前 45% 时间卷脊从容停留在右半屏，单页更优雅、快翻大半屏呈洁白覆盖），
    /// 过中线后顺势加速利落甩出左边缘，尾段干脆收尾不拖尾。
    public static func programmaticEase(_ rawT: Float) -> Float {
        let t = min(max(rawT, 0), 1)
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }
        let x1: Float = 0.34, y1: Float = 0.12
        let x2: Float = 0.54, y2: Float = 1.00
        let cx = 3 * x1
        let bx = 3 * (x2 - x1) - cx
        let ax = 1 - cx - bx
        let cy = 3 * y1
        let by = 3 * (y2 - y1) - cy
        let ay = 1 - cy - by
        var u = t
        for _ in 0..<5 {
            let x = ((ax * u + bx) * u + cx) * u - t
            let dx = (3 * ax * u + 2 * bx) * u + cx
            if abs(dx) < 1e-5 { break }
            u = min(max(u - x / dx, 0), 1)
        }
        return min(max(((ay * u + by) * u + cy) * u, 0), 1)
    }

    /// Apple Books 卡片推叠滑动时间曲线（归一化临界阻尼弹簧 ω = 5.4）：
    /// 零突跳顺滑起步、中段沉稳推进、尾段柔缓浮落卡位，优雅不发冲。
    public static func slideEase(_ rawT: Float) -> Float {
        let t = min(max(rawT, 0), 1)
        if t <= 0 { return 0 }
        if t >= 1 { return 1 }
        let omega: Float = 5.4
        let norm = 1 - (1 + omega) * exp(-omega)
        let value = 1 - (1 + omega * t) * exp(-omega * t)
        return min(max(value / max(norm, 1e-5), 0), 1)
    }

    /// 书页纸叠滑动进度映射（页码小在上、页码大在下，与 Apple Books 一致）：
    /// - 前翻（forward=true）：上层当前页向左划走露出底层下一页，`deckProgress = 0 → 1`；
    /// - 后翻（forward=false）：上层上一页从左侧向右拉回盖住当前页，`deckProgress = 1 → 0`；
    /// - 边界微拉：直接保留轻拉阻尼位移。
    public static func slideDeckProgress(userProgress: Float, forward: Bool, isBoundaryTug: Bool) -> Float {
        let p = min(max(userProgress, 0), 1)
        if isBoundaryTug || forward { return p }
        return 1 - p
    }

    /// 卡片推叠边缘投影渐入渐出系数：起止 6% 平滑归零，消除首尾硬边跳变。
    public static func slideShadowLift(deckProgress: Float) -> Float {
        let p = min(max(deckProgress, 0), 1)
        let rise = smoothstep(0.0, 0.06, p)
        let fall = smoothstep(0.0, 0.06, 1.0 - p)
        return min(rise, fall)
    }

    /// 推叠滑动模式的上层卡片圆角半径（物理像素），自动贴合设备屏幕圆角（全面屏 iPhone 52pt / 全面屏 iPad 18pt / 直角屏 0pt）。
    public static func slideCornerRadius(size: SIMD2<Float>, scale: Float, hasRoundedBezel: Bool, isPad: Bool) -> Float {
        guard hasRoundedBezel else { return 0 }
        let basePt: Float = isPad ? 18 : 52
        let px = basePt * max(scale, 1)
        let maxPx = min(size.x, size.y) * 0.16
        return min(px, max(maxPx, 0))
    }

    /// 根据自由页边侧与折痕倾角计算指向卷起侧的单位法向（手动抓角支持 ±54° 大幅偏折）。
    public static func creaseNormal(rightSide: Bool, tilt: Float) -> SIMD2<Float> {
        let clamped = min(max(tilt, -0.95), 0.95)
        return rightSide
            ? SIMD2(cos(clamped), sin(clamped))
            : SIMD2(-cos(clamped), sin(clamped))
    }

    /// 计算折痕基准点：progress=0 紧贴起手边，progress=1 超程移出对侧边缘 1.85r，
    /// 即使在 3D 透视放大与圆锥展开下也彻底清除对侧残留卷边。
    public static func creaseOrigin(progress: Float, rightSide: Bool, anchorY: Float, size: SIMD2<Float>, radius: Float) -> SIMD2<Float> {
        let p = min(max(progress, 0), 1)
        let overshoot = radius * 1.85
        let startX: Float = rightSide ? size.x : 0
        let endX: Float = rightSide ? -overshoot : (size.x + overshoot)
        let x = startX + (endX - startX) * p
        return SIMD2(x, anchorY)
    }

    /// 手动拖拽几何映射：
    /// - 水平有效位移驱动 progress（0...1），屏幕中部水平起手平滑线性推进；
    /// - 抓页角斜向拖拽（如右下角往左上拉）自然解锁 ±53°（±0.92 rad）大幅偏折，
    ///   且纵向位移方向与真实翻角物理一致（往上拉增大正倾角、往下拉增大负倾角）。
    public static func dragMetrics(
        from start: SIMD2<Float>,
        to current: SIMD2<Float>,
        rightSide: Bool,
        anchorY: Float,
        size: SIMD2<Float>
    ) -> (progress: Float, tilt: Float) {
        let dx = rightSide ? (start.x - current.x) : (current.x - start.x)
        let dy = start.y - current.y
        let posBias = (anchorY / max(size.y, 1) - 0.5) * 0.52
        // 手指向上斜拉（current.y < start.y）掀起底角 → 正倾角增大；向下斜拉掀起顶角 → 负倾角增大。
        let dyBias = (dy / max(size.y, 1)) * 1.55
        let tilt = min(max(posBias + dyBias, -0.92), 0.92)
        // 纸角粘指投影：仅在存在有效正向横移（dx > 0）时将斜向位移微幅投影到折痕法向，
        // 既缓解大角度斜拖时的纸角滞后，又确保纯纵向拖动（dx <= 0）绝不误推进翻页进度。
        let normalProjection = dx * cos(tilt) + min(abs(dy), dx) * sin(abs(tilt)) * 0.28
        let effectiveDx = dx > 0 ? max(dx, normalProjection) : dx
        let progress = min(max(effectiveDx / max(size.x * 0.85, 1), 0), 1)
        return (progress, tilt)
    }

    /// 根据点击高度估算常规程序化翻页中段的克制自然倾角（参考 Apple Books 常规点击翻页，
    /// 拇指热区约 6°–9° 灵动微斜，大幅偏折留给手动抓角拖拽）。
    public static func programmaticPeakTilt(originYRatio: Float) -> Float {
        let clamped = min(max(originYRatio, 0.15), 0.85)
        return min(max((clamped - 0.5) * 0.50, -0.20), 0.20)
    }

    /// 阴影与透视抬升系数：在 meshProgress 接近 0 或 1 时平滑归零，消除首尾硬跳变。
    public static func shadowLift(meshProgress: Float) -> Float {
        let p = min(max(meshProgress, 0), 1)
        let rise = smoothstep(0.0, 0.18, p)
        let fall = smoothstep(0.0, 0.12, 1.0 - p)
        return min(rise, fall)
    }

    /// 沿折痕轴向的轻量锥化强度参考值（兼容既有调用方）。
    public static func coneTaper(anchorY: Float, height: Float, rightSide: Bool) -> Float {
        let normY = min(max(anchorY / max(height, 1), 0), 1) - 0.5
        let sign: Float = rightSide ? -1 : 1
        return min(max(normY * 0.24 * sign, -0.12), 0.12)
    }

    /// 计算真实可展 3D 圆锥面的顶点坐标与半顶角正弦：
    /// - `dragConeFactor` = 1（手动拖拽）时允许锥顶贴近边界，形成「一端尖细、另一端舒展甩出」的强烈圆锥扭转；
    /// - `dragConeFactor` = 0（常规点击翻页）时保持克制微锥，与 Apple Books 正常点击翻页一致；
    /// - 锥顶严格置于视口四角之外，任意角度（±54°）下均无奇点与撕裂，且 `sinTheta → 0` 连续退化为圆柱。
    public static func coneGeometry(
        origin: SIMD2<Float>,
        normal: SIMD2<Float>,
        anchorY: Float,
        tilt: Float,
        radius: Float,
        size: SIMD2<Float>,
        lift: Float,
        dragConeFactor: Float
    ) -> (apex: SIMD2<Float>, sinTheta: Float) {
        guard lift > 0.001, radius > 0.5, size.x > 1, size.y > 1 else {
            return (.zero, 0)
        }
        let dragBlend = min(max(dragConeFactor, 0), 1)
        let normY = min(max(anchorY / size.y, 0), 1) - 0.5
        let yWeight: Float = 0.70 + (1.55 - 0.70) * dragBlend
        let tiltWeight: Float = 0.45 + (1.15 - 0.45) * dragBlend
        let combinedBias = normY * yWeight + tilt * tiltWeight
        let strength = min(max(abs(combinedBias), 0), 1) * lift
        guard strength > 0.04 else {
            return (.zero, 0)
        }

        // 统一折痕向下单位方向（兼容 LTR / RTL）：
        let rawD = SIMD2<Float>(-normal.y, normal.x)
        let downDir = rawD.y >= 0 ? rawD : -rawD
        let uAxis = combinedBias >= 0 ? downDir : -downDir

        let corners: [SIMD2<Float>] = [
            SIMD2(0, 0),
            SIMD2(size.x, 0),
            SIMD2(0, size.y),
            SIMD2(size.x, size.y)
        ]
        var minProj = Float.greatestFiniteMagnitude
        var maxProj = -Float.greatestFiniteMagnitude
        for c in corners {
            let p = simd_dot(c - origin, uAxis)
            if p < minProj { minProj = p }
            if p > maxProj { maxProj = p }
        }
        let span = max(maxProj - minProj, size.y * 0.5)

        // 二次缓出：手动抓角时一侧迅速收尖、另一侧饱满展开；常规点击仅产生柔和微锥。
        let curve = 1 - (1 - strength) * (1 - strength)
        let minMarginFactor: Float = 1.15 + (0.14 - 1.15) * dragBlend
        let maxMarginFactor: Float = 3.20
        let margin = span * (maxMarginFactor + (minMarginFactor - maxMarginFactor) * curve)
        let apex = origin + uAxis * (minProj - margin)

        let uRef = max(simd_dot(origin - apex, uAxis), margin + span * 0.35)
        let sinTheta = min(max(radius / uRef, 0), 0.16)
        return (apex, sinTheta)
    }

    /// 纸背镜像透墨默认强度（常规单页翻页与手拖）。
    public static let standardBackBleed: Float = 0.16

    /// 实体书脊映射：
    /// - 前翻（forward=true）：卷起当前页从自由边（LTR 右侧 / RTL 左侧）掀走，露出底层下一页，`meshProgress = progress`；
    /// - 后翻（forward=false）：从书脊边把上一页拉回盖在当前页上，底层静止为当前页，`meshProgress = 1 - progress`。
    public static func sheetProgress(userProgress: Float, forward: Bool, isBoundaryTug: Bool) -> Float {
        let p = min(max(userProgress, 0), 1)
        if isBoundaryTug || forward { return p }
        return 1 - p
    }

    private static func smoothstep(_ edge0: Float, _ edge1: Float, _ x: Float) -> Float {
        let t = min(max((x - edge0) / max(edge1 - edge0, 1e-5), 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: - Metal Shader 源码

    public static let shaderSource = """
    #include <metal_stdlib>
    using namespace metal;

    // 真实可展 3D 圆锥卷页着色器（对标 Apple Books）：
    // - 0 <= phi <= pi 段按精确等距圆锥面（无拉伸）绕锥轴卷起，sinTheta → 0 时平滑退化为圆柱；
    // - phi > pi 段沿圆锥顶部母线切平面平铺展开为纸背，C1 连续零自穿模；
    // - 真实透视相机投影呈现上下拱形开口立体感；
    // - 纸背洁白通透、透墨强度随单页/连翻动态控制；三层软阴影随局部锥径自然扩散。

    public struct CurlUniforms {
        float2 viewport;
        float progress;
        float radius;
        float2 origin;
        float2 nDir;
        float4 paper;
        float lift;
        float isUnderlying;
        float taper;
        float mode;
        float2 apex;
        float sinTheta;
        float backBleed;
    };

    public struct VertexIn {
        float2 position [[attribute(0)]];
    };

    public struct VertexOut {
        float4 position [[position]];
        float2 uv;
        float3 normal;
        float phi;
        float localR;
    };

    static float localCurlRadius(float2 p, constant CurlUniforms &u) {
        if (u.sinTheta >= 0.001) {
            float2 dDir = float2(-u.nDir.y, u.nDir.x);
            float uSign = dot(u.origin - u.apex, dDir) >= 0.0 ? 1.0 : -1.0;
            float2 uAxis = dDir * uSign;
            float uCoord = max(dot(p - u.apex, uAxis), 1.0);
            return max(uCoord * u.sinTheta, 1.0);
        }
        return max(u.radius, 1.0);
    }

    static float2 curlPoint(
        float2 p,
        constant CurlUniforms &u,
        thread float3 &normal,
        thread float &phi,
        thread float &z,
        thread float &localR
    ) {
        float2 dDir = float2(-u.nDir.y, u.nDir.x);
        float2 rel = p - u.origin;
        float b = dot(rel, u.nDir);
        normal = float3(0.0, 0.0, 1.0);
        phi = 0.0;
        z = 0.0;
        localR = localCurlRadius(p, u);
        if (b <= 0.0 || u.progress <= 0.0001) {
            return p;
        }
        float sT = clamp(u.sinTheta, 0.0, 0.25);
        if (sT >= 0.001) {
            // 精确可展 3D 圆锥面等距映射：点到圆锥顶点距离 R 严格守恒，文字随曲面自然弯曲旋转无拉伸
            float uSign = dot(u.origin - u.apex, dDir) >= 0.0 ? 1.0 : -1.0;
            float2 uAxis = dDir * uSign;
            float uCoord = max(dot(p - u.apex, uAxis), 1.0);
            float R = sqrt(uCoord * uCoord + b * b);
            float gamma = atan2(b, uCoord);
            float cT = sqrt(max(1.0 - sT * sT, 0.0001));
            localR = max(R * sT, 1.0);
            phi = gamma / sT;
            if (phi <= 3.14159265) {
                float cPhi = cos(phi);
                float sPhi = sin(phi);
                float uPrime = R * (cT * cT + sT * sT * cPhi);
                float bPrime = R * sT * sPhi;
                z = R * sT * cT * (1.0 - cPhi);
                float nU = sT * cT * (1.0 - cPhi);
                float nB = -cT * sPhi;
                float nZ = sT * sT + cT * cT * cPhi;
                float2 nXY = uAxis * nU + u.nDir * nB;
                normal = float3(nXY.x, nXY.y, nZ);
                return u.apex + uAxis * uPrime + u.nDir * bPrime;
            } else {
                float delta = gamma - 3.14159265 * sT;
                float c2T = cT * cT - sT * sT;
                float s2T = 2.0 * sT * cT;
                float cD = cos(delta);
                float sD = sin(delta);
                float uPrime = R * cD * c2T;
                float bPrime = -R * sD;
                z = R * cD * s2T;
                float2 nXY = uAxis * s2T;
                normal = float3(nXY.x, nXY.y, -c2T);
                return u.apex + uAxis * uPrime + u.nDir * bPrime;
            }
        }
        // sinTheta → 0 的纯圆柱连续极限（水平中线平拉）
        float a = dot(rel, dDir);
        float r = max(u.radius, 1.0);
        localR = r;
        phi = b / r;
        if (phi <= 3.14159265) {
            float cPhi = cos(phi);
            float sPhi = sin(phi);
            z = r * (1.0 - cPhi);
            normal = float3(-u.nDir * sPhi, cPhi);
            return u.origin + dDir * a + u.nDir * (r * sPhi);
        } else {
            float extra = b - 3.14159265 * r;
            z = 2.0 * r;
            normal = float3(0.0, 0.0, -1.0);
            return u.origin + dDir * a - u.nDir * extra;
        }
    }

    vertex VertexOut curlVertex(VertexIn in [[stage_in]],
                                constant CurlUniforms &u [[buffer(1)]]) {
        VertexOut out;
        // 网格顶点存的是归一化坐标，卷曲与推叠模型均在像素空间计算。
        float2 pixel = in.position * u.viewport;
        if (u.mode > 0.5) {
            float sign = u.nDir.x >= 0.0 ? 1.0 : -1.0;
            float p = clamp(u.progress, 0.0, 1.0);
            float shiftX = 0.0;
            float zNdc = 0.5;
            if (u.isUnderlying > 0.5) {
                // 底层页（前翻为下一页、后翻为当前页）：随上层页划走从轻微侧偏（10%）柔和浮现归位
                shiftX = sign * u.viewport.x * 0.10 * (1.0 - p);
                zNdc = 0.85;
            } else if (u.taper > 0.5) {
                // 边界橡皮筋轻拉
                shiftX = -sign * u.viewport.x * p;
                zNdc = 0.25;
            } else {
                // 上层页（前翻当前页往左划走 0→-W，后翻上一页从左侧拉回 -W→0；RTL 自动镜像）
                shiftX = -sign * u.viewport.x * p;
                zNdc = 0.25;
            }
            float2 wp = float2(pixel.x + shiftX, pixel.y);
            out.position = float4(wp.x / u.viewport.x * 2.0 - 1.0,
                                  1.0 - wp.y / u.viewport.y * 2.0,
                                  zNdc, 1.0);
            out.uv = in.position;
            out.normal = float3(0.0, 0.0, 1.0);
            out.phi = 0.0;
            out.localR = 1.0;
            return out;
        }
        float3 normal;
        float phi;
        float z;
        float localR;
        float2 wp = curlPoint(pixel, u, normal, phi, z, localR);
        // 真实针孔透视相机投影（z=0 时缩放恒为 1.0 与原生 WebView 像素级一致；
        // 卷起与掀角抬升时呈现 Apple Books 标志性的 3D 上下拱形开口与近大远小立体感）。
        if (z > 0.001) {
            float2 center = u.viewport * 0.5;
            float camZ = max(u.viewport.x * 2.75, 1.0);
            float persp = camZ / max(camZ - min(z, camZ * 0.42), 1.0);
            wp = center + (wp - center) * persp;
        }
        // Metal NDC z：0 近 1 远；卷起（z 越大）越靠近观察者
        float zNdc = 1.0 - clamp(z / (u.viewport.x * 0.85), 0.0, 0.999);
        out.position = float4(wp.x / u.viewport.x * 2.0 - 1.0,
                              1.0 - wp.y / u.viewport.y * 2.0,
                              zNdc, 1.0);
        out.uv = in.position;
        out.normal = normal;
        out.phi = phi;
        out.localR = localR;
        return out;
    }

    static float roundedRectSDF(float2 p, float2 halfSize, float r) {
        float2 q = abs(p) - halfSize + float2(r);
        return length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - r;
    }

    fragment float4 curlFragment(VertexOut in [[stage_in]],
                                 texture2d<float> frontTex [[texture(0)]],
                                 sampler s [[sampler(0)]],
                                 constant CurlUniforms &u [[buffer(1)]]) {
        if (u.mode > 0.5) {
            float4 color = frontTex.sample(s, in.uv);
            float sign = u.nDir.x >= 0.0 ? 1.0 : -1.0;
            float p = clamp(u.progress, 0.0, 1.0);
            float paperLum = dot(u.paper.rgb, float3(0.299, 0.587, 0.114));
            float darkFactor = smoothstep(0.18, 0.0, paperLum);
            float cornerR = clamp(u.radius, 0.0, min(u.viewport.x, u.viewport.y) * 0.25);
            if (u.isUnderlying > 0.5) {
                // 上层滑动页在屏幕空间的圆角矩形投影：阴影与压暗自然环绕上下圆角过渡
                float shiftX = -sign * u.viewport.x * p;
                float2 halfSize = u.viewport * 0.5;
                float2 cardCenter = float2(halfSize.x + shiftX, halfSize.y);
                float dist = max(roundedRectSDF(in.position.xy - cardCenter, halfSize, cornerR), 0.0);
                float dimStrength = mix(0.14, 0.20, darkFactor) * (1.0 - p);
                float tightShadow = exp(-dist / max(u.viewport.x * 0.013, 4.0)) * mix(0.15, 0.24, darkFactor) * u.lift;
                float wideShadow = exp(-dist / max(u.viewport.x * 0.065, 18.0)) * mix(0.12, 0.18, darkFactor) * u.lift;
                color.rgb *= max(1.0 - dimStrength - tightShadow - wideShadow, 0.0);
                return float4(clamp(color.rgb, 0.0, 1.0), color.a);
            }
            // 上层滑动页圆角裁切（对齐 Apple Books / iOS 屏幕圆角，亚像素抗锯齿 alpha 混合）
            float alpha = color.a;
            if (cornerR > 1.0 && p > 0.0001 && u.taper <= 0.5) {
                float2 halfSize = u.viewport * 0.5;
                float2 localPx = in.uv * u.viewport;
                float d = roundedRectSDF(localPx - halfSize, halfSize, cornerR);
                alpha *= smoothstep(0.75, -0.75, d);
                if (alpha <= 0.001) {
                    discard_fragment();
                }
                // 深色主题下沿外露侧圆角切边加 1.5px 极淡微光纸边，纯黑 OLED 下圆角轮廓依然清晰
                if (u.lift > 0.001 && darkFactor > 0.01) {
                    float exposedMask = sign > 0.0 ? smoothstep(0.45, 0.65, in.uv.x) : smoothstep(0.55, 0.35, in.uv.x);
                    float rim = smoothstep(-2.5, -0.5, d) * exposedMask * 0.10 * darkFactor * u.lift;
                    color.rgb = clamp(color.rgb + float3(rim), 0.0, 1.0);
                }
            } else if (u.lift > 0.001 && darkFactor > 0.01 && u.taper <= 0.5) {
                float edgePx = sign > 0.0 ? (1.0 - in.uv.x) * u.viewport.x : in.uv.x * u.viewport.x;
                float rim = smoothstep(2.5, 0.0, edgePx) * 0.09 * darkFactor * u.lift;
                color.rgb = clamp(color.rgb + float3(rim), 0.0, 1.0);
            }
            return float4(color.rgb, alpha);
        }
        float2 pixel = in.uv * u.viewport;
        float2 rel = pixel - u.origin;
        float b = dot(rel, u.nDir);
        float r = max(in.localR, 1.0);

        // 第一层：静止底层页（随圆锥局部半径自然扩散的干净软阴影：紧贴卷脊一侧利落立体，让白纸卷在白底上清晰跃出）
        if (u.isUnderlying > 0.5) {
            float4 color = frontTex.sample(s, in.uv);
            if (b > 0.0 && u.lift > 0.0001) {
                float rLocal = localCurlRadius(pixel, u);
                float d = max(b - rLocal * 0.82, 0.0);
                float tightShadow = exp(-d / max(rLocal * 0.24, 4.5)) * 0.21 * u.lift;
                float wideShadow = exp(-d / max(rLocal * 1.40, 15.0)) * 0.16 * u.lift;
                color.rgb *= max(1.0 - tightShadow - wideShadow, 0.0);
            }
            return color;
        }

        // 第二层：纸张背面（统一方向光哑光漫反射 + 折痕柔影 + 深色主题低透字与微光轮廓）
        if (in.normal.z < 0.0) {
            float3 lightDir = normalize(float3(-0.18, -0.22, 1.0));
            float3 backN = normalize(-in.normal);
            float ndotl = max(dot(backN, lightDir), 0.0);
            float diffuse = 0.90 + 0.10 * pow(ndotl, 0.85);
            float creaseShade = mix(0.925, 0.995, smoothstep(1.5708, 3.25, in.phi));
            float farFade = 1.0 - 0.015 * smoothstep(3.40, 16.0, in.phi);
            float backTone = creaseShade * farFade * diffuse;
            float3 paper = u.paper.rgb;
            float paperLum = dot(paper, float3(0.299, 0.587, 0.114));
            float darkFactor = smoothstep(0.16, 0.0, paperLum);
            // 纯黑 / 极暗主题下把纸背底色微微抬至炭灰，并收敛透墨避免脏污鬼影
            float3 backPaper = mix(paper, max(paper, float3(0.085, 0.085, 0.095)), darkFactor);
            float bleed = clamp(u.backBleed, 0.0, 0.35) * mix(1.0, 0.35, darkFactor);
            float3 base;
            if (bleed > 0.001) {
                float3 through = frontTex.sample(s, in.uv).rgb;
                base = mix(backPaper, through, bleed) * backTone;
            } else {
                // 快速连续翻页时呈洁净纯纸背，无镜像重影干扰
                base = backPaper * backTone;
            }
            // 丝滑纸脊高光与夜间折痕边缘微光（Rim Light），纯黑 OLED 下 3D 弧顶轮廓清晰可辨
            float crestSpec = 0.038 * exp(-pow((in.phi - 2.05) / 0.55, 2.0)) * (1.0 + 1.15 * darkFactor);
            float darkRim = pow(1.0 - clamp(abs(backN.z), 0.0, 1.0), 2.8) * 0.065 * darkFactor;
            base += float3(crestSpec + darkRim);
            // 纸张外缘与纸角 2px 极淡厚度反光
            float edgeX = min(in.uv.x, 1.0 - in.uv.x) * u.viewport.x;
            float edgeY = min(in.uv.y, 1.0 - in.uv.y) * u.viewport.y;
            float edgeDist = min(edgeX, edgeY);
            float rim = smoothstep(2.5, 0.0, edgeDist) * (0.03 + 0.06 * darkFactor);
            base += float3(rim);
            return float4(clamp(base, 0.0, 1.0), 1.0);
        }

        // 第三层：卷曲页正面（常规单页显示完整正文；高频快翻/退场叠页平滑淡为洁净纯纸面，对齐 Apple Books；
        // 平铺区接收翻起纸背前缘的悬空软投影；卷曲段保持轻盈亮洁真纸过渡）
        float frontBlank = clamp(u.taper, 0.0, 1.0);
        float4 color;
        if (frontBlank >= 0.999) {
            color = float4(u.paper.rgb, 1.0);
        } else if (frontBlank > 0.001) {
            color = mix(frontTex.sample(s, in.uv), float4(u.paper.rgb, 1.0), frontBlank);
        } else {
            color = frontTex.sample(s, in.uv);
        }
        if (u.progress <= 0.0001) {
            return color;
        }
        if (b <= 0.0) {
            // 沿 +nDir 求当前扫描线到视口边界的精确距离，计算纸背前缘实际投影位置
            float tMax = 1e6;
            if (u.nDir.x > 1e-4) tMax = min(tMax, (u.viewport.x - pixel.x) / u.nDir.x);
            else if (u.nDir.x < -1e-4) tMax = min(tMax, -pixel.x / u.nDir.x);
            if (u.nDir.y > 1e-4) tMax = min(tMax, (u.viewport.y - pixel.y) / u.nDir.y);
            else if (u.nDir.y < -1e-4) tMax = min(tMax, -pixel.y / u.nDir.y);
            float maxB = max(b + max(tMax, 0.0), 0.0);
            float flapExtent = max(maxB - 3.14159265 * r, 0.0);
            float distPastFlap = max(-(b + flapExtent), 0.0);
            float flapShadow = exp(-distPastFlap / max(r * 1.18, 14.0)) * 0.17 * u.lift;
            float contactShadow = exp(-distPastFlap / max(r * 0.24, 5.0)) * 0.13 * u.lift;
            color.rgb *= max(1.0 - flapShadow - contactShadow, 0.0);
        } else {
            float3 lightDir = normalize(float3(-0.18, -0.22, 1.0));
            float3 frontN = normalize(in.normal);
            float ndotl = max(dot(frontN, lightDir), 0.0);
            float diffuse = 0.87 + 0.13 * pow(ndotl, 0.85);
            float creaseAO = mix(0.92, 1.0, clamp(abs(frontN.z), 0.0, 1.0));
            float frontSpec = 0.032 * exp(-pow((in.phi - 1.32) / 0.45, 2.0));
            color.rgb *= diffuse * creaseAO;
            color.rgb += float3(frontSpec);
        }
        return float4(clamp(color.rgb, 0.0, 1.0), color.a);
    }
    """
}
