# 行间 · InterLine 开发文档

本文档记录 **InterLine（行间）** 的软件架构、核心设计约定与开发规范，供维护者与 AI 编程助手在后续功能迭代、重构与评审时统一遵循。

---

## 1. 项目概览与技术栈

- **产品定位**：纯本地优先的 iOS EPUB 电子书与漫画阅读器（无后端服务器、无遥测；仅在用户主动触发时直连百度网盘/阿里云盘开放接口或 Bangumi 公开元数据接口）。
- **最低系统版本**：iOS 17.0+，全面适配 iOS 26 Liquid Glass 设计语言并在 iOS 17–25 自动回退至系统材质。
- **核心技术栈**：
  - **UI 层**：SwiftUI + UIKit 混合架构（导航/表单/书架/设置使用 SwiftUI；高性能分页、条漫滚动、缩放、气泡定位、文档选择器等使用 UIKit 原生控件桥接）。
  - **持久化**：SwiftData（`Book`、`BookFolder`、`ReadingRecord`）、`UserDefaults` / `@AppStorage`（全局偏好）、Keychain（网盘凭证与令牌）、应用沙盒文件系统（原书、封面、漫画缓存、导入字体）。
  - **电子书引擎**：Readium Swift Toolkit `3.11.1`（SPM 精确锁定版本）。
  - **漫画解析**：PDFKit（PDF）+ 纯 Swift 解析（MOBI / EPUB 图片包）+ `CGImageSource` 离屏降采样与白边裁剪。
  - **工程管理与 CI**：XcodeGen（[project.yml](project.yml)）+ GitHub Actions（`.github/workflows/build.yml`、`release.yml`）。

---

## 2. 软件架构

### 2.1 分层与数据流

```mermaid
flowchart TD
    UI["界面层：App / Reader / Comic / Settings / Stats / Cloud / UI"]
    VM["状态与业务层：ShelfModel / ReaderViewModel / ComicReaderViewModel / SettingsStore / CloudDriveStore"]
    Service["引擎与服务层：ReadiumService / ComicPageSource / BookImporter / ComicImporter / BangumiClient / CloudDriveClient"]
    Storage["持久化层：SwiftData (Book, BookFolder, ReadingRecord) / BookStorage / UserDefaults / Keychain"]

    UI --> VM
    VM --> Service
    Service --> Storage
    VM --> Storage
```

### 2.2 模块目录职责

| 目录 | 职责与核心文件 |
| --- | --- |
| `InterLine/App/` | 应用入口与根标签栏（`InterLineApp`、`RootTabView`）、书架与系列（`ShelfView`、`LibraryView`、`FolderBooksView`、`ShelfHeader`、`ShelfBookCell`、`SeriesCoverFan`）、底部搜索（`LibrarySearchView`）、书籍详情与元数据（`BookDetailScreen`、`BookMetadataEditor`、`BangumiScraperSheet`）。 |
| `InterLine/Library/` | 数据模型（`Book`、`BookFolder`、`ReadingRecord`）、原子变更与回滚（`LibraryChanges`、`FolderChanges`、`BookMetadata`）、沙盒路径与封面缓存（`BookStorage`、`CoverImages`）、阅读时长落盘（`ReadingSession`）、EPUB 解析与导入（`ReadiumService`、`BookImporter`、`EPUBWordCounter`）、Bangumi 公开 v0 API 客户端（`BangumiClient`）。 |
| `InterLine/Reader/` | 电子书阅读器：`ReaderScreen`、`ReaderViewModel`、`NavigatorContainer`（UIKit 托管 Readium + 被动滑页收起工具栏）、`ReaderSettings`、`ReaderSettingsFlow`（阅读器内快捷/二级设置）、`ReaderHUD`、`ReadingHUDSettings`、`TableOfContentsView`、`FootnotePopupView`、`EastAsianCSS`、`PublisherPanel`（书内红底/彩底整页延伸）、`ImageCentering`、`ImportedFont`。 |
| `InterLine/Comic/` | 漫画阅读器：`ComicReaderScreen`、`ComicReaderViewModel`、`ComicReaderSettings`、`ComicSettingsFlow`、`ComicThumbnailScrubber`（胶片缩略图进度条）、`ComicBookmarksView`；核心渲染双原生控制器 `ComicPagedViewController`（`UIPageViewController(.scroll)` + `UIScrollView`）与 `ComicVerticalViewController`（`UICollectionView` + `ComicVerticalLayout`）；数据源抽象 `ComicPageSource`（`PDFComicPageSource`、`ImageDirectoryComicPageSource`）与解析器（`MOBIImageExtractor`、`EPUBImageExtractor`、`ComicCache`、`ComicImageTrimmer`）。 |
| `InterLine/Settings/` | iOS 系统设置风格全局设置：`SettingsView`（顶部概览卡 + 搜索直达 + 子页）、`SettingsComponents`（标准徽章/头卡/搜索索引/存储测算）、`GlobalReadingSettings`（全局电子书/漫画纯多级 Form）、`StorageSettings`（彩色分段空间条与清理）、`LibraryBackup`（整库导出与恢复）。 |
| `InterLine/Stats/` | 阅读统计与日历（`StatsView`）与 Swift Charts 图表卡片（`StatsCharts`）。 |
| `InterLine/Cloud/` | 百度网盘与阿里云盘开放平台直连客户端（`BaiduPanClient`、`AliyunPanClient`）、授权与钥匙串管理（`CloudDriveStore`、`CloudDriveTransport`、`CloudAuthSheet`）、网盘目录浏览与限速测速下载（`CloudBrowserView`、`CloudFileDownloader`、`CloudAccountView`）。 |
| `InterLine/UI/` | 跨模块通用交互与样式：`GlassStyle`（iOS 26 Liquid Glass / 低版本材质适配、触觉反馈封装）、`ReaderControls`（工具栏与进度条）、`ReaderTapZones`（可调比例九宫格热区）、`ReadingEnvironment`（独立亮度与竖屏锁定）、`ReadingSettingsPanel`（半屏面板容器）、`HighRefreshManager`（ProMotion 高刷管理）、`VolumeKeyControl`（实体音量键翻页）、`PendingDeletion`（延迟撤销删除）。 |
| `Tests/` | XCTest 单元测试与 UI 回归测试（设置解码、备份恢复、漫画分页/条漫布局、封面取色、热区比例、Bangumi 解析、EPUB 诊断、设置搜索等）。 |

