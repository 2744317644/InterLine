# InterLine 全架构代码评审报告

> **审查基线**：`main` @ `dc29f39`（`chore: 发布 v1.7.1`）
> **审查方式**：按模块并行静态审查 + 主审交叉复核重点问题源码 + WSL 交叉编译验证
> **代码改动**：仅审查，未修改任何仓库源码。仓库 `git status` 在评审前后保持一致。

---

## 1. 验证结论与架构红线

### 1.1 编译与测试验证

- **交叉编译通过**：在 WSL `Ubuntu-24.04` 中通过现有的 xtool 包装工程 `/home/fzy/interline-xtool`（软链接指向本仓库 `InterLine/` 与 `Packages`）执行 `xtool dev build`，对当前 HEAD `dc29f39` 编译 `arm64-apple-ios` 成功：`Build complete! (52.82 secs)`，产出 `InterLine.app`，覆盖全部 5 个 SwiftPM target 和 App 壳层。
- 仅有常规 Swift 5 targeted 并发警告（如 SwiftData `#Predicate` 宏展开内 `KeyPath` 未遵循 `Sendable`）。
- **本机编译注意事项**：
  - 直接执行 `swift build --sdk <iPhoneOS.sdk>` 在本环境会失败：Linux SwiftPM 平台解析依赖 `xtool` 的运行时环境；且 `/opt/swift-6.4.2`（swift.org 开源 Linux 版）与 xtool 下载的 Apple 版 SDK（`swiftlang-6.4.2.1.9`）编译器标识不一致（报 `no such module 'SwiftShims'` / `SDK is not supported by the compiler`）。
  - 本机做交叉编译请统一走 `xtool dev build`（`DEVELOPER_DIR` 指向 bundle、使用 native/SWB 包装调用）。
  - WSL 的 `/tmp` 为 tmpfs 内存盘，WSL 虚拟机空闲退出后会被清空，构建脚本和构建缓存不要放在 `/tmp`。
- **语法级检查**：全部 144 个项目 Swift 文件（`Packages/Sources`、`InterLine`、`Tests`）通过 `swiftc -parse -swift-version 5`，0 失败。
- **单元测试未在本机运行**：Linux 无 iOS UIKit/Metal 运行时。GitHub CI 核实：
  - `v1.7.1` 标签对应的 `Release` 归档流水线在 Xcode CI 成功（13m25s）。
  - 前一个代码提交 `cb71322` 的 `Build`（含全量单元测试）为绿。
  - HEAD `dc29f39` 的 `Build` 推送任务在 22 秒时被取消（非编译失败）。

### 1.2 物理模块架构红线（合规）

对照 `Packages/Package.swift` 依赖声明与 `DEVELOPMENT.md` 拓扑图，全量扫描 `Packages/Sources` 所有 `import`：

| 架构红线 | 检查结果 |
| --- | --- |
| `EpubFeature`、`ComicFeature`、`RemoteSources` 特性层彼此零直接 `import` | 合规 |
| `CurlEngine` 零业务依赖，不 import Readium / `Book` / 其它业务模块 | 合规（仅 `InterLineCore` + 系统框架） |
| `RemoteSources` 只依赖 `InterLineCore` | 合规 |
| `InterLineCore` 不依赖上层模块 | 合规 |

**总体评价**：物理模块隔离干净，文件命名与 `Tests/` 业务域划分清晰。主要风险集中在**跨模块共享的状态契约**（continuation 配对、翻页槽位所有权）、**整库备份/恢复原子性与合并语义**、**设置 Store 快照与面板提交/取消语义**、**外部文件/远端清单的资源预算与路径校验**、**OAuth/WebDAV 并发与原子写**以及**主线程重 I/O**。

---

## 2. 跨模块系统性根因（建议优先治理）

以下问题被多组独立评审交叉命中，并经主审逐行核实源码。先修这些根因，收益远大于修零散 UI 瑕疵。

### S1. 翻页 continuation 永久挂起与任务槽位竞争（CurlEngine × EpubFeature）

- **位置**：
  - `Packages/Sources/EpubFeature/Reader/Engine/Curl/CurlSyncCoordinator.swift:150-169`（`invalidateInFlightState` 不恢复 `turnContinuation`）
  - `Packages/Sources/CurlEngine/MetalCurlPager.swift:790-810`（`reset()` 直接清空 `activeProgrammaticID`/`animation`，不发 `onTurnInterrupted`）
  - `Packages/Sources/EpubFeature/Reader/Engine/Curl/ReaderViewModel+Curl.swift:208-225`（`invalidateCurlSnapshotsForVisualChange`）
  - `Packages/Sources/EpubFeature/Reader/Engine/ReaderViewModel+Navigation.swift:108,124-134`（`cancelPendingTurns` 提前清 `activeTask`）
- **触发与后果**：
  1. 程序化翻页停在 `withCheckedContinuation`（`Navigation.swift:190`）等待时，若用户调整主题/字号/边距、30s 定时自动夜间跨点或系统深浅色切换触发 `invalidateCurlSnapshotsForVisualChange()`，`turnContinuation` 永远无人 resume（直到协调器 `deinit`），`turnQueue.activeTask` 永不为 nil，后续所有点击/音量键/自动翻页永久卡死；220ms 重同步任务也因 `guard self.turnTask == nil` 永不执行。
  2. `cancelPendingTurns` / `TurnQueueCoordinator.cancelAll` 立即把 `activeTask` 置 nil，但旧任务可能仍卡在不可取消的 `navigator.goForward` 内。随后新任务写入槽位，旧任务结束时执行 `self.turnQueue.activeTask = nil`（`Navigation.swift:108`）抹掉新任务引用，导致后续并发 `performTurn` 并覆盖同一个 `curlSync.turnContinuation`，被覆盖者的 continuation 永久泄漏。
- **修复建议**：
  - 把 `resumeTurnContinuation(false)` 收进 `invalidateInFlightState` 内部，保证「作废状态」与「唤醒等待者」原子完成。
  - `MetalCurlPager.reset()` 存在在途动画/提交时统一触发取消收尾与配对回调。
  - `TurnQueueCoordinator` 增加单调递增 `turnRunID`，尾部仅在 `runID` 匹配时清理 `activeTask`；`performTurn` 每次 `await` 后检查 `Task.isCancelled`。
  - 外层 `withCheckedContinuation` 与内部 `commitTask`/`captureTask` 等待加超时 watchdog（2–3s 超时作废票据并恢复阅读器）。

### S2. 整库备份恢复「丢记录 + 半提交 + 残留旧设置」（Core × Settings × WebDAV）

1. **已存在书籍的阅读时长记录被静默丢弃**：`Packages/Sources/InterLineCore/LibraryBackup.swift:458` 写 `guard let book = inserted[row.book]`，而 `inserted`（`:439-455`）只包含本次新建的书。目标机已导入过同 hash 书籍但没有对应 `ReadingRecord` 时，备份里的时长记录全部跳过，UI 仍提示「恢复成功」。
2. **提交并销毁回滚点后才复制字体**：`LibraryBackup.swift:462-463` 先 `commit(context)`、`files.commit()`，`:465-475` 字体 `copyItem` 失败直接 throw，`defer files.rollback()` 已无备份可回滚，且跳过 `:477-480` 的偏好恢复与 `reloadDefaults()`。结果 UI 报「恢复失败」，实际书籍已入库、字体只恢复一半、全局设置未应用。
3. **`PreferencesSnapshot.apply` 只写非 nil 字段**：`LibraryBackup.swift:175-204` 全部 `if let`。源设备未设置/主动关闭的项（典型如关闭漫画独立点击热区会删除 `reader.tapZones.comic.v1` 使快照为 nil）恢复到目标机时，目标机旧值原样保留。WebDAV 偏好同步（`WebDAVStore.swift:382-385`）复用同一方法，缺陷相同。
- **修复建议**：
  - 记录映射改为「备份 bookKey → 本机全部（已有 + 新建）书籍字典」，按 `(bookID, 本地日)` 与本地记录合并去重保证幂等，摘要报告合并条数。
  - 字体复制放入 `context` 提交前的 `LibraryFiles` 可回滚阶段；提交后的收尾改为不中断的逐项告警并始终执行 `prefs.apply` + `reloadDefaults()`。
  - 区分「整库替换恢复」与「增量合并」语义：整库恢复对快照管理的键 nil 时 `removeObject`（或显式写回默认）。

### S3. 非独立单书设置 Store 静态快照 + 面板假取消（Epub 与 Comic 同构）

- **位置**：
  - `Packages/Sources/EpubFeature/Reader/Controls/ReaderSettings.swift:716-722,751-765`
  - `Packages/Sources/ComicFeature/ComicReaderSettings.swift:220-226,251-268`
- **触发与后果**：非独立模式下子 Store 只在 `init` 拷贝一次 `shared.settings`，`reloadFromDefaults()` 对子 Store `guard book == nil` 直接返回。阅读中发生备份恢复或 WebDAV 偏好同步，当前阅读页不热更新；随后用户在本书面板改任意一个设置，`persist()` 执行 `shared.settings = settings` 把整份过期快照写回，冲掉刚同步的新全局设置。WebDAV 回写 `book.readingPreferences` 时，已打开的独立 Store 也不会刷新。
- **同源取消问题**：
  - `ReaderCustomizeSheet.swift:733-741` 与 `ComicSettingsFlow.swift:151-158,745-757` 的 `cancelAndClose()` 只恢复本书设置快照；若面板中途关掉了「本书独立样式」导致后续编辑直接写入 `shared.settings`，点 × 取消不会回滚被改脏的全局值。
  - 两个面板都未禁用交互下滑，点 × 回滚、下滑手势关闭保留全部修改，结果相反。
  - 单书 `persist()` 只写 `book.readingPreferences` 不显式触发防抖 `context.save()`，改完不翻页直接杀进程有丢失风险。
- **修复建议**：非独立 Store 订阅/转发 `shared.$settings` 并抑制回写；面板内维护本地草稿（`settings` + `isIndependent`），仅点「完成」一次性提交写回并触发保存，× 与下滑统一走同一关闭语义（或 `.interactiveDismissDisabled()` 强制二选一）。

### S4. 外部输入缺资源预算与路径校验（解析层 / 导出器 / WebDAV 恢复）

- 漫画 MOBI 非单调偏移磁盘放大、EPUB 重复 `itemref`/`<img>` 解压炸弹、PDF `Int(inf)` 强转崩溃、导出器 OPF 解压无上限（详见模块章节）。
- **WebDAV 恢复在字段校验前先拼路径下载**：`Packages/Sources/RemoteSources/WebDAV/WebDAVStore.swift:519` 解码远端 JSON 后，`:537-576` 直接用未校验的 `item.filename`、`item.hash`、`font.file` 拼本地路径，直到 `:582` 进入 `LibraryBackup.restore` 内部才做 hash/白名单校验。而 `WebDAVClient.swift:324-328` 会创建父目录、**先删除已存在目标文件再 move**。被入侵/篡改的 WebDAV 清单用 `hash = "../../..."` 可在哈希校验前覆盖损坏沙盒内已有书籍、封面或配置数据库文件，后续 `read()` 报错也无法恢复被覆盖的原文件。
- **修复建议**：解码 `LibraryBackup` 后立即执行纯字段校验（与 `read()` 共用同一校验函数），所有目标路径经 `standardizedFileURL` 检查必须位于对应暂存子目录之下；`BookStorage` 路径构造函数也应对 hash/format 做白名单夹紧。

### S5. 网盘 OAuth 令牌轮换竞态误删有效会话（Cloud）

- **位置**：`AliyunPanClient.swift:594-677`、`BaiduPanClient.swift:546-576`、`CloudDriveStore.swift:112,162,186`、`CloudBrowserView.swift:470`
- **触发与后果**：每次列表/请求新建 client actor，`refreshTask` 去重只在单实例内有效；401 后 `forceRefresh: true` 不比对 Keychain 是否已被并发流程刷新，拿旧 refresh token 再次刷新（两边 refresh token 均为单次使用后旋转），后到的刷新收到 `invalid_grant`/`RefreshTokenInvalid` 后执行 `clearSession`，**把另一实例刚写入的新 token 一并删掉**，强制登出。同实例内并发两个 401 先后到达也会重复旋转。此外 `ShelfView` 的 `CloudClientCache` 在批量导入期间缓存旧 client，中途改凭证/换应用后旧 client 会拿旧 AppKey 刷新新账号 refreshToken 并清会话。
- **修复建议**：
  - 按 `(provider, clientId)` 共享单一 client/TokenManager 实例。
  - 401 重试前先比较 Keychain 当前 `accessToken` 与本次失败请求所用 token：不同则直接用新 token 重试业务请求，不再刷新。
  - `clearSession` 前复核 Keychain 中 refresh token 是否仍是本次拿去刷新的那一个，已被替换则保留会话。
  - 客户端刷新落盘走 `CloudDriveStore` 统一入口同步更新内存镜像；`selectDrive` 写回前先读 Keychain 最新值只改 `driveId/driveKey`。

### S6. 取消/关闭后的迟到写库与队列收尾窗口（App × Epub × Comic × Remote）

- 单书刮削 `applySelection` 未托管 `Task`（`InterLine/App/BangumiScraperSheet.swift:638-665`）与批量刮削封面下载后未查取消（`BangumiBatchScraper.swift:622-637`）在用户点停止/关闭弹窗后仍落库或覆盖编辑器草稿。
- **导入队列 180ms 窗口吞任务**：`InterLine/App/ShelfView.swift:202` 用 `queue.isEmpty` 判断是否有活动消费者，而旧任务在 `:306-308` `sleep(180ms)` 后才 `queue.removeAll()`、`importTask = nil`。窗口内通过外部 `.onOpenURL` 投递的文件追加后因 `begin == false` 返回，随后被 `removeAll()` 清掉，用户只收到第一批成功提示。应改用 `importTask != nil` 判断消费者活性，并按批次原子交换队列消费。

---

## 3. 分模块详细发现

严重度标记：**[高]** 数据丢失/永久卡死/崩溃/越界写入/严重安全或核心功能失效；**[中]** 特定场景功能错误、明显性能或规范违背；**[低]** 边界体验、死代码、可维护性问题。

### 3.1 `InterLineCore`（数据模型 / 原子变更 / 存储 / 备份 / 通用原语）

除根因 S2、S4 外：

#### [高]
1. **`VolumeKeyControl` 失活恢复顺序错误且无法撤回已排队 KVO 回调**
   - 位置：`Packages/Sources/InterLineCore/VolumeKeyControl.swift:75-79,115-118,128-145`
   - 问题：`handleWillResignActive` 先 `restoreSavedVolume()`（内部先把 `savedVolume` 清 nil）再 `observation?.invalidate()`；KVO 回调走 `DispatchQueue.main.async`，`invalidate()` 无法撤回已投递闭包，期间 `enabled` 仍为 true。下拉通知中心/切后台瞬间可能误翻一页并把刚恢复的系统音量拉回锚点，此后 `stop()` 因 `savedVolume == nil` 再也恢复不了用户原音量。
   - 建议：与 `stop()` 顺序对齐——先 invalidate 并置 `enabled = false`/推后 `suppressUntil` 或递增 generation 丢弃排队闭包，最后恢复音量并置 nil。

2. **`DiagnosticsLog` 锁外读盘与写盘/轮转并发会静默丢掉整份日志；写盘在锁内主线程逐条开关文件**
   - 位置：`Packages/Sources/InterLineCore/DiagnosticsLog.swift:250-258,293-310`
   - 问题：`collectRecentEvents` 不持 `lock` 直接读盘并做严格 UTF-8 `String(contentsOf:encoding:)` 解码，`try?` 失败整体丢弃。与 `appendToDisk` 写半行中文并发时，2MB 日志在导出报告中整份消失；`fileExists(rotated)` 后若发生轮转也会漏批。另 `appendToDisk` 每条日志都重新 open/seek/write/close 并查一次 `attributesOfItem`，在锁内由调用线程同步执行，落盘开启时 `CurlMetalRenderer` 纹理生成与翻页主线程路径会因此争抢 I/O。`:254` 还无大小上限读取已无写入方的旧 `curl-diag.log`。
   - 建议：所有磁盘读写/轮转/清理收敛到同一串行队列，常驻 `FileHandle` 异步批量写；读盘改 `Data` + `String(decoding:as:)` 容错解码并限制最大读取字节数。

