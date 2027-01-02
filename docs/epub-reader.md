# EPUB 电子书阅读器模块（`Packages/Sources/EpubFeature/`）

> **返回总文档**：[DEVELOPMENT.md](../DEVELOPMENT.md)

本文档说明基于 Readium Swift Toolkit `3.11.1` 构建的 EPUB 阅读引擎、样式注入管线、手势/进度控制、Apple Books 风格阅读设置流，以及自研 Metal 交互式卷页引擎（独立模块 `Packages/Sources/CurlEngine/`，EPUB 侧协调代码位于 `Packages/Sources/EpubFeature/Reader/Engine/Curl/`）的设计要点。

---

## 1. 核心架构与数据流

```mermaid
flowchart LR
    Screen["ReaderScreen (SwiftUI)"] --> VM["ReaderViewModel (@Observable @MainActor)"]
    VM --> Host["NavigatorHostController (UIKit)"]
    Host --> Readium["EPUBNavigatorViewController"]
    Host --> Curl["MetalCurlPager"]
    VM --> Settings["ReaderSettingsStore"]
    VM --> Session["ReadingSession / SwiftData"]
```

- **二级目录分层**：
  - `Packages/Sources/EpubFeature/Reader/ReaderScreen.swift`：全屏阅读入口，协调引擎视口、HUD 与设置弹窗。
  - `Packages/Sources/EpubFeature/Reader/Engine/`：Readium 托管与位置桥接（`NavigatorContainer.swift`、`Book+Readium.swift`）、核心状态与生命周期（`ReaderViewModel.swift`）、整页底色与章节分页协调器（`PageCanvasCoordinator.swift`）、连点翻页队列协调器（`TurnQueueCoordinator.swift`）、翻页/书签/预览文本（`ReaderViewModel+Navigation.swift`）、目录索引与当前章定位（`ReaderContentsIndex.swift`）、下滑阅读越界垂直切章（`ScrollChapterTransition.swift`）、章尾空白页防护（`TrailingBlankPageGuard.swift`）、样式与排版注入（`EastAsianCSS.swift`、`PublisherPanel.swift`、`ImageCentering.swift`、`ImportedFont+Readium.swift`）以及 EPUB 侧卷页协调子目录 `Engine/Curl/`（`CurlSyncCoordinator.swift`、`ReaderViewModel+Curl.swift`；卷页引擎本体位于 `Packages/Sources/CurlEngine/`，`ImportedFont.swift` 位于 `Packages/Sources/InterLineCore/ImportedFont.swift`）。
  - `Packages/Sources/EpubFeature/Reader/Controls/`：偏好模型与 Apple Books 风格设置流（`ReaderSettings.swift`、`ReaderSettingsFlow.swift`、`ReaderCustomizeSheet.swift`、`ReaderSettingsComponents.swift`、`ReaderQuickSettings.swift`、`ReaderSettingsView.swift`、`ReadingOptionPicker.swift`）、HUD（EPUB 侧包装 `ReaderHUD.swift`，共享视图 `ReadingHUD.swift` 与设置模型 `ReadingHUDSettings.swift` 位于 `Packages/Sources/InterLineCore/`）、目录（`TableOfContentsView.swift`）与脚注弹窗（`FootnotePopupView.swift`）。
  - `Packages/Sources/EpubFeature/Service/`：EPUB 解析与导入/导出服务（`ReadiumService.swift` 纯本地 `AssetRetriever` + `PublicationOpener` 解析栈、`BookImporter.swift` 按分区 SHA-256 去重导入与封面提取、`EPUBWordCounter.swift` 后台字数统计、`EPUBMetadataExporter.swift` 带元数据导出；导入入库链路与 `ImportDiagnostics` 职责详见 [书架、详情与数据层](shelf-and-library.md)）。

---

## 2. 排版更新边界与页面布局

