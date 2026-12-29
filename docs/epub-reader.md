# EPUB 电子书阅读器模块（`InterLine/Reader/`）

> **返回总文档**：[DEVELOPMENT.md](../DEVELOPMENT.md)

本文档说明基于 Readium Swift Toolkit `3.11.1` 构建的 EPUB 阅读引擎、样式注入管线、手势/进度控制、Apple Books 风格阅读设置流，以及自研 Metal 交互式卷页引擎（`InterLine/Reader/Curl/`）的设计要点。

---

## 1. 核心架构与数据流

```mermaid
flowchart LR
    Screen["ReaderScreen (SwiftUI)"] --> VM["ReaderViewModel (@MainActor)"]
    VM --> Host["NavigatorHostController (UIKit)"]
    Host --> Readium["EPUBNavigatorViewController"]
    Host --> Curl["CurlPaging (MetalCurlPager / PageCurlPager)"]
    VM --> Settings["ReaderSettingsStore"]
    VM --> Session["ReadingSession / SwiftData"]
```

- **UIKit 托管层（`NavigatorContainer.swift`）**：通过 `NavigatorHostController` 将 Readium `EPUBNavigatorViewController` 嵌入 SwiftUI，同时附加可并存识别的 `UIPanGestureRecognizer`，在用户横向翻页或纵向滚动起步瞬间立即收起悬浮工具栏，避免遮挡正文；`viewDidAppear` 回调触发卷页首帧快照捕获。
- **ViewModel 模块拆解**：
  - `ReaderViewModel.swift`：核心状态、初始化/绑定、主题与画布底色同步（含 iOS 26 `UIScrollView` 内部浮层防遮挡与 `topEdgeEffect`/`bottomEdgeEffect` 隐藏）、生命周期与前后台恢复、防抖进度持久化（800ms 防抖写库，退页/切后台强制 `flushProgress()`）及 `EPUBNavigatorDelegate`。
  - `ReaderViewModel+Navigation.swift`：点击热区与翻页串行队列（含连点批量快进）、目录树/书签读写、位置索引、章节页码测算、当前页实时预览文本提取与 6 秒「返回原位置」。
  - `Curl/ReaderViewModel+Curl.swift`：卷页引擎挂载/摘除、程序化翻页并行预取、往返邻居快照捕获、视觉变更防抖失效与重同步、点击链接/脚注透传。

---

## 2. 排版更新边界与页面布局

1. **热提交 vs 重建 Navigator**：
   - 字号、主题色、自定义配色、行距、字间距、段落间距、对齐、页边距、分页/滚动切换均优先走 `navigator.submitPreferences(...)` 实时热更新，无需重载页面；卷页模式下 `applyPreferences()` 与 `syncContentInsets()` 会立即撤下旧快照露出实时画面，防抖 220ms 后重捕三页纹理。
   - **仅当** `isCJKStyleEnabled`、`usePublisherStyles` 或 `importedFont` 发生变化时，才重建 `EPUBNavigatorViewController` 并精准恢复当前 `Locator`，确保已预加载章节与后续章节的 CSS/字体注入完全一致。
2. **上下边距与画布同步**：
   - 底部 HUD 显示开关或上下边距变化时，`ReaderScreen` 触发 `ReaderViewModel.syncContentInsets()`，直接更新 `navigator.additionalSafeAreaInsets`（零重建、无闪烁、无底部多余留白）。
   - `applyCanvasColor` 仅修改包含 `WKWebView` 的严格祖先容器底色，绝不给 iOS 26 `UIScrollView` 内部浮层/边缘效果兄弟视图涂不透明色，彻底防止后台返回后正文空白；同时记录 `lastAppliedSystemIsDark` 过滤 iOS 后台切屏快照触发的虚假深浅色翻转。
3. **专项渲染增强**：
   - **`EastAsianCSS.swift` & `InterLine/Resources/cjk.css`**：限定 `:lang(zh*)/:lang(ja)` 的东亚排版规则（避头尾、两端对齐、首行缩进排除标题/图注/居中段、着重号代替中文斜体同时保护西文斜体、防图片溢出与图文防跨页截断）。
   - **`PublisherPanel.swift`**：识别出版商彩底/红底面板并在分页边界处自然延伸至整页背景，避免半截色块割裂。
   - **`ImageCentering.swift`**：流式 EPUB 的纯图片章节自动水平垂直居中；深色模式下智能检测并提亮大面积透明插画中的深色线条。
   - **`ImportedFont.swift`**：管理用户导入的 TTF/OTF 自定义字体（沙盒落盘、CoreText 预览注册与 Readium `fontFamily` 注入）。