### 2.3 双阅读引擎架构要点

1. **电子书（EPUB）**：
   - 基于 Readium `EPUBNavigatorViewController`，由 `NavigatorHostController` 桥接至 SwiftUI，通过同时识别的 `UIPanGestureRecognizer` 在滑动/滚动起步瞬间收起悬浮工具栏。
   - 排版变更优先走 `navigator.submitPreferences(...)` 热提交；仅在 `isCJKStyleEnabled`、`usePublisherStyles`、`importedFont` 变化时重建 navigator（保留当前 `Locator`）。
   - 上下边距与底部 HUD 留白通过 `navigator.additionalSafeAreaInsets` 实时同步（`ReaderViewModel.syncContentInsets()`），不重建 WebView。
   - 进度写入采用 800ms 防抖，退页与切后台强制 `flushProgress()`。

2. **漫画（PDF / MOBI / EPUB 图片包）**：
   - **单页 / 双页对开**（`ComicPagedViewController`）：使用 UIKit 原生 `UIPageViewController(transitionStyle: .scroll, interPageSpacing: 16)` + 每页独立 `UIScrollView` 实现 120Hz 原生跟手物理与苹果相册式焦点缩放，支持 LTR/RTL、双页对开与邻居预取。
   - **连续纵向 / 条漫**（`ComicVerticalViewController`）：使用 UIKit 原生 `UICollectionView` + `ComicVerticalLayout`（O(log N) 二分查询可见页）+ `UICollectionViewDataSourcePrefetching` + 原生滚动代理触底检测 + 双指/双击焦点缩放（1x–3x）。
   - 两种模式默认关闭双击放大，保证中央呼出工具栏与边缘翻页均为 **0ms 零延迟**，双指捏合缩放全程可用；用户可在漫画设置中按需开启双击放大。

---

## 3. 开发核心规则（原生组件优先）

> **最高原则：能用 iOS 原生 SwiftUI / UIKit 组件解决的，绝不自己手搓。**
> 系统的原生控件在 120Hz ProMotion 物理手感、iOS 26 Liquid Glass 材质采样、动态字体、无障碍（VoiceOver）、辅助功能（减弱动态效果 / 降低透明度）与未来系统升级兼容性上，永远优于自定义实现。

### 3.1 技术选型决策顺序

开发任何新界面或交互时，严格按以下优先级选型：