1. **热提交 vs 重建 Navigator**：
   - 字号、主题色、自定义配色、行距、字间距、段落间距、对齐、页边距、分页/滚动切换均优先走 `navigator.submitPreferences(...)` 实时热更新，无需重载页面；卷页模式下 `applyPreferences()` 与 `syncContentInsets()` 会立即撤下旧快照露出实时画面，防抖 220ms 后重捕三页纹理。
   - **常规偏好变更中仅当** `isCJKStyleEnabled`、`usePublisherStyles` 或 `importedFont` 发生变化时，才重建 `EPUBNavigatorViewController` 并精准恢复当前 `Locator`，确保已预加载章节与后续章节的 CSS/字体注入完全一致（另有 **2 条非偏好自愈重建路径**：后台回前台且窗口尺寸较切后台前变化时 `scenePhaseChanged` 触发 `rebuildNavigator`；回前台 `recoverTerminatedWebViewsIfNeeded` 检测到活动 `WKWebView` 内容进程终止（`!isLoading && url == nil`）时重建恢复）。
2. **上下边距与画布同步**：
   - 底部 HUD 显示开关或上下边距变化时，`ReaderScreen` 触发 `ReaderViewModel.syncContentInsets()`，直接更新 `navigator.additionalSafeAreaInsets`（零重建、无闪烁、无底部多余留白）。
   - `applyCanvasColor`（位于 `PageCanvasCoordinator`）仅修改包含 `WKWebView` 的严格祖先容器底色，绝不给 iOS 26 `UIScrollView` 内部浮层/边缘效果兄弟视图涂不透明色，彻底防止后台返回后正文空白；`ReaderViewModel` 同时记录 `lastAppliedSystemIsDark` 并配合 `pendingAppearanceUpdate` 过滤 iOS 后台切屏快照触发的虚假深浅色翻转。
3. **专项渲染增强（位于 `Engine/`）**：
   - **`EastAsianCSS.swift` & `Packages/Sources/EpubFeature/Resources/cjk.css`**：限定 `:lang(zh*)/:lang(ja)` 的东亚排版规则（避头尾、两端对齐、首行缩进排除标题/图注/居中段、着重号代替中文斜体同时保护西文斜体、防图片溢出与图文防跨页截断）。
   - **`PublisherPanel.swift`**：识别出版商彩底/红底/黑底面板并在分页边界处自然延伸至整页背景，避免半截色块割裂；`documentEnd` 仅在明确探测到特殊底色时早报（避免普通页与延迟样式章双发消息），`ReaderViewModel` 预缓存排序后的全书路径并推迟 120Hz 翻页动画期间的 `pageBackground`（`@Observable` 存储属性）/ 隐藏态工具栏深浅色重建，杜绝特殊背景页翻页掉帧。
   - **`ImageCentering.swift`**：流式 EPUB 的纯图片章节自动水平垂直居中；深色模式下智能检测并提亮大面积透明插画中的深色线条。
   - **`Packages/Sources/InterLineCore/ImportedFont.swift` & `ImportedFont+Readium.swift`**：管理用户导入的 TTF/OTF 自定义字体（前者位于 InterLineCore，负责沙盒落盘与 CoreText 预览注册；后者位于 `Engine/`，负责 Readium `fontFamily` 注入）。

---

## 3. 阅读交互、目录、脚注与设置面板（`Controls/`）

