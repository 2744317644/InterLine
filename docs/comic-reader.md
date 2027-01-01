# 漫画阅读器模块（`Packages/Sources/ComicFeature/`）

> **返回总文档**：[DEVELOPMENT.md](../DEVELOPMENT.md)

本文档说明漫画多格式解析管道、双 UIKit 原生渲染控制器、UIKit 网格目录与浮窗转场、0ms 零延迟手势机制以及缩略图胶片进度条的设计与维护规范。

---

## 1. 数据源与多格式解析管线

所有漫画格式统一抽象为 `ComicPageSource` 协议（`ComicPageSource.swift`），向渲染层提供总页数、尺寸查询、目标分辨率异步渲染、缩略图缓存与邻居预取能力：

| 文件 | 职责说明 |
| --- | --- |
| `PDFComicPageSource.swift` | 基于 `PDFKit` 按目标像素尺寸离屏渲染，结合 `NSCache` 缓存与前后页预取。 |
| `MOBIImageExtractor.swift` | 纯 Swift 解析 PDB / MOBI / EXTH 头部（提取书名、作者、封面），检测加密字段拦截 DRM 保护文件，按图像魔数解包 JPEG/PNG/GIF/WebP 至缓存目录（底层二进制读取原语位于 `Packages/Sources/InterLineCore/Data+BinaryReading.swift`）。 |
| `EPUBImageExtractor.swift` & `Packages/Sources/InterLineCore/EPUBPageOrder.swift` | 纯 Swift ZIP（系统 `Compression`）按 spine/章节页序提取 EPUB 漫画图片包至同一缓存目录（页序解析 `EPUBPageOrder` 已下沉 `InterLineCore`）。 |
| `ImageDirectoryComicPageSource.swift` & `ComicCache.swift` | 读取解包后的磁盘图片目录（`Caches/ComicPages/<sha256>/`），基于 `CGImageSource` 按屏幕尺寸降采样（流畅/高清两档）避免大图爆内存。 |
| `ComicImageTrimmer.swift` | 可选「自动裁白边」：离屏检测页面四周近纯白边缘并记录裁剪框。 |
| `ComicImporter.swift` | 漫画专用入库流程（提取封面、页数、SHA-256 分区去重与失败清理）。 |

---

## 2. 双 UIKit 原生渲染引擎

为获得与苹果相册/图书一致的 120Hz 跟手物理、缩放焦点与内存控制，漫画核心阅读视口全部采用原生 UIKit 控制器桥接，并在 iOS 26+ 关闭 `topEdgeEffect` / `bottomEdgeEffect` 消除状态栏后的滚动边缘模糊带：

### 2.1 单页 / 双页对开引擎（`ComicPagedViewController.swift`、`ComicCurlCoordinator.swift` & `ComicCurlSupport.swift`）
- 基于原生 `UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 16])`。
- 每页承载独立的 `UIScrollView` 实现 1×–4× 焦点缩放与惯性平移；支持 LTR / RTL（日漫从右到左）、单页适配（完整显示/适宽/适高）、横屏自动双页与封面单页策略。
- 支持翻页效果三选一（`ComicPageTurnStyle`：**滑动 / 卷页 / 无动画**）：选「滑动」或「卷页」时由 `ComicCurlCoordinator` 独占托管 `MetalCurlPager` 生命周期、后台快照同步令牌、单槽待播队列与翻页节奏追踪器（`.slide` Apple Books 卡片推叠 / `.curl` 实体书脊 3D 卷页，支持无缝热切换），并由 `ComicCurlSnapshotComposer` 离主线程合成单/双页位图并直传 GPU 纹理（零 WebView 开销、原生支持日漫 RTL 方向）；静止态自动空闲透传，放大浏览时通过 `canBeginDrag` 优先放行缩放平移。
- 手动滑动开始/完成及快照准备时自动清空 `queuedTurn` 并收起卷页遮罩；提供精确单页/对页图像捕获（`captureHeroPage(at:afterUpdates:)`）供目录浮窗转场使用。

### 2.2 连续纵向 / 条漫引擎（`ComicVerticalViewController.swift`）
- 基于原生 `UICollectionView` + 自定义 `ComicVerticalLayout`（采用 **O(log N) 二分查询**快速定位可见页与高度更新，支持动态页间距 0–24pt，程序化间距变更同步保护 `isApplyingProgrammaticScroll` 标记）。
- 接入 `UICollectionViewDataSourcePrefetching` 异步预热与取消离屏请求；通过原生 `UIScrollViewDelegate` 实现丝滑触底感知与当前页同步。
- 支持双指捏合（1×–3×）及可选双击焦点缩放；`scrollToPage` 正确重置内部编程滚动标记并尊重 `accessibilityReduceMotion`；提供单页可见切片捕获供目录浮窗转场使用。

---

## 3. 零延迟交互、目录浮窗转场、胶片进度条与设置

- **0ms 零延迟热区策略**：
  - 单页与条漫模式默认关闭双击放大（`comic.doubleTapZoom = false`），避免单击等待双击失败导致的 ~350ms 延迟，点击中央呼出工具栏与点击边缘翻页均为即时响应；双指捏合缩放全程可用。
  - 用户在漫画设置中主动开启「双击放大」后，才启用双击手势并允许在 1.5×–4× 之间调节放大倍数。
- **顶部工具栏与悬浮进度胶囊（`ComicReaderScreen.swift`）**：
  - 顶栏 1:1 对齐 Apple Books 布局（左侧返回、右侧统一液态玻璃胶囊承载目录 / 书签 / `ellipsis` 设置入口，高度 `44pt`）。
  - 右上方悬浮进度胶囊（`GlassToolbar`、`36pt` 高度）：在非沉浸态或滑动阅读中显示，沉浸且静止时自动隐藏；条漫模式下不展示底部横轨，点击右侧进度胶囊可展开竖向胶片快速跳页。
- **缩略图胶片条（`ComicThumbnailScrubber.swift`）**：
  - 分页模式底部展示均匀采样胶片轨道（自动适配 RTL），拖动时浮出高清晰预览卡（对开模式并排显示两页）并按页触发 `.appSensoryFeedback(.selection)`；条漫模式支持右侧可展开竖向胶片条。
- **原生 UIKit 网格目录与双向浮窗转场（`ComicBookmarksView.swift`）**：
  - 基于原生 `UICollectionView`（`ComicBookmarksGridController` + `ComicSpreadGridCell`）构建双列对开缩略图网格，保留 SwiftUI Liquid Glass 顶栏、LTR/RTL 排列、全部页面 / 仅书签筛选与长按 `UIContextMenuInteraction` 切换书签。
  - 进入目录前同步定位至当前页对应网格槽位（`ComicHeroGeometry.centeredOffsetY` + `layoutIfNeeded()`）并精确读取窗口坐标，将当前阅读页缩成浮窗平滑飞入目标页位；选页或返回时反向飞回阅读视口（若目标页已滑出视口则优雅淡出）。
- **漫画阅读设置（`ComicReaderSettings.swift` & `ComicSettingsFlow.swift`）**：
  - 偏好模型支持本书独立覆盖与翻页效果（滑动 / 卷页 / 无动画，向下兼容旧版 `animatePageTurn`）；「漫画设置」面板右上胶囊菜单仅负责翻页效果（条漫下为页间距）与画质/裁白边，「从右到左（日漫）」阅读方向统一收纳在二级「自定义设置」的「翻页与对开」分组与全局漫画设置中，手势设置归入全局「设置 → 手势与操作」。