1. **第一顺位 — SwiftUI 原生组件与修饰器**：`NavigationStack`、`TabView`、`List` / `Form`、`ToolbarItem` / `ToolbarItemGroup`、`Menu`、`Picker`、`Toggle`、`Slider`、`Stepper`、`.searchable`、`.sheet`、`.confirmationDialog`、`.alert`、`.contextMenu`、`Charts`、`PhotosPicker`、`ContentUnavailableView`。
2. **第二顺位 — UIKit 原生控制器 / 布局 / 手势桥接**：当 SwiftUI 尚未暴露同等性能或物理控制能力时（如 `UIPageViewController`、`UICollectionView`、`UIScrollView` 焦点缩放、`UIPopoverPresentationController`、`UIDocumentPickerViewController`、`MPVolumeView`），通过 `UIViewControllerRepresentable` / `UIViewRepresentable` 桥接原生 UIKit，而不是在 SwiftUI 里用 `DragGesture` + `.offset` 拼凑替代品。
3. **第三顺位 — 极小范围自定义组件**：仅当系统不存在对应语义控件且交互收益明确（如漫画缩略图胶片条 `ComicThumbnailScrubber`、可拖拽比例的九宫格热区编辑器 `ReaderTapZoneGridEditor`）时才允许定制，且内部尽量复用系统语义色、系统字体与系统动画曲线。

### 3.2 原生组件使用规范与避坑对照表（本项目实战沉淀）

| 场景 | 必须这样做（原生规范） | 禁止这样做（反模式） |
| --- | --- | --- |
| **页面顶部工具栏 / 按钮** | 使用 `.toolbar { ToolbarItem / ToolbarItemGroup }`，让系统渲染 iOS 26 原生 Liquid Glass 按钮、按压弹性、流光高亮与滚动边缘渐变。 | 禁止 `.toolbar(.hidden)` 后手写 `HStack` 假顶栏或套 `.buttonStyle(.plain)`，会丢失原生按压动效与导航栏过渡。 |
| **一级快捷下拉菜单** | 使用原生 `Menu`（iOS 26 上系统自动执行无箭头 Liquid Glass 原地变形展开）。 | 禁止手写绝对定位浮层面板模拟下拉菜单。 |
| **模态详情与确认弹窗** | 非全屏详情页（如 `BookDetailScreen`）优先用 `.sheet` + `.presentationDragIndicator(.visible)`；破坏性操作用 `.confirmationDialog`；错误提示用 `.alert`；仅全屏沉浸阅读器用 `.fullScreenCover`。 | 禁止把普通详情页写成 `.fullScreenCover` 阻断下拉关闭，也禁止手搓半透明黑底 `ZStack` 假弹窗。 |
| **跟随锚点移动的气泡** | 桥接 `UIPopoverPresentationController` 时，挂载 1×1 透明 `anchorView` 作为 `sourceView` 且设 **`sourceRect = .null`**，同时设 **`hosting.view.backgroundColor = .clear`** 与 `popover.backgroundColor = nil`，拖动时更新 `anchorView.frame` 并触发 `containerView` 布局。 | 禁止仅反复修改已展示 popover 的 `sourceRect`（导致气泡卡顿不跟随），禁止保留 `UIHostingController` 默认不透明底色遮盖原生液态玻璃。 |
| **翻页、长图滚动与缩放** | 分页用 `UIPageViewController(.scroll)` + `UIScrollView`；条漫用 `UICollectionView` + `UICollectionViewDataSourcePrefetching` + 原生 `UIScrollViewDelegate`。 | 禁止用 SwiftUI `DragGesture + .offset` 模拟翻页物理，或用 `LazyVStack + GeometryReader/PreferenceKey` 监听滚动触底。 |
| **点按零延迟与手势共存** | 单点操作不得默认等待双击失败；需要可选双击时通过 `doubleTapGesture.isEnabled` 或 `UIGestureRecognizerDelegate.shouldReceive` 精确放行热区，默认保持 0ms 响应。 | 禁止无条件在全屏挂 `singleTap.require(toFail: doubleTap)` 或 `SpatialTapGesture(count: 2).exclusively(before: ...)`（会引入 ~350ms 迟钝感）。 |
| **iOS 26 Liquid Glass 边界** | 严格遵循 Apple HIG：`.glassEffect` / `.toolbarGlass` **仅用于悬浮导航层、工具栏和控制胶囊**；iOS 26+ 的 `.sheet` 不再覆盖 `.presentationBackground`，让系统原生液态玻璃自动跟随系统透明度设置与「降低透明度」；滚动内容卡片统一使用 `.contentCard` 语义实底。 | 禁止在 iOS 26+ 的 `.sheet` 上覆盖 `.presentationBackground { .glassEffect(...) }`（会叠加或屏蔽系统透明度设置），禁止给滚动内容卡片套玻璃材质，禁止在 Swift Charts 标注胶囊中用 `.regularMaterial`，禁止在 iOS 26 玻璃上叠加手绘白色描边。 |
| **全局设置页规范** | 对齐 iOS 18/26 系统设置：首页 `.large` + `.searchable` + 顶部概览卡；二级页统一 `.inline` + `SettingsHeaderCard` + `29×29` `SettingsIconBadge` + `.alignmentGuide(.listRowSeparatorLeading)`；用多级 `Form` 下钻而非在 `Form` 外套 Segmented 灰条。 | 禁止在多个设置入口重复堆砌相同开关，禁止在设置首页堆砌大段长脚注。 |
| **触觉反馈、按压与辅助功能** | 所有设置滑杆（`Slider`）、分段切换（`Picker`）、步进器（`Stepper`）及自定义色卡/胶囊按钮均统一挂 `.appSensoryFeedback(.selection, ...)`；带 `.contextMenu` 或多选态的书架卡片使用 `NoFlashButtonStyle`；动效尊重 `accessibilityReduceMotion`，材质尊重 `accessibilityReduceTransparency`。 | 禁止忽略 `reduceMotion` 硬写动画，禁止绕过 `app.haptics` 直接调用 `UIImpactFeedbackGenerator`，禁止让 `Slider`/分段切换无触觉反馈。 |