| 文件 | 职责说明 |
| --- | --- |
| `ReaderScreen.swift` | 全屏阅读主容器：协调阅读画面、HUD、悬浮顶/底栏（`ReadingBar` 使用 `GlassToolbar` 统一玻璃采样）、自动翻页循环、亮度/竖屏锁修饰器（`.readingBrightness()` / `.readingOrientationLock()`）、ZStack 隐藏音量键视图（`VolumeKeyControl`）与原生从下往上 `.sheet` 弹窗。 |
| `Controls/ReaderSettings.swift` | 排版偏好模型 `ReaderSettings`（Codable + 颜色模式/自动夜间/周边环境亮度解析 + 6 大主题预设）与 `ReaderSettingsStore`（管理全局 `reader.settings.v2` 与本书 `readingPreferences`；切换 `setIndependent` 在 Store，「重置」由 `ReaderSettingsFlow` 视图层生成默认配置后写回）。 |
| `Controls/ReaderSettingsFlow.swift` | 一级原生 `Menu`（`ReaderQuickMenu`）与二级「主题与设置」弹窗（1:1 复刻 Apple Books：字号「小 \| 大」胶囊与档位圆点、翻页动画与颜色模式双菜单、亮度滑块、3×2 主题预设卡与「自定义」入口）。 |
| `Controls/ReaderCustomizeSheet.swift` | 全高 `.large`「自定义主题」弹窗（`ReaderCustomizeSheetContainer` & `ReaderCustomizeSettingsView`）：透明导航栏 + 顶部固定实时正文预览 + 合并后的字体/排版/页面卡片设置（手势统一归入全局设置）。 |
| `Controls/ReaderSettingsComponents.swift` | 自定义主题复用原语：原生 `UILabel` + `NSParagraphStyle` 正文预览（`CustomizePreviewParagraph`）、Apple Books 滑块前置图标、内置与导入字体统一选择页（`ReaderFontPickerView`）。 |
| `Controls/ReaderQuickSettings.swift` / `ReadingOptionPicker.swift` / `ReaderSettingsView.swift` | 通用阅读控件（主题色卡、字号控制、字体胶囊、选项器与导入字体管理），供全局电子书设置页等复用。 |
| `Controls/ReaderHUD.swift`（Epub 侧包装 `ReaderHUD`） & `Packages/Sources/InterLineCore/ReadingHUD.swift` / `Packages/Sources/InterLineCore/ReadingHUDSettings.swift` | 沉浸式底部状态行（进度/电量/时间）与状态栏显示策略设置；共用部分已下沉 `InterLineCore`，电子书与漫画共享。 |
| `Controls/TableOfContentsView.swift` & `Engine/ReaderContentsIndex.swift` | 原生 `.sheet` 目录与书签页（无目录时自动回退 spine）：层级目录树折叠/展开（`collapsedIDs`）、当前章自动计算与高亮定位（`ReaderContentsIndex.currentEntry` + `ScrollViewReader`）、顶部原生胶囊分段控件「章节 / 书签」切换与书签点击跳转/删除。 |
| `Controls/FootnotePopupView.swift` | 拦截 `shouldNavigateToNoteAt`，以纯离线受限 CSP `WKWebView` 弹窗展示脚注并支持一键跳转原文。 |
| `Packages/Sources/InterLineCore/ReaderControls.swift` | 底部紧凑进度条（`DragGesture(minimumDistance: 4)` 判定横向拖动意图后超过阈值即跟手、拖动时轨道放大、松手直入沉浸模式），气泡 `ScrubPopover` 采用 1×1 透明 `anchorView + sourceRect = .null`、动态边缘贴合箭头与 `hosting.view.backgroundColor = .clear`。 |

---

## 4. 交互式 Metal 翻页引擎（`Packages/Sources/CurlEngine/`）

卷页与滑动模式下平时保持**空闲透传**（隐藏 Metal 层但保留三张 GPU 纹理温热驻留），横向拖拽或点击翻页第 0 帧零延迟唤醒 Metal 动画（`.curl` 为实体书脊 3D 卷页，`.slide` 为 Apple Books 书页纸叠滑动：前翻当前页在上层向左划走、底层下一页带切边投影与微视差浮现提亮，后翻上一页从左侧拉回盖住当前页），真实翻页（`navigator.goForward/Backward`）与邻居预捕获在遮罩态下静默完成。