#### [中]
3. **`LibraryChanges.collect` 在 `@MainActor` 同步递归删除漫画解包目录**
   - 位置：`LibraryChanges.swift:62,117,121-150`；调用点 `RootTabView.swift:85`、`PendingDeletion.swift:100`
   - 问题：主线程 fetch 全表书籍并对整个 `Caches/ComicPages/<hash>/` 同步 `removeItem`，删除数千文件的大漫画或启动清理时卡 UI，违背 `DEVELOPMENT.md:72` 后台文件 I/O 红线。
   - 建议：主线程只完成 SwiftData 删除与引用快照，磁盘删除移入 `Task.detached` 异步执行后回写 pending 列表。

4. **自定义封面只按 `fileHash` 命名，同一 EPUB 分属书库与漫画时互相串改封面**
   - 位置：`BookStorage.swift:42-44`、`BookMetadata.swift:133-141`（同 hash 共存场景见 `Tests/LibraryAndShelfTests.swift:900-915`）
   - 问题：两条不同 `Book` 记录共享 `Covers/<fileHash>.jpg`，修改其中一本封面直接覆盖共享文件并使同 hash 缓存全部失效；备份每个 hash 也只导出一份封面。
   - 建议：自定义封面路径包含 `book.id`（或 `contentKind + hash`），同步调整 `collect` 清理与备份逻辑。

5. **`CoverImages.load` 与 `invalidate` 竞态使旧封面重新回填缓存**
   - 位置：`CoverImages.swift:21-31,154-167`
   - 问题：后台解码完成无条件 `cache.setObject`，不校验任务是否已失效。`invalidate` 清空缓存后，早先启动的旧解码任务完成又把旧图写回同键。建议为每 hash 维护加锁保护的单调 `generation`，回填前校验未变，并合并同键在途请求；缓存 `cost` 应按实际高宽比估算（当前低估约 31%）。

6. **封面缩放与 JPEG 编码被 `@MainActor` 强制放主线程**
   - 位置：`BookMetadata.swift:99,180-196`；调用点 `InterLine/App/BookMetadataEditor.swift:118-121`、`Packages/Sources/RemoteSources/Metadata/BangumiClient.swift:875-878`
   - 问题：`encodeCover` 是纯图像处理，却因类型标注走主线程；相册选图还在主线程 `UIImage(data:)` 解码全尺寸原图。建议改 `nonisolated` 并用 ImageIO `CGImageSourceCreateThumbnailAtIndex` 后台下采样编码。

7. **音量键 0.25s 盲屏蔽既吞快速连按又防不住慢回显自循环**
   - 位置：`VolumeKeyControl.swift:120-125,165-183`
   - 问题：翻页后 `suppressUntil = now + 0.25` 忽略窗口内一切变化，250ms 内连按两下只翻一页；而蓝牙 KVO 经系统回写若超 250ms 才返回，自身回写会被误判为下一次按键继续翻页。另 `stop()` 无条件 `AVAudioSession.setActive(false)`（`:128-136`）并改共享 session category 为 `.ambient`，会干扰系统朗读屏幕/外部音频会话。
   - 建议：改为按 `pendingAnchorTarget` 目标值匹配过滤自写事件，连按不做长盲屏蔽；仅在本模块独占激活过会话时才恢复/去激活。

8. **弹窗打开时硬件音量键仍在底层阅读器翻页**
   - 位置：`Packages/Sources/EpubFeature/Reader/ReaderScreen.swift:164-170`（仅判 `scenePhase == .active`）、`Packages/Sources/ComicFeature/ComicReaderScreen.swift:549`（漏 `isSettingsPresented` 与侧栏）
   - 问题：目录、设置、脚注 sheet 打开时按音量键会在弹窗背后翻页并触发 `hideChrome()`。同文件自动翻页已屏蔽这些弹窗（`ReaderScreen.swift:325,334-335`），策略不一致。补齐与自动翻页一致的 `enabled` 条件。

9. **高刷租约无悬挂兜底，且「高刷锁定」开关不同步到 Metal 动画**
   - 位置：`HighRefreshManager.swift:120-125,158-165`；租约持有 `ComicPagedViewController.swift:1243-1272`；Metal 档位 `Packages/Sources/CurlEngine/MetalCurlPager.swift:238,258-269,1107-1112`、`CurlMetalRenderer.swift:109`
   - 问题：pan/zoom 租约只靠正常结束回调释放，减速中切后台/手势取消会永久悬挂锁 120Hz；开关变更只刷 `HighRefreshManager` 自己的空转 link，不触发 `MetalCurlPager.updateQualityProfile()`，阅读内改开关需切后台再回来才生效；`CurlQualityProfile` 硬编码读 `UserDefaults.standard`。
   - 建议：给租约加 TTL 兜底并在 `scenePhase != .active` / `viewWillDisappear` / 手势 cancelled 显式释放；Metal 侧订阅 `HighRefreshManager` 状态。

10. **`EPUBPageOrder` 正则回退与数量门槛导致漫画 EPUB 丢页/错序**
    - 位置：`EPUBPageOrder.swift:36-48,69-97`（消费方 `ComicFeature/EPUBImageExtractor.swift:185`）
    - 问题：回退正则 `<...([^>]*)/?>` 遇属性值含 `>` 提前截断丢 `src`；`fallback.count > refs.count` 在相等时丢弃更完整的回退结果，残留 XMLParser 中途报错前的部分引用；回退取先出现属性而主路径取 `src ?? xlink:href ?? href` 优先级不一致。
    - 建议：改用带引号状态机的轻量扫描器，统一属性优先级，并按文档顺序合并去重而非比数量。

#### [低]
11. **其它数据/工具问题**：
    - `LibraryBackup.Entry` 未包含 `Book.wordCount`，恢复后字数默认 0，未打开详情页的书长期为 0（`LibraryBackup.swift:8-19,441-450`）。建议加可选字段兼容解码。
    - `BookMetadataChanges.save` 仅非 nil 才写 `bangumiSubjectID`，但 `matches` 认为 `nil` 是差异，无法解除错误刮削关联（`BookMetadata.swift:68,154-156`）。
    - `BookFolder.id` 无 `@Attribute(.unique)`，`LibraryBackup.swift:422` 与 `BangumiBatchScraper.swift:474` 用 `Dictionary(uniqueKeysWithValues:)`，存在重复 ID 脏数据时直接 fatal error（改用 `uniquingKeysWith`）。
    - `Data+BinaryReading.swift:9,16,25,31` 用 `offset + length <= count` 判界，外部传入超大 `offset/length` 时加法先溢出 trap（改 `offset <= count - length` 减法判界并补 `Int.max` 测试）。
    - `InterLineSchemaV1`（`InterLineSchema.swift:8-13`）直接引用 live `Book`/`ReadingRecord`/`BookFolder` 类型，未固化独立模型副本，与 `docs/shelf-and-library.md:12` 宣称的「V1 冻结」不符。
    - 强类型视图 `resolvedContentKind`/`resolvedFileFormat` 生产代码未使用（业务全比字符串，未知值静默回退 `.book`/`.epub`），建议统一使用或清理。

12. **控件与环境细节**：
    - `ScrubPopover`（`ReaderControls.swift:494-534`）：旧气泡收起动画未完成时同 runloop `dismiss` 后立刻 `present` 易被 UIKit 拒绝，而 `coordinator.presented` 已提前写入无效实例，后续只更新 `rootView` 不重新 present，整段拖动无气泡。建议复用同一 `UIHostingController` 或在 dismiss completion 后再 present。
    - `ReadingOrientationLock`（`ReadingEnvironment.swift:76-86`）：`connectedScenes.first` 多窗口下无序，`keyWindow` 为 nil 时不刷新 VC 方向缓存，`onDisappear` 无条件清成 `.allButUpsideDown` 会互相清掉另一窗口的锁。建议基于 `window?.windowScene` 和持有者 token 恢复。
    - `TapZoneRatioSlider`（`ReaderTapZones.swift:417-449`）：首帧方向判定后不再重判，斜起手 4pt 偏纵向就整次不能横向拖；任意位置起拖直接用 `location.x` 使分割线瞬移到手指（建议 8–10pt 容差窗 + 记录抓握偏移做相对位移）。
    - 日志存放与泄露（`DiagnosticsLog.swift:164-172,201-209`）：日志放在开启文件共享的 `Documents/` 下并随备份，建议改 `Library/Caches/Diagnostics` 且 `isExcludedFromBackup = true`；`ReaderViewModel.swift:680` 回退记 `webView.url.path` 会带沙盒完整路径；导出文件按秒命名且从不清理旧导出。

### 3.2 `CurlEngine`（Metal 卷页与物理状态机）

#### 旧稿 `docs/curl-engine-review.md`（2026-12-28）复核

该未跟踪文件引用的是迁移前的旧路径 `EpubFeature/Reader/MetalCurlPager.swift`，且 `PageCurlPager.swift` 已从仓库移除：

| 旧编号 | 当前状态 | 依据 |
| --- | --- | --- |
| P0-1 非 sRGB 偏暗 | 已修复 | 纹理/管线/layer 统一 `.bgra8Unorm`（`CurlMetalRenderer.swift:252,451,929`） |
| P0-2 程序化翻页方向读错 | 已修复 | `finishProgrammaticTurn` 取 `.timed` 的 `commitDirection`（`MetalCurlPager.swift:704-711`），但缺动画期注入 pan 的回归测试 |
| P1-3 `isBlank` 误判白页 | 未根治 | 见下方高 1 |
| P1-4 `PageCurlPager` 白图盖书 | 对象已不存在 | 该文件已移除 |
| P2-5 未变邻居重光栅化 | 开销已修，内存双份仍在 | `suspendNeighbors` 复用纹理；但位图双驻留见中 6 |
| P2-6 松手折痕跳变 | 已修复 | 弹簧直接积分 `progress`（`CurlPhysicsState.swift:51-55`） |
| P2-7 多重缠绕 / 透字镜像 | 已修复 | `CurlGeometry.swift:388-431,578` |
| P2-8 手势转场被刷新打断 | 大部分已修 | 另有 `reset`/视觉失效缺口，见根因 S1 |
| P3-9 每次安装重编译 shader | 仍存在 | `CurlMetalRenderer.swift:220-337` |
| P3-10 降级态拖拽提交翻页 | 仍存在 | 见下方中 1 |
| P3-11 固定 1500ms 看门狗 | 已修复 | `max(1.5, duration + 0.5)` |
| P3-12 `rotate` RTL 重复分支 | 已修复 | 纯槽位轮转 |

建议：若保留该文件请加显著「历史归档，路径与部分结论已过时」说明，不要作为当前发布文档提交。

#### 当前代码发现

#### [高]
1. **`isBlank` 仍把合法纯白/极简页判为捕获失败，空转自愈并禁用该侧卷页**
   - 位置：`CurlMetalRenderer.swift:407,620,644-667`、`MetalCurlPager.swift:375-378`、`ReaderViewModel+Curl.swift:478-487,510-515`
   - 问题：64×64 网格配 `interpolationQuality = .low`（点采样而非面积均值），`maxL - minL < 3 && minL > 200` 即拒。`captureCurlPageRaw` 已用 `!webView.isLoading` 拦住加载中白屏，主路径得到的纯白页多数是真实章节扉页/短页码页，却被标记 `isBlankRejected` 不上传纹理。当前页触发最多 8 次约 10.8s 退避重捕，邻居则 `canAnimateTurn` 变 false 静默退化为直接翻页。
   - 建议：对已通过加载状态检查的预合成/`takeSnapshot` 路径取消纯白像素拒绝，仅在 `takeSnapshot` 抛错/无图时判失败；同步修改 `Tests/CurlEngineTests.swift:525-534` 中固化纯白拒绝的断言。

#### [中]
2. **降级态（`currentTexture == nil`）拖拽盲目提交翻页，`animateTurn` 同样空播**
   - 位置：`MetalCurlPager.swift:569-575,875-876,995-1000,1683-1684`
   - 问题：只检查目标纹理存在；当前纹理缺失时 Metal 层隐藏，用户看不到任何翻页反馈，松手仍进入提交弹簧触发 `onWillCommitTurn`/`onCommitTurn`。锁定方向与 `hasTarget` 分支都需加 `currentTexture != nil` 条件，缺失时走 `onFallbackSwipe` 或不响应。

3. **边界橡皮筋/遮罩拖拽中 `renderForward` 被位移符号反复改写**
   - 位置：`MetalCurlPager.swift:890-905,922-925`
   - 问题：`curlForward == nil` 时手指横向越过起点使 `translation.x` 变号即改写 `renderForward`，`dragOriginatesRight` 翻转、折痕左右瞬移、`progress` 归零。`isBoundaryTug` 期间应锁定初始 `tugForward`。

4. **动画进行中热切换 `transitionMode` 曲线与几何瞬时跳变**
   - 位置：`MetalCurlPager.swift:19-26,1143-1145`；`ReaderViewModel+Curl.swift:23-28`
   - 问题：切换 `transitionMode` 保留 `elapsed/progress` 只换曲线和 `slideDeckProgress`/`meshProgress` 映射，`slideEase` 前段远快于 `programmaticEase`，进度猛跳且圆锥卷曲直接变平面位移。切换时应中断当前动画走配对取消回调，或按剩余时间重映射。

5. **放大态滚动手势让位与注释意图相反，多指捏合参与横滑判定**
   - 位置：`MetalCurlPager.swift:1036-1075`
   - 问题：`zoomScale > 1.01` 时 `shouldBeRequiredToFailBy` 返回 false 且 `shouldRecognizeSimultaneouslyWith` 也返回 false，形成自由竞争，而 `gestureRecognizerShouldBegin` 不看 `zoomScale`（EPUB 侧也未设 `canBeginDrag`），放大平移图片可能被卷页抢走。`panGesture` 也未限制 `maximumNumberOfTouches = 1`（或在 `shouldReceive` 拦截多指）。

6. **`willResignActive` 阻塞主线程排空 GPU，且后台生成的单层纹理永久缺 Mipmap**
   - 位置：`CurlMetalRenderer.swift:87-92,433-455`、`MetalCurlPager.swift:201-206`
   - 问题：`willResignActive` 与 `didEnterBackground` 共用 `enterBackground`，下拉通知中心/控制中心也在主线程 `inFlightGroup.wait`（最长 250ms）；非激活期在途合成因 `beginGPUWork() == false` 产出 `mipmapped: false` 的合法纹理，回前台后作为邻居/当前页纹理长期驻留，8x 各向异性 + `mipFilter = .linear` 导致斜角文字闪烁/摩尔纹。`enterBackground` 只应挂 `didEnterBackground`；记录单层降级纹理，回前台补 Mipmap 或重捕。

7. **每页快照在 CPU（`UIImage`/`CGImage`）与 GPU（`MTLTexture`）双份驻留**
   - 位置：`CurlMetalRenderer.swift:10-20,577,619`、`MetalCurlPager.swift:82-133`、`ReaderViewModel+Curl.swift:958-969`
   - 问题：三槽位视图各持一份 CPU 位图和一份 GPU 纹理，快翻时 `retiringSheets`、`stashedNext/Previous` 额外保留多份，3x 全屏位图下叠加可逼近/超过 120MB 常驻，增加 jetsam 风险。纹理上传接管后应释放视图内 `image`。

#### [低]
8. **收尾时序、Shader 缓存与死代码**：
   - `onAnimationSettled` 在提交和 `rotate` 之前触发（`MetalCurlPager.swift:714-715,1124-1130`），宿主若依赖它判断「已静止」会在半卷态收到回调。应在提交与轮转完成后再发。
   - Shader/管线/静态网格每次 `make()` 重新编译创建（`CurlMetalRenderer.swift:220-337`），开关卷页时主线程同步 `makeLibrary(source:)` 有百毫秒级卡顿风险，建议按 `MTLDevice` 缓存共享。
   - 死代码：`suppressCommit`（`MetalCurlPager.swift:154,718-726,794-795`——`reset` 先清 `activeProgrammaticID` 使 `finishProgrammaticTurn` 的 guard 先失败，`if suppressCommit` 不可达）、`CurlGeometry.coneTaper`（`CurlGeometry.swift:227-231` 零调用）、11 个仅转发旧测试的静态兼容方法（`MetalCurlPager.swift:484-521`）。
   - `CurlLog.log` 参数非 `@autoclosure`（`CurlDiagnostics.swift:6-9`），关闭落盘也先拼字符串、加锁写环形缓冲并读 `UserDefaults`，高频路径固定开销可省。

### 3.3 `EpubFeature`（Readium 引擎 / 排版注入 / 导入导出 / 阅读控件）

除根因 S1（翻页挂起与槽位竞争）、S3（非独立 Store 快照）外：

#### 引擎与翻页

