# 原生组件与交互规范（`Packages/Sources/InterLineCore/`）

> **返回总文档**：[DEVELOPMENT.md](../DEVELOPMENT.md)

本文档定义 InterLine（行间）的 **iOS 原生 SwiftUI / UIKit 优先开发准则**、iOS 26/27 Liquid Glass 使用边界、触觉反馈与辅助功能约定，以及 `Packages/Sources/InterLineCore/` 通用交互基础设施的维护说明。

---

## 1. 最高设计原则与三级技术选型

> **能用 iOS 原生 SwiftUI / UIKit 组件解决的，绝不自己手搓。**
> 系统原生控件在 120Hz ProMotion 物理手感、iOS 26/27 Liquid Glass 实时采样与系统透明度联动、动态字体、VoiceOver、减弱动态效果 / 降低透明度与跨版本兼容上，永远优于手写替代品。

开发任何新界面或交互时，严格按以下优先级选型：

1. **第一顺位 — SwiftUI 原生组件与修饰器**：`NavigationStack`、`TabView`、`List` / `Form`、`ToolbarItem` / `ToolbarItemGroup`、`Menu`、`Picker`、`Toggle`、`Slider`、`Stepper`、`.searchable`、`.sheet`、`.confirmationDialog`、`.alert`、`.contextMenu`、`Charts`、`PhotosPicker`、`ContentUnavailableView`。
2. **第二顺位 — UIKit 原生控制器 / 布局 / 手势桥接**：当 SwiftUI 尚未暴露同等性能或物理控制能力时（如 `UIPageViewController`、`UICollectionView`、`UIScrollView` 焦点缩放、`UIPopoverPresentationController`、`UIDocumentPickerViewController`、`MPVolumeView`），通过 `UIViewControllerRepresentable` / `UIViewRepresentable` 桥接原生 UIKit，而不是在 SwiftUI 里用 `DragGesture` + `.offset` 模拟。
3. **第三顺位 — 极小范围自定义组件**：仅当系统不存在对应语义控件且交互收益明确（如漫画缩略图胶片条 `ComicThumbnailScrubber`、可调比例九宫格热区 `ReaderTapZoneGridEditor`、物理 3D 纸张卷页渲染器 `MetalCurlPager`）时才允许定制，内部仍应复用系统语义色、系统字体与系统动画曲线。

---

## 2. 实战规范与反模式对照表