| 文件 | 职责说明 |
| --- | --- |
| `Packages/Sources/CurlEngine/CurlGeometry.swift` | 纯几何数学、坐标/速度归一化、实体书脊前/后翻与卡片推叠进度映射、Apple Books 卷页/推叠响应曲线、锥化参数与内嵌 Metal Shader 源码（无状态，便于单测直接验证）。 |
| `Packages/Sources/CurlEngine/CurlPhysicsState.swift` | 纯 Swift 卷页物理步进器（无 UIKit 依赖）：封装提交/回弹阻尼弹簧刚度/阻尼计算、状态积分（`CurlSpringPhysicsState`）与退场叠页惯性步进（`CurlRetiringPhysicsState`），便于确定性单元测试。 |
| `Packages/Sources/CurlEngine/CurlMetalRenderer.swift` | Metal 渲染管线、动态 4x/2x/1x MSAA（Apple GPU `.memoryless` 零显存）、Mipmap + 8x 各向异性过滤采样器、72×96 卷曲网格与 2 三角形静止/推叠平面缓冲、后台执行守卫（`MetalExecutionGuard`）、温控/低电量/高刷自适应档位（`CurlQualityProfile`）、非阻塞三缓冲信号量与离屏回归渲染钩子（电子书与漫画共用）。 |
| `Packages/Sources/CurlEngine/MetalCurlPager.swift` | 自研 Metal 交互式翻页控制器（支持 `.curl` 卷页与 `.slide` Apple Books 卡片推叠无缝热切换）：手势状态机（支持 `canBeginDrag` 缩放拦截与选字手柄放行）、实体书脊与卡片推叠双模式调度、空闲透传显隐管理、120Hz `CADisplayLink` 弹簧/定时动画与边界软弹簧回弹。 |
| `Packages/Sources/EpubFeature/Reader/Engine/Curl/CurlSyncCoordinator.swift` | 卷页同步与预捕获状态机：独占管理取消令牌 `captureToken`、代次 `turnGeneration`、票据 `turnTicket`、预取任务、遮罩守卫与退避自愈计数。 |
| `Packages/Sources/EpubFeature/Reader/Engine/Curl/ReaderViewModel+Curl.swift` | 宿主协同层：快照合成、程序化并行预取、往返预捕获与视口锚点校验、遮罩态统一同步（`syncCurlMaskingState`）、手势提交防竞态、视觉变更实时失效重捕与遮罩期链接/脚注点击透传。 |
| `Packages/Sources/CurlEngine/CurlDiagnostics.swift` | 卷页诊断日志薄封装（`CurlLog`），转发至统一诊断日志 `DiagnosticsLog`。 |

```mermaid
flowchart LR
    Idle["静止阅读（Metal 隐藏透传原生 WebView，三张纹理温热驻留）"] --> Drag["宿主容器横向 Pan 第 0 帧唤醒"]
    Idle --> Tap["原生点击 / 音量键 / 自动翻页"]
    Tap --> Turn["performTurn → animateTurn + beginCurlProgrammaticPrefetch"]
    Drag --> Pan["handlePan → onWillCommitTurn 并行预取 + 弹簧（支持无缝续滑）→ onCommitTurn"]
    Turn --> Commit["onCommitTurn（锁定遮罩）→ rotate 轮转快照"]
    Pan --> Commit
    Commit --> Finish["真实翻页与邻页补齐完成 → 释放遮罩回到 Idle"]
```

### 关键约定

1. **空闲透传与原生体验无妥协**：
   - 静止阅读（`!isMaskingLiveView && !dragLocked && animation == nil && progress <= 0.0001`）时 `metalView.isHidden = true`、`isUserInteractionEnabled = false`，横向拖拽手势挂在宿主容器 `host.view` 上并放行文本选区手柄与控件。
   - **原生 `WKWebView` 矢量清晰度、长按选字/查词/复制、正文链接/脚注以及设置面板实时预览全部 100% 恢复**；仅在后台往返预捕获、手势提交翻页或程序化预取期间锁定遮罩态防止底图闪烁。
