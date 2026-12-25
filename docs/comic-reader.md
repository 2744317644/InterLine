# 漫画阅读器模块（`InterLine/Comic/`）

> **返回总文档**：[DEVELOPMENT.md](../DEVELOPMENT.md)

本文档说明漫画多格式解析管道、双 UIKit 原生渲染控制器、0ms 零延迟手势机制以及缩略图胶片进度条的设计与维护规范。

---

## 1. 数据源与多格式解析管线

所有漫画格式统一抽象为 `ComicPageSource` 协议（`ComicPageSource.swift`），向渲染层提供总页数、尺寸查询、目标分辨率异步渲染、缩略图缓存与邻居预取能力：

| 文件 | 职责说明 |
| --- | --- |
| `PDFComicPageSource.swift` | 基于 `PDFKit` 按目标像素尺寸离屏渲染，结合 `NSCache` 缓存与前后页预取。 |
| `MOBIImageExtractor.swift` & `ComicBinaryReader.swift` | 纯 Swift 解析 PDB / MOBI / EXTH 头部（提取书名、作者、封面），检测加密字段拦截 DRM 保护文件，按图像魔数解包 JPEG/PNG/GIF/WebP 至缓存目录。 |
| `EPUBImageExtractor.swift` & `EPUBPageOrder.swift` | 纯 Swift ZIP（系统 `Compression`）按 spine/章节页序提取 EPUB 漫画图片包至同一缓存目录。 |
| `ImageDirectoryComicPageSource.swift` & `ComicCache.swift` | 读取解包后的磁盘图片目录（`Caches/ComicPages/<sha256>/`），基于 `CGImageSource` 按屏幕尺寸降采样（流畅/高清两档）避免大图爆内存。 |
| `ComicImageTrimmer.swift` | 可选「自动裁白边」：离屏检测页面四周近纯白边缘并记录裁剪框。 |
| `ComicImporter.swift` | 漫画专用入库流程（提取封面、页数、SHA-256 分区去重与失败清理）。 |

---

## 2. 双 UIKit 原生渲染引擎

为获得与苹果相册/原生应用一致的 120Hz 跟手物理、缩放焦点与内存控制，漫画核心阅读视口全部采用原生 UIKit 控制器桥接：

### 2.1 单页 / 双页对开引擎（`ComicPagedViewController.swift`）
- 基于原生 `UIPageViewController(transitionStyle: .scroll, navigationOrientation: .horizontal, options: [.interPageSpacing: 16])`。
- 每页承载独立的 `UIScrollView` 实现 1×–4× 焦点缩放与惯性平移；支持 LTR / RTL（日漫从右到左）、单页适配（完整显示/适宽/适高）、横屏自动双页与封面单页策略。
- 支持翻页动画开关，拖动或点击边缘翻页时同步预取相邻页位图。

### 2.2 连续纵向 / 条漫引擎（`ComicVerticalViewController.swift`）
- 基于原生 `UICollectionView` + 自定义 `ComicVerticalLayout`（采用 **O(log N) 二分查询**快速定位可见页与高度更新，支持动态页间距 0–24pt）。
- 接入 `UICollectionViewDataSourcePrefetching` 异步预热与取消离屏请求；通过原生 `UIScrollViewDelegate` 实现丝滑触底感知与当前页同步。
- 支持双指捏合（1×–3×）及可选双击焦点缩放；`scrollToPage` 正确重置内部编程滚动标记并尊重 `accessibilityReduceMotion`。

---

## 3. 零延迟交互、缩略图条与设置

- **0ms 零延迟热区策略**：
  - 单页与条漫模式默认关闭双击放大（`comic.doubleTapZoom = false`），避免单击等待双击失败导致的 ~350ms 延迟，点击中央呼出工具栏与点击边缘翻页均为即时响应；双指捏合缩放全程可用。
  - 用户在漫画设置中主动开启「双击放大」后，才启用双击手势并允许在 1.5×–4× 之间调节放大倍数。
- **底部缩略图胶片条（`ComicThumbnailScrubber.swift`）**：
  - 均匀采样整部漫画缩略图形成胶片轨道，自动适配 RTL 镜像方向；拖动时在上方浮出高清晰预览卡（对开模式并排显示两页）并按页触发 `.appSensoryFeedback(.selection)`；点击当前滑块弹出精确跳页输入。
- **其余组件**：
  - `ComicReaderScreen.swift` & `ComicReaderViewModel.swift`：全屏漫画主界面、顶栏玻璃控件（返回 / 书签列表 / 书签切换 / `ComicQuickMenu`）、HUD、自动翻页与进度防抖落盘。
  - `ComicReaderSettings.swift` & `ComicSettingsFlow.swift`：漫画偏好模型（支持本书独立覆盖）与二级分类设置面板（画面 / 页面 / 手势）。
  - `ComicBookmarksView.swift`：漫画书签列表弹窗（复用 `ReadingSettingsPanel`）。
