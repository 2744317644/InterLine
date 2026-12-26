# 动画与操作体验修复 · 改动说明（供审计）

| 项 | 值 |
| --- | --- |
| 分支 | `bug_fix`（基于 `main` @ `1bbc101`） |
| 提交 | `d925f1b` — `fix(ui): repair page-turn transitions, modal handoffs and interaction feel` |
| 日期 | 2026-12-26 |
| 范围 | 全项目动画与操作体验代码的审查与修复（工作区当时无未提交改动，故非 diff 审查） |
| 改动量 | 19 个文件，+307 / −69 |
| 本地验证 | **未编译、未跑测试、未真机验证**（审查与修改均在 Windows 上完成，本机无 Swift / Xcode 工具链） |
| CI | 已用 `workflow_dispatch` 触发 `build.yml`（XcodeGen + 模拟器构建 + `InterLineTests`），运行地址见文末第 7 节 |

## 0. 阅读须知

- 每条包含：**问题**（触发路径 → 后果）、**改动**（改了什么、为什么）、**位置**（当前行号）、**待确认**（需要真机或编译验证的点）。
- 高、中优先级每条都逐一读过相关代码并核对了触发路径；低优先级在最后一轮逐条复核（行号已按最终代码重新取过）。
- 判定依据是仓库自己的规范：`docs/native-ui-guidelines.md`（点按零延迟、触觉统一入口 `.appSensoryFeedback`、动效尊重 `accessibilityReduceMotion`、玻璃材质边界）与 `DEVELOPMENT.md`。
- 有意未修的条目见第 4 节，不要当作遗漏。

## 1. 高优先级

### H1 电子书「卷页 / 快速淡入淡出」翻页动画不生效

- **问题**：设置里选这两种翻页动画后点边缘翻页。旧代码先 `await navigator.goForward(animated: false)` 等翻页完成，再对同一个 `navigator.view` 调 `UIView.transition(..., animations: nil)`。过渡块为空，只能发生在"翻页后状态 → 翻页后状态"之间：淡入淡出大概率是瞬切，卷页则是新页自己卷一下再落下。
- **改动**：新增 `turnPageWithSnapshotTransition`。翻页前用 `snapshotView(afterScreenUpdates: false)` 把当前画面截成覆盖层盖在阅读视图上（视觉零跳变），无动画翻页，等 WebView 把新页提交到图层后，用 `UIView.transition` 把覆盖层移除——过渡的"旧状态"因此一定是翻页前的画面。边界翻不动时直接撤掉覆盖层并返回 `false`；截不到快照时退回无动画翻页；连续翻页会先清掉上一层覆盖层。
- **位置**：`InterLine/Reader/ReaderViewModel.swift:374`（新方法）、`:345`（`turnPage` 入口）。
- **待确认**：新页绘制完成是靠 `Task.sleep(34ms)`（约两帧）等出来的，属启发式。若 WebView 提交慢于两帧，过渡退场时会短暂露出旧画面再跳到新页（仍优于原来的自卷，但需真机确认）。这是本次唯一带时间假设的改动。

### H2 统计页日明细里点书没有任何反应

- **问题**：日明细 sheet 的行回调只写 `selectedBook`，而 `.bookOpenPresenter(selectedBook:)` 挂在同一视图链上；SwiftUI 同时只能呈现一个模态，结果点书后界面不动，等手动关掉日明细后阅读器/详情页才突然弹出。
- **改动**：行回调改为写 `pendingOpenBook` 并先把 `selectedDay` 置 `nil` 关掉 sheet，在 `.sheet(item:onDismiss:)` 里再把书交给开书呈现器。
- **位置**：`InterLine/Stats/StatsView.swift:23`（新增状态）、`:112-124`。
- **待确认**：`onDismiss` 里触发第二个模态在 iOS 16+ 一般可行，但需真机确认确实会弹出。

### H3 网盘切换平台后目录列表残留旧平台条目且可点