2. **实体书脊卷页 & Apple Books 卡片推叠双模式**：
   - **卷页模式（`.curl`）**：采用精确等距可展 3D 圆锥面 + 针孔透视相机模型（`CurlUniforms` 80 字节，含 `apex`、`sinTheta`、`backBleed` 与 `taper`/`frontBlank`），卷筒收紧至 `0.050×` 屏宽并结合动态 MSAA、GPU Blit Mipmap 与 8x 各向异性过滤消除斜边锯齿与细笔画闪烁；正反面采用统一方向光哑光漫反射 + `creaseAO`，深色主题背面保持与正常页面底色一致，收敛透字并保留轻微纸脊微光。前翻从自由边掀走当前页露出下一页（`meshProgress: 0 → 1`）；后翻从书脊边把上一页拉回盖在当前页上（`meshProgress: 1 → 0`，底层静止为当前页）。常规单页点击采用带真实起手惯性的卷页曲线（`cubic-bezier(0.34, 0.12, 0.54, 1.00)`）、柔和微锥（`0.25`）、全程保持自然微斜卷脊（定时动画倾角按正弦包络 `(0.55 + 0.45 * sin(progress * .pi)) * peakTilt` 从起手 55% 峰值隆起至满峰值再回落）与柔和镜像透墨；手动抓页角拖拽解锁 `±53°` 大幅斜向偏折、锚点纵向平滑跟随、首帧同步渲染防闪旧帧与后续 VSync 合批提交，松手提交态低阻尼倾角惯性飞出（`exp(-2.2·dt)`）；高频连续翻页采用速度自适应早交接（中速 `24%` → 极速 `11%`）、前/后翻对称快翻占位接力与最多 3 层并发退场白纸叠页（受 `CurlQualityProfile` 温控/低电量/高刷开关联动约束，单 Pass 均分 `MTLViewport` 深度，稳 120fps）。
   - **滑动模式（`.slide`）**：采用 Apple Books 书页纸叠模型（页码小在上、页码大在下），全帧仅绘制 2 个平面四边形（4 三角形）。上层滑动页在片元着色器中按设备屏幕圆角做亚像素抗锯齿 SDF 圆角裁切（全面屏 iPhone 52pt / 全面屏 iPad 18pt / 直角屏 0pt），前翻时当前页带圆角在上层向左划走，底层下一页从 `+10%` 微视差柔和浮现提亮（浅色 `14%` / 深色 `20%` 渐散暗幕）并接收沿上层圆角轮廓自然环绕的紧致接触影与宽软投影（深色模式额外沿外露圆角切边补充 1.5px 极淡微光纸边）；后翻对称将上一页带圆角从左侧拉回盖住当前页（RTL 自动镜像）。手势拖拽 1:1 严格跟手，点击采用零突跳归一化临界阻尼曲线（`ω = 5.4`），手势与点击体验完全统一。
   - **Apple Books 风格退场叠页与从容节奏**：手势提交弹簧保持柔缓减速余韵（刚度 `220–540`、阻尼 `1.90×√k`，快甩 ~275ms / 轻拉 ~355ms）；连滑打断或连点拉开 `28%` 视觉间距时，上一页平滑转入退场叠页（`RetiringSheet`）携带原速度继续滑/卷出屏幕（退场叠页倾角按 `exp(-1.2·dt)` 缓衰，由 `CurlRetiringPhysicsState` 积分），同时下一页立即接力运动（`.curl` 模式下通过单 Pass 内 `MTLViewport` 硬件深度分段隔离两张 3D 纸卷，零穿模且稳 120fps）。单点时长卷页 `0.42s` / 滑动 `0.36s`，连翻克制收紧至 `0.24s / 0.22s`，不再把连续翻页压缩成闪切。
3. **快照管线与样式变更联动**：
   - `WKWebView.takeSnapshot` 采集原始位图后，在后台线程单缓冲合成、判空并零拷贝直传非 sRGB `bgra8Unorm` 纹理（与 `CAMetalLayer` 一致，防止中间调偏暗与主线程掉帧）。
   - 主题、字号、排版、上下边距或单页装帧底色变化时，调用 `invalidateCurlSnapshotsForVisualChange()` 立即撤下旧快照露出实时页面，防抖 220ms 后重捕三页纹理。
