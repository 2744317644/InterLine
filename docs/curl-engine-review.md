# 卷页引擎代码审查记录

> **历史归档（CR-503）**：本文为 2026-12-28 的静态审查留档，其中引用的 `PageCurlPager.swift`、`EpubFeature/Reader/MetalCurlPager.swift` 等旧路径已迁移至 `Packages/Sources/CurlEngine/`，部分结论与当前实现不符。请以 `docs/code-review-2027-01-fix-checklist.md` 与现行源码为准，勿直接按本文行号定位。

> 审查对象：行间 InterLine 的卷页（page curl）引擎
> 审查日期：2026-12-28
> 状态：**仅代码审查，未编译、未真机实测**（审查环境为 Windows，无 Xcode / Metal 运行环境）。所有结论来自静态阅读，下方每条都给出了位置与验证方式，修复前建议按「验证方式」实测确认。

## 审查范围

| 文件 | 角色 |
| --- | --- |
| `Packages/Sources/EpubFeature/Reader/MetalCurlPager.swift` | 自研 Metal 卷页渲染器（页角锥形卷曲、弹簧/定时动画、快照纹理、shader） |
| `Packages/Sources/EpubFeature/Reader/PageCurlPager.swift` | 系统 `UIPageViewController(.pageCurl)` 版卷页，含横向拖动兜底 |
| `Packages/Sources/EpubFeature/Reader/CurlDiagnostics.swift` | 卷页诊断日志（开关、落盘、2MB 轮转） |
| `Packages/Sources/EpubFeature/Reader/ReaderViewModel.swift` | 卷页与阅读器的集成：快照捕获、提交、预取、翻页串行化、降级自愈 |
| `Tests/CurlEngineTests.swift` | 现有回归测试（shader 编译、空白检测、离屏渲染帧、捕获时序门） |

## 问题总览

| 编号 | 严重度 | 问题 | 主要位置 |
| --- | --- | --- | --- |
| P0-1 | 高 | 纹理 sRGB / drawable 非 sRGB，页面内容整体偏暗 | `MetalCurlPager.swift:299`、`:151`、`:902` |
| P0-2 | 高 | 程序化翻页提交方向读错状态，可反向提交 | `MetalCurlPager.swift:438`、`:716`、`:488` |
| P1-3 | 中高 | `isBlank` 误判合法空白页，引擎降级并空转重试 | `MetalCurlPager.swift:329`、`ReaderViewModel.swift:525` |
| P1-4 | 中高 | `PageCurlPager` 缺少「不盖空白页」保护，捕获失败即白屏盖书 | `ReaderViewModel.swift:273`、`PageCurlPager.swift:63` |
| P2-5 | 中 | 每次刷新都重光栅化未变一侧的邻居，主线程开销 + 内存翻倍 | `ReaderViewModel.swift:482`、`:553` |
| P2-6 | 中 | 松手瞬间折痕方向跳变（手指位置被参数轨迹覆盖） | `MetalCurlPager.swift:616`、`:368` |
| P2-7 | 中 | 卷筒多重缠绕；背面透字按页面中线镜像而非折痕线 | `MetalCurlPager.swift` shader、`:867` |
| P2-8 | 中 | 手势转场进行中可能被刷新打断，甩页丢失 | `ReaderViewModel.swift:465`、`MetalCurlPager.swift:204` |
| P3-9 | 低 | 着色器每次安装都运行时重编译 | `ReaderViewModel.swift:268`、`MetalCurlPager.swift:131` |
| P3-10 | 低 | 降级态（当前纹理缺失）下拖拽仍会提交翻页 | `MetalCurlPager.swift` `handlePan` |
| P3-11 | 低 | 看门狗固定 1500ms，不随时长缩放 | `MetalCurlPager.swift:413`、`PageCurlPager.swift` |
| P3-12 | 低 | `rotate` 的 RTL 分支逐字重复（死代码） | `MetalCurlPager.swift:254` |

---

## P0-1 纹理 sRGB / drawable 非 sRGB，页面内容整体偏暗

**位置**
- `MetalCurlPager.swift:299`：页面纹理 `pixelFormat: .bgra8Unorm_srgb`
- `MetalCurlPager.swift:151`：渲染管线 `colorAttachments[0].pixelFormat = .bgra8Unorm`
- `MetalCurlPager.swift:902`：`metalLayer.pixelFormat = .bgra8Unorm`，且未设置 `colorspace`