| 场景 | 必须这样做（原生规范） | 禁止这样做（反模式） |
| --- | --- | --- |
| **顶部导航栏与按钮** | 使用 `.toolbar { ToolbarItem / ToolbarItemGroup }`，让系统渲染 iOS 26/27 原生 Liquid Glass 按钮、按压弹性、流光与滚动边缘渐变。 | 禁止 `.toolbar(.hidden)` 后手写 `HStack` 假顶栏；禁止在普通页面强设 `.toolbarBackground(.visible, for: .navigationBar)` 破坏液态玻璃过渡。 |
| **一级快捷下拉菜单** | 使用原生 `Menu`（iOS 26+ 自动执行无箭头 Liquid Glass 原地变形展开）。 | 禁止手写绝对定位浮层面板模拟下拉菜单。 |
| **模态页与确认弹窗** | 非全屏详情/编辑页、阅读设置与目录页优先用原生从下往上 `.sheet`；破坏性操作用 `.confirmationDialog`；错误提示用 `.alert`；仅全屏沉浸阅读器用 `.fullScreenCover`。 | 禁止把普通详情页写成 `.fullScreenCover` 阻断下拉关闭，禁止手搓半透明黑底 `ZStack` 假弹窗。 |
| **iOS 26/27 Liquid Glass 边界** | `.glassEffect` / `.toolbarGlass` / `.adaptiveGlass` **仅用于悬浮导航层、工具栏、悬浮提示胶囊**，相邻按钮用 `GlassToolbar`（`GlassEffectContainer`）统一采样；滚动内容卡片统一使用 `.contentCard` 语义实底；全出血阅读画布需隐藏 `UIScrollView.topEdgeEffect` / `bottomEdgeEffect` 避免状态栏后模糊带。 | 禁止给滚动列表/卡片内按钮套玻璃材质；禁止玻璃叠玻璃；禁止在 Swift Charts 标注胶囊中用 `.regularMaterial`；禁止在 iOS 26 玻璃上叠加手绘白色描边。 |
| **iOS 26/27 `.sheet` 背景** | iOS 26+ **不要覆盖 `.presentationBackground`**，交由系统原生 `.sheet` 渲染液态玻璃，自动跟随系统「液态玻璃透明度」与「降低透明度」设置（仅 iOS 17–25 使用 `ReadingSheetBackground` 回退）。 | 禁止在 iOS 26+ `.sheet` 上覆盖 `.presentationBackground { Color.clear.glassEffect(...) }`（会叠加或屏蔽系统透明度设置）。 |
| **UIKit 气泡（`UIPopoverPresentationController`）** | 挂载 1×1 透明 `anchorView` 作为 `sourceView` 且设 **`sourceRect = .null`**；必须设 **`hosting.view.backgroundColor = .clear`** 与 `popover.backgroundColor = nil`，让系统液态玻璃与透明度设置完整透出；拖动时更新 `anchorView.frame` 并刷新 `popover.containerView` 布局。 | 禁止仅修改已展示 popover 的 `sourceRect`（会导致气泡卡在原地不跟随）；禁止保留 `UIHostingController` 默认不透明 `.systemBackground` 底色遮盖液态玻璃。 |
| **翻页、长图滚动与缩放** | 分页用 `UIPageViewController(.scroll)` + `UIScrollView`；条漫与漫画目录网格用 `UICollectionView` + `UICollectionViewDataSourcePrefetching` + 原生 `UIScrollViewDelegate`。 | 禁止用 SwiftUI `DragGesture + .offset` 拼凑翻页，禁止用 `LazyVStack + GeometryReader` 监听触底。 |
| **点按零延迟与手势共存** | 单点操作不得默认等待双击失败；需要可选双击时通过 `doubleTapGesture.isEnabled` 或 `UIGestureRecognizerDelegate.shouldReceive` 放行热区，默认保持 0ms 响应。 | 禁止无条件在全屏挂 `singleTap.require(toFail: doubleTap)` 或 `SpatialTapGesture(count: 2).exclusively(before: ...)`（会引入 ~350ms 迟钝感）。 |
| **触觉反馈统一入口** | SwiftUI 控件统一使用 `.appSensoryFeedback(...)`，UIKit 触觉生成器必须校验 `app.haptics` 开关；滑块条仅在触达最左/最右端点时震动一次，避免与 `Toggle` 原生震动重叠。 | 禁止绕过 `app.haptics` 直接调用 `UIImpactFeedbackGenerator` 或裸 `.sensoryFeedback`。 |
| **按压防闪烁与辅助功能** | 带 `.contextMenu` 或多选态的卡片、色卡/胶囊按钮使用 `NoFlashButtonStyle`；动效必须尊重 `accessibilityReduceMotion`；材质尊重 `accessibilityReduceTransparency`。 | 禁止忽略 `reduceMotion` 硬写动画，禁止给多选卡片套默认按压透明动画导致与蒙版叠加闪烁。 |

---

## 3. `Packages/Sources/InterLineCore/` 核心文件职责

| 文件 | 职责说明 |
| --- | --- |
| `GlassStyle.swift` | 封装 `GlassToolbar`（`GlassEffectContainer`）、`toolbarGlass`、`adaptiveGlass`（iOS 26+ 原生 `Glass.regular`，旧系统回退材质且响应 `accessibilityReduceTransparency`）、`contentCard`、`ShelfPressStyle`、`NoFlashButtonStyle` 与 `.appSensoryFeedback`。 |
| `ReaderControls.swift` | 阅读器悬浮顶栏 `ReaderControls`、底栏圆按钮 `ReadingCircleButton` / `ReadingCircleMenu`、触碰即拖放大式进度条 `ReadingScrubber`（松手直入沉浸模式）与动态边缘箭头气泡 `ScrubPopover`。 |
| `ReadingSettingsPanel.swift` | 旧系统（iOS 17–25）半屏材质背景 `ReadingSheetBackground` 与 `readingPanelRow` 环境键。 |
| `ReaderTapZones.swift` | 点击热区数据模型 `ReaderTapZoneLayout`、持久化 `ReaderInteractionStore`、3×3 自定义网格编辑器 `ReaderTapZoneGridEditor` 与 `@GestureState` 双滑块行高/列宽比例条 `TapZoneRatioSlider`。 |
| `ReadingEnvironment.swift` | 独立阅读亮度（`ReadingBrightness`、`ReadingBrightnessControls`、`ReadingBrightnessRow`）、竖屏方向锁（`ReadingOrientationLock`、`AppOrientation`）。 |
| `HighRefreshManager.swift` | 按需租约式 ProMotion 高刷管理（滚动、缩放与非 Metal 翻页过渡期按租约/脉冲拉高至 80–120Hz 并带 300ms 防抖冷却，静止阅读自动交还 LTPO 降频省电；低电量、退后台或机身过热 `.serious`/`.critical` 时立即熔断）。 |
| `VolumeKeyControl.swift` | 隐藏式 `MPVolumeView` 拦截实体音量键翻页（退出阅读自动恢复系统音量）。 |
| `PendingDeletion.swift` | 书架与系列延迟撤销删除队列及底部悬浮撤销提示 `DeletionUndoToast`。 |