##### [高]
1. **纵向越界切章动画的 Task、animator、continuation 全部脱离取消与队列管理**
   - 位置：`Packages/Sources/EpubFeature/Reader/Engine/ScrollChapterTransition.swift:200-202,256-278,302-329`
   - 问题：非结构化 `Task` 启动后丢弃句柄，`animator` 仅为局部常量，`withCheckedContinuation` 未存进协调器。加载循环因 `Task.isCancelled` 退出后**没有中止流程**，反而继续 sleep 并播放 0.32s 动画；`cancelPendingTurns`/`stopActiveSlideTransition`/`rebuildNavigator` 都无法停止动画或唤醒 continuation。若动画 completion 在视图销毁后未回调，continuation 永久挂起，`defer` 不复位，`isScrollChapterTransitioning` 一旦卡 true 后续垂直切章全部被 `guard` 拒绝；重建后 `:276` 无动画分支还可能对**新** `navigator` 多翻一章。
   - 建议：任务句柄、animator、continuation 统一纳入协调器管理；取消/重建/销毁时停 animator 并安全 resume（置 nil 后 resume）+ 超时兜底；每段 `await` 后同时检查 `Task.isCancelled` 与状态标记。

##### [中]
2. **翻页串行链多条 `await` 无超时兜底，WebContent 进程自愈仅在前台切换时执行**
   - 位置：`ReaderViewModel+Navigation.swift:168-169`、`ReaderViewModel+Curl.swift:82-83,366,462`、`ReaderViewModel.swift:493-509`
   - 问题：`await curlSync.commitTask?.value`、`captureTask?.value`、`go` 本身均无超时。WKWebView 内容进程前台挂起导致 Readium `go` 不回调时，链式等待把所有后续 `performTurn` 永久堵在入口；而 `recoverTerminatedWebViewsIfNeeded` 只在回前台触发。建议套 2–3s 超时竞态等待，超时递增票据作废并触发 `rebuildNavigator()`。

3. **切后台只取消 `captureTask` 且不递增 `captureToken`，`commitTask`/`resyncTask` 继续在后台翻页**
   - 位置：`ReaderViewModel.swift:467-483`、`ReaderViewModel+Curl.swift:471-474,623-718,81-115`、`CurlSyncCoordinator.swift:103-105`
   - 问题：进入非激活时先 `captureTask?.cancel()` 再 `flushProgress()`，但不取消 `commitTask`/`resyncTask`，也不递增 `captureToken`。`commitTask` 在后台继续 `goForward` 并因 `isSuppressingLocationCallbacks` 不含它而更新 `currentLocator`、触发 800ms 防抖二次落盘——发生在 `flushProgress` **之后**，下次打开比切后台时多翻一页。预捕获任务因 `token` 未变且多处只查 token 不查 `Task.isCancelled`，还可能继续执行返程 `goBackward`。切后台落盘应与在途导航取消严格互斥。

4. **开启「原始排版」（`usePublisherStyles`）仍注入 `ImageCentering` 与 `TrailingBlankPageGuard`**
   - 位置：`ReaderViewModel.swift:753-770`、`TrailingBlankPageGuard.swift:89,111-118`、`ImageCentering.swift`
   - 问题：两处注入条件只有 `isReflowable`，未判断 `!usePublisherStyles`（同函数内 `EastAsianCSS` 有判断）。原始排版开启后章尾仍被 `display:none !important`、尾部祖先 margin/padding 清零，单图页仍被改 `100vh` flex，改变书商分页边界与 `Locator.progression`。建议统一加 `!usePublisherStyles`，若产品坚持章尾防护不受控应在设置 UI 与文档明示。

5. **99% 读完判定取页首 `totalProgression`，与字号切分粒度强绑定**
   - 位置：`ReaderViewModel.swift:566-571`、`Packages/Sources/InterLineCore/ReadingSession.swift:74-78`
   - 问题：Locator `totalProgression` 通常是当前页首位置。字号大位置数少于 100 时，最后一页页首进度可能只有 0.983（如 N=60），读完整本也不标 `finishedAt`；字号小位置多时刚翻到末页页首就标读完；0.95–0.99 区间回看书末注释会反复清除 `finishedAt` 抖动。建议用末页判定 + 页内 progression 显式标记完成，避免单一 0.99 阈值承担两种语义。

6. **位置表/目录索引主线程 O(TOC×positions) 解析 + 目录锚点 fragment 匹配失败率高**
   - 位置：`ReaderViewModel+Navigation.swift:508-527,622-629,747-807`、`Controls/TableOfContentsView.swift:150`
   - 问题：大书 2 万位置 × 数百带子锚点目录项在 MainActor 双重循环并每次 `components(separatedBy:)` 分配解码，影响首屏与目录滚动。`startingPosition` 全表线性扫描、`updateChapterRemaining` 每次翻页 `filter` 全部位置。fragment 匹配要求 `position.locations.fragments.contains(anchor)`（`:753`），而 Readium 位置 fragments 常为空导致子目录项被整批丢弃；`anchor` 做了 `removingPercentEncoding` 而 `fragments` 元素未解码直接比（`:804`）编码必失配；失配后回退文件第一个位置（`:782`），同一 XHTML 所有子章节页码全一样；`chapterTitle` 在首目录项前回退 `chapterIndex.first`（`:724`）使封面气泡显示第一章名。
   - 建议：离线预处理 href→解码 fragment 索引字典，按连续区间二分查章节，两侧 fragment 统一 percent-decode，无 fragment 时用 CFI/progression 就近匹配，`chapterIndex` 失配前保留 `locator.title` 回退分支。

7. **`ImageCentering` 破坏 `<a>` 图片链接热点，深色笔画检测阈值过低误染彩插**
   - 位置：`ImageCentering.swift:49-76,136-196`
   - 问题：对页内单图给 `<img>/<svg>` 到 body 的全部祖先加 `display: contents !important` 并把图片 absolute 化——连环画 EPUB 常见的 `<a href="下一页.xhtml">` 包装在 WebKit 下不再生成点击盒，图片翻页链接失效或热区偏移；`body` `overflow: clip` + `100vh` 未扣安全区导致放大后画面裁切。`checkInk` 只要求透明过半且暗像素 ≥4 个（约 0.1% 面积）即把暗部替换成浅灰，透明底彩插少量深色描边被误染，细线稿 64×64 下采样反因变灰漏检。
   - 建议：祖先含 `a[href]`/`<map>`/`<area>` 时跳过单图改造；高度用可用内容高度、避免对 body `overflow: clip`；暗像素占比阈值提高到 >2% 并排除高饱和像素。

8. **`recoverTerminatedWebViewsIfNeeded` 把预加载未加载 WebView 误判为进程终止**
   - 位置：`ReaderViewModel.swift:500-509`（文档 `docs/epub-reader.md:33` 写的是「活动 WKWebView」）
   - 问题：收集视图树内所有 WKWebView，只要任一 `!isLoading && url == nil` 就全量 `rebuildNavigator()`。Readium 预加载队列里刚创建未开始加载的 WebView 也满足条件，每次回前台偶发全阅读器重建闪烁与位置偏移。建议接入 `webViewWebContentProcessDidTerminate` 精确恢复，或只判定主可见章节 WebView。

#### Service / 导出 / 导入

##### [高]
9. **导出器解压 `container.xml`/OPF 无大小上限，可被解压炸弹 OOM**
   - 位置：`Packages/Sources/EpubFeature/Service/EPUBMetadataExporter.swift:571-581`（调用点 `:354,364`）
   - 问题：`readDecompressed` 直接按中央目录 `uncompressedSize` `Data(count:)` 分配内存，无上限、无压缩比校验；`method == 0` 分支不核对实际字节数。OPF 声明伪造为 2–4GB 时导出即触发 jetsam。应加 16/32MB 上限和压缩比阈值、流式读取，并校验 stored 长度一致。

##### [中]
10. **`BookImporter` 全局写锁跨整个导入流程且内部无取消检查；默认移走源文件并忽略传入 `ModelContext`**
    - 位置：`BookImporter.swift:18,25,35-87`、`BookStorage.swift:77-85`
    - 问题：SHA-256、Readium 打开、封面解码、字数统计全程持 `LibraryChanges.writing` 布尔锁，期间删除/编辑/备份全报 `.busy`；`importBook` 无 `Task.checkCancellation()`，`:87` `Task.detached` 不继承取消，取消后仍跑完哈希和字数统计；`sha256` 同步 `FileHandle` 循环在协作线程池上阻塞执行；`installBook` 默认 `copy: false` 用 `moveItem` 把调用方原始文件移走（测试 fixture 也因此被移走过）；init 忽略传入 context 自建 `ModelContext(context.container)`。建议缩小临界区到文件安装+提交，解析哈希放锁外并传递取消，`sha256` 放 detached，公开 API 默认 `copy: true` 并复用传入 context。

11. **非 PNG/JPEG 封面替换后内容与扩展名、`media-type` 不一致**
    - 位置：`EPUBMetadataExporter.swift:376-387`（已核）
    - 问题：仅当原封面 `ext == "png"` 写 PNG，其余（包括 `.svg`、`.webp`、`.gif` 及 JPEG 编码失败场景）一律把 JPEG 字节写进原条目路径，manifest 的 `href` 和 `media-type` 保持不变，导出后封面无法解码/校验失败。应按目标 media-type 编码；非 JPG/PNG 封面需新增 `.jpg` 条目并同步更新 OPF manifest `href`/`media-type` 与替换表，或保留原封面不替换。

12. **OPF 正则改写可能输出非法 XML、重复作者或静默不改写**
    - 位置：`EPUBMetadataExporter.swift:98-108,249-265`
    - 问题：`<metadata>` 正则只匹配无前缀非自闭合标签，遇 `<opf:metadata>` 或 `<metadata/>` 原样返回但仍提示导出成功；`stripElements` 不匹配自闭合 `<dc:creator/>`，残留空标签加新标签产生重复作者；`xmlns:dc=` 用子串判断，原文件写合法的 `xmlns:dc = "..."`（等号带空格）会重复插入 `xmlns:dc` 属性使 XML 直接解析失败；`escapeXML` 只转义 `& < >`，未剔除 `\u{B}` 等 XML 1.0 非法控制字符。建议改用 XML 解析器按命名空间改写 `<metadata>` 节点，剔除非法控制标量，输出后用 `XMLParser` 自检失败即抛错。

13. **ZIP 写回 32 位溢出、ZIP64 哨兵与目录属性丢失**
    - 位置：`EPUBMetadataExporter.swift:495,508-510,581,606,621-656,691`
    - 问题：条目级 `compressedSize`/`uncompressedSize`/`localHeaderOffset` 为 ZIP64 哨兵 `0xFFFFFFFF` 时未解析 ZIP64 extra 导致合法 ZIP64 EPUB 导出失败；`UInt32(archive.count)` 超 4GB 直接 trap，条目数 `writtenCount &+= 1` 超 65535 静默回绕使 EOCD 目录损坏；全量内存拼装 `archive` 并对每项 `subdata` 复制导致内存翻倍；`appendRecord` 写死 `versionMadeBy = 20` 并清零 `externalFileAttributes`，原 ZIP 目录项变成 0 字节普通文件。另与 `EPUBWordCounter` 对 EOCD 尾部附加数据的严格/回退判定不一致。建议加 32 位/条目数边界抛错、ZIP64 extra 支持或显式报错、透传目录属性并改流式写临时文件。

14. **导出失败/取消时 `InterLineExport-*` 临时目录永久残留**
    - 位置：`EPUBMetadataExporter.swift:405-439`（单本分支 `:408-415` 也未先查取消）、`InterLine/Settings/BookExportSheet.swift:375-381`
    - 问题：只有成功后的取消分支和分享 sheet `onDisappear` 清理 staging；导出循环中任一本损坏抛错或 `Task.checkCancellation()` 命中时，外层拿不到 `stagingRoot` 路径，已写出的数十至上百本 EPUB（可达数 GB）留在 tmp。建议 `exportBatch` 内 `catch` 删除 `stagingRoot` 后重抛，单本分支前加 `try Task.checkCancellation()`，进入导出页时顺带清理陈旧 `InterLineExport-*`。按系列分目录时 `prefix(120)` 清洗后重名还会把不同系列静默合并进同一子目录（`:427-449`，需维护文件夹 `used` 映射）。

15. **字数统计 OPF 路径未归一化、编码/实体处理误差大且无解压总量预算**
    - 位置：`EPUBWordCounter.swift:19-50,65-79,105,114-128,149-178,200-211`
    - 问题：ZIP 键经 `normalizePath`，但 `read("META-INF/container.xml")` 与 `read(package)` 查询串直接查表，OPF `full-path` 含 `./`、反斜杠或 `%20` 时读不到 OPF 字数直接为 0；非 UTF-8 中文（GBK/Big5）回退 Latin1 乱码算成英文词；只替换 6 种命名实体，`&#20013;` 等数字引用算成英文词；未剔除 `head`/`title` 和 HTML 注释；`<[^>]+>` 遇属性内 `>` 截断错；CJK 缺扩展 B 以后区间（`0x20000...0x2FFFF`）；spine `idref` 不去重、无累计字节预算、循环内无取消检查；ZIP64 静默返回 0 且解压不校验 CRC32。
    - 建议：查询路径统一 `normalizePath` + `removingPercentEncoding`；改用 `XMLParser` 提取文本节点（自动解实体、忽略注释、跳过 script/style/head）并按声明编码处理；限制章节数与累计解压预算并检查取消。

#### Controls / 设置面板

##### [高]
16. **全局「设置 → 电子书」主题色卡/跟随系统与 `themePreset`/`colorMode` 脱节，点色卡不生效**
    - 位置：`InterLine/Settings/GlobalReadingSettings.swift:45,228-248`；`Packages/Sources/EpubFeature/Reader/Controls/ReaderSettings.swift:335,359-365,551-558,571-600`
    - 问题：阅读器内应用主题预设写 `themePreset`、应用颜色模式写 `colorMode`，渲染层（`:551,571,594`）优先读 `themePreset` 和 `colorMode`。全局设置页的 `themeBinding`/`followSystemBinding` 只改 `theme` 和 `customColorsEnabled`，不清 `themePreset`/`colorMode`；色卡选中高亮也只看 `theme`。结果在全局设置点色卡后，阅读器外观根本不变。建议全局主题/跟随系统写入同时清空 `themePreset` 与 `colorMode`，高亮态按 `resolved` 外观计算。

17. **全局「翻页方式/翻页动画」与 `resolvedPageTurnStyle` 双轨并存**
    - 位置：`InterLine/Settings/GlobalReadingSettings.swift:130,154,273`；`Packages/Sources/EpubFeature/Reader/Controls/ReaderSettings.swift:316-330`
    - 问题：阅读器菜单写 `resolvedPageTurnStyle`（`.slide/.curl/.fastFade/.scroll`，setter 非滚动强制 `animatePageTurn = true`），全局设置却直接绑 `scroll` 布尔和 `animatePageTurn` 开关。全局从连续滚动切回分页只改 `scroll = false`，保留旧 `pageTurnStyle`（如 `.fastFade`）；全局关 `animatePageTurn` 也不清 `pageTurnStyle`（getter 优先返回非空非 scroll 的它），两界面状态表达互相矛盾。建议全局改绑统一的四态 `resolvedPageTurnStyle`，动画开关与其做一致映射。

##### [中]
18. **「自定义主题」取消回滚不全且下滑关闭绕过取消**
    - 位置：`Packages/Sources/EpubFeature/Reader/Controls/ReaderCustomizeSheet.swift:38,92-105,152,733-741`；`ReaderSettingsFlow.swift:173-181`
    - 问题：见根因 S3。补充本文件细节：`cancelAndClose` 仅绑在左上角 `xmark`，右上角 `checkmark` 直接 `onClose`，容器 `.presentationDetents([.large])` 及嵌套 sheet 均未禁用手势下滑，下滑关闭全部保留；`initialSettings` 只是本书快照，不含 `shared.settings` 快照。建议草稿化一次性提交或禁用交互下滑并在 `onDismiss` 统一处理。

19. **脚注弹窗「查看原文」跳向注释本体并清掉返回原位置；含图脚注被 CSP 拦截**
    - 位置：`Controls/FootnotePopupView.swift:25,78,94-97`；`ReaderScreen.swift:282-286`；`ReaderViewModel.swift:28,33,720`；`ReaderViewModel+Navigation.swift:885`
    - 问题：
      - 按钮「查看原文」执行 `viewModel.go(to: footnote.link)`，`link` 是尾注目标链接（`notes.xhtml#note1`），弹窗打开期间正文位置根本没动——点击把读者拉到书末尾注页，且 `go(to:)` 先调 `clearJumpBack()` 把工具栏「返回原位置」也清掉，`Footnote.referrer` 存了从未使用。应直接关闭弹窗即回原文，或跳回打开时记录的 `currentLocator` 并保留 jumpBack。
      - `loadHTMLString(wrappedHTML, baseURL: nil)` 使相对路径插图无基准 URL，CSP `img-src data:` 明确禁止非 `data:` 图片，含插图脚注永远裂图。建议把引用图片内联为 `data:`（或传受限 fileURL 作 baseURL 并放行）。另外 `:root { color-scheme: light dark; }` 跟系统而非阅读器 `controlsScheme`，可能出现黑字落在深色弹窗底上。