**根因**
采样 sRGB 纹理时 Metal 会把值解码成线性空间；而写入非 sRGB 的颜色附件时不会再编码回去，`CAMetalLayer.colorspace` 为 nil 时也不做色彩匹配。整条链路只做了 sRGB→线性，没有回程。

**影响**
- 黑字白底看不出差异，但中灰、抗锯齿文字边缘、图片、插图会明显变暗。
- 背面着色把 sRGB 编码的 `paper` 与线性的 `through` 混合（`MetalCurlPager.swift:867` 附近），混合比例失真。

**建议修法（二选一）**
- A（推荐）：页面纹理改为 `.bgra8Unorm`，与 drawable 一致；着色里的明暗乘法本来就是按 gamma 空间写的。
- B：drawable 与管线改为 `.bgra8Unorm_srgb`，同时把 `paper` / `clearColor` 转成线性值。

**验证方式**
用中灰纯色页做一次离屏渲染往返，断言读回亮度与源值偏差在几个色阶内；真机对比同一页开/关卷页的截图。

**现有测试盲区**
`debugRenderFrame` 的读回目标同样是 `.bgra8Unorm`，且只断言粗阈值（红/蓝/纸白占比），无法发现偏暗。

---

## P0-2 程序化翻页提交方向读错状态

**位置**
- `MetalCurlPager.swift:438`：`onCommitTurn?(curlForward ?? true)`
- `MetalCurlPager.swift:716`：`let forward = curlForward ?? false`（挑选底层纹理）
- `MetalCurlPager.swift:488` / `:506` / `:538`：`handlePan` 的 `.changed` / `.ended` / `.cancelled` 分支在 `.timed` 动画期间显式 `curlForward = nil`

**根因**
程序化翻页的方向已经存在 `.timed` 动画的 `commitDirection` 里，但收尾（`finishProgrammaticTurn`）与渲染（`render`）读的是可被手势清空的 `curlForward`。代码本身预期「程序化翻页期间会收到手势事件」（三个分支专门处理了这种情况），但这条路径上的方向落到默认值。

**影响**
程序化翻页期间收到手势事件时：提交方向恒为 `forward`、渲染揭示的底层页恒为 `backward`。向后翻会被提交成向前翻，快照轮转与真实导航一起跑偏，页面位置与画面不一致。

**触发窗口**
需要 `animateTurn` 在 `progress < 0.001` 时被接受：拖拽刚开始（手指几乎在页角）时按下音量键或触发自动翻页。窗口窄，但一旦发生是方向性错误。

**建议修法**
`finishProgrammaticTurn` 与 `render()` 都改为读取 `.timed` 动画里保存的方向（或新增一个专用的 `programmaticDirection` 状态），不再依赖 `curlForward`。

**验证方式**
单测：发起向后程序化翻页，动画期间注入一次 pan `.changed` 事件，断言最终提交方向为向后。

---

## P1-3 `isBlank` 误判合法空白页，引擎降级并空转重试

**位置**
- `MetalCurlPager.swift:329` `isBlank`：`MetalCurlPager.swift:341` 用 `.none` 最近邻把整页采成 32×32（仅 1024 个采样点），判定条件为「亮度极差 < 3 且最暗值 > 200」
- `MetalCurlPager.swift:208` / `:265`：纹理为 nil 时隐藏 Metal 层
- `ReaderViewModel.swift:525`：`degraded` 判定，跳过邻居往返导航
- `ReaderViewModel.swift:499-507`：当前页快照缺失时退避自愈，最多 8 次（延迟 0.3×n，合计约 11 秒）

**根因**
最近邻采样只取 1024 个点，只要都没落在墨迹上且都近白，就判为「未渲染画面」。合法内容与捕获失败被混为一谈。

**影响**
- 章节间的空白页、只有一行字的扉页、大片留白的插图页会被判空白 → Metal 层隐藏、降级、约 11 秒空转重试后放弃。
- 若空白页是**邻居**：该方向没有目标纹理，`canAnimateTurn` 为假，这一方向没有卷页动画，退化为直接翻页。

**建议修法**
区分「捕获什么都没画出来」与「这页本来就是白的」：
- 只对 `drawHierarchy` 兜底路径做空白判定，命中 `layer.contents` 时不判；
- 或加密采样 / 改用区域均值（盒式滤波）而非单点最近邻；
- 或直接依赖 `captureCurlPageView` 已有的 `isLoading` 门（`ReaderViewModel.swift:642`）。

