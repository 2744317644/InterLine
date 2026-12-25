# EPUB 电子书阅读器模块（`InterLine/Reader/`）

> **返回总文档**：[DEVELOPMENT.md](../DEVELOPMENT.md)

本文档说明基于 Readium Swift Toolkit `3.11.1` 构建的 EPUB 阅读引擎、样式注入管线、手势/进度控制以及阅读器内设置面板的设计要点。

---

## 1. 核心架构与数据流

```mermaid
flowchart LR
    Screen["ReaderScreen (SwiftUI)"] --> VM["ReaderViewModel (@MainActor)"]
    VM --> Host["NavigatorHostController (UIKit)"]
    Host --> Readium["EPUBNavigatorViewController"]
    VM --> Settings["ReaderSettingsStore"]
    VM --> Session["ReadingSession / SwiftData"]
```

- **UIKit 托管层（`NavigatorContainer.swift`）**：通过 `NavigatorHostController` 将 Readium `EPUBNavigatorViewController` 嵌入 SwiftUI，同时附加可并存识别的 `UIPanGestureRecognizer`，在用户横向翻页或纵向滚动起步瞬间立即收起悬浮工具栏，避免遮挡正文。
- **进度与阅读时长（`ReaderViewModel.swift`）**：
  - 阅读位置通过 Readium 官方 `Locator.jsonData()` 序列化存入 SwiftData，采用 **800ms 防抖**写库；退页与切后台时强制调用 `flushProgress()`。
  - 阅读时长由 `ReadingSession` 累计落盘至 `ReadingRecord`。

---

## 2. 排版更新边界与页面布局

1. **热提交 vs 重建 Navigator**：
   - 字号、主题色、自定义配色、行距、字间距、段落间距、对齐、页边距、分页/滚动切换均优先走 `navigator.submitPreferences(...)` 实时热更新，无需重载页面。
   - **仅当** `isCJKStyleEnabled`、`usePublisherStyles` 或 `importedFont` 发生变化时，才重建 `EPUBNavigatorViewController` 并精准恢复当前 `Locator`，确保已预加载章节与后续章节的 CSS/字体注入完全一致。
2. **上下边距与 HUD 实时同步**：
   - 底部 HUD 显示开关或上下边距变化时，`ReaderScreen` 触发 `ReaderViewModel.syncContentInsets()`，直接更新 `navigator.additionalSafeAreaInsets`（零重建、无闪烁、无底部多余留白）。
3. **专项渲染增强**：
   - **`EastAsianCSS.swift` & `InterLine/Resources/cjk.css`**：限定 `:lang(zh*)/:lang(ja)` 的东亚排版规则（避头尾、两端对齐、首行缩进排除标题/图注/居中段、着重号代替中文斜体同时保护西文斜体、防图片溢出与图文防跨页截断）。
   - **`PublisherPanel.swift`**：识别出版商彩底/红底面板并在分页边界处自然延伸至整页背景，避免半截色块割裂。
   - **`ImageCentering.swift`**：流式 EPUB 的纯图片章节自动水平垂直居中；深色模式下智能检测并提亮大面积透明插画中的深色线条。
   - **`ImportedFont.swift`**：管理用户导入的 TTF/OTF 自定义字体（沙盒落盘、CoreText 预览注册与 Readium `fontFamily` 注入）。

---

## 3. 阅读交互、目录、脚注与面板

| 文件 | 职责说明 |
| --- | --- |
| `ReaderScreen.swift` | 全屏阅读主容器：协调阅读画面、HUD、悬浮顶/底栏（`ReadingBar` 使用 `GlassToolbar` 统一玻璃采样）、自动翻页循环、亮度/竖屏锁/音量键修饰器与各类弹窗。 |
| `ReaderSettings.swift` | 排版偏好模型 `ReaderSettings`（Codable + 自动夜间时段判断 + 主题解析）与 `ReaderSettingsStore`（支持「全局默认 / 本书独立样式」切换与重置）。 |
| `ReaderSettingsFlow.swift` | 阅读器内一级快捷菜单 `ReaderQuickMenu`（原生 `Menu`）与二级分类设置面板 `ReaderSettingsFlow`（外观 / 排版 / 页面 / 手势，使用原生 iOS 26 `.sheet` 液态玻璃，所有滑杆与分段开关均配 `.appSensoryFeedback`）。 |
| `ReaderQuickSettings.swift` / `ReadingOptionPicker.swift` / `ReaderSettingsView.swift` | 复用控件：主题色卡 `ReaderThemeSwatches`、字号步进+滑杆 `ReaderFontSizeControl`、字体胶囊 `ReaderFontChips`、自适应分段/菜单选项器 `ReadingOptionPicker`、实时排版预览 `ReadingSample`、导入字体管理 `ImportedFontsView`。 |
| `ReaderHUD.swift` & `ReadingHUDSettings.swift` | 沉浸式底部状态行（进度/电量/时间）与状态栏显示策略设置（电子书与漫画共用）。 |
| `TableOfContentsView.swift` & `ReaderContentsIndex.swift` | 目录树构建（无目录时自动回退 spine）、关键词搜索、当前章节定位按钮、目录/书签分段切换。 |
| `FootnotePopupView.swift` | 拦截 `shouldNavigateToNoteAt`，以纯离线受限 CSP `WKWebView` 弹窗展示脚注并支持一键跳转原文。 |
| `ReaderControls.swift`（位于 `UI/`） | 底部紧凑进度条（单击跳页、长按拖动展开章节刻度），气泡 `ScrubPopover` 采用 1×1 透明 `anchorView + sourceRect = .null` 与 `hosting.view.backgroundColor = .clear` 实现实时跟随与系统液态玻璃透明度联动。 |