- **问题**：两个平台都已登录时，`CloudFolderListView` 没有按 `provider` 重置视图身份，`@State entries` 原样保留；在新的 `.task(id: refreshKey)` 返回前旧条目可见可点，而导航目标用的是**新** provider + 旧 entryID，会按新平台去请求旧路径。
- **改动**：两处 `CloudFolderListView` 加 `.id("\(provider.rawValue)|folder.id")`，平台或起始目录一变就重建视图，状态归零并直接进加载态。
- **位置**：`InterLine/Cloud/CloudBrowserView.swift:72`、`:135`。
- **待确认**：无（纯视图身份改动）。

### H4 Bangumi 搜索页推入详情后加载态卡死

- **问题**：根视图 `onDisappear` 会取消 `searchTask`，而 `runSearch` / `loadMore` 在取消分支直接 `return`，不复位 `isSearching` / `isLoadingMore`。正在"加载更多"或重新搜索时点进某条结果再返回，底部永久显示"正在加载更多…"且按钮禁用。
- **改动**：`onDisappear` 取消后同步复位两个标志并清空 `searchTask`（两个文件同一模式都改了）。
- **位置**：`InterLine/App/BangumiScraperSheet.swift:101`、`InterLine/App/BangumiFolderAndBatchSheets.swift:119`。
- **待确认**：返回列表后若首次搜索未完成（`hasSearched == false`），`onAppear` 会重新发起搜索——此为预期行为。

## 2. 中优先级

### M1 点击热区比例滑条：手指一落下就改分割线，还抢走表单纵向滚动

- **问题**：`highPriorityGesture(DragGesture(minimumDistance: 0))`，首次 `onChanged` 就按触点选最近圆点并立刻写值。只想点一下、或从这一行起手滚动页面，比例就被改掉并写进 UserDefaults。
- **改动**：改为 `simultaneousGesture(DragGesture(minimumDistance: 4))`，首次 `onChanged` 做方向判定（横向才接管，纵向标记 `isVerticalDrag` 交给表单滚动）。
- **位置**：`InterLine/UI/ReaderTapZones.swift:338`（新增状态）、`:394-422`。
- **待确认**：横向拖动时列表的 pan 会同时识别，手指斜走时列表可能轻微跟随——这是让出滚动的代价，需真机看手感。

### M2 电子书点击翻页没有互斥保护

- **问题**：`handleTap` 每次直接 `await turnPage`，`turnPage` 没有进行中标记。快速连点会产生两路并发导航；卷页/淡入淡出模式下还会对同一 view 背靠背调两次 `UIView.transition`。
- **改动**：`turnPage` 变成排队入口，真正翻页挪进 `performTurn`，每次调用先等 `lastTurnTask` 结束；卷页/淡入淡出路径在过渡播完（`duration + 20ms`）后才返回，保证队列覆盖动画本身。音量键、自动翻页、`advance` 走同一队列。
- **位置**：`InterLine/Reader/ReaderViewModel.swift:71`、`:345-372`。
- **待确认**：连点两下应稳定翻两页且动画不被截断；用 `Task.sleep` 而非 `completion` 等待动画，是为了避免视图被移除时 continuation 悬空导致队列卡死。

### M3 漫画分页连点边缘时第二次翻页无动画并截断进行中的动画

- **问题**：`turnPage` 里 `shouldAnimate` 会因 `isProgrammaticTransition` 为真而变 `false`，于是第二次点击直接 `setViewControllers(animated: false)`，而第一次动画还在飞。连续点两下时能看到明显跳切；SwiftUI 驱动的 `update()`（音量键/自动翻页/进度条步进）同样逻辑。
- **改动**：新增 `queuedTurn` + `drainQueuedTurn()`：动画进行中不再做非动画替换，而是记下目标，动画结束后再翻（延后一个 runloop 执行，避免在 completion 与 `didFinishAnimating` 回调里重入 `setViewControllers`）。多次连点合并成一次，不会无限排队；结构性重建与非动画跳转会清空队列。
- **位置**：`InterLine/Comic/ComicPagedViewController.swift:135`、`:263-278`、`:341-378`、`:384-397`、`:435-445`。
- **待确认**：连点两下是否稳定翻两页；多次连点合并成一次是有意取舍。