---

## 3. 阅读交互、目录、脚注与设置面板

| 文件 | 职责说明 |
| --- | --- |
| `ReaderScreen.swift` | 全屏阅读主容器：协调阅读画面、HUD、悬浮顶/底栏（`ReadingBar` 使用 `GlassToolbar` 统一玻璃采样）、自动翻页循环、亮度/竖屏锁/音量键修饰器与原生从下往上 `.sheet` 弹窗。 |
| `ReaderSettings.swift` | 排版偏好模型 `ReaderSettings`（Codable + 颜色模式/自动夜间/周边环境亮度解析 + 6 大主题预设）与 `ReaderSettingsStore`（支持「全局默认 / 本书独立样式」切换与重置）。 |
| `ReaderSettingsFlow.swift` | 一级原生 `Menu`（`ReaderQuickMenu`）与二级「主题与设置」弹窗（1:1 复刻 Apple Books：字号「小 \| 大」胶囊与档位圆点、翻页动画与颜色模式双菜单、亮度滑块、3×2 主题预设卡与「自定义」入口）。 |
| `ReaderCustomizeSheet.swift` | 全高 `.large`「自定义主题」弹窗（`ReaderCustomizeSheetContainer` & `ReaderCustomizeSettingsView`）：透明导航栏 + 顶部固定实时正文预览 + 合并后的字体/排版/页面卡片设置（手势统一归入全局设置）。 |
| `ReaderSettingsComponents.swift` | 自定义主题复用原语：原生 `UILabel` + `NSParagraphStyle` 正文预览（`CustomizePreviewParagraph`）、Apple Books 滑块前置图标、内置与导入字体统一选择页（`ReaderFontPickerView`）。 |
| `ReaderQuickSettings.swift` / `ReadingOptionPicker.swift` / `ReaderSettingsView.swift` | 通用阅读控件（主题色卡、字号控制、字体胶囊、选项器与导入字体管理），供全局电子书设置页等复用。 |
| `ReaderHUD.swift` & `ReadingHUDSettings.swift` | 沉浸式底部状态行（进度/电量/时间）与状态栏显示策略设置（电子书与漫画共用）。 |
| `TableOfContentsView.swift` & `ReaderContentsIndex.swift` | 原生 `.sheet` 目录与书签页：目录树构建（无目录时自动回退 spine）、关键词搜索、当前章节定位按钮、目录/书签分段切换。 |
| `FootnotePopupView.swift` | 拦截 `shouldNavigateToNoteAt`，以纯离线受限 CSP `WKWebView` 弹窗展示脚注并支持一键跳转原文。 |
| `ReaderControls.swift`（位于 `UI/`） | 底部紧凑进度条（触碰即拖、拖动时轨道放大、松手直入沉浸模式），气泡 `ScrubPopover` 采用 1×1 透明 `anchorView + sourceRect = .null`、动态边缘贴合箭头与 `hosting.view.backgroundColor = .clear`。 |

---

## 4. 交互式卷页引擎（`InterLine/Reader/Curl/`）

卷页模式下阅读视图由卷页引擎覆盖，翻页动画播在快照上，真实翻页（`navigator.goForward/Backward`）藏在动画时长里完成。

| 文件 | 职责说明 |
| --- | --- |
| `Curl/CurlPaging.swift` | 卷页引擎统一协议 `CurlPaging`（解耦渲染实现与 `ReaderViewModel`）。 |
| `Curl/CurlGeometry.swift` | 纯几何数学、坐标/速度归一化、实体书脊前/后翻进度映射、锥化参数与内嵌 Metal Shader 源码（无状态，便于单测直接验证）。 |
| `Curl/CurlMetalRenderer.swift` | Metal 渲染管线、96×128 网格缓冲、深度状态、`bgra8Unorm` 纹理上传、64×64 面积降采样判空、`CurlMetalView` 及离屏回归渲染钩子。 |
| `Curl/MetalCurlPager.swift` | 自研 Metal 卷页交互控制器（默认）：手势状态机、实体书脊双面调度、120Hz `CADisplayLink` 弹簧/定时动画、弹簧飞一半被新手势打断时的无缝提交交接与边界软弹簧回弹。 |
| `Curl/PageCurlPager.swift` | 系统 `UIPageViewController(.pageCurl)` 兜底引擎，共用 `CurlPaging`。 |
| `Curl/ReaderViewModel+Curl.swift` | 宿主协同层：快照合成、程序化并行预取、往返预捕获、手势提交防竞态、视觉变更实时失效重捕与链接/脚注点击透传。 |
| `Curl/CurlDiagnostics.swift` | 卷页诊断日志（`CurlLog`），设置 → 关于行间 → 诊断中开启，导出 `curl-diag.log`。 |