20. **自定义字体注册散落、删除不注销 CoreText 且其他书残留失效引用**
    - 位置：`Packages/Sources/InterLineCore/ImportedFont.swift:37-39,52-55`、`Controls/ReaderSettingsComponents.swift:296`、`Controls/ReaderSettingsView.swift:58-67`、`Controls/ReaderCustomizeSheet.swift:654,722`、`Controls/ReaderQuickSettings.swift:163-164`、`Controls/ReaderSettings.swift:370,813`
    - 问题：`CTFontManagerRegisterFontsForURL` 在 body/`updateUIView` 反复调用且忽略重复注册返回码；`delete()` 只删文件不 `CTFontManagerUnregisterFontsForURL`（字体驻留至重启），且只把当前 store 的 `importedFont` 置 nil——其他书独立样式仍保留已删引用。渲染层 `preferences` 有 `url == nil` 兜底回退内置字体，但 `currentFontLabel`/`ReaderFontChips`/`isActivePresetCustomized` 只看 `importedFont != nil`，继续显示已删字体名/预设 `*` 星号而实际渲染是内置字体。`ReaderQuickSettings.swift:164` 导入字体胶囊 action 还是空闭包 `{}` 且未 `registerPreview()`。建议进程内幂等注册表、启动与恢复后统一注册、删除前反注册并清洗全库引用，UI 判断统一用 `importedFont?.url != nil`。

21. **目录同文件多锚点高亮固定回退第一节 & 参数死代码**
    - 位置：`Engine/ReaderContentsIndex.swift:14`、`Controls/TableOfContentsView.swift:18-20,136-143`、`Controls/ReaderSettingsFlow.swift:127,132`
    - 问题：`currentEntry` 在 fragment 和 title 都不匹配时返回 `candidates.first`，读同一 XHTML 后半小节时目录始终高亮并滚回第一个小节。建议回退用位置表/各候选起始 `totalProgression` 取「不超过当前位置的最晚一项」。`ReaderSettingsFlow(initialCategory:)` 仅判断 `!= nil` 设置 `openedDirectly`，具体 `.appearance`/`.typography` 分类被忽略，属误导性参数（要么实现路由要么删除）。

22. **偏好键字面量散落直读 `.standard` & 过期注释**
    - 位置：`Controls/ReaderSettings.swift:736`（`"reader.settings.v2"`，另见 `LibraryBackup.swift:144,176`）、`ReaderViewModel.swift:170,273,422-424`、`ReaderViewModel+Navigation.swift:36`、注释 `Navigation.swift:61,105`、`Curl/ReaderViewModel+Curl.swift:1040`
    - 问题：近期提交刚把 `highRefreshLock` 收敛到 `AppConfigKeys`，这些键仍硬编码并直读 `UserDefaults.standard`（绕过注入 `defaults`）；`reloadFromDefaults`（`ReaderSettings.swift:753`、`ComicReaderSettings.swift:254`）也固定读 `.standard`。另外翻页时长注释写「0.36s→0.085s / 0.30s→0.085s」，与 `PageTurnPaceTracker.swift:80-88`（curl 0.24–0.42s、slide 0.22–0.36s）及 `docs/epub-reader.md:95` 不符；`TurnQueueCoordinator.clearPending`（`TurnQueueCoordinator.swift:68-70`）零调用、`maxPendingTurns` 未接入队列；目录视图自拉 TOC 不写回 `viewModel.tocEntries` 导致 `adjacentScrollChapterInfo` 缺标题。建议统一常量化与清理死代码、同步过期注释。

---

### 3.4 `ComicFeature`（PDF/MOBI/EPUB 解析、缓存、分页/条漫双引擎）

#### 解析 / 缓存 / 设置数据

##### [高]
1. **MOBI PDB 记录偏移未校验单调性，同一图片记录可被重复落盘数万次**
   - 位置：`Packages/Sources/ComicFeature/MOBIImageExtractor.swift:71-78`（已核）、`:199-209,251-256`
   - 问题：只校验 `start` 在文件内，区间用 `min(max(end, start), data.count)` 把倒序区间压成空区间而非拒绝。偏移交替 `A, B, A, B` 时奇数区间全是同一段图片数据，被重复收集最多约 `recordCount/2`（记录数 `UInt16`，最高约 3.2 万次）并逐份写独立文件，小压缩文件放大出数百 GB 磁盘写入，耗尽磁盘并长期占住 `LibraryChanges` 写锁。
   - 建议：强制 `offsets` 单调不减、首偏移不早于记录表末尾、区间不重叠；去重记录区间并设累计提取字节数与最大页数硬上限；`extract` 失败清理部分写出文件。另收紧容器识别（`:59` `BOOK || creator == "MOBI"` 改为严格匹配并校验 record 0 `MOBI` 签名），`BOUNDARY` 后 KF8 头长度 <16 应抛 `.invalidFile` 而非静默跳过 DRM 检查（`:185-191`）。

2. **EPUB 图片提取只限单条目 128MB，不限 spine 数、重复引用与累计字节；首个取消检查在 spine 全量解压之后**
   - 位置：`Packages/Sources/ComicFeature/EPUBImageExtractor.swift:180-218,384-403`、`Packages/Sources/InterLineCore/EPUBPageOrder.swift:25-49`
   - 问题：
     - `EPUBPageOrder` 对 `spine` 的 `itemref` 不去重、保留重复 `<img>` 引用；主提取循环只检查单 `entry.uncompressedSize <= 128MB`，无总页数、累计落盘字节上限。压缩包几百 KB 的 EPUB（十万次重复 `itemref` 或单章数十万次 `<img src="p.png">`）可把 16MB 的 PNG 反复落盘十万次至 TB 级。
     - 构建 `order.pages` 时对所有非图片章节调 `extract(entry:)`（单次上限 8MB）解压并跑 XMLParser/正则，循环内无取消检查，首个 `Task.checkCancellation()` 在 `:202` 整个 spine 遍历完后才执行。重复 `itemref` 使同一章节被反复 inflate，取消导入/退出页面无法中断。`extractEntry` 只看本地头签名和 nameLen/extraLen 定位，不校验本地头 method/flags 与中央目录条目名一致。
   - 建议：限制 spine `itemref` 总数、单章引用数与总页数并合并异常重复引用；缓存已解压章节数据避免重复 inflate；全过程维护累计实际写出字节预算，超限抛错并清理暂存目录；`EPUBPageOrder` 循环内加取消检查；本地头 method/加密标志交叉校验。

3. **PDF 页尺寸可产生 `inf` / 超 `Int` 目标尺寸，`cacheKey` 直接转 `Int` 闪退**
   - 位置：`Packages/Sources/ComicFeature/PDFComicPageSource.swift:185-188`（已核）、`:55,86,180-182`
   - 问题：`cacheKey` 直接 `Int(targetSize.width.rounded())`。恶意 PDF MediaBox/CropBox 宽高比达 `1e308` 量级时 `pageAspect` 及目标尺寸乘算溢出为 `inf`（有限值超 `Int.max` 同样 fatal）。`cachedImage` 在主线程同步调 `cacheKey` 直接 trap。另外 `ComicReaderSettings.swift:160` 的 `autoTurnSeconds` 只做 `max(2, ...)` 不夹上限，持久化 JSON 中 `1e30` 在设置面板 `Int(settings.autoTurnSeconds.rounded())`（`ComicSettingsFlow.swift:660,809`）同样崩。
   - 建议：`init` 过滤非有限页尺寸并限制单边与宽高比合理上限；`cacheKey`/`render`/`targetPixelSize` 入口校验 `isFinite` 并夹紧到像素预算；`autoTurnSeconds` 限制在 `2...30` 有限范围。

##### [中]
4. **只验图片魔数不验证可解码性，坏图写入缓存后永久判为有效**
   - 位置：`EPUBImageExtractor.swift:205-224,241-254`、`MOBIImageExtractor.swift:204-208,288-308`、`ComicCache.swift:106`
   - 问题：只检查前 12 字节魔数，PNG 头后接垃圾数据也会落盘并计入页数；`ComicCache.invalidReason` 只比对文件大小与 `pages.json`，永远判有效，每次打开都显示破图也不重建。建议提取时用 `CGImageSourceCopyPropertiesAtIndex` 校验宽高帧数并限制最大像素面积（防像素炸弹），抽验缩略解码；解码失败页应剔除或回退重建。

5. **单条目 128MB 上限产生 256MB 瞬时双缓冲，封面提取在 `autoreleasepool` 外**
   - 位置：`EPUBImageExtractor.swift:384-386,225-230,411-425`
   - 问题：`[UInt8]` 128MB 缓冲再 `Data(out.prefix)` 全量复制一份，单页瞬时超 256MB（不含 mmap 与 ImageIO 解码）；封面 `cover: Data` 在循环外解压后一直保留到封面缩略图生成完。建议单图片条目上限降到 32MB、流式解压写文件消除二次复制，封面纳入 `autoreleasepool` 并限字节。

6. **预取字典 `completionBlock` 无身份校验误删新任务；正文与预取不共享在途任务**
   - 位置：`PDFComicPageSource.swift:139-168`、`ImageDirectoryComicPageSource.swift:107-192`；调用放大点 `ComicPagedViewController.swift:846-866`
   - 问题：超额淘汰取消排队旧任务 A 后，A 的 `completionBlock` 要等调度到才执行，期间同 key 新任务 B 入队写入字典，A 的 completion 无条件 `removeValue(key)` 把 B 删掉，后续反复重投绕过并发上限。正文 `image(at:)` 完全不查预取字典导致同一页重复解码；分页预取前后最多铺 8 页高清大图（单张 30–50MB）挤爆 160MB `NSCache` 把当前页逐出。建议字典 value 绑定 token/operation 标识仅在自身匹配时删除；建立按缓存键共享的在途任务表让正文复用预取结果并提升优先级，收敛预取范围到前后各 1 对开。

7. **磁盘漫画页缓存无 LRU/容量管理，手动清理抽掉活动阅读器的图片文件**
   - 位置：`ComicCache.swift:115-186`、`LibraryChanges.swift:9-15`、`InterLine/Settings/StorageSettings.swift:157-167`
   - 问题：解包原图长期堆积在 `Caches/ComicPages/<hash>` 无容量/LRU 淘汰；`.old-<UUID>` 与中断残留暂存目录无启动清理；设置页手动清缓存只锁新 `open/rebuild`，不通知已打开阅读器的 `ImageDirectoryComicPageSource`，其 `fileURLs` 指向已删文件，本次会话未进内存的页直接解码失败也不重建。建议加 LRU 和启动孤儿目录回收；手动清理排除当前阅读 hash，或清理后触发活动页源失效并在下次解码时自动单书重建。

#### 分页控制器、缩略图与 Metal 集成（`ComicPagedViewController` 等）

##### [高]
8. **Metal 拖拽或编程翻页进行中外部改页直接替换底层 VC，可跳错页/多翻一页**
   - 位置：`ComicPagedViewController.swift:340,369,437,605,665`、`MetalCurlPager.swift:317`
   - 问题：`isProgrammaticTransition` 不覆盖 Metal `animateTurn` 和手动 `panGesture` 拖拽（拖拽时 `activeCurlTarget` 也是 nil）。拖拽 `progress > 0` 时外部 `update` 调 `animateTurn` 被守卫拒绝后落到非动画 `transition`，提前改 `currentAnchor` 并 `setViewControllers`，而 Metal `setCurrent` 因拖拽延期仍显示旧页卷页；松手后 `onCommitTurn` 按已被改过的 `currentAnchor` 再加一次方向偏移，直接跳两页或画面错位。建议统一宿主「翻页忙」状态，忙时外部 `update` 只更新单槽 `pendingJump` 待提交/中断后消费；非相邻跳转立即生效前先 `pager.reset()` 中止 Metal 手势。

9. **开启双击放大后左右翻页热区被硬 `require(toFail:)` 拖出约 350ms 延迟**
   - 位置：`ComicPagedViewController.swift:259-260`（已核注释矛盾）、`:827-833`；条漫同类 `ComicVerticalViewController.swift:286-295`
   - 问题：注释写「翻页热区均 0ms」，下一行无条件 `singleTapGesture.require(toFail: doubleTapGesture)`。`shouldReceive` 返回 false 只让双击忽略该触点，**不解除 `require(toFail:)` 等待依赖**，单击必须等双击超时失败。条漫控制器未设 `doubleTap.delegate`，开启双击放大后全屏单击菜单都延迟 300–350ms。建议去掉硬 `require`，改用 `gestureRecognizer(_:shouldBeRequiredToFailBy:)` 按落点动作（`.toggleMenu` 或已放大）返回，并给条漫补同样代理。

10. **编程式 `setViewControllers` 提前写死 `currentAnchor` 且忽略 `finished`**
    - 位置：`ComicPagedViewController.swift:437-441,486-495,750-752`
    - 问题：`setViewControllers(animated: true)` 之前就改 `currentAnchor` 并回调 `onPageChanged`，completion 参数写 `_` 丢弃 `finished`，`didFinishAnimating` 在 `completed == false` 时直接 return。动画被手势接管/布局突变打断后 `UIPageViewController` 停在与 `currentAnchor` 不同的页，后续 `prevAnchor/nextAnchor` 与翻页方向全部基于错误锚点（跳页、反向或无反应）。应在 completion 检查 `finished` 并以真实 `viewControllers?.first` anchor 对账回写，或动画完成才提交逻辑锚点。

##### [中]
11. **双页布局下的单页对开（封面单页/奇数末页）按半宽解码 PDF 且与 Metal 快照尺寸不一致**
    - 位置：`ComicPagedViewController.swift:39-41,860,1291-1295,1180-1188`、`ComicCurlSupport.swift:37,46`
    - 问题：`targetPixelSize` 双页分支写死 `isDouble: true` 用半宽，`isDouble` 计算未看 `pages.count`；而封面/末页只有 1 页时 `doubleStackView` 一个子视图占满全宽，PDF 横向位图分辨率减半放大发虚。Metal 合成器对同一页用 `pages.count > 1` 传全宽，卷页高清纹理揭开变成半清 PDF 位图且 PDF 缓存键不一致。应统一按该对开实际 `pages(at:).count`（或真实槽位尺寸）计算目标尺寸，预取/实载/快照共用同一入口。

12. **视觉配置变更只刷当前 VC，重设 `dataSource` 清不掉预缓存邻页**
    - 位置：`ComicPagedViewController.swift:328-338`
    - 问题：改适配方式/画质/裁白边/背景色只调 `currentSpreadController.apply(config:)`，随后 `dataSource = nil; dataSource = self`。`UIPageViewController(.scroll)` 内部预缓存的相邻 VC 不会因重设 dataSource 销毁，滑过去仍显示旧适配/画质；Metal 模式下层盖的是新配置快照、静止揭开是旧画面。建议对所有 `pageViewController.viewControllers` 统一 `apply(config:)` 并 `setViewControllers([makeSpreadController(anchor: currentAnchor)], animated: false)` 重建当前页触发邻页重载。

13. **缩略图缓存不分尺寸桶，高清预览卡复用胶片条小图；进度条高亮与浮标口径不一**
    - 位置：`ComicThumbnailScrubber.swift:40-49,241,260-285`、`ImageDirectoryComicPageSource.swift:63-74`、`PDFComicPageSource.swift:89-98`
    - 问题：胶片条把约 110–132px 小图写进 `thumbCache[index]`（缓存键只有页码且像素上限 48–240），预览卡高 120/180pt（@3x 需 360–540px，请求 864px）看到缓存非空直接跳过，把小图拉伸显示，「高清预览卡」永远模糊；预览还排在胶片条后共用 2 并发低优先级队列且双页串行 `await`。另外高亮页码用锚点 `currentPageIndex`、浮标 `displayFraction` 用 `visibleProgress`（取 `spread.pages.last`），双页 `[1,2]` 时高亮第 2 页缩略图而浮标停在第 3 页位置。建议缓存按 `(index, pixelBucket)` 分桶或大图覆盖小图，预览独立高优先级通道并发解码；高亮与浮标统一用同一页口径。