---

## P1-4 `PageCurlPager` 缺少「不盖空白页」保护

**位置**
- `ReaderViewModel.swift:273`：安装时统一 `pager.setCurrent(view: nil)`
- `PageCurlPager.swift:63` `setCurrent`：`currentVC.pageView` 为 nil 时不隐藏任何视图
- 对照：`MetalCurlPager.swift:208` / `:265` 在纹理缺失时 `metalView.isHidden = true`

**影响**
首次捕获成功之前（视图未上窗 / WebView 仍在加载 / 捕获持续失败），系统引擎用一个纯画布色的空页盖住 navigator，读者看到白屏；Metal 引擎则隐藏自己露出真实正文。`reading.curl.metal = false` 的对照模式下差异最明显。

**建议修法**
在 `PageCurlPager` 侧镜像同一保护：`needsCurrent` 为真时隐藏 `controller.view`（或先不覆盖 navigator，首个快照到达后再挂载）。

---

## P2-5 每次刷新都重光栅化未变一侧的邻居

**位置**
- `ReaderViewModel.swift:482`：`let retained = pager.suspendNeighbors()`
- `MetalCurlPager.swift:240` `suspendNeighbors` → `clearNeighbors()`：连带丢弃纹理
- `ReaderViewModel.swift:553-554`：`pager.setNext(needNext && !degraded ? nextView : retained.next)`（`setPrevious` 同理）

**根因**
`suspendNeighbors` 只返回视图、丢掉纹理；结尾把保留的视图重新 `setNext/setPrevious` 时，`makeTexture` 会再跑一次整页 `CGContext` 绘制 + 上传。只缺一侧的刷新也要为另一侧付这份主线程开销。

**影响**
- 每次 `makeTexture` 分配 `宽×高×4` 临时数组（1179×2556 设备约 12MB），外加整页绘制与上传，全部在主线程。
- 三个纹理 + 三个保留的 `UIImageView` 让每页位图存了两份，大屏设备上这一层约 75MB。

**建议修法**
让 `suspendNeighbors` 连纹理一起保留（或给 pager 增加「只清一侧」的接口），只重捕真正需要重捕的一侧；视图与纹理的生命周期对齐，避免同一页存两份位图。

---

## P2-6 松手瞬间折痕方向跳变

**位置**
- `MetalCurlPager.swift:616`：弹簧分支用 `curlFinger = fingerPath(progress, corner: curlCorner, size: drawableSize, arc: true)` 覆盖手指位置
- `MetalCurlPager.swift:368` `fingerPath`：水平扫过 + 中段拱起的参数轨迹

**影响**
用户斜着捏页角拖拽（最常见的卷页手势）时，一松手折痕角度就从实际拖拽方向跳到水平轨迹上，观感上是明显的顿挫。

**建议修法**
保留松手时的实际手指方向，只沿该方向插值距离；或从松手位置平滑过渡到参数轨迹。

---

## P2-7 卷筒多重缠绕；背面透字镜像轴不对

**位置**
- `MetalCurlPager.swift` shader `curlPoint`：`phi = b / r`，`r` 随进度缩小，中段 `phi` 可达约 3.5π
- `MetalCurlPager.swift:867`：`float2 muv = float2(1.0 - in.uv.x, in.uv.y)`

**影响**
- 网格绕卷筒超过一整圈；超过 3π/2 后 `normal.z` 重新为正，`isBack` 判成正面，卷筒内侧可能露出一条正面内容。
- 透字按页面竖直中线镜像，几何上应按折痕线镜像，因此只有折痕正好在页面中线时才对。

**建议修法**
对 `phi` 做上限钳制或折叠网格；透字改为按折痕线镜像（用 `nDir` 反射 `uv`）。两者都只影响观感，不影响翻页正确性。

---

## P2-8 手势转场进行中可能被刷新打断

**位置**
- `ReaderViewModel.swift:465` `refreshCurlSnapshots`：未检查 pager 是否正在手势转场中
- `MetalCurlPager.swift:204` `setCurrent`：重置 `progress` / `animation`，静默取消进行中的弹簧（不发 `onTurnInterrupted`）
- `PageCurlPager.swift:63` `setCurrent`：直接 `setViewControllers`，会换掉正在卷的 VC
- `ReaderViewModel.swift:586` `scheduleCurlResyncIfNeeded`：120ms 防抖，容易与拖拽撞上