```mermaid
flowchart LR
    Tap["点击 / 音量键 / 自动翻页"] --> Turn["performTurn"]
    Turn --> Anim["pager.animateTurn（按点击高度定时卷曲）"]
    Turn --> Pre["beginCurlProgrammaticPrefetch（并行真实翻页 + 捕获下一侧）"]
    Anim --> Commit["onCommitTurn → rotate 轮转快照"]
    Pre --> Commit
    Commit --> Apply["finishCurlPrefetch：补位置状态 + 挂邻居快照"]
    Drag["手指拖拽"] --> Pan["handlePan → 弹簧（支持无缝续滑） → onCommitTurn"]
```

### 关键约定

1. **实体书脊几何与三层阴影**：
   - 前翻从自由边（LTR 右侧 / RTL 左侧）掀走当前页露出下一页（`meshProgress: 0 → 1`）；后翻从书脊边把上一页拉回盖在当前页上（`meshProgress: 1 → 0`，底层静止为当前页）。
   - 顶点着色器叠加轻量透视抬升与沿折痕轻微锥化，`phi > π` 沿顶部切线平铺防穿模；片元着色器分三层渲染（底层页宽软投影、纸背前缘落在正面平铺区的悬空投影、纸背镜像透墨 + 深色模式炭灰微提亮与加性脊线高光），首尾均受 `shadowLift` 平滑调制。
2. **快照管线与样式变更联动**：
   - `WKWebView.takeSnapshot` 逐个合成可见 WebView → `UIImageView` → `CurlMetalRenderer.makeTexture` 光栅化为非 sRGB `bgra8Unorm` 纹理（与 `CAMetalLayer` 一致，防止中间调偏暗）。
   - 主题、字号、排版、上下边距或单页装帧底色变化时，调用 `invalidateCurlSnapshotsForVisualChange()` 立即撤下旧快照露出实时页面，防抖 220ms 后重捕三页纹理。
3. **预捕获、提交串行与位置抑制**：
   - 往返捕获期间 `isCurlCapturing = true` 丢弃 `locationDidChange`；跳转 / 切后台 / 样式变化通过递增 `curlCaptureToken` 作废整轮任务。
   - 手势连续提交按 `curlCommitID` 排队，仅最新一笔提交完成后才触发 `refreshCurlSnapshots`；若队列中任意一笔未翻动则汇总后触发 `resyncCurrent: true`。
   - 手势弹簧飞向提交态途中若再次起手拖拽，`settleInFlightSpringForNewGesture()` 先结算并轮转上一页再锁定新拖拽，不断档也不丢页。
4. **`suspendNeighbors` 暂存纹理 & 前置校验**：
   - 预捕获期间收起邻居时连同纹理暂存，原视图归还时直接复用；`render()` 所有前置校验排在 `nextDrawable()` 之前，避免耗尽 drawable 池。
5. **边界手感、降级自愈与点击透传**：
   - 边界轻拉采用软弹簧回弹 + 轻触觉反馈（受 `app.haptics` 开关控制）；纹理缺失时自动隐藏 Metal 层露出真实页面并退避重捕（最多 8 次）。
   - 翻页热区 0ms 直出并带入点击高度 `originYRatio`（默认时长 `0.38s`）；非翻页热区先做 `elementFromPoint` 探测透传正文链接与脚注。**长按选中文字在卷页模式下当前仍不可用**（计划在后续「空闲透传」阶段恢复）。

### 调试开关

- `UserDefaults` 键 `reading.curl.metal = false`：回退系统 `UIPageViewController` 卷页做对照。
- 设置 → 关于行间 → 诊断 → 「卷页诊断日志」：开启后记录安装、捕获、渲染阻塞与翻页提交日志。