14. **缩略图替换为原图时无条件重置 `contentOffset`，适宽阅读中被拉回顶部**
    - 位置：`ComicPagedViewController.swift:1218-1225,1374-1379`
    - 问题：解码源用 `UIImage(cgImage:)`，`size` 即像素尺寸，108px 缩略图与 1200px 原图 `imageSize` 必不等，全图返回必触发 `layoutContent` 把 `contentOffset` 重置到顶部/RTL 右缘。大图解码 1s+ 期间用户先浏览缩略图会被强行拉回顶部。仅当宽高比变化超容差（如 0.005）才重新定位，同比例保持/等比换算偏移。

15. **滑页动画器 completion 自捕获 + `stopAnimation(true)` 泄漏 animator 和全屏快照**
    - 位置：`ComicPagedViewController.swift:224,243,474-478,532,548-563`
    - 问题：completion 闭包强捕获 `animator` 自身与 `overlay` 快照形成 `animator → block → animator/overlay` 循环；加速翻页（`:532`）和 `stopActiveSlideTransition`（`:558`）调用 `animator.stopAnimation(true)`，按 UIKit 语义不完成也不触发 completion，随后宿主把引用置 nil，循环自留的对象和屏幕截图永远无法释放。空 `deinit {}`（`:224`）也未对 `internalScroll.panGestureRecognizer` 调 `removeTarget`（`:243` 挂载），Metal 手势迁移回卸载时也需注意解绑。建议闭包用 `[weak self, weak overlay]`，清理逻辑移到显式 `finishSlideOverlay` 并在 `stopAnimation(true)` 后立即调用，`deinit` 解绑手势 target。

16. **进度条跳页与进行中转场/手势缺乏互斥，Metal 遮罩期双层 tap 并存**
    - 位置：`ComicThumbnailScrubber.swift`、`ComicReaderScreen.swift:955-963`、`ComicPagedViewController.swift:250-261,360-367,497-500,678-680,834`
    - 问题：拖动结束 `onSelectPage` 走 `setPage` 非动画跳转：遇到 `isProgrammaticTransition` 被塞进面向连点的 `queuedTurn` 排队，拖完还要等旧页翻完且进度条回跳；遇到用户交互式滑动（`isProgrammaticTransition == false`）直接中途 `setViewControllers(animated: false)` 有闪回风险。应提供专用 `jumpToPage` 入口先停掉在飞转场与交互手势。另外 Metal 可见/遮罩期 `metalView` 自带 `tap` 走 `onTap`，宿主 `view` 上 `singleTap` 又恒 `shouldReceive == true`，两层识别器无互斥约束，存在一次点击调两次 `handleTapLocation` 翻两页的风险，建议只保留一层点击入口。

17. **卷页看门狗中断残留 `queuedTurn` 使后续点击陷入只排队不翻页**
    - 位置：`ComicCurlCoordinator.swift:114-116`；链路 `MetalCurlPager.swift:616-622,743-750`、`ComicPagedViewController.swift:608-627`
    - 问题：`onTurnInterrupted` 只清 `activeCurlTarget` 不清 `queuedTurn` 也不触发排空。此后每次点击：立即翻页分支要求 `queuedTurn == nil` 不满足，排队分支因 `queuedTurn != nil` 恒真进入，调用对空闲 pager 无效的 `accelerateActiveTurn` 后 `return`，翻页持续失效直到某次布局/快照刷新碰巧排空。建议 `onTurnInterrupted` 清理并排空/直接跳转 `queuedTurn`，同步复位遮罩与宿主状态。

18. **双页快照一页解码失败时另一页被放错槽位；`Task.detached` 不响应取消与主线程兜底合成**
    - 位置：`ComicCurlSupport.swift:8,37-55,98-111,121-153`、`ComicCurlCoordinator.swift:157-164`
    - 问题：`rendered` 紧凑收集成功解码图再按 `enumerated()` 槽位放置，LTR 双页 `[1,2]` 第 1 页坏时第 2 页被画进左侧 `slot 0` 并固化为卷页当前纹理（RTL 同理）。建议保留原 `(slot, index)` 映射，或双页非边界单页缺失时返回 nil 走降级。另外 `Task.detached` 不继承父任务取消，取消快照任务后后台仍继续分配整屏缓冲与上传 GPU，连续改设置时新旧合成重叠；非 `.up` 图片 fallback 用 `@MainActor` 的 `UIGraphicsImageRenderer` 在主线程做全屏合成（`ComicCurlSupport.swift:121-153`），违背 `docs/comic-reader.md:31` 离主线程合成约定。应改可取消子任务并在合成关键步骤检查 `Task.isCancelled`，兜底也移出主线程。

#### 条漫 / 书签 / 设置（`ComicVerticalViewController` 等）

##### [高]
19. **条漫触底保存「100% 进度 + 顶部页页码」，重进回到中段；长图页内偏移完全丢失**
    - 位置：`ComicVerticalViewController.swift:623-643`、`ComicReaderViewModel.swift:65-66,83,223-229`、`ReadingSession.swift:72-77`
    - 问题：滑到底时 `atBottom = true` 使 `visibleProgress` 取末页（1.0，且触发 `finishedAt` 书架显示已读完），但 `persist()` 写 `session.save` 的 `page` 是 `currentPageIndex`（当前屏幕顶部页，如 95/100），冷启动 `init` 按 `book.currentPageIndex` 恢复到第 96 页顶部而非书末。且当前页只看顶部 `contentOffset.y + 8`，单张跨多屏长图滚数屏页码和进度都不变，退出重进跳回该长图顶部。建议触底持久化末页（或存 `atBottom` 标记 + 页内比例 `offsetInPage`），恢复时还原对应偏移。

20. **跳转尾页/近底页被 `maxY` 夹紧后 `currentPage` 不回校，轻微滚动即页码回跳**
    - 位置：`ComicVerticalViewController.swift:309-312,394-398,506-523,623-632`
    - 问题：目标页靠后时 `targetY = min(frame.minY, maxY)` 把 offset 夹在底部，`update` 却预先把 `currentPage` 设为目标页（如 99），实际顶部可见页是 96。非动画滚动结束 `isApplyingProgrammaticScroll` 立即复位且不校准，用户轻推或橡皮筋回弹 1pt 算出 `topPage = 96 != currentPage` 回调 `onPageChanged(96)` 把页码拉回 96。建议非动画结束与 `scrollViewDidEndScrollingAnimation` 按最终 `contentOffset.y` 统一校准上报页码。

21. **条漫布局首帧主线程逐页读磁盘尺寸、缩放每帧 O(N) 重建，且裁白边后比例未更新**
    - 位置：`ComicVerticalViewController.swift:44-69,264-266,525-598,680-690`、`ImageDirectoryComicPageSource.swift:49-56,218-221,238-249`
    - 问题：`prepare()` 对 `0..<pageCount` 调 `aspectRatio` → `source.pageSize` 未命中时主线程 `CGImageSourceCreateWithURL` + `CopyPropertiesAtIndex` 同步读文件，几千页首帧卡主线程；`sizeCache.countLimit = 2048` 之外的超大型漫画每次捏合缩放 `invalidateLayout` 都重扫磁盘。`pageAspect` 返回原始文件宽高比，裁白边后图片实际变窄，cell 按旧比例占位并用 `scaleAspectFit` 居中，无缝 0 间距下也产生背景色条/伪缝隙。建议后台一次性解析裁剪后尺寸到不可变内存数组，`prepare` 只做纯数值计算；裁剪完成/开关切换时更新比例并精确失效对应 index 区间。

##### [中]
22. **条漫未实现 `cancelPrefetchingForItemsAt`，预取与可见页共用 3 并发队列且 3× 缩放不重解码**
    - 位置：`ComicVerticalViewController.swift:207-210,525-598,660-703,764-790`、`ImageDirectoryComicPageSource.swift:14-20,107-149`
    - 问题：只实现 `prefetchItemsAt` 漏掉 `cancelPrefetchingForItemsAt`，与 `docs/comic-reader.md:36`「取消离屏请求」不符；手动 `prefetchAround` 与系统预取叠加。预取只执行前查一次 `op.isCancelled`，解码开始不可取消且照样写入 160MB 缓存挤掉可见图；预取与当前屏 `image(at:)` 共用同一 3 并发队列，快速滑动时可见页高优先级任务等预取让槽。另外 `targetPixelSize` 宽度固定用 `bounds.width` 不含 `zoomScale`，放大 1×–3× 只拉伸原图，流畅模式 3× 下明显模糊且放大结束不补高清图。建议实现预取取消并加 `cancelPrefetch` 接口、预取独立限流队列、移除手动重复预取，`targetPixelSize` 乘 `zoomScale`（或分档）并在捏合/双击结束时刷新可见 cell 目标尺寸。

23. **条漫书签作用于顶部擦边页；条漫目录残留 RTL 倒序**
    - 位置：`ComicVerticalViewController.swift:625`、`ComicReaderViewModel.swift:150-163`、`ComicReaderScreen.swift:501`、`ComicBookmarksView.swift:209-220,327-331`
    - 问题：条漫顶部 8pt 落在第 10 页（哪怕屏幕 2/3 是第 11 页）时点书签标记的是第 10 页，且同屏已有书签时图标不高亮；书签跳回也只到页顶。目录 `rightToLeft: settings.rightToLeft` 不看是否条漫模式，单页设过 RTL 后切条漫目录仍按 `[1,0],[3,2]` 两两倒序。建议书签按视口中心/最大可视面积页判定，条漫模式目录强制 `rightToLeft: false`。

24. **设置面板取消/独立切换/恢复默认语义不一致，4 项偏好不受「本书独立」约束**
    - 位置：`ComicSettingsFlow.swift:5-14,126-129,549-559,578-598,614-619,728-772`、`ComicReaderSettings.swift:209-268`
    - 问题：除根因 S3 的「关独立后改全局再取消不回滚全局」和下滑绕过外：
      - 面板「本书独立设置」footer 宣称画面偏好仅保存在本书，但 `comicFit`（单页适配）、双击放大开关/倍数、`comicAutoDouble` 都直接读写全局 `AppConfigKeys`，开启独立也会改到其它漫画。
      - 「恢复默认」在非独立模式把这 4 项一起重置，独立模式反而保留面板显示的旧值，重置结果与面板可见状态不一致。
      - 死代码/无效参数：`initialCategory` 只判断 `!= nil`（`.image`/`.page` 无导航作用）；`ComicReaderViewModel.deleteBookmark(_:)` 全工程无调用方（书签页无侧滑删除入口）。
    - 建议：若属本书偏好纳入 `ComicReaderSettings` 持久化，若属全局则分组标注「全局通用」并统一重置行为；清理或实现死参数/死方法。

25. **目录网格 `prefetchTasks` 句柄覆盖竞态与筛选切换残留任务**
    - 位置：`ComicBookmarksView.swift:464,574-588,777-800`
    - 问题：旧任务 A 被取消后闭包稍后返回仍执行 `self?.prefetchTasks[page] = nil`，把同页新任务 B 的字典槽位清掉，B 此后无法取消/去重。`slots` 筛选变化触发 `reloadData()` 时不取消已不在筛选结果内的预取任务（仅 `deinit` 兜底取消）。建议字典值包一层 box/token 仅当引用仍是自己时才删除，`slots` 变更时取消不在新 `slots` 集合中的任务。

#### 已核实无问题的点（避免误报）
- **条漫 cell 图片防串页到位**：`ComicVerticalViewController.swift:753-762,801-803` 在 `prepareForReuse` 取消任务并清空 `currentKey`，回调同时校验 `!Task.isCancelled && self.currentKey == key`。
- **书签不会悬空**：漫画书签存于 `book.bookmarkData`（`ComicReaderViewModel.swift:84-88`）随 `Book` 实体生命周期销毁。
- **PDFKit 未跨线程并发访问**：`PDFComicPageSource` 在 `init` 缓存 `pageCount`/`pageSizes`，渲染集中在 `maxConcurrentOperationCount = 1` 的队列，未发现后台并发碰 `PDFDocument`。
- **ZIP bit 3 与路径穿越**：`extractEntry` 尺寸取自中央目录，本地头 bit 3 为 0 不影响数据定位；输出文件名固定 `%06d.<白名单扩展名>`，`../` 不参与落盘路径；裁白边像素扫描有界未越界。

---

### 3.5 `RemoteSources`（Cloud 网盘 / WebDAV / Bangumi）

除根因 S4（WebDAV 下载阶段路径穿越）、S5（OAuth 刷新竞态）外：

#### Cloud（百度网盘 / 阿里云盘）

##### [高]
1. **Client 刷新只写 Keychain，`CloudDriveStore` 内存镜像脱节导致旧 refresh token 回写覆盖**
   - 位置：`BaiduPanClient.swift:602,470`、`AliyunPanClient.swift:636,676`、`CloudDriveStore.swift:75,112,162,186`
   - 问题：Client 刷新成功后直接 `CloudCredentialStore.saveSession` 落盘，不更新 `@MainActor CloudDriveStore.sessions`（与 `docs/cloud-drive.md:25-26` 描述不符）。用户在设置页切换阿里存储盘时，`selectDrive` 从内存旧 `session` 取出含旧 refresh token 的副本整体写回 Keychain，把刚轮换的新 refresh token 覆盖作废，下次刷新失败登出。反向地，client 刷新失败 `clearSession` 只清 Keychain 不清内存 `sessions`，`isSignedIn` 仍显示已登录；`refreshKey` 拼内存 `accessToken` 也不会因刷新变化而刷新列表。
   - 关联：`performRefresh` 在发起刷新前捕获 `session` 快照，网络返回后只改 token 字段整体 `saveSession`（`AliyunPanClient.swift:606-624`、`BaiduPanClient.swift:557-590`），刷新在途期间若 `selectDrive` 切盘或 `refreshAccountName` 更新了 `accountName/driveOptions`，会被旧快照回滚。
   - 建议：会话写入/清除统一走 `CloudDriveStore` 入口（或回调同步内存）；`selectDrive`/`performRefresh` 写回前重读 Keychain 最新 session，仅合并修改的字段；`isSignedIn` 以同步后状态或 Keychain 为准。

2. **下载器只认 2xx、无大小/哈希校验，HTTP 200 错误体可入库；无断点续传与直链过期恢复**
   - 位置：`Packages/Sources/RemoteSources/Cloud/CloudFileDownloader.swift:107,125,137-144`、`AliyunPanClient.swift:571-579`
   - 问题：`didFinishDownloadingTo` 只看 `200..<300` 就移动到目标并 `finish(.success)`，不校验 body 是否 JSON/XML 错误包、不核对 `Content-Length`/`CloudEntry.size`/网盘哈希。百度 dlink/CDN 在链接失效或风控时可能 HTTP 200 返回错误体，保存为 `.epub` 送导入器产生莫名解析失败。无 `resumeData`/`Range` 断点续传，网络中断或 3600s 超时后整包重下；阿里直链 `expire_sec: 900` 固定 15 分钟，排队或下载超时后不重新调用 `downloadRequest` 刷新直链只报错一次。`AliyunPanClient.swift:579` 未像百度（`BaiduPanClient.swift:264-266`）强制升级 `https`，若返回 http 链接有中间人篡改风险。磁盘满/写盘失败在 `:142-144` 被统一映射成 `.network("下载超时/网络请求失败")`，误导排查。
   - 建议：下载器接收 `expectedSize` 和可选哈希，落盘前核对字节数与哈希；解析错误体具体 errno/code，对链接过期/401/403 重新获取 `downloadRequest` 重试一次；支持 `Range`（校验 206，返回 200 则覆盖重下）；阿里下载 URL 强制 https；`NSFileWriteOutOfSpaceError` 单独映射磁盘空间不足提示。

##### [中]
3. **Keychain 增删改 OSStatus 全部丢弃，持久化/删除失败无感知**
   - 位置：`CloudDriveTransport.swift:70,81,85`（`KeychainSecretStore`）
   - 问题：`set` 返回 `Void`，`SecItemUpdate`/`SecItemAdd`/`SecItemDelete` 的 OSStatus 均未检查。设备锁定（`errSecInteractionNotAllowed`）或 `errSecDuplicateItem` 时刷新后的新 refresh token 未落盘，下次用旧（已旋转作废）token 刷新失败强制登出；退出登录删除失败被吞掉后重启「复活」。`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` 只在 Add 分支设置，Update 不修正旧属性。
   - 建议：协议改 `throws` 传递错误；Update 遇 NotFound 走 Add、遇 Duplicate 回退 Update；按需显式更新 `kSecAttrAccessible`；删除失败至少记诊断并标记内存不一致。