4. **预捕获防回退锚点校验、提交串行与遮罩闭环**：
   - 往返捕获前后同步采集主可见 `WKWebView` 的原生滚动锚点 `CurlScrollAnchor`（章节路径 + `contentOffset` + 定位键）：真实翻页落稳后再发起邻页往返；若邻页前进后锚点未变则禁止执行返程导航，返程后核对锚点归位，彻底杜绝「翻页显示一瞬下一页又退回原页」。
   - **跨章与特殊背景页零卡顿/零闪烁**：只要处于快翻节奏（`pace.factor < 0.72`）、连点队列活跃（`!pendingTurns.isEmpty`）或本次发生跨章，一律跳过 150–340ms `captureCurlNeighbor` 邻页往返与主线程 `takeSnapshot` 争抢；`.curl` 样式在前/后翻跨章支持快翻占位接力（由 `canUseRapidCurlPlaceholder` 判定：仅限 `style == .curl`、目标方向因快翻被跳过未捕获（`skippedTarget`）、`!pager.needsCurrent`，且处于快翻节奏（`pace.factor < 0.72` 或 `!pendingTurns.isEmpty`）或 `!pager.canAnimateTurn` 时启用，减少向后跨章 `no-snapshot direct` 硬切与 400ms 重捕；`.slide` 或无快照兜底仍回退非动画 `goForward/goBackward`），并在首/末页严格拦下空播动画；连点穿透黑底扉页/独立章节时仅给新章 ≤120ms 就绪窗口。`syncCurrentPageBackground` 优先按主可见 `WKWebView` 实时 URL 解析底色（彻底消除 Readium 异步滞后 `currentLocator` 导致的白底章闪黑 300ms），其推迟守卫覆盖整条翻页/连点周期（`isTurningOrAnimatingCurl`）并在连点期间合并分页查询与章节标题重绘，停手落定 0ms 即刻收敛；快翻纯白过渡页始终遵循阅读主题纸色（`themePaperColor`）。
   - 手势松手进入提交弹簧瞬间通过 `onWillCommitTurn` 并行启动真实翻页与下一侧邻页预捕获（同时计入 `PageTurnPaceTracker` 节奏），将跨章加载与快照耗时藏进弹簧飞行窗口，消除松手后的邻页空窗；连续手势提交按 `commitID` 排队并等待在途预捕获退出，弹簧飞向提交态途中若再次起手拖拽，`settleInFlightSpringForNewGesture()` 先结算并轮转上一页再锁定新拖拽，不断档也不丢页。
5. **`suspendNeighbors` 选择性挂起、在途接管与降级自愈**：
   - `refreshCurlSnapshots` 仅挂起缺失待重捕的一侧（`suspendNeighbors(next:previous:)`），已有效的反方向纹理全程保持温热可用，并通过 `turnGeneration` 防止过期异步捕获覆写新页槽位；跨章返程优先按原生视口锚点归位，过滤 offscreen 预加载邻章误判。
   - 后台捕获在途时若邻页纹理尚未到达，拖拽阶段不做 6% 边界橡皮筋拉扯（彻底消除松手归零产生的「被拉回一下」），且纹理中途就绪即刻无缝接管为跟手拖拽；真正到达书首/书尾边界轻拉仍保留软弹簧回弹 + 轻触觉反馈（受 `app.haptics` 开关控制）。纹理缺失时自动隐藏 Metal 层露出真实页面并退避重捕（最多 8 次）；翻页热区 0ms 直出并带入点击高度 `originYRatio`（单点默认时长卷页 `0.42s` / 滑动 `0.36s`，连点克制收紧至 `0.24s / 0.22s` 并叠加退场叠页交接）。

### 调试开关

- 设置 → 关于行间 → 诊断 → 「导出诊断日志」：记录并导出卷页捕获、渲染阻塞、帧率遥测与翻页提交诊断报告。