### M4 条漫调整页间距时内容整屏跳变、页码失步

- **问题**：`spacingChanged` 分支只改 `layout.spacing` + `invalidateLayout`，不平移 `contentOffset` 也不刷新 `currentPage`。读到第 120 页时把间距 0→16pt，内容整体挪约 1920pt；布局变化不触发 `scrollViewDidScroll`，HUD 仍显示旧页码。
- **改动**：改间距前记录当前页 `minY` 与 `contentOffset`，布局后按差值平移 offset 并 clamp 到 `[0, maxY]`，拿不到几何时退回 `scrollToPage`，最后刷新底部状态。
- **位置**：`InterLine/Comic/ComicVerticalViewController.swift:325-341`。
- **待确认**：设置面板开着（半屏）时拖页间距滑块，内容应保持不动。

### M5 系列页删除任意一本书，扇形封面被重置回「上次阅读卷」

- **问题**：`onChange(of: books.map(\.id))` 无条件调用 `positionFanAtLastRead()`；`books` 会随延迟删除队列立刻变化，所以滑到第 3 卷后删掉任意一本，封面、书名、"阅读本卷"目标同时瞬切，撤销时再跳一次。
- **改动**：新增 `fanCenteredID` 记住当前居中的卷；增删后它还在列表里就只修正索引，只有它被移除或索引越界才就近落位。
- **位置**：`InterLine/App/FolderBooksView.swift:40`、`:337`、`:403-411`。
- **待确认**：删除当前居中卷时仍会就近落位（无法保持原卷），属预期。

### M6 删除撤销提示到期时瞬消

- **问题**：倒计时结束分支把 `message = nil` 放在动画之外，而 `schedule` 和 `undo` 都用 `withAnimation(deletionAnimation)`。
- **改动**：到期分支与 `flush()` 的 `message` / `remainingSeconds` 清理都包进 `withAnimation(deletionAnimation)`。
- **位置**：`InterLine/UI/PendingDeletion.swift:56-63`、`:84-91`。
- **待确认**：无。

### M7 自动翻页到末页后不再恢复

- **问题**：两个阅读器的 `runAutoTurn` 都在末页 `return`，而 `.task(id:)` 的 key 只含开关/间隔/工具栏/前台/阻塞状态，不含页码。往回翻一页后自动翻页静默失效，必须开关一次工具栏才重启。
- **改动**：到末页不再 `return` 而是 `continue`，任务保持存活，往回翻后下一轮继续。
- **位置**：`InterLine/Comic/ComicReaderScreen.swift`（`runAutoTurn`）、`InterLine/Reader/ReaderScreen.swift`（`runAutoTurn`）。
- **待确认**：停在末页时每个间隔会做一次无副作用的 `turnPage` / `advance` 调用（返回 `false`，不改状态）。

### M8 导出取消后后台仍在导出

- **问题**：取消只作用于外层 `exportTask`，真正干活的是 `Task.detached`（不继承取消）；旧任务的进度回调没有代次校验，会串写进度并在结束时把正在进行的导出踢回表单。
- **改动**：单独持有并取消后台任务（`exportWorker`），取消按钮与 `onDisappear` 统一走 `cancelExport()`；新增 `exportGeneration` 代次校验，旧任务迟到的进度与收尾写入一律丢弃。`exportBatch` 本身已有 `Task.checkCancellation()`，因此取消会在**当前这本书导出完后**停下。
- **位置**：`InterLine/Settings/BookExportSheet.swift:38-40`、`:341-392`。
- **待确认**：取消后是否立刻停（当前书完成后才停）；中途取消仍会在 `temporary/` 留下未完成的暂存目录——这是原有行为，本次未改导出器。

## 3. 低优先级

### L1 多处动效未尊重「减弱动态效果」