4. **限流无退避重试、部分限流码漏映射；请求用默认 60s 超时与共享会话**
   - 位置：`BaiduPanClient.swift:187,300,608`、`AliyunPanClient.swift:293,363`、`CloudDriveTransport.swift:12`
   - 问题：百度只把 `errno == 20012` 映射 `rateLimited`（漏 31034 等），HTTP 429 body 无 `error` 字段时返回 `.server(code:"429")`；阿里虽映射 `TooManyRequests`，但两端没有任何地方捕获 `rateLimited` 做退避或读 `Retry-After`（同仓库 WebDAV 已有 429 退避可参考），限流直接打断目录加载。请求未设 `timeoutInterval`，用 `URLSession.shared` 默认 request 60s / resource 7 天且带共享 cookie/cache，挂起请求叠加等待很久。
   - 建议：传输层统一识别 HTTP 429 + body 限流码，读 `Retry-After` 做有上限指数退避；API 请求设 15–30s 超时并用 `URLSessionConfiguration.ephemeral`（禁缓存/剥离 Cookie）。

5. **授权轮询遇一次瞬时网络错误即终止；百度轮询先解析 body 后查 HTTP 状态**
   - 位置：`CloudAuthSheet.swift:272,294,301`、`BaiduPanClient.swift:417`
   - 问题：`runBaidu`/`runAliyun` 对 `poll...` 无任何容错重试，切后台回前台一次 DNS 抖动/502/429 即整体进入 failure 状态，扫码进度作废重来。阿里固定 2s 轮询遇限流不拉长间隔；二维码 UI 有效期写死 180s 未读服务端字段（有 `QRCodeExpired` 兜底）。`pollDeviceToken` 先 `parseTokenPoll(data)` 后查 HTTP 状态码，非 2xx 返回非 JSON 时误报 `invalidResponse`。
   - 建议：轮询内对 `.network`/5xx/`.rateLimited` 容错 3–5 次并退避，仅对拒绝/过期立即终止；百度先检查 HTTP 状态（同时尽量提取 body 错误码）再解析 token。

6. **切换账号/凭证/存储盘后旧勾选与旧列表未隔离**
   - 位置：`CloudBrowserView.swift:108,112,137,251,465`、`CloudDriveModels.swift:256`
   - 问题：`onChange(of: cloud.sessions)` 只按 `sessions[provider] != nil` 过滤 `selection`——同平台重新授权换另一个账号时 `selection` 原样保留旧账号条目，在新账号点导入会拿旧 `entry.id` 请求。`onChange(of: cloud.credentials)` 完全不清 `selection`。`CloudSelectionKey` 只有 `provider + entryID` 不含账号/`driveId`。阿里切存储盘根视图 `.id` 只含 `provider + root.id`（固定 `"root"`）不含 `driveId`，且 `load()` 返回前不清旧 `entries`，切换瞬间旧存储盘文件仍可点选。
   - 建议：`selection` 绑定当前 `clientId + driveId`（账号/存储盘变化清空或隔离），凭证变化同步清空；根列表 `.id` 纳入 `driveId` 与 `rootPath`，加载期间禁用旧条目交互或显示骨架 loading。

7. **URL/参数编码与分页游标缺陷**
   - 位置：`BaiduPanClient.swift:238,255,373,384`、`AliyunPanClient.swift:286,462`、`CloudBrowserView.swift:497`
   - 问题：
     - 百度 `dir` 用 `URLComponents.queryItems` 编码，`+` 不会编码成 `%2B`（空格编成 `%20`），目录名含 `+`（如 `/apps/C++`）被服务端按 form-urlencoded 解析成空格，查询报 `errno -9`。应额外把 `+` 替换为 `%2B`。
     - `fileMetaRequest` 手拼 `"fsids": "[\(fsId)]"` 未 JSON 转义，而 `parseList` 在 `fs_id` 缺失时把 `id` fallback 成 `item.path` 或文件名（含 `/`、引号即拼出非法 JSON）。建议 `JSONSerialization` 序列化数值数组，`fs_id` 缺失条目跳过/标记不可下载。
     - 阿里 `pollQRCodeStatus` 把 `sid` 直接字符串插值进 URL path，`URLComponents(...)!` 和 `components.url!` 双重强解包，异常 `sid` 含非法 `%` 转义可崩溃。建议 path segment 编码并去掉 `!` 改抛 `invalidResponse`。
     - `loadMore` 用 `fresh.isEmpty` 提前把 `nextMarker` 置 nil（本页全为重复项但服务端给了新 marker 时截断后续页），游标循环只比相邻两次 marker 无法检测 A→B→A 环路。应只看服务端 marker 是否为空并维护已见 marker 集合。

##### [低]
8. **内置凭证测试断言冲突 & 协议适配层死代码**
   - `CloudBuiltInApps.swift:10-16` 当前四项全空，**无 secret 泄露**；但头注释鼓励维护者填凭证重编，而 `Tests/CloudDriveTests.swift:872` 硬编码断言 `CloudBuiltInApps.all.isEmpty`——维护者按注释填内置 AppKey 后测试必败（测试已支持 `builtIn:` 参数注入，建议删掉对全局静态 `.all` 的断言）。内置百度 App 必须编译进 SecretKey，本身必然随安装包公开，不能当保密凭证，需依赖百度后台配额限制。
   - `RemoteSources/Core/RemoteBookSource+Providers.swift:38,62,82,138` 的 `CloudRemoteBookSource`/`makeRemoteSource` 生产零调用（仅 `Tests/WebDAVTests.swift` 引用），生产走 `CloudClientFactory` + `CloudFileDownloader`。该适配层不共享缓存，且 `listItems` 把传入 `path` 当阿里 `folder.id`（`file_id`）发送（`AliyunPanClient.swift:553`），未来传入 `"/sub"` 路径会报 `NotFound.FileId`。若不接入统一管线建议移除或明确标注，保留时目录导航应传结构化 `CloudFolder`（同时携带 `id` 与展示 `path`）。
   - `BaiduDeviceCode.qrcodeURL`（`BaiduPanClient.swift:82`）解析后 UI 未使用，属冗余字段。

#### WebDAV

##### [高]
9. **进度冲突按 `lastOpenedAt` 裁决，而每次保存/退后台 flush 都刷新它；书签整组二选一丢失**
   - 位置：`Packages/Sources/RemoteSources/WebDAV/WebDAVModels.swift:487-511`（已核）、`Packages/Sources/InterLineCore/ReadingSession.swift:79`、`Packages/Sources/EpubFeature/Reader/Engine/ReaderViewModel.swift:470-473`、`WebDAVStore.swift:326-337`
   - 问题：`resolveBookProgress` 用 `openedAt`（即 `Book.lastOpenedAt`）比新旧，但 `ReadingSession.save` 在翻页防抖、60s checkpoint、退后台 `flushProgress`（即使 locator 未变）都会把 `book.lastOpenedAt = .now`。
     - 典型场景：A 设备 12:00 读到 80% 并同步；B 设备停在 30%，12:05 切多任务触发 `flushProgress`，把 30% locator 配上新 `lastOpenedAt=12:05` 上传，B 胜出覆盖云端，A 回前台同步被拉回 30%。
     - 书签 `bookmarkData` 是整组 Locator JSON 数组（`ReaderViewModel+Navigation.swift:846`），合并规则 `primary.bookmarkData ?? secondary.bookmarkData`（`:510`）意味着胜方只要有书签，另一端新增或删除的书签整组丢失；设备时钟偏快会长期霸榜。另外只比 `abs(remoteDate - localDate) > 1.0` 再退化比 `progress`，可能把页码/位置回退但 progress 略高的一方判胜。
   - 建议：新增独立 `progressUpdatedAt` 仅在 locator/页码真实变化时更新（远端回写本机时保留远端时间而非刷成 now）；书签按稳定键做并集合并加墓碑删除记录；对无重读动作的大幅进度回退增加保护。

10. **`InterLine-sync.json` 读-改-写无并发控制（无 ETag 条件写），且损坏 JSON 永久卡死后续同步**
    - 位置：`WebDAVStore.swift:276-283,388-391`、`WebDAVClient.swift:480-488`
    - 问题：两台设备同时 GET 旧清单各自合并后无条件 PUT 覆盖（无 `If-Match`），后上传者把先上传者独有的进度/时长从清单抹掉（清单级 last-write-wins）。上传 PUT 被 `autoSyncTask?.cancel()` 或杀进程截断后，后续每次 `syncProgressNow` 都在 `JSONDecoder().decode` 抛 `invalidBackup`，没有任何用本机快照重建云端的自愈路径，只能用户手动去服务器删文件。
    - 建议：GET 记录 `ETag`，PUT 携带 `If-Match`（首次创建用 `If-None-Match: *`），412 时重新拉取合并（限制重试次数）；或先 PUT 临时文件再 WebDAV `MOVE` 覆盖目标清单；decode 失败时将远端坏文件改名备份并用本机合并结果重建。

11. **增量备份仅凭「远端文件名存在」跳过上传，半截远端文件永久污染备份并一票否决恢复**
    - 位置：`WebDAVStore.swift:431-463`（已核）、`LibraryBackup.swift:351-361`
    - 问题：已有文件名取 `listDirectory` 的 `\.name`（`name` 优先取 `displayname`，若服务端 `displayname` 与实际文件名不一致，判断还会失灵/误判）不比大小/ETag/哈希。某次大文件 PUT 中断在服务端留下截断 `<sha256>.epub` 后，后续每次增量备份都跳过它，而最后上传的 `InterLine.json` 清单正常引用它。恢复时 `LibraryBackup.read` 对任一书籍 SHA-256 不符直接抛 `fileReadCorruptFile` 中止整个恢复；封面只检查是否普通文件，半截封面静默写入书库。
    - 建议：跳过前比对远端 `size` 与本地字节数一致（远端文件名统一用 `href` 末段而非 `displayname`）；上传先写 `.part` 成功后 `MOVE` 改名覆盖；恢复下载后先算 SHA-256，单本损坏重试或单独报错跳过继续其余恢复，并在摘要报告失败明细，不要一本坏书否决全库。

##### [中]
12. **`WebDAVXMLParser` 去重条件写反、放行无有效 propstat 条目，且 href 双重百分号解码导致路径错位**
    - 位置：`Packages/Sources/RemoteSources/WebDAV/WebDAVXMLParser.swift:28-64,222-252`（核心 `:249`）
    - 问题：
      - `:249` 写 `if hasValidPropStat || !entries.contains(where: { $0.path == entry.path }) { entries.append(entry) }`：正常带 200 propstat 条目恒为真**永不去重**，服务端/聚合网关返回重复 `<response>` 时 `WebDAVEntry.id == path` 重复，SwiftUI `ForEach` 报 ID 冲突且勾选状态错乱；只有 404 propstat 的条目（如失效软链接）只要未重复反而被 append 成正常文件。`entries.contains` 是 O(n²) 查找。应改为 `guard hasValidPropStat else { return }` + `Set` O(1) 去重。
      - `href` 解析对无 scheme 相对 href 调 `fullyDecodePercent` 连续做 2 次 `removingPercentEncoding`（绝对 URL 经 `URL.path` 已解码一次再叠 2 次最多 3 次）。真实文件名含字面 `%`（如 `a%20b.epub`）被二次解码成 `a b.epub`，重新编码后下载到错误文件或 404（现有测试 `Tests/WebDAVTests.swift:162` 只测了人为双重编码字符串，未覆盖字面 `%`）。`%2F` 被解码成 `/` 后经 `normalizePath` 拆成多级目录；无 scheme 分支只按 `?` 截断未剥 `#fragment`；href 不在 `baseURL.path` 前缀下时原样返回再被 `url(forPath:)` 拼接造成路径前缀重复。
    - 建议：基于 `percentEncodedPath`（或原始编码态字符串）先剥掉原始 `?query`/`#fragment` 后**只做一次**百分号解码并按分段处理；按 `(scheme, host, port)` 与前缀正确归一化相对 href。

13. **重定向只比较 `host`（跨端口/HTTPS→HTTP 泄露 Basic 凭证）；自签名证书豁免对重定向后任意主机生效**
    - 位置：`WebDAVClient.swift:116-128,164-169,282-287`
    - 问题：`redirectedRequest` 只判 `targetHost != originalHost` 不判端口和 scheme。`https://192.168.1.10:5006` 302 到 `http://192.168.1.10:5244`（同 IP 局域网明文已被 ATS `NSAllowsLocalNetworking` 放行）或跨端口时 `Authorization: Basic ...` 原样发出。开启 `allowUntrustedCertificate` 后，`SessionDelegate` 与 `StreamingDownloader` 对任何 `protectionSpace` 的 ServerTrust 都直接 `useCredential` 放行，不校验 host/port——AList 跳外部对象存储 CDN 时重定向目标被劫持也信任自签名证书。
    - 建议：重定向比较规范化 `(scheme, host, port)`（含默认端口 80/443），不一致一律剥离 `Authorization`（尤其禁止 HTTPS→HTTP 携带凭证）；ServerTrust 放行前校验 `protectionSpace.host` 与端口匹配原服务器。

14. **`Retry-After` 转 `Int` 溢出崩溃；上传/下载不走 429 退避；每次请求新建 `URLSession`**
    - 位置：`WebDAVClient.swift:37-76,223-230,491-508,517-520`
    - 问题：`:518` `Int($0 * 1000)` 之后才 `min(..., 3000)`，异常 `Retry-After: 1e20` 在转 `Int` 时溢出 fatal trap 闪退（应先把值夹到 `0...60` 有限范围再乘 1000 转 Int）。`sendWithRateLimitRetry` 也不支持 RFC 7231 HTTP 日期格式的 `Retry-After`；`uploadFile`/`downloadFile` 直接调 `transport.upload/download` 绕过 429 退避，整库备份几百本书遇到限流立即中断。每次请求都新建 `ephemeral` `URLSession` 并在完成后销毁，无法复用 TCP/TLS 连接，Digest 认证缓存每次清空导致先发 Basic 吃 401 再发 Digest，请求量翻倍更易触发限流。
    - 建议：安全解析夹紧 `Retry-After`；上传/下载纳入退避重试（下载写临时 `.part` 文件）；每个 client/transport 复用单个 `URLSession` 并用统一 URLSession 认证挑战处理 Digest。

15. **进度同步在独立 context 直接覆盖正在阅读的书；前后台频繁取消网络任务；手动同步遇忙直接返回伪结果字符串**
    - 位置：`WebDAVStore.swift:176-178,202-208,233-234,263-380`、`RootTabView.swift:40-45`
    - 问题：`syncProgressNow` 新建 `ModelContext(container)` 在主线程无过滤拉全表 `Book` 与全部 `ReadingRecord`（记录随时间无限增长），然后覆盖 `locatorJSON/totalProgression/bookmarkData`。阅读器若压在导航栈下未销毁（回前台只要距上次超 60s 就会触发同步），内存里 `currentLocator` 不更新，下一次翻页/checkpoint 又把旧进度写回并刷新 `lastOpenedAt` 形成拉锯。`triggerAutoSyncOnExit/Foreground` 一上来就 `autoSyncTask?.cancel()` + `endActiveBackgroundTask()`，切回前台立刻取消仍在飞行的后台 PUT 并结束后台任务断言，增大上传半途截断概率。手动 `syncProgressNow` 遇到 `isSyncing == true` 在 `:264` 直接返回字符串 `"同步进行中…"` 而不排队，调用方把它当同步结果展示。
    - 建议：活动阅读会话中的书跳过远端回写（或发通知让阅读器确认后跳转）；改用 `pendingAutoSync` 串行接续而非反复取消飞行中的网络请求；手动同步在已有任务时 `await` 现有任务或排队补跑；全表拉取放后台 `ModelActor` 并按需过滤。

16. **公网 HTTP 被 ATS 拦截只给英文系统错误；Keychain 保存失败无提示**
    - 位置：`project.yml:54-55`、`WebDAVModels.swift:171-173`、`WebDAVSettingsView.swift:250,277`、`WebDAVClient.swift:68`、`WebDAVStore.swift:119`
    - 核实：项目只开 `NSAllowsLocalNetworking`、未滥用 `NSAllowsArbitraryLoads` 是正确的，`docs/webdav.md:32` 也准确说明公网明文受 ATS 保护。但设置页 footer 和示例 `http://局域网IP` 未明确提示公网必须 HTTPS，用户填公网 `http://` 报 `URLError -1022` 被包装成英文 `网络连接失败：The resource could not be loaded because the App Transport Security policy...`。另外 `saveServer` 忽略 `KeychainSecretStore.set` 结果，极端写入失败界面提示已保存而重启丢密码。建议把 `-1022` 单独映射为中文「iOS 安全策略禁止非局域网明文 HTTP，公网请改用 HTTPS」。