**影响**
窗口很窄（需要一次 resync 恰好落在拖拽期间），但表现是甩页丢失、页面突然弹回。

**建议修法**
`refreshCurlSnapshots` 增加「pager 正在手势/弹簧转场」的判定并延后；Metal 侧取消弹簧时补发 `onTurnInterrupted` 或至少让 pager 暴露转场中状态。

---

## P3-9 着色器每次安装都运行时重编译

**位置**
- `ReaderViewModel.swift:268`：`MetalCurlPager.make()`
- `MetalCurlPager.swift:131` `make()`：每次 `device.makeLibrary(source:)` + 管线/深度状态/网格缓冲全部重建

**影响**
`updateCurlPager` 挂在 `applyInteractionSettings` 上，只要发生重装（parent 变化）就要在主线程重编一次 shader。

**建议修法**
把 `MTLLibrary` / 管线状态 / 顶点索引缓冲做静态缓存（按 device 缓存），`make()` 只创建视图与手势。

---

## P3-10 降级态下拖拽仍会提交翻页

**位置**
`MetalCurlPager.swift` `handlePan` `.began`：`curlForward` 仅由 `targetTexture(forward:)` 决定，未检查 `currentTexture`；`render()` 在「no current texture」时直接返回，什么都不画。

**影响**
当前纹理缺失、邻居纹理存在时，拖拽没有任何画面反馈，但 `.ended` 照样弹簧提交翻页。

**建议修法**
`.began` 的判定加上 `currentTexture != nil`，降级时直接走 `onFallbackSwipe`。

---

## P3-11 看门狗固定 1500ms

**位置**
- `MetalCurlPager.swift:413-418`
- `PageCurlPager.swift` `animateTurn` 内的看门狗

**影响**
不随 `duration` 缩放，也不区分「display link 停了」与「主线程被预取自身的捕获工作卡住」。触发后按中断收尾并恢复位置。当前 0.45s / 0.18s 的时长余量足够，风险低。

**建议修法**
按 `duration` 加余量计算超时；或记录动画是否已推进过帧，区分「完全没动」与「卡住」。

---

## P3-12 `rotate` 的 RTL 分支逐字重复

**位置**
`MetalCurlPager.swift:254` / `:257`：`rotate` 里 `if isRTL` 的两个分支完全相同（`next/previous` 是逻辑命名而非物理左右），`backward` 分支同理。

**影响**
不影响行为，但容易让人误以为 RTL 有特殊处理。

**建议修法**
合并分支，加注释说明 `next/previous` 为逻辑方向。

---

## 现有设计中做得好的地方

- `CurlPaging` 协议把快照捕获、提交、预取对两套引擎完全屏蔽，引擎可互换。
- 手势提交的真实翻页用 `curlCommitTask` 串行；程序化翻页用 ticket + generation 防止迟到回调覆盖新状态。
- 两套引擎都有次号 + 看门狗，避免翻页 continuation 永久挂起。
- Metal 侧降级时不做往返导航，避免真实页面来回跳动；宁可露出真实页也不盖白图。
- `PageCurlPager` 的兜底 pan 只在对应方向邻居缺失时放行，避免一次拖动翻两页。
- `CurlDiagnostics` 有开关、落盘与 2MB 轮转，不无限增长。

## 建议修复顺序

1. **P0-1、P0-2**：画面正确性与方向正确性，改动都只有几行，优先。
2. **P1-3、P1-4**：降级判定，决定「哪些页面没有卷页动画 / 会白屏盖书」。
3. **P2-5、P2-6**：能明显感觉到的流畅度与手感收益。
4. **P2-7、P2-8、P3-9 ~ P3-12**：攒一批一起清理。

## 建议补充的测试

| 目的 | 断言 |
| --- | --- |
| 挡住 P0-1 | 中灰纯色页经 `debugRenderFrame` 往返后，亮度与源值偏差在几个色阶内 |
| 挡住 P0-2 | 向后程序化翻页期间注入 pan `.changed` 事件，最终提交方向仍为向后 |
| 挡住 P1-3 | 合法空白页（有少量文字或纯白）不应被判为空白 / 不应进入降级 |
| 挡住 P1-4 | 首次捕获失败时，卷页层不得遮住 navigator 视图 |
| 挡住 P2-5 | 只缺一侧邻居的刷新，另一侧不得重新光栅化 |