- **问题**：硬写 spring / snappy / easeInOut，与 `docs/native-ui-guidelines.md` 的强制条目冲突。
- **改动**：统一加 `reduceMotion ? nil :`；条漫缩放动画改用 `UIAccessibility.isReduceMotionEnabled` 判断（`ComicVerticalViewController.swift:506`）。
- **位置**：`SeriesCoverFan.swift`（`adjustIndex`、`finishDrag`）、`TableOfContentsView.swift`（折叠展开）、`ComicThumbnailScrubber.swift`（预览卡弹出、缩略图放大，横向条与右侧竖条）、`StatsView.swift:473`（切月）、`LibraryView.swift`（选择计数、`LastReadCard` 底色）、`FolderBooksView.swift`（选择计数、背景氛围图）。
- **待确认**：开启"减弱动态效果"后逐项确认不再有弹簧/淡入动画。

### L2 分区切换触觉重复触发

- **问题**：根修饰符与工具栏菜单 label 上各挂了一个 `.appSensoryFeedback(.selection, trigger: shelf.section)`，一次切换震两下。
- **改动**：删掉菜单 label 上那处。
- **位置**：`InterLine/App/LibraryView.swift`（工具栏分区菜单 label）。

### L3 选择态触觉在程序性清空时误触发

- **问题**：触发器是 `selectedBookIDs.count`，点「完成」、切分区、删除都会额外震一次，删除时还与 impact 叠加。
- **改动**：书架与系列页都换成专用 `selectionFeedback` 计数器，只在 `toggleBookSelection` / `toggleSelectAll` 里递增。
- **位置**：`InterLine/App/LibraryView.swift:32`、`:204`、`:619`、`:628`；`InterLine/App/FolderBooksView.swift:23`、`:132`、`:695`、`:704`。

### L4 系列页背景氛围图硬切

- **问题**：`loadBackdrop` 原地替换 `UIImage`，`Image` 身份未变，图内容替换不是可动画属性，`.animation(value: backdropHash)` 实际无效。
- **改动**：给氛围图 `Image` 加 `.id(backdropHash)` + `.transition(.opacity)`，换卷时真正交叉淡化。
- **位置**：`InterLine/App/FolderBooksView.swift:423`。

### L5 条漫宽度变化后可见页不重解码，画面发虚

- **问题**：旋转或开合右侧胶卷栏后，布局按新宽度放大 cell，但该分支只 `invalidateLayout` / `scrollToPage` / `prefetchAround`，可见 cell 仍保留旧尺寸位图。
- **改动**：宽度变化分支里对 `collectionView.visibleCells` 重新 `configure(cell:at:)`。
- **位置**：`InterLine/Comic/ComicVerticalViewController.swift:273-289`。

### L6 条漫放大倍数被静默钳到 3×

- **问题**：设置允许 1.5–4×，条漫 `maxZoomScale = 3.0`，用户设 4× 时被静默钳制。
- **改动**：**没有改上限**（`docs/comic-reader.md` 明确写条漫 1×–3×，且 4× 会把 cell 宽度放大 4 倍、有内存风险）。改为在设置面板 footer 写明「连续纵向（条漫）模式下放大倍数最高 3×」。
- **位置**：`InterLine/Comic/ComicSettingsFlow.swift:571`。
- **待确认**：若产品上更希望条漫也支持 4×，需单独评估内存影响并同步改文档。

### L7 网盘目录首次进入闪现「此文件夹为空」

- **问题**：初始 `isLoading = false` + `entries` 为空，先渲染空态再切到加载态。
- **改动**：`isLoading` 初始值改为 `true`。
- **位置**：`InterLine/Cloud/CloudBrowserView.swift:227`。

### L8 连续滚动模式下自动翻页 / 音量键导航未纳入取消链

- **问题**：`scrollByScreen` 取消的是别人的 `navigationTask`，自己发起的 `go(to:)` 无人接管，会与拖动进度条跳转竞争。
- **改动**：新增 `scrollNavigationTask` 持有该导航，并在 `clearJumpBack()`（所有导航入口都会调用）里取消它。
- **位置**：`InterLine/Reader/ReaderViewModel.swift:105`（新增属性）、`:442`（`scrollByScreen`，导航登记在该函数末尾）、`:1071`（`clearJumpBack`）。