##### [低]
17. **XML 命名空间/嵌套文本与内存、死代码**
    - 位置：`WebDAVXMLParser.swift:12-14,66-76,118-156,218-219`、`WebDAVClient.swift:52-60`
    - `Foundation.XMLParser` 默认 `shouldResolveExternalEntities == false`（XXE 风险低，建议显式写出防误改）。开启 `shouldProcessNamespaces` 后忽略 `namespaceURI`（`:118-156`），非 `DAV:` 扩展命名空间里同名 `response`/`href` 标签也会污染状态；`textBuffer` 非栈式共享，嵌套子标签时 `didStart/didEnd` 清空缓冲会拼错外层文本；`inResourceType` 遇结束标签直接置 false 非栈式。PROPFIND 先整包 `data(for:)` 再同步建全部 entries，万级目录 XML 20–50MB 内存叠加。建议限定 `DAV:` 命名空间处理、用文本栈、XML 解析排序移非主 actor；删未读取的 `currentElement`（`:74,126,219`）。

**已核实无问题的 WebDAV 项**
- 密码只存 Keychain（`KeychainSecretStore` service `com.interline.webdav`），`UserDefaults` 只存元数据与同步开关，不进 `LibraryBackup`（有单测 `WebDAVTests.swift:301-305`）。
- 恢复暂存目录布局（原书/封面在根、`fonts/` 子目录）与 `LibraryBackup.export`/`read` 一致，无层级错位；`LibraryBackup.read` 在真正写库前做 SHA-256 与 hash/format/字体名校验（但如 S4 所述，挡不住下载阶段先越界覆盖本地文件）。

#### Metadata（Bangumi 刮削与批量调度）

##### [高]
18. **自动匹配无置信度门槛，误匹配写入 `bangumiSubjectID` 后被永久视为「已刮削」跳过**
    - 位置：`BangumiBatchScraper.swift:106-135`（已核）、`:180,563-575`、`Packages/Sources/InterLineCore/Book.swift:115-119`
    - 问题：`pickBestSeries` 在候选池取第一个平台匹配项或直接 `pool.first`，不比较本地书名与 Bangumi 标题相似度，系列定错后按卷号对上的书批量写入另一作品元数据。回退单书 `pickBestStandaloneMatch` 无卷号直接返回 `ordered.first`；有卷号只比 `volumeNumber == targetVolume` 不校验是否同系列。`mergeBookDraft` 虽只补空字段不改本地 `title`，但会写入简介/作者/ISBN/标签并**无条件设置 `next.bangumiSubjectID = detail.id`**，`hasScrapedMetadata` 只看 `bangumiSubjectID != nil`，后续默认开启的「跳过已刮削」永久跳过这本错配书。弹窗文案「仅补充空白…不会覆盖本地书名和已有封面」掩盖了写错作者/ISBN/简介并锁死的风险。
    - 建议：自动落库设最低置信度（规范化标题相似度阈值 + 平台匹配 + 卷号归属已确认系列；本地已有 ISBN 时要求候选 ISBN 一致）；无卷号盲选 `first` 不自动落库改放「待人工确认」；区分「自动猜测」与「用户确认」的 subjectID（或用独立确认标记字段）。

19. **限流链多处失效：3 路并发绕过节流，429 失败被缓存为空列表污染整轮匹配**
    - 位置：`Packages/Sources/RemoteSources/Metadata/BangumiClient.swift:729-744,869-879`、`BangumiBatchScraper.swift:644-695`
    - 问题：`searchBooksPage` 内用 `withTaskGroup` 同时并发 3 个 `fetchRelatedSubjects`，这 3 个请求既不经 `politePause` 也不经 `retryOnRateLimit`，错误被 `try?` 吞掉，形成 1 搜索 + 3 关联的瞬时突发。批量节流只是固定 `Task.sleep(320ms)`，429 后固定睡 2s 只重试 1 次且不读 `Retry-After`。更严重的是 `cachedVolumes`（`:648-656`）和 `cachedStandaloneSearch`（`:659-666`）用 `try?` 把 429/超时/5xx 失败转成 `[]` **写入缓存**：某系列触发一次 429，本轮后续所有书都拿到空卷表转而逐本回退单书盲搜，进一步放大请求量与误匹配面。`downloadCover` 不受 `politePause` 节流，且缩放 JPEG 编码在 `MainActor.run` 中执行（`BangumiClient.swift:875-878`）批量时卡 UI。
    - 建议：节流与 429 退避下沉到 `BangumiClient` actor 内统一执行（令牌桶间隔 ≥600ms，429 按 `Retry-After` 指数退避 3–4 次）；系列展开也走该通道并限制并发 ≤2；缓存仅在请求成功（HTTP 200 且 decode 成功）时写入；封面编码移到后台；`BangumiBatchScraper` 改注入 `BangumiClient` 依赖（当前硬编码 `.shared` 在 `:626,650,672,679`）以便测试。

20. **批量控制器取消/重启生命周期竞态、陈旧草稿全字段覆盖、失败谎报为「未找到匹配」**
    - 位置：`BangumiBatchScraper.swift:261-314,330-332,338,350,360-371,447,468-469,613-641`、`InterLine/App/BangumiFolderAndBatchSheets.swift:569-572,585-589,705`、`Packages/Sources/InterLineCore/BookMetadata.swift:123-125,144-153`
    - 问题：
      - `startXxxBatch` 可随时再次调用，`resetCounters()` 取消旧 `task` 并立刻覆盖 `self.task`，旧任务在 `:350`、`:447` 等路径仍写共享 `phase`，把新任务的 `.running` 覆盖成 `.cancelled` 导致 UI 提前显示停止、`isRunning=false` 再放出并发任务。
      - `cancel()` 立即把 `phase` 置 `.cancelled`；`scrapeAndSaveBook` 在 `:622` 检查后 `await downloadCover`（最长 20s），返回后**未再查取消**于 `:637` `BookMetadataChanges.save`——用户看到已停止后该书仍被写库。
      - 草稿在封面下载前由本地快照构造，下载后经 `BookMetadataChanges.save` 无条件全字段回写 `title/author/series/isbn/summary` 等——批量运行期间用户手动改过的字段会被旧草稿覆盖回去。
      - `LibraryChanges.begin()` 遇锁抛 `LibraryError.busy`、`fetchDetail` 遇 429/网络错误全被吞成 `return false`，UI 统一计入 `unmatchedItems` 显示「未找到精确匹配」，误导用户反复重试。
      - 系列写入 `try? FolderChanges.updateMetadata`（`:363-365`）丢弃错误仍无条件 `updatedFoldersCount += 1`（`:370`）；`totalCount`（`:472`）未按 `skipScraped` 扣除已刮削项，开始时与按钮「待处理 N 项」跳变；全表 `context.fetch` 与排序在 `@MainActor` 执行。
    - 建议：每次运行分配 `generation: UUID` 写 `phase`/计数前校验；所有 `await`（含封面）后写库前再次 `try Task.checkCancellation()`，`phase = .cancelled` 等收尾退出后再置（或文案显示「正在停止…」）；落库前基于最新 fetch 按字段「仍为空才补」而非全字段覆盖；把「网络/限流失败」「存储忙/写库失败」「未匹配」分开计数展示；系列写入用 `do/catch` 成功才计数；全量拉取排序移后台 actor。

---

### 3.6 App 壳层（`InterLine/App`、`InterLine/Settings`、`InterLine/Stats`）

除根因 S2、S6 及前述位于壳层的调用点外：

#### `InterLine/App`（书架 / 系列 / 导入 / 详情 / 刮削入口）

##### [高]
21. **外部安全作用域 URL 推迟到排队消费时才 `startAccessing`，`.fileImporter` 回调也未立即开启**
    - 位置：`project.yml:53`、`RootTabView.swift:86-91`、`ShelfView.swift:223-243,599-604`、`BookStorage.swift:54-73`
    - 问题：开了 `LSSupportsOpeningDocumentsInPlace` 时外部文件仍在提供方沙盒。`onOpenURL` 只把 URL 入队，轮到该项时 `stageImport` 才 `startAccessingSecurityScopedResource`（内部成对 `start/stop` 本身无误，但时机太晚）；`.fileImporter` 回调同样未当场开启。队列前有大文件时扩展可能已失效或返回 false，`NSFileCoordinator` 读取失败被归为 `needsReselection` 要求重新手选。另外 `stageImport` 内部 `Task.detached` 拷贝不继承父任务取消，点取消后大文件仍拷完才退出。应在两个回调第一时刻同步 `startAccessing` 并立即把文件复制到沙盒暂存目录（或立即启动持有 scope 的后台 stage 任务完成后再 `stop`），队列只接收沙盒 URL，staging 任务支持取消传播。

##### [中]
22. **延迟删除撞全局锁重试耗尽后彻底放弃，普通移动/编辑遇锁直接报忙**
    - 位置：`LibraryChanges.swift:64-76`（布尔 `writing` 锁遇忙直接抛 `.busy`）、`BookImporter.swift:35-87`、`ComicCache.swift:168-184`、`PendingDeletion.swift:94-112`、`LibraryView.swift:677-689`
    - 问题：导入或漫画解包持锁超 10s 时，`PendingDeletion.settle` 最多重试 12×700ms（约 8.4s）即放弃并 `hiddenBookIDs.subtract` 让书重新出现；移动系列/新建系列无重试直接弹错；批量刮削写库 `save` 同样遇 `.busy` 失败并因上游问题被计成「未匹配」。
    - 建议：`LibraryChanges` 改可挂起排队的 actor/异步信号量，并把哈希/解析/解包移出锁只留真正提交临界区；`PendingDeletion.settle` 区分 `.busy` 与普通错误采用更长退避。

23. **系列卡片 `FolderCover` 换封面后不刷新**
    - 位置：`InterLine/App/FolderCover.swift:36,49-62,80-90`；对比 `ShelfCover` 订阅 `CoverImages.didInvalidate`
    - 问题：`@State cover` 优先短路显示，`playback` 只含 `hashes` 与 `active`，既不监听 `CoverImages.didInvalidate`，重跑 task 时旧 `cover.hash` 仍在列表里也不清空。更换某书封面后系列卡片要等 6s 轮换到别的 hash 才变；关闭轮换、单书系列或「减弱动态效果」下永远停留在旧图直到视图销毁重建。建议 `.onReceive(CoverImages.didInvalidate)` 匹配当前 hash 时清空 `cover` 并把 revision 纳入 task id 重载。

24. **`@Query` 全量拉取含大 Data 列，派生列表每次 body 多轮 O(N) 过滤与 O(F×N) 查找**
    - 位置：`LibraryView.swift:15-16,114-141,333-343,524-527`、`FolderBooksView.swift:18,51-57`、`LibrarySearchView.swift:17-54,91-123`、`Book.swift:29-32`
    - 问题：`@Query` 无 predicate 拉全库所有分区 `Book`（随行带出 `locatorJSON`/`bookmarkData` Data 列）。`body` 每次求值全表 filter 多遍、`Dictionary(grouping:)`、找 max 再排序；`seriesName` 每本书线性扫 `allFolders.first`；搜索页计算属性 `matchedFolders/matchedBooks` 在条件与分支中重复求值，`folderRow` 每个系列行再跑一次 `visibleBooks.filter` 计数（每次击键 O(F×N) 加多轮 `localizedStandardCompare`）。阅读翻页/WebDAV 同步更新 `lastOpenedAt` 都触发全表 `@Query` 刷新所有页面。
    - 建议：`@Query` 加 `#Predicate`（`contentKind`、固定 `folderID` 等）按分区/文件夹查询；body 开头一次算好局部 `let` 分组字典、`folderCounts` 字典和 `id→name` 字典；搜索页缓存规范化小写字符串减少 `localizedStandardCompare` 开销。

25. **搜索承诺搜「系列」但 `book.series` 不参与匹配**
    - 位置：`LibrarySearchView.swift:5,63`（prompt「搜索书名、作者或系列」）vs `ShelfHeader.swift:113-115`（仅匹配 `title` 和 `author`）
    - 问题：未归入 `BookFolder` 的散书即使 EPUB 元数据带 `series`（详情页有展示）也搜不到；文件夹内书籍 `series` 与文件夹名不同也搜不到书。建议 `matchesShelfSearch` 加入 `series` 字段匹配并补测试。

26. **刮削单书「应用」未托管 Task 迟到覆盖草稿 / 关闭弹窗后静默写库；手动系列刮削默认覆盖已有作者/出版社**
    - 位置：`InterLine/App/BangumiScraperSheet.swift:71,572-574,638-665`、`BookMetadataEditor.swift:91-96`、`BookDetailScreen.swift:179-181,532-535`、`BangumiFolderAndBatchSheets.swift:394,450-471`
    - 问题：
      - `applySelection` 创建 `Task { @MainActor in ... }` 未存属性，下载封面（超时 20s）后无 `Task.isCancelled` 判断就执行 `onConfirm(next)`。期间「取消」按钮/返回/下拉关闭都没禁用。从编辑器打开时点「应用」后立刻取消，随后继续改书名，20s 内基于旧快照 `currentDraft` 的 `next` 直接整体覆盖 `draft` 冲掉新输入；从详情页打开时关闭弹窗后仍会静默落库。建议把 task 存 `@State` 在 `.onDisappear` 取消、下载前后查取消、`isApplying` 时禁用取消并 `.interactiveDismissDisabled(isApplying)`；编辑器回调改为增量合并并校验当前 draft 未变，详情页 sheet 已关闭时丢弃迟到结果。
      - 系列刮削 `applyAuthor`/`applyPublisher` 默认等于 `fetched.author != nil`，不看本地是否已有值，一键应用直接覆盖用户手改的作者（如汉化组署名）/出版社（单书刮削已按「本地为空才默认勾选」处理，行为不一致），footer 文案只承诺不覆盖系列名称。建议默认值改为对应本地字段为空。

27. **原生规范红线冲突与详情页小问题**
    - 位置：`BookDetailScreen.swift:142,566-574`、`FolderBooksView.swift:118-120`、`RootTabView.swift:47-63,200-205`、`BookMetadataEditor.swift:64-67`、`AppDependencies.swift:44,53`；对照 `docs/native-ui-guidelines.md:26-30`
    - 问题：
      - 书籍详情页/系列详情页不是全出血阅读画布，却隐藏导航栏背景与顶部滚动边缘模糊（`scrollEdgeEffectHidden`），滚动文字直接穿过顶部，绕过 Liquid Glass 过渡与系统降低透明度适配。建议去掉隐藏（氛围背景可放 `safeAreaBar` 而非隐藏玻璃）。
      - 导入进度浮层用手搓 `Color.black.opacity(0.32)` ZStack + 实色圆角卡片模拟模态，违背规范「禁止手搓假弹窗」；底层 `tabs` 未设 `.accessibilityHidden`、浮层未设 `.isModal`，触控被挡但 VoiceOver 可穿透聚焦触发底层书架按钮。建议改原生不可下滑关闭 `.sheet`（`.interactiveDismissDisabled(true)` + detents），或至少补 `.accessibilityHidden(shelf.progress != nil)` 与 `.isModal`。
      - `BookMetadataEditor` 禁用了有改动时的下拉关闭（`.interactiveDismissDisabled(hasChanges && !isSaving)`），但左上角「取消」无二次确认一键丢弃所有文字和已选封面修改——建议 `hasChanges` 时弹 `.confirmationDialog`。
      - `BookDetailScreen` 只在 `onAppear` 和刮削回调重算封面 `accent` 主色，从编辑器换封面保存后顶部 `ambientBackground` 仍是旧色（`LastReadCard` 有监听 `didInvalidate`，这里漏了）。
      - `AppDependencies.swift:53` 对 `reloadDefaults` 重复赋值（`:44` 初始化已传入），属冗余死代码（已核实闭包未捕获 `webdavStore` 本身，`AppDependencies` 闭包不存在循环引用）。

#### `InterLine/Settings`（设置 / 搜索 / 存储 / 导出）