---

## 4. 工程与代码质量规则

### 4.1 持久化、并发与文件安全
1. **原子化变更**：书库增删、移动系列、修改元数据/封面、备份恢复等涉及文件与 SwiftData 联动的操作，必须通过 `LibraryChanges` / `FolderChanges` / `BookMetadataChanges` 执行并发锁与失败回滚，禁止在 View 中直接散落 `FileManager` 写操作。
2. **后台 I/O 与解码**：文件哈希、EPUB 字数统计、漫画解包、图片解码、目录体积计算一律放后台（`Task.detached` / `actor`），UI 仅在 `@MainActor` 更新状态；视图复用或消失时及时取消 `Task`。
3. **偏好设置联动检查清单**：每次新增 `@AppStorage` / `UserDefaults` 偏好时，必须同步检查以下三处：
   - **备份还原**：是否纳入 `LibraryBackup.PreferencesSnapshot`，恢复后对应 `ObservableObject`（如 `ReaderSettingsStore`、`ComicSettingsStore`、`ReaderInteractionStore`、`HighRefreshManager`）是否调用 `reloadFromDefaults()`。
   - **设置搜索**：是否已补充进 `SettingsSearchIndex.allItems` 及其常用中文/英文别名。
   - **阅读器热更新**：若在阅读器内可修改该偏好，阅读器视图（如 `ReaderScreen.settingsObservation`）必须监听变化并即时生效，不得要求重开书籍。

### 4.2 代码卫生与可维护性
1. **零死代码原则**：重构或替换旧界面/旧参数后，必须同步清理不再使用的结构体、参数、环境键（`@Entry`）、废弃 `UserDefaults` 键与过时测试用例。
2. **注释与文档**：代码注释用简洁中文说明**设计意图与非显而易见的边界条件**（为什么这样做），而非重复代码字面意思；修改无关代码时保留原有有效注释。
3. **测试优先**：凡涉及纯逻辑或几何/解析/持久化（如排版设置编解码、备份与恢复、点击热区映射、漫画分页与条漫布局、封面取色、设置搜索、Bangumi 清洗与 infobox 解析、EPUB 诊断），必须编写或更新 `Tests/` 下对应的 `XCTest` 用例。

---

## 5. 构建、CI 与发版流程

### 5.1 本地与云端工程生成
- 工程由 [project.yml](project.yml) 驱动，XcodeGen 自动扫描 `InterLine/` 与 `Tests/` 下的全部 Swift 文件，**新增文件后无需手动编辑 `.xcodeproj`**。
- 本地生成工程：
  ```sh
  brew install xcodegen
  xcodegen generate
  open InterLine.xcodeproj
  ```

### 5.2 GitHub Actions CI 规范
- 每次推送到 `main` 会自动触发 `.github/workflows/build.yml`（`xcode-27` runner）：执行 `xcodegen generate` → 无签名 iOS Simulator 编译 → 全量 `xcodebuild test` → 导出阅读器面板测试截图。
- **发版前必须保证最新提交的 `Build` 工作流全部绿灯通过**，不得跳过编译或单测直接打标签。

### 5.3 发版步骤
1. 在 [project.yml](project.yml) 中递增 `MARKETING_VERSION`（例如 `"1.3.30"`）。
2. 在 `.github/release-notes/vX.Y.Z.md` 编写面向用户的简洁中文更新说明与 compare 链接。
3. 提交 `chore: 发布 vX.Y.Z`，打标签 `git tag vX.Y.Z`，推送 `git push origin main vX.Y.Z`。
4. `.github/workflows/release.yml` 自动归档构建未签名 IPA（`InterLine-X.Y.Z-unsigned.ipa`）并发布 GitHub Release。