### L9 元数据编辑器连续换封面有竞态

- **问题**：`.task(id: pickerItem)` 用 `defer { isLoadingCover = false }` 复位；旧任务被取消后仍执行 `defer`，可能提前清掉新任务的加载指示器，使"保存"丢掉未加载完的新封面。
- **改动**：`defer` 改为只有 `self.pickerItem == pickerItem` 时才复位。
- **位置**：`InterLine/App/BookMetadataEditor.swift:114`。

## 4. 有意未修复

- **N1 条漫首屏进入卡顿**（`ComicVerticalViewController.swift` 的 `ComicVerticalLayout.prepare()`）：在主线程按页数同步读盘取尺寸。可行修法只有两条——异步预热 `pageSize`，或让 `prepare()` 不碰数据源。前者要求 `ImageDirectoryComicPageSource` 的尺寸缓存线程安全（未见同步保护，盲改有数据竞争风险），后者是布局引擎重构。建议单独开一个改动。
- **N2–N4 非本主题、仅记录未改**：网盘未配置表单跨平台保留草稿（`CloudBrowserView.swift` 的 `CloudSetupView`，可能把百度凭证存成阿里云盘）；退出登录无二次确认（`CloudAccountView.swift`）；整库备份快照漏 `library.detailOnOpen` 等偏好（`LibraryBackup.swift`）。这三条属数据正确性/破坏性操作，不在本次动画与交互范围内。

## 5. 改动文件清单

`InterLine/App/`：`BangumiFolderAndBatchSheets.swift`、`BangumiScraperSheet.swift`、`BookMetadataEditor.swift`、`FolderBooksView.swift`、`LibraryView.swift`、`SeriesCoverFan.swift`
`InterLine/Cloud/`：`CloudBrowserView.swift`
`InterLine/Comic/`：`ComicPagedViewController.swift`、`ComicReaderScreen.swift`、`ComicSettingsFlow.swift`、`ComicThumbnailScrubber.swift`、`ComicVerticalViewController.swift`
`InterLine/Reader/`：`ReaderScreen.swift`、`ReaderViewModel.swift`、`TableOfContentsView.swift`
`InterLine/Settings/`：`BookExportSheet.swift`
`InterLine/Stats/`：`StatsView.swift`
`InterLine/UI/`：`PendingDeletion.swift`、`ReaderTapZones.swift`

## 6. 审计复核建议

1. **先看编译与测试**：本次改动全部未经编译器验证，`Tests/` 中与本次相关的是 `ReaderTapZonesTests.swift`（测 `ReaderTapZoneLayout` 模型，模型未改）、`ReaderBackendReviewTests.swift`、`UIReviewP1Tests.swift`、`UIReviewRemainingTests.swift`、`ReviewRegressionTests.swift`。以 CI 结果为准。
2. **真机必查（按风险排序）**：H1（卷页/淡入淡出是否真的过渡、是否露旧画面）、H2（点书是否在日明细关闭后弹出）、M2/M3（连点两下是否稳定翻两页、动画是否被截断）、M1（滑条横向拖动是否顺滑、列表是否跟随）、M8（取消是否立刻停）。
3. **已知残留风险**：
   - H1 依赖 34ms 的绘制等待假设；
   - M2 用 `Task.sleep` 等待动画结束，若动画时长被系统拉长，排队可能提前放行；
   - M8 中途取消会留下临时暂存目录；
   - L6 只是把静默钳制改成文档说明，行为未变。

## 7. CI

- 触发方式：`gh workflow run build.yml --ref bug_fix`（`workflow_dispatch`）
- 运行地址：https://github.com/2744317644/InterLine/actions/runs/51904480030
- 撰写本文档时状态：**queued**（`build` 作业使用自托管 `xcode-27` runner，尚未开始）。结果出来后应把结论补进本节。