##### [中]
28. **设置全文搜索单向子串匹配漏原名关键词，且三级页不能直达**
    - 位置：`InterLine/Settings/SettingsComponents.swift:201-204,217,261-270`、`GlobalReadingSettings.swift:95,122,471,481`、`Packages/Sources/InterLineCore/ReadingHUDSettings.swift:84,91`
    - 问题：匹配要求整个查询词是某条 keyword 子串，但 keyword 比界面控件原名短：
      - 搜「背景颜色」（Picker 原名 `:471`）：漫画关键词只有「漫画背景」，只返回电子书结果或不全。
      - 搜「电量显示」「进度显示」（HUD 原名）：关键词只有「电量」「进度」，返回不到 `.hud` 甚至空结果。
      - 电子书 `ebook.page` 关键词缺「卷页」「滑动」「快速淡入淡出」「颜色模式」，搜「卷页」反而命中 `comic.zoom` 跳到漫画设置（且全局电子书页本身也没提供卷页入口，见 Epub #17）。
      - `comic.image` 的 `path` 写「画面与缩放」实际 Section 标题是「画面」；`comic.zoom` path 写「翻页与缩放」实际是「适配与缩放」「翻页」。
      - 「漫画点击区域」「行距与段落」「管理导入字体」命中后只跳二级页（`.gestures`/`.ebook`），对应三级页仍需手动二次点击。路由枚举 `SettingsDestination` 本身无缺失分支（`SettingsView.swift:105-130`）。
    - 建议：keyword 补齐所有控件完整原标题或改双向规范化匹配；`SettingsSearchItem` 增加可选子目标/锚点支持直达三级页并校正 `path` 文案。现有搜索测试只测 6 个精选词，建议对全部控件原标题做召回断言。

29. **存储分析在书架删书/导书后不刷新，字节统计未排除目录自身**
    - 位置：`InterLine/Settings/StorageSettings.swift:18,116,203-205`、`SettingsComponents.swift:133-139`
    - 问题：`StorageBreakdown.measure()` 放 `Task.detached` 后台遍历（这点正确），但触发时机只有首次 `.task` 与本页 `perform` 收尾；Tab 保活期间书架删书、导入新书、WebDAV 恢复后不触发重新测量，存储条长期显示旧占用。`bytes(in:)` 统计所有枚举 URL 的 `fileSizeKey`（含目录项 inode 大小，未用 `totalFileAllocatedSizeKey`）。建议加 `.onAppear` 节流刷新 + 书库变更/缓存清理通知驱动刷新，统计时过滤目录并考虑 allocated size。

##### [低]
30. **备份快照主线程全表抓取与物理复制、清单版本未与 Schema 版本绑定**
    - 位置：`LibraryBackup.swift:275,291-331`、`StorageSettings.swift:100,139`、`InterLineSchema.swift:9`
    - 核实：恢复前 `read` 有 `version == 1`、哈希/符号链接/字段边界检查且在任何写库前执行；正常导出 sheet `onDisappear` 会清理临时目录（这两项没问题）。残余：`@MainActor init` 主线程 fetch 全表 map；`export()` 用 `copyItem` 把全部原书复制到 tmp（瞬时磁盘翻倍，同卷可用 `linkItem` 硬链接优先、失败回退 copy），被强杀/未呈现时 tmp 目录需启动兜底清理；清单 `version = 1` 硬编码与 `InterLineSchemaV1.versionIdentifier` 无关联约束。

#### `InterLine/Stats` 与阅读记录（跨 Core）

##### [中]
31. **`ReadingSession.save` 按绝对时间戳精确匹配 `day`，跨时区后同书同日拆成多条记录**
    - 位置：`Packages/Sources/InterLineCore/ReadingSession.swift:37,58-69`、`ReadingRecord.swift:12`、`LibraryBackup.swift:459-460`、`InterLine/Stats/StatsView.swift:344,542-546`
    - 问题：`day` 存的是「当地 00:00」对应的绝对 `Date`（北京 00:00 是 `16:00Z`，纽约 00:00 是 `05:00Z`），备份恢复直接保留原 `row.day`。跨时区恢复后或跨时区旅行继续读同一本书，`$0.day == day` 精确相等匹配不到同一本地自然日旧记录，新建第二条；若已有两条后续 `fetch.first` 只累加其中一条。`StatsView` 用 `calendar.startOfDay(for:)` 分组会把两条都放进同一天，日明细列表出现同书两行且标题「\(records.count) 本」虚增本数，单书时长被拆散。
    - 建议：查询改区间 `day >= startOfDay && day < endOfDay`（或持久化本地 `yyyy-MM-dd` 日期串作分桶键），日明细按 `bookID` 聚合后统计本数。

32. **统计页全量拉取所有历史记录并在每次 body 求值跑十余趟全量遍历**
    - 位置：`StatsView.swift:8,57-65,79,181-198,205-222,240-247`
    - 问题：`@Query` 无 predicate/limit 全量拉 `ReadingRecord`。每次 body 计算构造 `ReadingSummary`、`ReadingChartData`、`todayDuration` 各全扫一遍；`activeDays` 每次访问分配 `Set<Date>` 并被 `streak`/`streakHint` 间接调用 5–6 次；`weekTotals` 被算 3 次。数年使用累积数万条后，翻月/选图表/数字动画每次重绘在主线程跑十余遍全量扫描导致掉帧。建议按月 predicate 拉取月历与日明细，全量汇总指标在后台算好缓存成单一纯值聚合结果一次发布。

---

## 4. 「偏好设置三处联动」核对总表

核对 `AppConfigKeys`（`Packages/Sources/InterLineCore/AppConfigStore.swift`）、`PreferencesSnapshot`（`LibraryBackup.swift:135-204`）、`SettingsSearchIndex`（`InterLine/Settings/SettingsComponents.swift`）与热更新闭包 `makeReloadDefaults`（`InterLine/App/AppDependencies.swift:58-72`）：

| 设置项 / 键 | 1. 备份快照 | 2. 搜索索引 | 3. 阅读器热更新 | 结论 |
| --- | --- | --- | --- | --- |
| 电子书 `reader.settings.v2` 模型字段 | ✅ | ✅ 主要项齐（`ebook.page` 漏「卷页/滑动」等词） | ⚠️ 本地修改热更新正常，但非独立单书 Store 不跟随外部重载且回写覆盖（S3）；全局页主题/翻页双轨（Epub #16/#17） | 有缺陷 |
| 漫画 `comic.settings.v1` | ✅ | ⚠️ 「背景颜色」漏词、`path` 分组名与 Section 不一致 | ⚠️ 同 S3 非独立单书 Store 快照问题 | 有缺陷 |
| 漫画外置 4 键（`comic.autoDouble`/`doubleTapZoom`/`zoom`/`fit`） | ✅ | ✅（`path` 文案需校正） | ✅ `AppConfigStore` reload | 模型外键不受「本书独立」约束（Comic #24） |
| 点击区域 `reader.tapZones.v1` / `comic.v1` | ✅ | ✅（只跳二级页） | ✅ `ReaderInteractionStore` reload | ⚠️ 快照 nil 时旧覆盖不清理（S2） |
| 外观/书架标量、`highRefreshLock` | ✅ | ✅ | ⚠️ `AppConfigStore` 立即响应，但 Metal 卷页帧率/画质档位未订阅（Core #9） | Metal 不同步 |
| HUD 6 键 / 手势屏幕反馈 / `dailyGoalMinutes` | ✅ | ⚠️ 「电量显示/进度显示」搜不到 | ✅（亮度/竖屏经 onChange，HUD 经 `config`） | 搜索漏词 |
| `reading.brightness`、`library.detailOnOpen` | ❌ | ✅ 均在索引 | ✅ | **设计排除非缺陷**：`Tests/UIToolkitTests.swift:396` 明确注释属设备本地状态。但 `AppConfigStore.swift:123` 注释只标了 `shelf.sort/filter` 不备份，UI 也无提示，建议注释/文档补齐说明 |
| `shelf.sort` / `shelf.filter` | ❌（明确设计） | 不在（视图状态） | ✅ | 一致 |
| 诊断落盘开关 `reading.curl.log.enabled` | ❌（本地诊断开关，合理） | ✅ `about.diagnostics` | ✅ 写时即生效 | 合理 |
| 热更新统一入口 `makeReloadDefaults` | — | — | ✅ 覆盖 `ReaderSettingsStore`、`ComicSettingsStore`、`ReaderInteractionStore`、`HighRefreshManager`、`AppConfigStore` 5 处 | 入口齐，缺单书活跃子 Store 广播 |

---

## 5. 测试覆盖盲区汇总

### 5.1 零直接覆盖或名不副实的单元
- **`PendingDeletion` 零单测**：未覆盖撤销恢复隐藏集合、连续两次删除交错 flush、`.busy` 重试耗尽、`scenePhase` 触发时机。
- **`CloudFileDownloader` 零单测**：只测了 `DownloadSpeedTracker`。缺 HTTP 200 JSON 错误体、大小/哈希不符、直链过期重取、取消/断网临时文件清理、Range 200/206 处理、磁盘满错误映射测试。
- **`EPUBWordCounter` 零引用零单测**：缺 OPF `./`/`%20` 路径、GBK/Big5、数字实体、`<script>`/注释、CJK 扩展 B、超大 entry、重复 spine 测试。
- **`ComicCurlCoordinator` 零直接测试**：缺看门狗中断后排空 `queuedTurn` 等场景。
- **`BangumiClient` 网络层与 `BangumiBatchScrapeController` 无测试**：现有 Bangumi 测试全是纯函数匹配/DTO decode；控制器硬编码 `.shared` 导致无法注入 mock 测 429 退避、缓存不污染、取消后不落库。建议构造函数注入协议化 client。
- **`Tests/ReaderControlsTests.swift` 名实不符**：大部分在测 `ReaderSettings` 模型，几乎没测 `ReadingScrubber`（拖动方向拒绝、取消清理）、`ScrubPopover`（present/dismiss 状态机）、`VolumeKeyControl`（全工程零测试）、`ReadingHUD`/`BatteryMonitor`。建议把 `VolumeKeyControl` 的自写过滤/恢复顺序抽成纯逻辑层补测。

### 5.2 高价值缺失测试场景
1. **翻页并发与 continuation 配对**：预置挂起的 `turnContinuation` 和在飞 `pager` 动画时调用 `applyPreferences`/`invalidateCurlSnapshotsForVisualChange`，断言 continuation 在超时内以 false 恢复且 `turnQueue.activeTask` 归零（现有 `testApplyPreferencesInvalidatesCurlSnapshotsAndSchedulesResync` 只在静止态测）；`cancelPendingTurns` 后立即二次翻页交错测试。
2. **备份恢复边界**：目标机预置同 hash 书但 0 条/部分记录时恢复记录合并且幂等；快照 nil 键清除目标机旧覆盖（如 `comicTapZones`）；提交前字体失败回滚一致性；WebDAV 恢复含非空 entries/原书/封面/字体的端到端测试（现有 `testWebDAVRestoreLibraryInvokesReloadDefaults` 用空 `entries`）；远端半截书 `.part` 重传与单本损坏不否决全库。
3. **OAuth 并发令牌轮换**：`MockCloudTransport` 目前只能顺序返回，需支持并发/交错响应以测多实例 401 不重复刷新、不误删新 token，`performRefresh` 在途时 `selectDrive`/`accountName` 不被回滚。
4. **WebDAV 网络与 XML**：`URLSessionWebDAVTransport` 真实 URLSession 行为未测（HTTPS→HTTP 降级剥离 Authorization、跨端口、自签名对重定向 host、Digest 多轮、超大 `Retry-After` 不崩）；XML 含字面 `%`、`%2F`、`#`、`?` 文件名，重复 `<response>` 去重，仅 404 propstat 剔除，非 `DAV:` 命名空间干扰。
5. **日志与进度持久化**：`Tests/SettingsAndStatsTests.swift:383-417` 只测内存缓冲，从未开启 `isFileLoggingEnabled`（未测 2MB 轮转、锁外读并发）；跨时区 `$0.day == day` 拆记录与重复恢复日明细本数。
6. **漫画与阅读器控制器交互**：`ComicPagerHostController` 在测试里只实例化后断言纯函数配置；缺转场 `finished == false` 锚点对账、Metal 拖拽中外部 `update`、双页含封面时 `targetPixelSize` 与快照缓存键一致性、开启双击放大后边缘单击延迟测试。MOBI 缺非单调偏移、ZIP 缺累计预算/坏魔数主体/本地头与中央目录不一致测试。
7. **设置取消状态机**：初始独立→切非独立改全局→取消；面板内改完下滑关闭 vs 点 × 的结果一致性；非独立子 Store 在 `shared` 外部 `reloadFromDefaults` 后立即跟随且不反向写回。偏好键覆盖测试（`UIToolkitTests.swift:283-408`）目前手列键名白名单，建议改为遍历 `AppConfigKeys` 注册全集减去显式声明的不备份集合。

---

## 6. 建议修复路线图

### 第一批：数据安全与核心可用性（改动集中、收益最大）
1. **WebDAV 恢复下载前预校验清单字段与路径范围**，堵死 `../` 越界覆盖沙盒文件（S4）。
2. **备份恢复三项修复**：已有书籍合并 `ReadingRecord`、字体复制移入 commit 前回滚区、整库恢复 `apply` 对 nil 键清除旧值（S2）。
3. **翻页 continuation 与槽位契约修复**：`invalidateInFlightState` 内恢复 `turnContinuation`、`pager.reset()` 配对发中断回调、`turnRunID` 防旧任务清槽（S1）。
4. **导入队列与延迟删除窗口**：`ShelfView` 用 `importTask != nil` 判活性并分批交换队列（S6）；`RootTabView` 只在 `.background` 时 `flush`。

### 第二批：设置、账户与同步一致性
5. **统一 Epub/Comic 设置 Store 与面板语义**：非独立子 Store 订阅 `shared` 并抑制回写；两个「自定义设置」面板改本地草稿、完成一次性提交并保存 context（S3）。
6. **Cloud TokenManager 收口**：共享单实例刷新、401 比对 Keychain token、`clearSession` 前复核 refreshToken、Keychain 错误抛错、下载大小/哈希与错误体校验（S5 及 Cloud #1–#3）。
7. **WebDAV 同步健壮性**：独立 `progressUpdatedAt` + 书签并集合并；`sync.json` ETag 条件写 + 临时文件 MOVE + 坏文件重建；原书 `.part` 上传与远端大小核对（WebDAV #9–#11）。
8. **音量键与高刷同步**：音量键弹窗屏蔽补全、失活恢复顺序与按目标值去抖；Metal 卷页订阅 `HighRefreshManager` 开关；分页/条漫边缘热区去硬 `require(toFail:)`（Core #1/#7–#9、Comic #9）。

### 第三批：解析安全预算与交互状态机
9. **文件解析与导出安全**：MOBI 偏移单调校验、EPUB spine/条目/累计字节预算与取消前移、PDF/自动翻页数值 `isFinite` 夹紧、导出器 OPF 大小上限 + XML 解析器改写 + 封面 media-type 处理 + ZIP 边界与失败清理（S4、Epub #9–#15、Comic #1–#5）。
10. **阅读器与漫画宿主状态机**：`ScrollChapterTransition` 纳入取消/协调器；后台取消 `commitTask` 并递增 token；`usePublisherStyles` 注入边界；漫画 Metal 忙态合并外部跳页、`UIPageViewController` 完成后提交锚点、动画器循环引用清理、`queuedTurn` 中断排空；条漫触底/页内偏移持久化与裁剪后尺寸缓存（Epub 引擎项、Comic 分页/条漫项）。
11. **Bangumi 匹配与限流收口**：匹配置信度门槛与未确认不落库；统一 actor 节流与 429 退避、失败不写缓存；批量控制器 `generation` 与取消后落库前检查、按最新字段补缺与失败分类计数（Bangumi #18–#20）。
12. **壳层体验与规范收口**：安全作用域 URL 当场 stage；`LibraryChanges` 锁缩临界区/排队化；全局设置页主题/翻页双轨合一；脚注「查看原文」与图片 CSP；`FolderCover` 监听封面失效；统计区间查 `day` 与预聚合；详情页隐藏玻璃与假弹窗规范整改、设置搜索关键词与三级直达。

### 顺手清理（低风险重构）
- 删除死代码：`suppressCommit`（含不可达分支）、`CurlGeometry.coneTaper`、`MetalCurlPager` 旧测试转发方法（测试改直调 `CurlGeometry`）、`TurnQueueCoordinator.clearPending`、`ComicReaderViewModel.deleteBookmark`（或补 UI 入口）、未接线的 `CloudRemoteBookSource` 适配层（或修正阿里 id/path 后接入）、`AppDependencies.swift:53` 冗余赋值。
- 硬编码键名统一走 `AppConfigKeys`：`"reader.settings.v2"`、`"reading.edge"`、`"app.haptics"`、`"hud.show*"`，并消除 Store `reloadFromDefaults` 对 `.standard` 的硬编码。
- 更新过期注释（`ReaderViewModel+Navigation.swift:61,105` 翻页时长、全局设置页与 `FolderCover` 注释）；给 `docs/curl-engine-review.md` 加「历史归档已过时」标注或移出发布文档目录。
