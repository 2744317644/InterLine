# InterLine 代码评审修复跟踪清单

> **来源**：[code-review-2027-01.md](./code-review-2027-01.md)（全架构代码评审报告）
> **基线**：`main` @ `dc29f39`（`chore: 发布 v1.7.1`）
> **生成日期**：2027-01-01
> **说明**：把评审报告中的 6 个跨模块根因（S1–S6）与 130+ 条分模块发现去重、合并为 **112 个可勾选任务 + 5 个前置决策项**，按「数据安全与核心可用性 → 设置/账户/同步 → 解析预算与状态机 → 壳层与体验 → 清理与测试」排序。来源编号中的 `§3.x #N` 指原报告对应模块章节的条目号，`S1–S6` 指原报告第 2 节根因编号。

## 使用方式

- 完成后把 `- [ ]` 改为 `- [x]`，并在任务末尾追加 `PR/commit`（如 `— 已修（#123 / abc1234）`）。
- 每完成一个批次，执行文末「回归与验证」清单，并在进度总览里勾选对应项。
- 标记说明：**等级** = 高/中/低（沿用原报告定义）；**量** = S（≤0.5 人日）/ M（0.5–2 人日）/ L（>2 人日的重构）；「依赖」列出的决策项需先拍板。
- 预计工作量仅为排期参考，基于原报告描述的改动面估算。

## 进度总览

| 分组 | 任务区间 | 数量 | 完成 |
| --- | --- | --- | --- |
| 前置决策项 | D1–D5 | 5 | 5（全部已定） |
| 第一批：数据安全与核心可用性（P0） | CR-101 ~ CR-109 | 9 | 9（CI 单测通过，待真机冒烟） |
| 第二批：设置、账户与同步一致性（P1） | CR-201 ~ CR-224 | 24 | 24（CI 单测通过 run 53169623712，待真机冒烟） |
| 第三批：解析预算与交互状态机（P1/P2） | CR-301 ~ CR-352 | 52 | 52（CI run 53200893214 通过） |
| 第四批：壳层体验、规范与性能（P2） | CR-401 ~ CR-420 | 20 | 20 |
| 第五批：清理与测试补强（P3） | CR-501 ~ CR-507 | 7 | 7（CI run 53200893214 通过） |
| **合计** | — | **112 项 + 5 决策** | **112 / 112 项 + 5 决策**（CR 全部关闭；V-4 真机冒烟待设备） |

---

## 0. 前置决策项（开工前拍板）

- [x] **D1 偏好快照 `apply` 的 nil 语义** — 已定（2027-01-01）：选 A（整库恢复=替换语义：28 个受管字段非 nil 写入、nil → `removeObject` 回默认、快照外键不动；WebDAV=逐字段非 nil 合并：nil 不清旧值，双方非 nil 冲突取 `updatedAt` 较新快照，上传合并后快照）
  选择理由：整库恢复要完整还原到备份状态（nil 应回默认），WebDAV 要避免把「未设置」当「清除」误伤他端；同时 WebDAV 整份快照 LWW 上传会抹掉对端独有字段，故合并与上传均改逐字段。局限：显式关闭漫画独立覆盖（删键→nil）不通过 A 传播，后续如需传播再改为写显式关闭值。影响 CR-104、CR-203、CR-212。
- [x] **D2 设置面板关闭语义** — 已定（2027-01-01）：选 A（本地草稿，仅「完成」提交；× 与下滑都丢弃草稿；草稿覆盖 HUD 等全局 AppConfig 键）
  落地方式：面板会话持本地草稿（`settings` + `isIndependent` + HUD 子页修改的全局 AppConfig 键），子页也绑草稿；仅点「完成」一次性提交写回并触发防抖保存；× 与下滑都丢弃草稿（草稿模式下无需禁下滑）。影响 CR-203。
- [x] **D3 Bangumi 自动匹配确认策略** — 已定（2027-01-01）：选 A（Book/BookFolder/备份增加可选确认字段；自动匹配写 auto/false，手动确认写 manual/true；跳过逻辑只跳过已确认；旧备份缺字段视为已确认）
  落地方式：`Book`/`BookFolder` 增加可选 `bangumiMatchConfirmed: Bool?`（或 `bangumiMatchSource: String?`），备份 `Entry`/`Folder` 增加同名可选字段；自动匹配写 `auto/false`，用户手动选择/确认写 `manual/true`；批量「跳过已刮削」只跳过已确认项，旧备份缺字段视为已确认；`BookMetadataChanges.save` 支持显式置 nil 解除关联。影响 CR-346、CR-417、备份模型。
- [x] **D4 漫画 4 项外置偏好归属** — 已定（2027-01-01）：选 A（4 项全部迁入本书 `ComicReaderSettings` 的可选覆盖字段；无值回退全局 AppConfigKeys 默认；独立模式写本书，非独立写全局）
  落地方式：`ComicReaderSettings` 增加 4 个可选覆盖字段 `fit`、`doubleTapZoomEnabled`、`doubleZoom`、`autoDoublePage`，无值回退全局 `AppConfigKeys` 默认；独立模式写本书 JSON，非独立写全局；开启独立时以当前生效值作初值，恢复默认写代码默认值，阅读器改读解析后的值。影响 CR-203、CR-204、CR-411。
- [x] **D5 WebDAV 同步协议演进与兼容** — 已定（2027-01-01）：选 A（增量可选字段：`progressUpdatedAt` + 书签墓碑；新写 `version = 2` 仅作标记，行为按字段存在性裁决；旧快照/旧客户端缺字段回退旧逻辑；`sync.json` 用 ETag/If-Match 条件写，服务器不支持时回退）
  落地方式：`BookProgress` 增加可选 `progressUpdatedAt`；书签改稳定键并集 + `removedBookmarks` 墓碑；新写 `WebDAVSyncSnapshot.version = 2` 仅作标记，行为按字段存在性裁决（缺字段/旧设备回退 `openedAt`）；`InterLine-sync.json` PUT 用 `If-Match`/首次 `If-None-Match: *`，412 重拉合并，服务器不支持 ETag 回退旧行为。旧客户端忽略未知字段、写回时可能丢墓碑，属可接受降级。影响 CR-212、CR-213、CR-214。

---

## 第一批：数据安全与核心可用性（P0，对应原报告 §6 第一批）

> **实施记录（2027-01-01；CI 单测通过，真机冒烟待执行）**
> - CR-101：新增 `LibraryBackup.validateManifest()` + `stagedURL(in:name:)`，`read()` 与 WebDAV 恢复共用；`WebDAVStore.restoreLibraryFromWebDAV` 解码后、任何下载前调用；`BookStorage` 对 hash/format 做白名单夹紧。
> - CR-102：恢复时建立备份 `entry.id` → 本机既有/新建书籍映射；记录按 `(bookID, 本地日)` 合并（取较长时长），摘要新增「合并 N 条阅读记录」。
> - CR-103：字体改用 `LibraryFiles.installFont` 在 `commit(context)` 前安装（随 `files.rollback()` 回滚），`files.commit()` 后再 `commit(context)`；提交后 `prefs.applyRestore` + `reloadDefaults` 不再被字体异常打断。
> - CR-104：`PreferencesSnapshot.applyRestore`（nil → `removeObject`）用于整库恢复；`applyMerge`（只写非 nil）+ `PreferencesSnapshot.merge(local:remote:remoteIsNewer:)` 字段级并集用于 WebDAV，`syncProgressNow` 应用并上传合并后的快照。
> - CR-105：`invalidateInFlightState` 内恢复 `turnContinuation(false)`；`MetalCurlPager.reset()` 在途时回调 `onTurnInterrupted`；`beginTurnTicket(timeout: 4s)` 看门狗；`waitForCompletion/waitForValue` 给 commit/capture/prefetch/导航/动画等待加超时。
> - CR-106：`TurnQueueCoordinator` 增加 `beginRun/isCurrentRun/finishRun` 所有权与 `cancelAll` 清理；`turnPage` 仅 owner 清理 `activeTask` 并做延迟刷新。
> - CR-107：`ShelfModel.start` 改用 `importTask == nil` 判活；队列按批次原子 `batch = queue; queue.removeAll()` 消费，180ms 窗口后重新取批次。
> - CR-108：`BangumiApplyView` 将 apply `Task` 存入 `@State applyTask`、`onDisappear` 取消、`interactiveDismissDisabled(isApplying)`、封面下载后与 `onConfirm` 前查取消；批量刮削各 `await` 后与写库前补取消检查；编辑器增量合并见 CR-406。
> - CR-109：`RootTabView` 仅 `.background` 调 `pendingDeletion.flush()`，`.active` 触发前台同步，`.inactive` 不触发。
> - 验证：WSL `Ubuntu-24.04` `xtool dev build` 通过（`Build complete! (3.09 secs)`，写出 `InterLine.app`）；`swiftc -parse -swift-version 5` 覆盖 144 个文件 0 错 0 警告；新增回归单测 7 个（`SettingsAndStatsTests` 3、`WebDAVTests` 2、`EpubReaderTests` 1、`CurlEngineTests` 1），2027-01-01 GitHub Actions `Build` 全量 **232 个单测 0 失败**（run `53150459794`）；真机冒烟（V-4）待执行。

- [x] **CR-101 [高·M] WebDAV 恢复下载前预校验清单字段与路径范围**（来源：S4）
  - 问题：`WebDAVStore.swift:519` 解码远端清单后，`:537-576` 直接用未校验的 `item.filename`/`item.hash`/`font.file` 拼本地路径下载；`WebDAVClient.swift:324-328` 先删已存在目标文件再 move。被篡改清单用 `hash = "../../..."` 可在 `:582` 进入 `LibraryBackup.restore` 校验前覆盖损坏沙盒内既有书籍/封面/字体/配置库。
  - 修：抽出纯字段/路径校验函数供下载前与 `LibraryBackup.read` 共用；filename 仅允许 basename（禁止 `/`、`\`、`..`、空）、hash 为 64 位 hex、format 白名单、字体名校验；所有目标路径经 `standardizedFileURL` 确认位于对应暂存子目录之下；`BookStorage` 路径构造函数（`BookStorage.swift:42-44`、`:77-85`）也应对 hash/format 做白名单夹紧。
  - 位置：`Packages/Sources/RemoteSources/WebDAV/WebDAVStore.swift:519-582`、`Packages/Sources/RemoteSources/WebDAV/WebDAVClient.swift:316-331`、`Packages/Sources/InterLineCore/LibraryBackup.swift`、`Packages/Sources/InterLineCore/BookStorage.swift`。
  - 验收：Mock 客户端新增单测：篡改清单（`../`、绝对路径、非 hex hash、非法字体名）必须在任何 `downloadFile`/本地删除调用之前抛错；正常清单全量恢复通过；既有 `Tests/WebDAVTests.swift` 全绿。

- [x] **CR-102 [高·M] 备份恢复：已存在书籍的阅读记录被静默丢弃**（来源：S2-1）
  - 问题：`LibraryBackup.swift:458` `guard let book = inserted[row.book]`，而 `inserted`（`:439-455`）只含本次新建书籍。目标机已导入同 hash 书但无对应 `ReadingRecord` 时，备份里的时长记录全部跳过，UI 仍提示恢复成功。
  - 修：建立「备份 bookKey/hash → 本机全部（已有 + 新建）书籍」映射；按 `(bookID, 本地日)` 与本地记录合并去重保证幂等；摘要报告合并条数。
  - 位置：`Packages/Sources/InterLineCore/LibraryBackup.swift:439-461`。
  - 验收：新增单测：目标机预置同 hash 书且 0 条/部分记录 → 恢复后记录合并完整、重复恢复幂等不重复累加；摘要数字正确。可放 `Tests/LibraryAndShelfTests.swift`。

- [x] **CR-103 [高·S] 备份恢复：字体复制移入可回滚阶段，提交后收尾不中断**（来源：S2-2）
  - 问题：`LibraryBackup.swift:462-463` 先 `commit(context)`/`files.commit()`，`:465-475` 字体 `copyItem` 失败直接 throw，`defer files.rollback()` 已无备份可回滚，且跳过 `:477-480` 的偏好应用与 `reloadDefaults()`，UI 报「恢复失败」但书籍已入库、字体半恢复、全局设置未应用。
  - 修：字体复制放入 `context` 提交前的 `LibraryFiles` 可回滚阶段；提交后收尾改为不中断的逐项告警收集，且无论字体结果如何都执行 `prefs.apply` + `reloadDefaults()`。
  - 位置：`Packages/Sources/InterLineCore/LibraryBackup.swift:462-480`。
  - 验收：注入字体复制失败（如目标位置不可写）单测：数据库无半提交或按设计完整回滚；若提交后失败仍应用偏好且摘要含警告。

- [x] **CR-104 [高·M] 区分「整库替换恢复」与「增量同步」的快照 nil 语义**（来源：S2-3；D1-A 已定）
  - 问题：`PreferencesSnapshot.apply`（`LibraryBackup.swift:175-204`）全部 `if let`，源设备未设置/主动关闭的项（如删除 `reader.tapZones.comic.v1` 后快照为 nil）恢复到目标机时保留旧值；WebDAV 偏好同步（`WebDAVStore.swift:382-385`）复用同一方法，缺陷相同。
  - 修：按 D1-A 拆入口：`applyRestore` 整库恢复对 28 个受管字段非 nil 写入、nil → `removeObject`（快照外键不动）；`applyMerge` WebDAV 只写非 nil，nil 不动本机。同时把 WebDAV 偏好合并/上传改为逐字段：双方非 nil 冲突取 `updatedAt` 较新快照的值，一边 nil 保留另一边非 nil，合并后的快照再上传（现为整份快照 LWW）。补齐 `AppConfigKeys` 清单驱动的受管键集合，避免遗漏。明确关闭漫画独立覆盖（删键→nil）暂不传播；如后续需要传播，改为写显式关闭值。
  - 位置：`Packages/Sources/InterLineCore/LibraryBackup.swift:135-204`、`Packages/Sources/RemoteSources/WebDAV/WebDAVStore.swift:382-385`。
  - 验收：单测覆盖 `comicTapZones` 等 nil 键：整库恢复清除目标旧值、WebDAV 合并不误清；字段级合并/上传不因 nil 抹掉对端字段；快照外键不受影响；两模式均有测试。

- [x] **CR-105 [高·M] 翻页 continuation 配对与 `reset()` 中断回调**（来源：S1-1）
  - 问题：`CurlSyncCoordinator.invalidateInFlightState`（`:150-169`）不恢复 `turnContinuation`，视觉变更（改主题/字号/边距、30s 自动夜间跨点、系统深浅色切换）导致 `withCheckedContinuation`（`Navigation.swift:190`）永久挂起、`turnQueue.activeTask` 永不为 nil，后续点击/音量键/自动翻页全部卡死；`MetalCurlPager.reset()`（`:790-810`）清 `activeProgrammaticID`/`animation` 不发 `onTurnInterrupted`；外层等待与 `commitTask`/`captureTask` 等待均无超时。
  - 修：把 `resumeTurnContinuation(false)` 收进 `invalidateInFlightState` 内部保证原子配对；`MetalCurlPager.reset()` 在途动画/提交时统一取消收尾并配对回调；外层 continuation 与内部等待加 2–3s 超时 watchdog，超时作废票据并恢复阅读器。
  - 位置：`Packages/Sources/EpubFeature/Reader/Engine/Curl/CurlSyncCoordinator.swift:142-169`、`Packages/Sources/CurlEngine/MetalCurlPager.swift:790-810`、`Packages/Sources/EpubFeature/Reader/Engine/Curl/ReaderViewModel+Curl.swift:208-225`、`Packages/Sources/EpubFeature/Reader/Engine/ReaderViewModel+Navigation.swift:168-190`。
  - 验收：单测在挂起 `turnContinuation` + 在飞 pager 动画时调用 `applyPreferences`/`invalidateCurlSnapshotsForVisualChange`，断言 continuation 在超时内以 `false` 恢复、`activeTask` 归零；`reset()` 触发一次中断回调；现有 `testApplyPreferencesInvalidatesCurlSnapshotsAndSchedulesResync` 扩展静止/在途两态。

- [x] **CR-106 [高·M] TurnQueue `activeTask` 槽位竞争**（来源：S1-2）
  - 问题：`cancelPendingTurns`/`TurnQueueCoordinator.cancelAll` 立即把 `activeTask` 置 nil，但旧任务可能仍卡在不可取消的 `navigator.goForward`；新任务写入槽位后，旧任务结束时执行 `self.turnQueue.activeTask = nil`（`Navigation.swift:108`）抹掉新任务引用，后续并发 `performTurn` 并覆盖同一个 `turnContinuation`，被覆盖者永久泄漏。
  - 修：`TurnQueueCoordinator` 增加单调递增 `turnRunID`；尾部仅 `runID` 匹配时清理 `activeTask`；`performTurn` 每次 `await` 后检查 `Task.isCancelled`。
  - 位置：`Packages/Sources/EpubFeature/Reader/Engine/ReaderViewModel+Navigation.swift:108,124-134`、`TurnQueueCoordinator`。
  - 验收：单测：取消后立即二次翻页交错执行，旧任务结束不抹新任务引用；不会出现两个 `turnContinuation` 互相覆盖。

- [x] **CR-107 [高·S] 导入队列 180ms 窗口吞任务**（来源：S6）
  - 问题：`ShelfView.swift:202` 用 `queue.isEmpty` 判断活动消费者，旧任务在 `:306-308` `sleep(180ms)` 后 `queue.removeAll()`、`importTask = nil`。窗口内经外部 `.onOpenURL` 投递的文件追加后因 `begin == false` 返回，随后被 `removeAll()` 清掉，用户只收到第一批成功提示。
  - 修：改用 `importTask != nil` 判断消费者活性；按批次原子交换队列消费（取出当前批次后立即清空/切换队列）。
  - 位置：`InterLine/App/ShelfView.swift:202,223-243,306-308`。
  - 验收：单测/可测纯逻辑模拟 180ms 收尾窗口内追加任务不被丢弃；连续两次导入均提示成功。

- [x] **CR-108 [高·S] 取消/关闭后的迟到写库**（来源：S6；与 CR-406 协同）
  - 问题：单书刮削 `applySelection`（`InterLine/App/BangumiScraperSheet.swift:638-665`）创建未托管 `Task`，下载封面（最长 20s）后无取消检查即 `onConfirm(next)`；批量刮削 `BangumiBatchScraper.swift:622-637` 下载封面后未再查取消即 `save`，用户点停止后仍落库或覆盖编辑器草稿。
  - 修：Task 存 `@State`/属性，`.onDisappear` 取消；所有 `await`（含封面）后写库前 `try Task.checkCancellation()`；`isApplying` 时禁用取消并 `.interactiveDismissDisabled(isApplying)`；编辑器回调改增量合并，详情页 sheet 已关闭则丢弃迟到结果。
  - 位置：`InterLine/App/BangumiScraperSheet.swift:638-665`、`Packages/Sources/RemoteSources/Metadata/BangumiBatchScraper.swift:622-637`。
  - 验收：单测/Mock 封面下载延迟期间取消 → 无数据库写入、草稿不被覆盖。

- [x] **CR-109 [高·S] 对齐 RootTabView 前后台触发（`.background` 才 flush）**（来源：原报告 §6 第一批 4；相关 Epub §3.3 #3、WebDAV §3.5 #15）
  - 问题：前后台切换触发点过于宽泛：`.inactive`（通知中心/控制中心/来电）即触发进度 `flush`，刷 `lastOpenedAt` 并可能与在途导航/同步冲突；`RootTabView.swift:40-45` 前后台还会取消在飞 `autoSyncTask`。
  - 修：`RootTabView` 只在 `.background` 做退出 `flush`（阅读器内部在途导航的取消见 CR-314、WebDAV 同步收口见 CR-212/CR-218）。
  - 位置：`InterLine/App/RootTabView.swift:40-45,85`、`Packages/Sources/EpubFeature/Reader/Engine/ReaderViewModel.swift:467-473`。
  - 验收：单测/手测：下拉通知中心不触发额外 flush 与 `lastOpenedAt` 更新；真正切后台仍落盘。

---

## 第二批：设置、账户与同步一致性（P1，对应原报告 §6 第二批）

### 2A 设置 Store 与全局设置

- [x] **CR-201 [高·M] 非独立单书设置 Store 订阅 `shared.settings` 且不回写过期快照**（来源：S3）
  - 问题：非独立模式下子 Store 只在 `init` 拷一次 `shared.settings`，`reloadFromDefaults()` 对子 Store `guard book == nil` 直接返回；备份恢复/WebDAV 偏好同步后阅读页不热更新，随后面板改任意设置，`persist()` 执行 `shared.settings = settings` 把整份过期快照写回冲掉新全局设置；WebDAV 回写 `book.readingPreferences` 时已打开独立 Store 也不刷新。
  - 修：非独立 Store 订阅/转发 `shared.$settings`，抑制非独立态的整包回写（或基于当前 `shared.settings` 做字段级合并）；已打开独立 Store 监听本书偏好变更刷新。
  - 位置：`Packages/Sources/EpubFeature/Reader/Controls/ReaderSettings.swift:716-722,751-765`、`Packages/Sources/ComicFeature/ComicReaderSettings.swift:220-226,251-268`。
  - 验收：单测：非独立子 Store 在 `shared` 外部 `reloadFromDefaults` 后立即跟随；随后子 Store `persist` 不回写旧全局值；独立 Store 在 `book.readingPreferences` 变更后刷新。

- [x] **CR-202 [中·S] 单书 `persist()` 后触发防抖 `context.save()`**（来源：S3）
  - 问题：单书 `persist()` 只写 `book.readingPreferences`，不显式触发防抖保存，改完不翻页直接杀进程有丢失风险。
  - 修：`persist` 走统一的防抖保存入口（与翻页进度一致的 `context.save()` 调度）。
  - 位置：`ReaderSettings.swift`（单书 persist 路径）、`ComicReaderSettings.swift`。
  - 验收：单测/手测：改单书设置后不翻页等待防抖窗口 → 重启后值保留。

- [x] **CR-203 [中·L] 设置面板草稿化 + ×/下滑统一取消语义 + Comic 4 项外置偏好归属**（来源：S3、§3.3 #18、§3.4 #24；D2-A、D4-A 已定）
  - 问题：`cancelAndClose()`（`ReaderCustomizeSheet.swift:733-741`、`ComicSettingsFlow.swift:151-158,745-757`）只恢复本书快照；面板中途关掉「本书独立样式」后后续编辑写入 `shared.settings`，点 × 不回滚被改脏的全局值；点 × 回滚与下滑关闭保留修改结果相反，且两面板均未禁交互下滑；漫画 `comicFit`/双击放大/倍数/`comicAutoDouble` 4 项直读写全局 `AppConfigKeys`，开启本书独立也会改到其它漫画；独立模式「恢复默认」与面板显示状态不一致。
  - 修：面板会话内维护本地草稿（`settings` + `isIndependent` + HUD 子页修改的全局 AppConfig 键 `hudShow*`/`hudProgressStyle`/`hudBatteryStyle`/`readerStatusBarMode`），子页也绑定草稿，仅点「完成」一次性提交写回并触发防抖保存；× 与下滑关闭统一丢弃草稿。按 D4-A 把漫画 4 项迁入 `ComicReaderSettings` 可选覆盖字段（见 D4 记录）。
  - 位置：`ReaderCustomizeSheet.swift:38,92-105,152,733-741`、`ReaderSettingsFlow.swift:173-181`、`ComicSettingsFlow.swift:5-14,126-129,151-158,549-559,578-598,614-619,728-772,745-757`、`ComicReaderSettings.swift:209-268`。
  - 验收：状态机单测：初始独立→切非独立改全局→取消 → 全局回滚；× 与下滑结果一致（都丢弃）；草稿期间 HUD/字体等子页修改不落盘；独立模式改 4 项漫画偏好不影响其它书，非独立模式写全局；恢复默认与面板显示一致。

- [x] **CR-204 [中·M] 全局「设置 → 电子书」主题/跟随系统与翻页方式双轨合一**（来源：§3.3 #16、#17）
  - 问题：①阅读器写 `themePreset`/`colorMode`，渲染优先读它们；全局页 `themeBinding`/`followSystemBinding` 只改 `theme`/`customColorsEnabled` 不清 `themePreset`/`colorMode`，点色卡不生效，高亮态只看 `theme`。②阅读器菜单写 `resolvedPageTurnStyle`，全局页却直接绑 `scroll` 与 `animatePageTurn`：从滚动切回分页保留旧 `pageTurnStyle`（如 `.fastFade`）；关闭动画也不清 `pageTurnStyle`，两界面状态矛盾。
  - 修：全局主题/跟随系统写入时同时清空 `themePreset` 与 `colorMode`，高亮态按 resolved 外观计算；全局改绑统一四态 `resolvedPageTurnStyle`，动画开关与其做一致映射。
  - 位置：`InterLine/Settings/GlobalReadingSettings.swift:45,130,154,228-248,273`、`Packages/Sources/EpubFeature/Reader/Controls/ReaderSettings.swift:316-330,335,359-365,551-558,571-600`。
  - 验收：单测：全局点色卡/跟随系统后阅读器渲染外观变化正确；滚动↔分页、开/关动画切换后两界面 getter 一致。

### 2B 云盘（Cloud）

- [x] **CR-205 [高·L] 网盘 OAuth 令牌轮换竞态误删有效会话**（来源：S5、§3.5 Cloud 1）
  - 问题：每次请求新建 client actor，`refreshTask` 去重只在单实例内有效；401 后 `forceRefresh: true` 不比对 Keychain 是否已被并发流程刷新，两边用单次有效 refresh token 重复刷新，后到者 `invalid_grant`/`RefreshTokenInvalid` 后 `clearSession` 把新 token 一并删掉强制登出；`ShelfView.CloudClientCache` 批量导入期间缓存旧 client，中途改凭证/换应用后旧 client 拿旧 AppKey 刷新新账号 refreshToken 并清会话。
  - 修：按 `(provider, clientId)` 共享单一 client/TokenManager 实例；401 重试前比较 Keychain 当前 `accessToken` 与失败请求所用 token，不同则直接重试；`clearSession` 前复核 Keychain refresh token 是否仍是本次拿去刷新的那一个；凭证变化时失效旧 client 缓存。
  - 位置：`AliyunPanClient.swift:594-677`、`BaiduPanClient.swift:546-576`、`CloudDriveStore.swift:112,162,186`、`CloudBrowserView.swift:470`、`CloudClientCache`（`ShelfView`）。
  - 验收：扩展 `MockCloudTransport` 支持并发/交错响应（`Tests/CloudDriveTests.swift`），测两实例并发 401 只刷新一次、不误删新 token、凭证切换后旧 client 不再被使用。

- [x] **CR-206 [高·M] CloudDriveStore 统一写入口、内存镜像同步与 Keychain 错误处理**（来源：§3.5 Cloud 1、3；S5）
  - 问题：client 刷新成功直接 `CloudCredentialStore.saveSession` 落盘不更新 `@MainActor CloudDriveStore.sessions`，`selectDrive` 用内存旧 session 写回把新 refresh token 覆盖作废；刷新失败 `clearSession` 只清 Keychain 不清内存 `isSignedIn` 仍显示已登录；`performRefresh` 基于旧快照整体 `saveSession`，在途期间 `selectDrive`/`refreshAccountName` 更新被回滚；`KeychainSecretStore`（`CloudDriveTransport.swift:70,81,85`）`set` 返回 `Void` 丢弃全部 OSStatus，设备锁定或 Duplicate 时新 token 未落盘/删除失败被吞。
  - 修：会话写入/清除统一走 `CloudDriveStore` 入口（或回调同步内存）；`selectDrive`/`performRefresh` 写回前重读 Keychain 最新 session 仅合并修改字段；`isSignedIn` 以同步后状态或 Keychain 为准；Keychain 接口改 `throws`/返回状态，处理 NotFound/Duplicate，删除失败至少记诊断并标记内存不一致。
  - 位置：`BaiduPanClient.swift:470,602`、`AliyunPanClient.swift:606-636,676`、`CloudDriveStore.swift:75,112,162,186`、`CloudDriveTransport.swift:70,81,85`。
  - 验收：单测：刷新成功后内存与 Keychain 一致；`performRefresh` 在途切盘不丢最新 `driveId`/`accountName`；Keychain 返回失败错误可传播/记录。

- [x] **CR-207 [高·L] 云盘下载器完整性校验与失败恢复**（来源：§3.5 Cloud 2）
  - 问题：`CloudFileDownloader.swift:107,125,137-144` 只认 2xx 就移动到目标并 `finish(.success)`，不校验 body 是否 JSON/XML 错误包、不核对 `Content-Length`/`CloudEntry.size`/网盘哈希，HTTP 200 错误体可保存为 `.epub` 送导入器；无 `resumeData`/`Range` 续传；阿里直链 `expire_sec: 900` 过期后不重新调用 `downloadRequest` 只报错一次；`AliyunPanClient.swift:579` 未强制升级 https；磁盘满/写盘失败被映射成网络超时文案。
  - 修：下载器接收 `expectedSize`/可选哈希，落盘前核对字节数与哈希，识别错误体具体 errno/code；链接过期/401/403 重新获取下载链接重试一次；支持 `Range`（校验 206，返回 200 则覆盖重下）；阿里下载 URL 强制 https；`NSFileWriteOutOfSpaceError` 单独映射磁盘空间不足。
  - 位置：`Packages/Sources/RemoteSources/Cloud/CloudFileDownloader.swift:107-144`、`AliyunPanClient.swift:571-579`、`BaiduPanClient.swift:264-266`。
  - 验收：新增 `CloudFileDownloader` 单测（原报告 §5.1 指出零单测）：HTTP 200 错误体、大小/哈希不符、Range 206/200、直链过期重取、磁盘满错误映射、取消清理临时文件。

- [x] **CR-208 [中·M] 云盘限流退避、超时与独立会话**（来源：§3.5 Cloud 4）
  - 问题：百度只把 `errno == 20012` 映射 `rateLimited`（漏 31034 等），HTTP 429 无 `error` 字段返回 `.server(code:"429")`；两端没有捕获 `rateLimited` 做退避或读 `Retry-After`；请求未设 `timeoutInterval`，用 `URLSession.shared` 默认 60s/7 天共享 cookie/cache。
  - 修：传输层统一识别 HTTP 429 + body 限流码并读 `Retry-After` 做有上限指数退避；API 请求设 15–30s 超时并用 `URLSessionConfiguration.ephemeral`。
  - 位置：`BaiduPanClient.swift:187,300,608`、`AliyunPanClient.swift:293,363`、`CloudDriveTransport.swift:12`。
  - 验收：Mock 返回 429/限流码断言重试次数与退避间隔；请求超时配置断言。

- [x] **CR-209 [中·S] 云盘授权轮询容错与状态码检查顺序**（来源：§3.5 Cloud 5）
  - 问题：`CloudAuthSheet.swift:272,294,301` 对轮询无容错，一次瞬时网络错误即整体失败；阿里固定 2s 轮询遇限流不拉长；`pollDeviceToken` 先 `parseTokenPoll(data)` 后查 HTTP 状态，非 2xx 非 JSON 误报 `invalidResponse`。
  - 修：轮询内对 `.network`/5xx/`.rateLimited` 容错 3–5 次并退避，仅拒绝/过期立即终止；百度先查 HTTP 状态（尽量提取 body 错误码）再解析 token。
  - 验收：Mock 轮询序列（网络错误→成功、502×2→成功、429→退避）单测。

- [x] **CR-210 [中·M] 云盘账号/存储盘切换后旧勾选与旧列表隔离**（来源：§3.5 Cloud 6）
  - 问题：`CloudBrowserView.swift:108,112,137,251,465` `onChange(of: cloud.sessions)` 只按 `sessions[provider] != nil` 过滤 `selection`，同平台换账号保留旧 `entry.id`；`onChange(of: cloud.credentials)` 不清 `selection`；`CloudSelectionKey` 不含账号/`driveId`；阿里切盘根视图 `.id` 只含 `provider + root.id`（固定 `"root"`）不含 `driveId`，`load()` 前不清旧 `entries`，切换瞬间旧文件仍可点选。
  - 修：`selection` 绑定 `clientId + driveId`（账号/盘变化清空或隔离），凭证变化清空；根列表 `.id` 纳入 `driveId` 与 `rootPath`；加载期间禁用旧条目或显示 loading。
  - 位置：`CloudBrowserView.swift:108,112,137,251,465`、`CloudDriveModels.swift:256`。
  - 验收：单测/手动：切账号、切存储盘后勾选清空、旧条目不可点选。

- [x] **CR-211 [中·M] 云盘 URL/参数编码与分页游标缺陷**（来源：§3.5 Cloud 7）
  - 问题：百度 `dir` 用 `URLComponents.queryItems`，`+` 不编码成 `%2B`（`+` 目录名被按 form 解码成空格）；`fileMetaRequest` 手拼 `"fsids": "[\(fsId)]"` 未 JSON 转义，`fs_id` 缺失 fallback 成 `item.path`/文件名（含 `/`、引号可拼非法 JSON）；阿里 `pollQRCodeStatus` 把 `sid` 直接插值进 URL path 且双重强解包 `URLComponents(...)!`/`components.url!` 可崩；`loadMore` 用 `fresh.isEmpty` 提前置 nil `nextMarker`，游标循环只比相邻两次无法检测 A→B→A 环路。
  - 修：目录后把 `+` 替换为 `%2B`；`fileMetaRequest` 用 `JSONSerialization` 序列化，`fs_id` 缺失条目跳过/标不可下载；`sid` path segment 编码并去掉强解包改抛 `invalidResponse`；`nextMarker` 只看服务端是否为空并维护已见 marker 集合。
  - 位置：`BaiduPanClient.swift:238,255,373,384`、`AliyunPanClient.swift:286,462`、`CloudBrowserView.swift:497`。
  - 验收：单测：`/apps/C++` 编码正确、含引号文件名不出非法 JSON、异常 `sid` 不崩、重复页但新 marker 不截断、环路检测生效。

### 2C WebDAV 同步

- [x] **CR-212 [高·L] 进度冲突改按真正更新时间裁决 + 书签并集合并（含墓碑）**（来源：§3.5 WebDAV 9；D5-A 已定）
  - 问题：`resolveBookProgress`（`WebDAVModels.swift:487-511`）用 `openedAt`（`Book.lastOpenedAt`）比新旧，而 `ReadingSession.save` 在翻页防抖、60s checkpoint、退后台 `flushProgress`（即使 locator 未变）都刷新 `lastOpenedAt`（`:79`）；B 设备停在 30% 切后台即胜出覆盖云端 80% 进度。书签 `primary.bookmarkData ?? secondary.bookmarkData` 整组二选一，另一端新增/删除整组丢失；设备时钟偏快长期霸榜；只比 `abs(remoteDate-localDate)>1.0` 再退化比 `progress` 可能页码回退但进度略高的一方胜出。
  - 修：按 D5-A：`BookProgress` 增加可选 `progressUpdatedAt`，仅在 locator/页码真实变化时更新（远端回写本机保留远端时间不刷 now）；新写 `version = 2` 仅作标记，行为按字段存在性裁决，旧快照缺字段回退 `openedAt`；书签改稳定键并集合并 + `removedBookmarks` 墓碑（key → deletedAt，含 TTL 保留窗口）；对无重读动作的大幅进度回退增加保护。
  - 位置：`Packages/Sources/RemoteSources/WebDAV/WebDAVModels.swift:487-511`、`Packages/Sources/InterLineCore/ReadingSession.swift:79`、`ReaderViewModel.swift:470-473`、`WebDAVStore.swift:326-337`、`ReaderViewModel+Navigation.swift:846`。
  - 验收：单测：B 设备仅切后台（locator 未变）不覆盖 A 的高进度；书签两端各自新增合并保留、删除有墓碑；时钟偏移场景可预期。

- [x] **CR-213 [高·M] `InterLine-sync.json` 并发写控制与损坏自愈**（来源：§3.5 WebDAV 10）
  - 问题：`WebDAVStore.swift:276-283,388-391` 与 `WebDAVClient.swift:480-488` 无 ETag 条件写，两设备并发 GET-改-PUT 后上传者抹掉先上传者独有进度/时长；PUT 被 `autoSyncTask?.cancel()` 或杀进程截断后后续 `syncProgressNow` 每次 decode 抛 `invalidBackup`，无自愈路径只能手动删服务器文件。
  - 修：GET 记录 `ETag`，PUT 带 `If-Match`（首次创建 `If-None-Match: *`），412 重新拉取合并（限重试次数），服务器不支持 ETag 时回退现有行为；或先 PUT 临时文件再 WebDAV `MOVE` 覆盖；decode 失败时将坏文件改名备份并用本机合并结果重建（自愈路径）。
  - 位置：`WebDAVStore.swift:276-283,388-391`、`WebDAVClient.swift:480-488`。
  - 验收：单测/Mock：条件写 412 触发重拉合并；截断 JSON 能自动备份重建后续同步成功。

- [x] **CR-214 [高·M] 增量备份上传校验与恢复单本容错**（来源：§3.5 WebDAV 11）
  - 问题：`WebDAVStore.swift:431-463` 已有文件名仅凭 `listDirectory` 的 `\.name`（`displayname` 优先）跳过上传，不比大小/ETag/哈希；PUT 中断留下的截断远端文件后续永远被跳过，清单正常引用它；恢复时 `LibraryBackup.read`（`:351-361`）任一书籍 SHA-256 不符直接抛 `fileReadCorruptFile` 中止整个恢复，封面只检查普通文件静默写入。
  - 修：跳过前比对远端 `size` 与本地字节数一致（文件名用 `href` 末段非 `displayname`）；上传先写 `.part` 成功后 `MOVE` 改名覆盖；恢复下载后先算 SHA-256，单本损坏重试或单独报错跳过继续其余恢复，摘要报告失败明细，不一本坏书否决全库。
  - 位置：`WebDAVStore.swift:431-463`、`LibraryBackup.swift:351-361`。
  - 验收：单测：半截远端文件能重传；恢复含 1 本损坏时其余恢复成功且摘要列失败项；`displayname` 与文件名不一致仍判断正确。

- [x] **CR-215 [中·M] WebDAV XML 解析去重条件写反、误收 404 propstat、href 重复解码**（来源：§3.5 WebDAV 12）
  - 问题：`WebDAVXMLParser.swift:249` `if hasValidPropStat || !entries.contains(where: { $0.path == entry.path })`：带 200 propstat 条目恒真永不去重（重复 `<response>` 导致 `id==path` 冲突/勾选错乱），只有 404 propstat 条目未重复反被 append 成正常文件；`contains` O(n²)。href 对无 scheme 相对 href 连续 2 次 `removingPercentEncoding`（绝对 URL 经 `URL.path` 已解码一次再叠 2 次最多 3 次），真实文件名含字面 `%`（如 `a%20b.epub`）被错误解码成 `a b.epub`；`%2F` 解码成 `/` 被 `normalizePath` 拆目录；无 scheme 分支未剥 `#fragment`；href 不在 `baseURL.path` 前缀下被拼成重复前缀。
  - 修：改为 `guard hasValidPropStat else { return }` + `Set` O(1) 去重；基于 `percentEncodedPath`/原始编码态先剥 `?query`/`#fragment` 后只做一次百分号解码并按分段处理；按 `(scheme, host, port)` 与前缀正确归一化相对 href。
  - 位置：`Packages/Sources/RemoteSources/WebDAV/WebDAVXMLParser.swift:28-64,222-252`。
  - 验收：单测：重复 `<response>` 去重、仅 404 propstat 剔除；文件名含字面 `%`、`%2F`、`#`、`?` 路径正确；非 base 前缀 href 归一化正确。

- [x] **CR-216 [中·M] WebDAV 重定向剥离凭据与自签名证书豁免限定主机**（来源：§3.5 WebDAV 13）
  - 问题：`redirectedRequest` 只判 `targetHost != originalHost` 不判端口与 scheme；`https://192.168.1.10:5006` 302 到 `http://192.168.1.10:5244` 或跨端口时 `Authorization: Basic ...` 原样发出。开启 `allowUntrustedCertificate` 后 `SessionDelegate` 与 `StreamingDownloader` 对任何 `protectionSpace` 的 ServerTrust 都直接 `useCredential` 放行，AList 跳外部对象存储 CDN 时重定向目标被劫持也信任自签名证书。
  - 修：重定向比较规范化 `(scheme, host, port)`（含默认 80/443），不一致剥离 `Authorization`（禁止 HTTPS→HTTP 携带凭证）；ServerTrust 放行前校验 `protectionSpace.host` 与端口匹配原服务器。
  - 位置：`Packages/Sources/RemoteSources/WebDAV/WebDAVClient.swift:116-128,164-169,282-287`。
  - 验收：单测：跨端口/HTTPS→HTTP 301/302 后无 `Authorization`；自签名重定向到其他 host 不放行。

- [x] **CR-217 [中·M] WebDAV `Retry-After` 溢出、上传/下载退避与 URLSession 复用**（来源：§3.5 WebDAV 14）
  - 问题：`WebDAVClient.swift:518` `Int($0 * 1000)` 之后才 `min(..., 3000)`，`Retry-After: 1e20` 转 Int 溢出 fatal trap；不支持 HTTP 日期格式；`uploadFile`/`downloadFile` 绕过 `sendWithRateLimitRetry`（429 立即中断整库备份）；每次请求新建 `ephemeral URLSession` 并在完成销毁，连接/Digest 认证缓存不保留。
  - 修：先夹到 `0...60` 有限范围再乘 1000 转 Int；支持 RFC 7231 HTTP 日期；上传/下载纳入 429 退避重试（下载写 `.part`）；每 client/transport 复用单个 `URLSession`，统一认证挑战。
  - 位置：`WebDAVClient.swift:37-76,223-230,491-508,517-520`。
  - 验收：单测：`Retry-After: 1e20` 不崩并按上限等待；HTTP 日期解析；上传/下载 429 重试；会话复用断言。

- [x] **CR-218 [中·M] WebDAV 进度同步覆盖在读阅读器、前后台频繁取消网络、手动同步伪结果**（来源：§3.5 WebDAV 15）
  - 问题：`syncProgressNow`（`WebDAVStore.swift:176-178,202-208,233-234,263-380`）用新 `ModelContext` 在主线程无过滤拉全表 `Book` 与全部 `ReadingRecord`，再覆盖 `locatorJSON/totalProgression/bookmarkData`；阅读器若在导航栈下未销毁（回前台超 60s 触发同步）内存 `currentLocator` 不更新，下次翻页又把旧进度写回并刷新 `lastOpenedAt` 形成拉锯；`triggerAutoSyncOnExit/Foreground`（`RootTabView.swift:40-45`）上来就 `autoSyncTask?.cancel()` + `endActiveBackgroundTask()`，回前台取消在飞后台 PUT；手动 `syncProgressNow` 遇 `isSyncing == true`（`:264`）直接返回字符串「同步进行中…」被调用方当结果展示。
  - 修：活动阅读会话中的书跳过远端回写（或通知阅读器确认后跳转）；改用 `pendingAutoSync` 串行接续而非反复取消飞行请求；手动同步已有任务时 `await` 现有任务或排队补跑；全表拉取放后台 `ModelActor` 并按需过滤。
  - 位置：`WebDAVStore.swift:176-178,202-208,233-234,263-380`、`RootTabView.swift:40-45`。
  - 验收：单测/手动：打开阅读页时远端进度变更不覆盖正在读的 `currentLocator`；回前台不取消在飞 PUT；手动同步返回真实结果或排队状态。

- [x] **CR-219 [中·S] WebDAV ATS 拦截英文提示与 Keychain 保存失败无提示**（来源：§3.5 WebDAV 16）
  - 问题：项目只开 `NSAllowsLocalNetworking` 正确，但设置页 footer/示例未明确公网须 HTTPS，公网 `http://` 报 `-1022` 显示英文系统错误；`saveServer` 忽略 `KeychainSecretStore.set` 结果，写入失败仍提示已保存，重启丢密码。
  - 修：`-1022` 映射中文「iOS 安全策略禁止非局域网明文 HTTP，公网请改用 HTTPS」；footer 提示；`saveServer` 检查 Keychain 结果并报错。
  - 位置：`project.yml:54-55`、`WebDAVModels.swift:171-173`、`WebDAVSettingsView.swift:250,277`、`WebDAVClient.swift:68`、`WebDAVStore.swift:119`。
  - 验收：手动：公网 http URL 提示中文原因；模拟 Keychain 失败时保存提示失败。

- [x] **CR-220 [低·S] WebDAV XML 命名空间、嵌套文本与内存优化**（来源：§3.5 WebDAV 17）
  - 问题：`shouldProcessNamespaces` 后忽略 `namespaceURI`，非 `DAV:` 扩展命名空间同名标签污染状态；`textBuffer` 非栈式共享，嵌套子标签 `didStart/didEnd` 清空缓冲拼错外层文本；`inResourceType` 遇结束标签直接置 false 非栈式；PROPFIND 先整包 `data(for:)` 再同步建全部 entries，大目录内存叠加；`currentElement` 未读取。
  - 修：显式 `shouldResolveExternalEntities = false`；限定 `DAV:` 命名空间处理；文本栈；解析排序移非主 actor；删未读 `currentElement`。
  - 位置：`WebDAVXMLParser.swift:12-14,66-76,118-156,218-219`、`WebDAVClient.swift:52-60`。
  - 验收：单测嵌套标签文本正确、非 DAV 命名空间被忽略、大目录性能可接受。

### 2D 音量键、高刷与点击延迟

- [x] **CR-221 [中·M] VolumeKeyControl 失活恢复顺序、自写过滤与 AVAudioSession 归属**（来源：§3.1 Core 1、7）
  - 问题：`handleWillResignActive`（`:75-79`）先 `restoreSavedVolume()`（内部先清 `savedVolume`）再 `observation?.invalidate()`，KVO 回调走 `DispatchQueue.main.async`，`invalidate()` 撤回不了已投递闭包，且期间 `enabled` 仍为 true，下拉通知中心/切后台瞬间可能误翻页并把刚恢复的系统音量拉回锚点，此后 `stop()` 因 `savedVolume == nil` 恢复不了原音量。翻页后 `suppressUntil = now + 0.25` 盲屏蔽既吞 250ms 内连按又防不住超 250ms 回显自循环；`stop()` 无条件 `AVAudioSession.setActive(false)` 并把共享 session category 改 `.ambient`，干扰屏幕朗读/外部音频；`:254` 无大小上限读旧 `curl-diag.log`（属 DiagnosticsLog，见 CR-349）。
  - 修：失活顺序对齐 `stop()`：先 invalidate 并置 `enabled = false`/递增 generation 丢弃排队闭包，最后恢复音量置 nil；自写过滤改按 `pendingAnchorTarget` 目标值匹配，连按不长盲屏蔽；仅在本模块独占激活过会话时才恢复/去激活、不改共享 category。
  - 位置：`Packages/Sources/InterLineCore/VolumeKeyControl.swift:75-84,115-145,165-183`。
  - 验收：把自写过滤/恢复顺序抽成纯逻辑层补单测（原报告 §5.1 指出全工程零测试）：连按两下翻两页、通知中心下拉不误翻、`stop()` 恢复用户原音量、不误改外部音频会话。

- [x] **CR-222 [中·S] 弹窗打开时硬件音量键仍在底层翻页**（来源：§3.1 Core 8）
  - 问题：`ReaderScreen.swift:164-170` 仅判 `scenePhase == .active`；`ComicReaderScreen.swift:549` 漏 `isSettingsPresented` 与侧栏；目录/设置/脚注 sheet 打开时按音量键在弹窗背后翻页并触发 `hideChrome()`，与同文件自动翻页屏蔽条件（`ReaderScreen.swift:325,334-335`）不一致。
  - 修：补齐与自动翻页一致的 `enabled` 条件（目录/设置/脚注/侧栏等所有模态）。
  - 位置：`Packages/Sources/EpubFeature/Reader/ReaderScreen.swift:164-170`、`Packages/Sources/ComicFeature/ComicReaderScreen.swift:549`。
  - 验收：手动：打开各弹窗按音量键不翻页、不隐藏 chrome。

- [x] **CR-223 [中·M] HighRefreshManager 租约 TTL 与 Metal 卷页同步开关**（来源：§3.1 Core 9）
  - 问题：`HighRefreshManager.swift:120-125,158-165` 租约只靠正常结束回调释放，减速中切后台/手势取消永久悬挂锁 120Hz；开关变更只刷自己的空转 link 不触发 `MetalCurlPager.updateQualityProfile()`，阅读内改开关需切后台再回来才生效；`CurlQualityProfile` 硬编码读 `UserDefaults.standard`。
  - 修：租约加 TTL 兜底并在 `scenePhase != .active`/`viewWillDisappear`/手势 cancelled 显式释放；Metal 侧订阅 `HighRefreshManager` 状态；quality profile 走注入 defaults/AppConfigKeys。
  - 位置：`HighRefreshManager.swift:120-125,158-165`、`ComicPagedViewController.swift:1243-1272`、`MetalCurlPager.swift:238,258-269,1107-1112`、`CurlMetalRenderer.swift:109`。
  - 验收：单测/手动：手势取消/切后台后高刷释放；阅读内切换开关立即生效。

- [x] **CR-224 [中·M] 漫画双击放大致单击翻页热区约 350ms 延迟**（来源：§3.4 Comic 9）
  - 问题：`ComicPagedViewController.swift:259-260` 注释写「翻页热区均 0ms」但下一行无条件 `singleTapGesture.require(toFail: doubleTapGesture)`；`shouldReceive` 返回 false 只让双击忽略触点，不解除 `require(toFail:)` 等待；条漫 `ComicVerticalViewController.swift:286-295` 未设 `doubleTap.delegate`，开启双击放大后全屏单击菜单延迟 300–350ms。
  - 修：去掉硬 `require`，改用 `gestureRecognizer(_:shouldBeRequiredToFailBy:)` 按落点动作（`.toggleMenu` 或已放大）返回，并给条漫补同样代理。
  - 位置：`ComicPagedViewController.swift:259-260,827-833`、`ComicVerticalViewController.swift:286-295`。
  - 验收：手动/可测逻辑：开启双击放大后单击翻页/菜单无等待；双击菜单仍正常。

### P1 实施记录（2027-01-01）

- **2A 设置（CR-201~204）**：`ReaderSettingsStore`/`ComicSettingsStore` 订阅 `shared.$settings`、观察独立书 `readingPreferences`、支持草稿模式并在 `persist` 后防抖 `context.save()`；`AppConfigStore` 增加草稿层；电子书/漫画设置面板容器改为草稿会话（×、下滑都丢弃，仅「完成」提交）；漫画 4 项外置偏好迁入 `ComicReaderSettings` 可选覆盖字段并回退全局；全局「设置 → 电子书」主题/跟随系统/翻页动画与阅读器状态统一。单测：`Tests/ReaderControlsTests.swift`（跟随/草稿、AppConfig 草稿）、`Tests/ComicReaderTests.swift`（跟随/独立初值/四项解析）。
- **2B 云盘（CR-205~211）**：令牌刷新集中 `CloudTokenRefreshHub`，401 前后比对 Keychain token、仅匹配时清理；`CloudDriveStore` 统一会话写入口并上报 Keychain 错误；`CloudRetryTransport`/ephemeral 会话/超时/Retry-After 退避；`CloudFileDownloader` 流式 `.part` 下载 + 大小/哈希校验 + 错误体识别 + 链接过期重取 + 磁盘满映射；授权轮询瞬时容错；列表/勾选按 `clientId|driveId|rootPath` 作用域隔离；URL/参数编码与分页游标修复。单测：`Tests/CloudDriveTests.swift` 新增编码/分页/限流重试/链接过期/下载辅助/Keychain 失败用例。
- **2C WebDAV（CR-212~220）**：进度真实更新时间 `progressUpdatedAt` + 书签并集/墓碑（`BookmarkSync`）；`InterLine-sync.json` ETag 条件写/412 重拉合并/损坏备份重建；备份按大小校验并 `.part`+`MOVE` 原子上传、恢复逐本校验与跳过失败项；XML 解析去重/命名空间/单次解码；重定向去凭据与证书 host/port 限定；Retry-After 夹取/HTTP 日期/上传下载退避/会话复用；自动同步串行接续与手动同步排队、在读保护；ATS 中文提示与 Keychain 保存失败提示。单测：`Tests/WebDAVTests.swift` 新增书签并集/墓碑等用例。
- **2D 音量键/高刷/点击（CR-221~224）**：`VolumeKeyControl` 重写（失活先失效再恢复、自写目标队列、仅独占时激活/去激活、`VolumeKeyStepTracker` 纯逻辑），弹窗时屏蔽音量键翻页；`HighRefreshManager` 租约 TTL/续期/释放全部；Metal 卷页订阅高刷开关（注入 provider）；漫画分页/条漫双击放大去掉硬 `require(toFail:)`（仅在已放大时让单击等待），拖拽/缩放续租。单测：`Tests/CurlEngineTests.swift` 新增租约 TTL 与音量步进逻辑用例。
- **本地验证**：`xtool dev build` 成功；`swiftc -parse -swift-version 5` 全量 145 个文件 0 错。CI 结果由 V-3/V-5 记录。

---

## 第三批：解析安全预算与交互状态机（P1/P2，对应原报告 §6 第三批）

### P2 实施记录（2027-01-02）

- **3A 解析/提取/导出（CR-301~311）**：MOBI PDB 偏移单调/记录去重/KF8 头长度/页数上限/失败清理；EPUB 图片提取预算（单条目 32MB、3000 页、累计 1GB、像素上限、加密条目与本地头校验、页缓存、取消）；`EPUBPageOrder` 引号感知扫描回退+顺序合并与页数上限；PDF 页尺寸有限性夹紧与 `autoTurnSeconds` 2...30；EPUB 导出元数据改 XMLParser 重写、封面扩展名/media-type 一致、ZIP 条目数/大小/路径/压缩方法/写入上限、失败与取消清理暂存、目录重名合并；字数统计路径归一化、实体/编码解析、跳过 script/style、CJK 扩展 B 与解压预算。
- **3B 阅读状态机与 CurlEngine（CR-312~327）**：`ReadingCompletion` 末页口径、`ReadingPositionIndex` 预计算位置表、`ScrollChapterTransition` 取消/续接/看门狗、导航/翻页超时与 WebContent 进程自愈、后台取消在途提交与 token、发布者样式下图片居中与尾页守卫拆分、WebView 恢复仅检查可视与未加载页、导入流程后台哈希与原子提交/取消；CurlEngine 接受纯白页、降级不提交、边界橡皮筋方向锁定、热切换过渡模式中断当前动画、放大态横向手势让位、多指/单指处理、mipmap 后台生成与前台补齐、快照纹理预构建、测试同步更新。
- **3C 漫画（CR-328~345）**：分页协调器忙状态与待跳转合并、转场完成以实际可见页为准、双页对开半宽解码一致；Curl 快照槽位映射/缺页不占位/取消传播/后台兜底合成；条漫初始页内偏移持久化与触底按末页+偏移 1.0 保存、跳转夹紧后校准、后台预解码尺寸/缩放 O(N) 修正/裁白边更新比例、预取取消与可见页优先、缩略图分桶与在途共享/优先级提升、书签中心页与条漫目录 RTL 关闭、目录网格预取 token 身份校验与筛选清理、预取范围前后各 1 对开、高亮与浮标统一取对开末页口径；磁盘缓存访问时间/LRU 2GB 回收/孤儿目录清理/手动清理保护活动阅读缓存。
- **3D Bangumi（CR-346~348）**：Book/BookFolder/备份新增 `bangumiMatchConfirmed`/`bangumiMatchSource`（旧备份 nil 视为已确认）；自动匹配基于标题相似度/平台/卷号/ISBN 置信度门槛，低置信度转待人工确认；合并时记录确认与来源，手动关联写 manual/true；批量控制器取消改为收尾后置 cancelled、代际校验、失败分类（网络/存储/未匹配）、陈旧草稿改为重新取最新书后仅补空字段、缓存仅成功写入、封面编码移出主线程；`BangumiClient` 注入 session、全局节流器与 `Retry-After` 重试、系列搜索结果并发受控。
- **3E Core（CR-349~352）**：`DiagnosticsLog` 写队列与线程安全；`LibraryChanges.collect` 不再在 MainActor 同步递归删漫画目录（异步回收）；封面缓存键改 `(hash, bookID, pixels)` 并按 ID 命名，同一 hash 书库/漫画互不串改；`FolderCoverCycle` 按 `(hash, bookID)` 跟踪。
- **本地验证**：WSL `xtool dev build` 通过（`Build complete! (24.90 secs)`，写出 `InterLine.app`）；`swiftc -parse -swift-version 5` 全量 146 个文件 0 错；CI 结果由 V-3/V-5 记录。

---

### 3A 解析、提取与导出安全预算

- [x] **CR-301 [高·M] MOBI PDB 记录偏移单调校验与磁盘放大防护**（来源：§3.4 Comic 1）
  - 问题：`MOBIImageExtractor.swift:71-78` 只校验 `start` 在文件内，`min(max(end, start), data.count)` 把倒序区间压成空区间而非拒绝；偏移交替 `A,B,A,B` 时同一段图片记录重复收集最多约 `recordCount/2`（UInt16 最高约 3.2 万次）并逐份写文件，小文件放大数百 GB 并长期占 `LibraryChanges` 写锁；容器识别 `BOOK || creator == "MOBI"` 过宽；`BOUNDARY` 后 KF8 头长度 <16 静默跳过 DRM 检查。
  - 修：强制偏移单调不减、首偏移不早于记录表末尾、区间不重叠；记录区间去重并设累计提取字节数与最大页数硬上限；失败清理已写出文件；收紧容器识别并校验 record 0 `MOBI` 签名；KF8 头长度不足抛 `.invalidFile`。
  - 位置：`Packages/Sources/ComicFeature/MOBIImageExtractor.swift:59,71-78,185-191,199-209,251-256`。
  - 验收：单测：非单调偏移、重复区间、超累计预算被拒且无残留文件；非法容器/短 KF8 头正确报 `.invalidFile`。

- [x] **CR-302 [高·M] EPUB 图片提取预算、去重与取消前移**（来源：§3.4 Comic 2）
  - 问题：`EPUBPageOrder` 对 `spine` 的 `itemref` 不去重、保留重复 `<img>`；主提取循环只查单条目 `uncompressedSize <= 128MB`，无总页数/累计落盘字节上限，几百 KB EPUB 重复 `itemref`/`<img>` 可把 16MB PNG 反复落盘至 TB 级；构建 `order.pages` 时对所有非图片章节 `extract(entry:)`（单次 8MB）跑 XMLParser/正则，循环内无取消检查，首个 `Task.checkCancellation()` 在 `:202` spine 遍历完才执行；`extractEntry` 只凭本地头签名和 nameLen/extraLen 定位，不校验本地头 method/flags 与中央目录条目名一致。
  - 修：限制 spine `itemref` 总数、单章引用数与总页数并合并异常重复引用；缓存已解压章节避免重复 inflate；维护累计实际写出字节预算超限抛错并清理暂存目录；`EPUBPageOrder` 循环内加取消检查；本地头 method/加密标志交叉校验。
  - 位置：`EPUBImageExtractor.swift:180-218,384-403`、`Packages/Sources/InterLineCore/EPUBPageOrder.swift:25-49`。
  - 验收：单测：重复 `itemref`/`<img>` 触发页数或字节上限错误；取消可中断构建；本地头与中央目录不一致条目被拒。

- [x] **CR-303 [中·S] `EPUBPageOrder` 回退正则与顺序合并修复**（来源：§3.1 Core 10）
  - 问题：回退正则 `<...([^>]*)/?>` 遇属性值含 `>` 提前截断丢 `src`；`fallback.count > refs.count` 在相等时丢弃更完整的回退结果，残留 XMLParser 中途报错前部分引用；回退取先出现属性而主路径取 `src ?? xlink:href ?? href` 优先级不一致。
  - 修：带引号状态机的轻量扫描器，统一属性优先级，按文档顺序合并去重而非比数量。
  - 位置：`Packages/Sources/InterLineCore/EPUBPageOrder.swift:36-48,69-97`（消费方 `ComicFeature/EPUBImageExtractor.swift:185`）。
  - 验收：单测属性值含 `>`、`xlink:href`/`href` 优先级、部分解析失败后合并结果。

- [x] **CR-304 [高·S] PDF 页尺寸有限性/上限夹紧与 `autoTurnSeconds` 范围**（来源：§3.4 Comic 3）
  - 问题：`PDFComicPageSource.swift:186` `cacheKey` 直接 `Int(targetSize.width.rounded())`；恶意 PDF MediaBox/CropBox 宽高比达 `1e308` 量级时目标尺寸乘算溢出 `inf`（有限值超 `Int.max` 同样 fatal），`cachedImage` 在主线程同步调 `cacheKey` trap；`ComicReaderSettings.swift:160` `autoTurnSeconds` 只 `max(2, ...)` 不夹上限，JSON 中 `1e30` 在设置面板 `Int(settings.autoTurnSeconds.rounded())`（`ComicSettingsFlow.swift:660,809`）崩溃。
  - 修：`init` 过滤非有限页尺寸并限制单边与宽高比上限；`cacheKey`/`render`/`targetPixelSize` 入口校验 `isFinite` 并夹紧像素预算；`autoTurnSeconds` 限制 `2...30` 且读入时夹紧。
  - 位置：`Packages/Sources/ComicFeature/PDFComicPageSource.swift:55,86,180-188`、`ComicReaderSettings.swift:160`、`ComicSettingsFlow.swift:660,809`。
  - 验收：单测注入极端页尺寸不崩且像素在预算内；`1e30` 设置恢复为上限。

- [x] **CR-305 [中·M] 图片可解码性/像素面积校验与提取内存优化**（来源：§3.4 Comic 4、5）
  - 问题：提取只验前 12 字节魔数，PNG 头后接垃圾数据也落盘计入页数；`ComicCache.invalidReason` 只比对文件大小与 `pages.json` 永远判有效，破图每次打开都显示也不重建。`EPUBImageExtractor.swift:384-386` `[UInt8]` 128MB 缓冲再 `Data(out.prefix)` 复制一份瞬时超 256MB（不含 mmap/ImageIO）；封面 `cover: Data` 在循环外解压一直保留到缩略图完成。
  - 修：提取时用 `CGImageSourceCopyPropertiesAtIndex` 校验宽高帧数并限制最大像素面积（防像素炸弹），抽验缩略解码；解码失败页剔除或触发重建并让 `ComicCache.invalidReason` 检查解码有效性；单图片条目上限降到 32MB、流式解压写文件消除二次复制，封面纳入 `autoreleasepool` 并限字节。
  - 位置：`EPUBImageExtractor.swift:205-230,241-254,384-386,411-425`、`MOBIImageExtractor.swift:204-208,288-308`、`ComicCache.swift:106`。
  - 验收：单测坏 PNG（合法头+垃圾体）不落盘/能触发重建；大条目不再双份驻留（可用峰值内存断言/日志验证）。

- [x] **CR-306 [高·S] EPUB 导出器 `container.xml`/OPF 解压无上限**（来源：§3.3 Epub 9）
  - 问题：`EPUBMetadataExporter.swift:571-581` `readDecompressed` 直接按中央目录 `uncompressedSize` `Data(count:)` 分配，无上限无压缩比校验；`method == 0` 分支不核对实际字节数；OPF 声称 2–4GB 导出即 jetsam。
  - 修：加 16/32MB 上限与压缩比阈值、流式读取，并校验 stored 长度一致。
  - 位置：`EPUBMetadataExporter.swift:354,364,571-581`。
  - 验收：单测伪造 2GB `uncompressedSize` 抛错不分配；stored 长度不符抛错。

- [x] **CR-307 [中·S] 导出封面内容与扩展名/`media-type` 不一致**（来源：§3.3 Epub 11）
  - 问题：`EPUBMetadataExporter.swift:376-387` 仅原封面 `ext == "png"` 写 PNG，其余（`.svg`/`.webp`/`.gif` 及 JPEG 编码失败）一律把 JPEG 字节写进原条目路径，manifest `href`/`media-type` 不变，导出后封面无法解码/校验失败。
  - 修：按目标 media-type 编码；非 JPG/PNG 封面新增 `.jpg` 条目并同步更新 OPF manifest `href`/`media-type` 与替换表，或保留原封面不替换。
  - 位置：`EPUBMetadataExporter.swift:376-387`。
  - 验收：单测各原始封面格式导出后 manifest 与字节一致且可解码。

- [x] **CR-308 [中·L] 导出 OPF 正则改写改 XMLParser，防非法 XML/重复作者/命名空间/控制字符**（来源：§3.3 Epub 12）
  - 问题：`EPUBMetadataExporter.swift:98-108,249-265` `<metadata>` 正则只匹配无前缀非自闭合标签，遇 `<opf:metadata>`/`<metadata/>` 原样返回仍提示成功；`stripElements` 不匹配自闭合 `<dc:creator/>`，残留空标签加新标签重复作者；`xmlns:dc=` 子串判断，合法 `xmlns:dc = "..."` 会重复插入属性致 XML 解析失败；`escapeXML` 只转义 `& < >`，未剔除 `\u{B}` 等 XML 1.0 非法控制字符。
  - 修：用 XML 解析器按命名空间改写 `<metadata>` 节点，剔除非法控制标量，输出后用 `XMLParser` 自检失败即抛错。
  - 位置：`EPUBMetadataExporter.swift:98-108,249-265`。
  - 验收：单测前缀/自闭合/等号空格/非法控制字符/重复作者输入均输出合法 XML 且字段正确。

- [x] **CR-309 [中·L] ZIP 写回 ZIP64、32 位溢出、EOCD 与目录属性/流式内存**（来源：§3.3 Epub 13）
  - 问题：条目级 `compressedSize`/`uncompressedSize`/`localHeaderOffset` 为 ZIP64 哨兵 `0xFFFFFFFF` 时未解析 ZIP64 extra 导致合法 ZIP64 EPUB 导出失败；`UInt32(archive.count)` 超 4GB trap，`writtenCount &+= 1` 超 65535 回绕使 EOCD 损坏；全量内存拼 `archive` 并对每项 `subdata` 复制内存翻倍；`appendRecord` 写死 `versionMadeBy = 20` 清零 `externalFileAttributes`，原 ZIP 目录项变 0 字节普通文件；与 `EPUBWordCounter` 对 EOCD 尾部附加数据严格/回退判定不一致。
  - 修：加 32 位/条目数边界抛错、ZIP64 extra 支持或显式报错、透传目录属性、改流式写临时文件；统一 EOCD 尾部判定。
  - 位置：`EPUBMetadataExporter.swift:495,508-510,581,606,621-656,691`。
  - 验收：单测 ZIP64 条目、超 65535 条目/超 4GB 抛错、目录项属性保留、EOCD 尾部数据一致。

- [x] **CR-310 [中·S] 导出失败/取消临时目录残留与系列目录重名合并**（来源：§3.3 Epub 14）
  - 问题：`EPUBMetadataExporter.swift:405-439`（单本 `:408-415` 也未先查取消）导出循环中任一本损坏/取消命中时外层拿不到 `stagingRoot`，已写出数十至上百本 EPUB（数 GB）留 tmp；只有成功后的取消分支和 `BookExportSheet.swift:375-381` `onDisappear` 清理；按系列分目录 `prefix(120)` 清洗后重名把不同系列静默合并进同一子目录（`:427-449`）。
  - 修：`exportBatch` 内 `catch` 删除 `stagingRoot` 后重抛；单本分支前 `try Task.checkCancellation()`；进入导出页清理陈旧 `InterLineExport-*`；系列子目录维护 `used` 映射去重。
  - 位置：`EPUBMetadataExporter.swift:405-449`、`InterLine/Settings/BookExportSheet.swift:375-381`。
  - 验收：单测注入损坏 EPUB/取消后 tmp 无残留；两个清洗后同名系列输出不同目录。

- [x] **CR-311 [中·M] 字数统计路径归一化、编码/实体解析与解压预算**（来源：§3.3 Epub 15）
  - 问题：`EPUBWordCounter.swift:19-50,65-79,105,114-128,149-178,200-211` ZIP 键经 `normalizePath` 但 `read("META-INF/container.xml")` 与 `read(package)` 直接查表，OPF `full-path` 含 `./`、反斜杠或 `%20` 读不到字数即 0；非 UTF-8 中文（GBK/Big5）回退 Latin1 乱码算英文词；只替换 6 种命名实体，`&#20013;` 等数字引用算英文词；未剔 `head`/`title` 与 HTML 注释；`<[^>]+>` 遇属性内 `>` 截断；CJK 缺扩展 B 后区间；spine `idref` 不去重、无累计字节预算、循环内无取消；ZIP64 静默返回 0 且解压不校验 CRC32。
  - 修：查询路径统一 `normalizePath` + `removingPercentEncoding`；改 `XMLParser` 提取文本节点（解实体、忽略注释、跳过 script/style/head）并按声明编码处理；限制章节数与累计解压预算并检查取消；补 CJK 扩展区与 CRC32 校验。
  - 位置：`EPUBWordCounter.swift:19-50,65-79,105,114-128,149-178,200-211`。
  - 验收：新增单测（原报告 §5.1 指出零引用零单测）：OPF `./`/`%20`、GBK/Big5、数字实体、`<script>`/注释、扩展 B、超大 entry、重复 spine、ZIP64。

### 3B 阅读器状态机（Epub / Curl）

- [x] **CR-312 [高·M] 纵向越界切章 `ScrollChapterTransition` 纳入取消与协调器管理**（来源：§3.3 Epub 1）
  - 问题：`ScrollChapterTransition.swift:200-202,256-278,302-329` 非结构化 `Task` 启动后丢句柄，`animator` 仅局部常量，`withCheckedContinuation` 未存协调器；加载循环因 `Task.isCancelled` 退出后不中止流程反而继续 sleep 并播放 0.32s 动画；取消/重建/销毁都无法停动画或唤醒 continuation，completion 在视图销毁后未回调则永久挂起、`isScrollChapterTransitioning` 卡 true 后续垂直切章全被拒；重建后 `:276` 无动画分支还可能对新 `navigator` 多翻一章。
  - 修：任务句柄/animator/continuation 统一纳入协调器；取消/重建/销毁停 animator 并安全 resume（置 nil 后 resume）+ 超时兜底；每段 `await` 后同时检查 `Task.isCancelled` 与状态标记。
  - 位置：`Packages/Sources/EpubFeature/Reader/Engine/ScrollChapterTransition.swift:200-202,256-278,302-329`。
  - 验收：单测/模拟：取消或销毁时 continuation 以 false 恢复、标志复位、动画停止；重建不额外翻章。

- [x] **CR-313 [中·M] 翻页串行链 `await` 超时兜底与 WebContent 进程自愈前台化**（来源：§3.3 Epub 2）
  - 问题：`ReaderViewModel+Navigation.swift:168-169` `await curlSync.commitTask?.value`、`ReaderViewModel+Curl.swift:82-83,366,462` `captureTask?.value`、`go` 均无超时；WKWebView 内容进程前台挂起导致 Readium `go` 不回调时链式等待把后续 `performTurn` 永久堵在入口；`recoverTerminatedWebViewsIfNeeded`（`ReaderViewModel.swift:493-509`）只在回前台触发。
  - 修：套 2–3s 超时竞态等待，超时递增票据作废并触发 `rebuildNavigator()`；自愈在切前台之外也可按需触发。
  - 位置：`ReaderViewModel+Navigation.swift:168-169`、`ReaderViewModel+Curl.swift:82-83,366,462`、`ReaderViewModel.swift:493-509`。
  - 验收：注入不回调的 mock `go` 超时后入口释放、票据作废；后续翻页可恢复。

- [x] **CR-314 [中·M] 切后台取消 `commitTask`/`resyncTask` 并递增 `captureToken`，落盘与在途导航互斥**（来源：§3.3 Epub 3）
  - 问题：`ReaderViewModel.swift:467-483` 非激活先 `captureTask?.cancel()` 再 `flushProgress()`，但不取消 `commitTask`/`resyncTask`、不递增 `captureToken`；`commitTask` 在后台继续 `goForward` 并更新 `currentLocator` 触发 800ms 防抖二次落盘（发生在 `flushProgress` 之后），下次打开比切后台多翻一页；预捕获任务因 token 未变且多处只查 token 不查 `Task.isCancelled` 还可能继续返程 `goBackward`。
  - 修：进非激活取消 `commitTask`/`resyncTask` 并递增 `captureToken`；关键 `await` 后检查 `Task.isCancelled`；落盘顺序保证在途导航不再更新进度。
  - 位置：`ReaderViewModel.swift:467-483`、`ReaderViewModel+Curl.swift:81-115,471-474,623-718`、`CurlSyncCoordinator.swift:103-105`。
  - 验收：单测在途 `commitTask` 时切后台：不再二次落盘、进度与切后台时刻一致。

- [x] **CR-315 [中·S] `usePublisherStyles` 开启时仍注入 `ImageCentering`/`TrailingBlankPageGuard`**（来源：§3.3 Epub 4）
  - 问题：两处注入条件只有 `isReflowable`，未判 `!usePublisherStyles`（同函数 `EastAsianCSS` 有判）；原始排版开启后章尾被 `display:none !important`、尾部祖先 margin/padding 清零，单图页仍被改 `100vh` flex，改变书商分页边界与 `Locator.progression`。
  - 修：统一加 `!usePublisherStyles`；若产品坚持章尾防护不受控须在设置 UI 与文档明示。
  - 位置：`ReaderViewModel.swift:753-770`、`TrailingBlankPageGuard.swift:89,111-118`、`ImageCentering.swift`。
  - 验收：单测/手动：原始排版开启时无这些注入样式。

- [x] **CR-316 [中·S] 99% 读完判定改用末页/页内 progression**（来源：§3.3 Epub 5）
  - 问题：`ReaderViewModel.swift:566-571`/`ReadingSession.swift:74-78` 取页首 `totalProgression`；字号大位置数 <100 时末页页首进度可能只有 0.983，读完整本不标 `finishedAt`；字号小位置多时刚翻到末页页首就标读完；0.95–0.99 回看书末注释反复清除 `finishedAt` 抖动。
  - 修：用末页判定 + 页内 progression 显式标记完成，避免单一 0.99 阈值承担两种语义。
  - 位置：`ReaderViewModel.swift:566-571`、`Packages/Sources/InterLineCore/ReadingSession.swift:74-78`。
  - 验收：单测位置数 N=60/300 与末页/回看注释场景。

- [x] **CR-317 [中·M] 位置表/目录索引主线程 O(TOC×positions) 与 fragment 匹配失败**（来源：§3.3 Epub 6）
  - 问题：`ReaderViewModel+Navigation.swift:508-527,622-629,747-807`、`TableOfContentsView.swift:150` 大书 2 万位置×数百带子锚点目录项在 MainActor 双重循环并每次 `components(separatedBy:)`；`startingPosition` 全表线性扫描、`updateChapterRemaining` 每次翻页 `filter` 全部位置；fragment 匹配要求 `position.locations.fragments.contains(anchor)`（`:753`）而 Readium fragments 常为空导致子目录整批丢弃；`anchor` 做了 `removingPercentEncoding` 而 `fragments` 未解码直接比（`:804`）编码必失配；失配回退文件第一个位置（`:782`）致同一 XHTML 子章节页码全一样；`chapterTitle` 首目录项前回退 `chapterIndex.first`（`:724`）致封面气泡显示第一章名。
  - 修：离线预处理 href→解码 fragment 索引字典，按连续区间二分查章节，两侧 fragment 统一 percent-decode，无 fragment 用 CFI/progression 就近匹配，失配前保留 `locator.title` 回退分支。
  - 位置：`ReaderViewModel+Navigation.swift:508-527,622-629,747-807`、`Controls/TableOfContentsView.swift:150`。
  - 验收：单测 fragment 编码/空 fragments/子目录多锚点页码正确；大书预处理在主线程外。

- [x] **CR-318 [中·M] `ImageCentering` 破坏图片链接热点与深色阈值误染**（来源：§3.3 Epub 7）
  - 问题：`ImageCentering.swift:49-76,136-196` 对页内单图给 `<img>/<svg>` 到 body 全部祖先加 `display: contents !important` 并 absolute 化，`<a href="下一页.xhtml">` 包装在 WebKit 下不生成点击盒，图片翻页链接失效/热区偏移；`body overflow: clip` + `100vh` 未扣安全区致放大后裁切；`checkInk` 只要求透明过半且暗像素 ≥4 个（约 0.1% 面积）即把暗部替换浅灰，透明底彩插少量深色描边被误染，细线稿 64×64 下采样反漏检。
  - 修：祖先含 `a[href]`/`<map>`/`<area>` 时跳过单图改造；高度用可用内容高度、避免对 body `overflow: clip`；暗像素占比阈值提到 >2% 并排除高饱和像素。
  - 位置：`ImageCentering.swift:49-76,136-196`。
  - 验收：测试页：`<a>` 包裹图片热区正常；彩插不误染/细线稿不漏检。

- [x] **CR-319 [中·S] `recoverTerminatedWebViewsIfNeeded` 误判预加载未加载 WebView**（来源：§3.3 Epub 8）
  - 问题：`ReaderViewModel.swift:500-509` 收集视图树内所有 WKWebView，任一 `!isLoading && url == nil` 就全量 `rebuildNavigator()`；Readium 预加载队列里刚创建未开始加载的 WebView 也满足，回前台偶发重建闪烁与位置偏移（文档 `docs/epub-reader.md:33` 写的是「活动 WKWebView」）。
  - 修：接入 `webViewWebContentProcessDidTerminate` 精确恢复，或只判定主可见章节 WebView。
  - 位置：`ReaderViewModel.swift:500-509`。
  - 验收：单测/手动：有预加载 WebView 时回前台不误重建；真实终止可恢复。

- [x] **CR-320 [中·M] `BookImporter` 全局写锁跨全流程、缺取消、默认移走源文件、忽略 context**（来源：§3.3 Epub 10）
  - 问题：`BookImporter.swift:18,25,35-87` SHA-256/Readium 打开/封面解码/字数统计全程持 `LibraryChanges.writing`，期间删除/编辑/备份全报 `.busy`；`importBook` 无 `Task.checkCancellation()`，`:87` `Task.detached` 不继承取消，取消后仍跑完哈希字数；`sha256`（`BookStorage.swift:77-85`）同步 `FileHandle` 循环阻塞协作线程池；`installBook` 默认 `copy: false` 用 `moveItem` 把调用方原文件移走（测试 fixture 也被移走过）；init 忽略传入 context 自建 `ModelContext(context.container)`。
  - 修：缩小临界区到文件安装+提交，解析/哈希放锁外并传递取消，`sha256` 放 detached；公开 API 默认 `copy: true` 并复用传入 context。
  - 位置：`BookImporter.swift:18,25,35-87`、`BookStorage.swift:77-85`。
  - 验收：单测：取消导入不落库且源文件保留；导入期间删除/编辑不被锁住或能排队；传入 context 被复用。

- [x] **CR-321 [高·S] CurlEngine `isBlank` 误拒纯白/极简页**（来源：§3.2 Curl 1）
  - 问题：`CurlMetalRenderer.swift:407,620,644-667` 64×64 网格配 `.low` 点采样，`maxL-minL < 3 && minL > 200` 即拒；`captureCurlPageRaw` 已用 `!webView.isLoading` 拦住加载中白屏，主路径纯白页多是真实扉页/短页码页却被标 `isBlankRejected` 不上传纹理；当前页最多 8 次约 10.8s 退避重捕，邻居 `canAnimateTurn` 变 false 静默退化直接翻页（`MetalCurlPager.swift:375-378`、`ReaderViewModel+Curl.swift:478-487,510-515`）。
  - 修：对已通过加载状态检查的预合成/`takeSnapshot` 路径取消纯白像素拒绝，仅 `takeSnapshot` 抛错/无图判失败；同步修改 `Tests/CurlEngineTests.swift:525-534` 固化纯白拒绝的断言。
  - 位置：`Packages/Sources/CurlEngine/CurlMetalRenderer.swift:407,620,644-667`、`MetalCurlPager.swift:375-378`、`ReaderViewModel+Curl.swift:478-487,510-515`。
  - 验收：单测纯白页成功捕获并上传纹理；加载中白屏仍在 `!isLoading` 层被拦；更新原断言。

- [x] **CR-322 [中·S] CurlEngine 降级态（`currentTexture == nil`）拖拽/`animateTurn` 盲提交**（来源：§3.2 Curl 2）
  - 问题：`MetalCurlPager.swift:569-575,875-876,995-1000,1683-1684` 只检查目标纹理存在；当前纹理缺失时 Metal 层隐藏看不到反馈，松手仍进入提交弹簧触发 `onWillCommitTurn`/`onCommitTurn`；锁定方向与 `hasTarget` 分支都缺 `currentTexture != nil` 条件。
  - 修：缺当前纹理时走 `onFallbackSwipe` 或不响应，所有分支补检查。
  - 位置：`MetalCurlPager.swift:569-575,875-876,995-1000,1683-1684`。
  - 验收：单测/模拟缺当前纹理拖拽不触发提交回调。

- [x] **CR-323 [中·S] CurlEngine 边界橡皮筋拖拽时 `renderForward` 被位移变号反复改写**（来源：§3.2 Curl 3）
  - 问题：`MetalCurlPager.swift:890-905,922-925` `curlForward == nil` 时手指横向越过起点使 `translation.x` 变号即改写 `renderForward`，`dragOriginatesRight` 翻转、折痕左右瞬移、`progress` 归零。
  - 修：`isBoundaryTug` 期间锁定初始 `tugForward`。
  - 位置：`MetalCurlPager.swift:890-905,922-925`。
  - 验收：单测模拟越起点拖拽折痕方向/进度稳定。

- [x] **CR-324 [中·S] CurlEngine 动画中热切换 `transitionMode` 跳变**（来源：§3.2 Curl 4）
  - 问题：`MetalCurlPager.swift:19-26,1143-1145`、`ReaderViewModel+Curl.swift:23-28` 切换保留 `elapsed/progress` 只换曲线与映射，`slideEase` 前段远快于 `programmaticEase`，进度猛跳且圆锥卷曲直接变平面位移。
  - 修：切换时中断当前动画走配对取消回调，或按剩余时间重映射。
  - 位置：`MetalCurlPager.swift:19-26,1143-1145`、`ReaderViewModel+Curl.swift:23-28`。
  - 验收：单测动画中切换模式触发一次配对回调且无跳变。

- [x] **CR-325 [中·M] CurlEngine 放大态手势让位与多指捏合参与横滑**（来源：§3.2 Curl 5）
  - 问题：`MetalCurlPager.swift:1036-1075` `zoomScale > 1.01` 时 `shouldBeRequiredToFailBy` 返回 false 且 `shouldRecognizeSimultaneouslyWith` 也 false，自由竞争；`gestureRecognizerShouldBegin` 不看 `zoomScale`（EPUB 侧也未设 `canBeginDrag`），放大平移图片可能被卷页抢走；`panGesture` 未限 `maximumNumberOfTouches = 1`（或 `shouldReceive` 拦截多指）。
  - 修：放大态明确让位并设 `canBeginDrag`；`panGesture.maximumNumberOfTouches = 1` 或拦截多指。
  - 位置：`MetalCurlPager.swift:1036-1075`。
  - 验收：单测/手动：放大平移不触发卷页；双指捏合不误触发横滑。

- [x] **CR-326 [中·M] CurlEngine `willResignActive` 阻塞主线程排空 GPU + 后台单层纹理缺 Mipmap**（来源：§3.2 Curl 6）
  - 问题：`CurlMetalRenderer.swift:87-92,433-455` `willResignActive` 与 `didEnterBackground` 共用 `enterBackground`，下拉通知中心/控制中心也在主线程 `inFlightGroup.wait`（最长 250ms）；非激活期在途合成因 `beginGPUWork() == false` 产出 `mipmapped: false` 合法纹理，回前台后作为邻居/当前页纹理长期驻留，8x 各向异性 + `mipFilter = .linear` 致斜角文字闪烁/摩尔纹；`MetalCurlPager.swift:201-206` 挂两个通知。
  - 修：`enterBackground` 只挂 `didEnterBackground`；记录单层降级纹理，回前台补 Mipmap 或重捕。
  - 位置：`CurlMetalRenderer.swift:87-92,433-455`、`MetalCurlPager.swift:201-206`。
  - 验收：通知中心下拉不阻塞/不产降级纹理；后台返回后纹理 `mipmapped == true`。

- [x] **CR-327 [中·M] CurlEngine 每页快照 CPU 与 GPU 双份驻留**（来源：§3.2 Curl 7）
  - 问题：`CurlMetalRenderer.swift:10-20,577,619`、`MetalCurlPager.swift:82-133`、`ReaderViewModel+Curl.swift:958-969` 三槽位视图各持 CPU 位图与 GPU 纹理，快翻 `retiringSheets`、`stashedNext/Previous` 额外保留，3x 全屏位图叠加可逼近/超 120MB 常驻，增加 jetsam 风险。
  - 修：纹理上传接管后释放视图内 `image`；压测快翻常驻内存。
  - 位置：`CurlMetalRenderer.swift:10-20,577,619`、`MetalCurlPager.swift:82-133`、`ReaderViewModel+Curl.swift:958-969`。
  - 验收：快翻 20 页后进程内存显著下降且无崩溃。

### 3C Comic 交互状态机

- [x] **CR-328 [高·L] 漫画 Metal 拖拽/编程翻页中外部改页直接替换底层 VC**（来源：§3.4 Comic 8）
  - 问题：`ComicPagedViewController.swift:340,369,437,605,665`、`MetalCurlPager.swift:317` `isProgrammaticTransition` 不覆盖 Metal `animateTurn` 与手动 `panGesture` 拖拽（拖拽时 `activeCurlTarget` 也是 nil）；拖拽 `progress > 0` 时外部 `update` 调 `animateTurn` 被拒后落到非动画 `transition`，提前改 `currentAnchor` 并 `setViewControllers`，Metal `setCurrent` 因拖拽延期仍显示旧页；松手 `onCommitTurn` 按已改 `currentAnchor` 再加方向偏移，跳两页/错位。
  - 修：统一宿主「翻页忙」状态（含 Metal 拖拽/动画），忙时外部 `update` 只更新单槽 `pendingJump` 待提交/中断后消费；非相邻跳转立即生效前 `pager.reset()` 中止手势。
  - 位置：`ComicPagedViewController.swift:340,369,437,605,665`、`MetalCurlPager.swift:317`。
  - 验收：单测/手动：拖拽中收到外部跳页不提前替换 VC，松手后落在正确目标页。

- [x] **CR-329 [高·M] 编程式 `setViewControllers` 提前写死 `currentAnchor` 且忽略 `finished`**（来源：§3.4 Comic 10）
  - 问题：`ComicPagedViewController.swift:437-441,486-495,750-752` `setViewControllers(animated: true)` 前就改 `currentAnchor` 并回调 `onPageChanged`，completion 参数写 `_` 丢弃 `finished`，`didFinishAnimating` 在 `completed == false` 时直接 return；动画被手势接管/布局突变打断后停在不同于 `currentAnchor` 的页，后续 `prevAnchor/nextAnchor` 与翻页方向全错。
  - 修：completion 检查 `finished` 并以真实 `viewControllers?.first` anchor 对账回写，或动画完成才提交逻辑锚点。
  - 位置：`ComicPagedViewController.swift:437-441,486-495,750-752`。
  - 验收：单测/手动模拟动画被打断后锚点与实际页一致。

- [x] **CR-330 [中·S] 双页布局单页对开按半宽解码且与 Metal 快照尺寸不一致**（来源：§3.4 Comic 11）
  - 问题：`ComicPagedViewController.swift:39-41,860,1180-1188,1291-1295`、`ComicCurlSupport.swift:37,46` `targetPixelSize` 双页分支写死 `isDouble: true` 用半宽，`isDouble` 未看 `pages.count`；封面/末页单页时 `doubleStackView` 一个子视图占满全宽，PDF 横向位图分辨率减半发虚；Metal 合成器对同页用 `pages.count > 1` 传全宽，卷页揭开变半清且缓存键不一致。
  - 修：按该对开实际 `pages(at:).count`（或真实槽位尺寸）计算目标尺寸，预取/实载/快照共用同一入口。
  - 位置：`ComicPagedViewController.swift:39-41,860,1180-1188,1291-1295`、`ComicCurlSupport.swift:37,46`。
  - 验收：单测封面/奇数末页 targetPixelSize 与 Metal 快照缓存键一致。

- [x] **CR-331 [中·M] 视觉配置变更只刷当前 VC，重设 dataSource 清不掉预缓存邻页**（来源：§3.4 Comic 12）
  - 问题：`ComicPagedViewController.swift:328-338` 改适配/画质/裁白边/背景色只调 `currentSpreadController.apply(config:)`，随后 `dataSource = nil; dataSource = self`；`.scroll` 模式内部预缓存相邻 VC 不因重设 dataSource 销毁，滑过去仍显示旧配置；Metal 模式下层盖新配置快照、静止揭开是旧画面。
  - 修：对所有 `pageViewController.viewControllers` 统一 `apply(config:)` 并 `setViewControllers([makeSpreadController(anchor: currentAnchor)], animated: false)` 重建当前页触发邻页重载。
  - 位置：`ComicPagedViewController.swift:328-338`。
  - 验收：手动：改配置后立即滑动到下一页已是新配置；Metal 揭开画面一致。

- [x] **CR-332 [中·M] 缩略图缓存不分尺寸桶、预览卡复用胶片条小图、进度高亮与浮标口径不一**（来源：§3.4 Comic 13）
  - 问题：`ComicThumbnailScrubber.swift:40-49,241,260-285`、`ImageDirectoryComicPageSource.swift:63-74`、`PDFComicPageSource.swift:89-98` 胶片条约 110–132px 小图写进 `thumbCache[index]`（键仅页码，像素上限 48–240），预览卡高 120/180pt（@3x 需 360–540px，请求 864px）看到缓存非空就跳过，高清预览永远模糊；预览排在胶片条后共用 2 并发低优先级队列且双页串行 `await`；高亮页码用 `currentPageIndex`、浮标 `displayFraction` 用 `visibleProgress`（取 `spread.pages.last`），双页 `[1,2]` 高亮第 2 页而浮标停第 3 页位置。
  - 修：缓存按 `(index, pixelBucket)` 分桶或大图覆盖小图；预览独立高优先级通道并发解码；高亮与浮标统一用同一页口径。
  - 位置：`ComicThumbnailScrubber.swift:40-49,241,260-285`、`ImageDirectoryComicPageSource.swift:63-74`、`PDFComicPageSource.swift:89-98`。
  - 验收：单测分桶键与口径一致；手动预览卡清晰。

- [x] **CR-333 [中·S] 缩略图替换原图时无条件重置 `contentOffset`**（来源：§3.4 Comic 14）
  - 问题：`ComicPagedViewController.swift:1218-1225,1374-1379` 解码源用 `UIImage(cgImage:)`，`size` 即像素尺寸，108px 缩略图与 1200px 原图 `imageSize` 必不等，全图返回必触发 `layoutContent` 把 `contentOffset` 重置到顶部/RTL 右缘；大图解码 1s+ 期间用户浏览缩略图被强行拉回顶部。
  - 修：仅当宽高比变化超容差（如 0.005）才重定位，同比例保持/等比换算偏移。
  - 位置：`ComicPagedViewController.swift:1218-1225,1374-1379`。
  - 验收：单测同比例换图偏移保持。

- [x] **CR-334 [中·S] 滑页动画器 completion 强引用循环与 `stopAnimation(true)` 泄漏**（来源：§3.4 Comic 15）
  - 问题：`ComicPagedViewController.swift:224,243,474-478,532,548-563` completion 闭包强捕获 `animator` 自身与 `overlay` 快照形成循环；`:532` 加速翻页和 `:558` `stopActiveSlideTransition` 调 `animator.stopAnimation(true)`，UIKit 不完成也不触发 completion，宿主置 nil 后循环自留对象与屏幕截图永不释放；空 `deinit {}` 未对 `internalScroll.panGestureRecognizer` 调 `removeTarget`（`:243` 挂载）。
  - 修：闭包用 `[weak self, weak overlay]`，清理移到显式 `finishSlideOverlay` 并在 `stopAnimation(true)` 后立即调用；`deinit` 解绑手势 target。
  - 位置：`ComicPagedViewController.swift:224,243,474-478,532,548-563`。
  - 验收：内存/泄漏检查：强加速翻页与中途停止后无残留 overlay。

- [x] **CR-335 [中·M] 进度条跳页与在飞转场/手势缺乏互斥，Metal 遮罩期双层 tap**（来源：§3.4 Comic 16）
  - 问题：`ComicThumbnailScrubber.swift`、`ComicReaderScreen.swift:955-963`、`ComicPagedViewController.swift:250-261,360-367,497-500,678-680,834` 拖动结束 `onSelectPage` 走 `setPage` 非动画跳转：遇 `isProgrammaticTransition` 被塞进面向连点的 `queuedTurn`（等旧页翻完、进度条回跳）；遇交互式滑动（`isProgrammaticTransition == false`）直接中途 `setViewControllers(animated: false)` 有闪回风险；Metal 可见/遮罩期 `metalView` 自带 `tap` 走 `onTap`，宿主 `view` 上 `singleTap` 又恒 `shouldReceive == true`，两层识别器无互斥，可能一次点击调两次 `handleTapLocation` 翻两页。
  - 修：提供专用 `jumpToPage` 入口先停在飞转场与交互手势；只保留一层点击入口。
  - 位置：`ComicThumbnailScrubber.swift`、`ComicReaderScreen.swift:955-963`、`ComicPagedViewController.swift:250-261,360-367,497-500,678-680,834`。
  - 验收：手动：拖动进度条到任意页一次到位；单击只翻一页。

- [x] **CR-336 [中·S] 卷页看门狗中断残留 `queuedTurn` 使后续点击只排队不翻页**（来源：§3.4 Comic 17）
  - 问题：`ComicCurlCoordinator.swift:114-116` `onTurnInterrupted` 只清 `activeCurlTarget` 不清 `queuedTurn` 也不排空；`ComicPagedViewController.swift:608-627` 后续点击进入排队分支、`accelerateActiveTurn` 对空闲 pager 无效后 return，持续失效直到某次布局/快照刷新碰巧排空。
  - 修：`onTurnInterrupted` 清理并排空/直接跳转 `queuedTurn`，同步复位遮罩与宿主状态。
  - 位置：`ComicCurlCoordinator.swift:114-116`、`ComicPagedViewController.swift:608-627`、`MetalCurlPager.swift:616-622,743-750`。
  - 验收：单测看门狗中断后立即点击仍能翻页。

- [x] **CR-337 [中·M] 双页快照单页解码失败槽位错位 + `Task.detached` 不响应取消 + 主线程兜底合成**（来源：§3.4 Comic 18）
  - 问题：`ComicCurlSupport.swift:8,37-55,98-111,121-153`、`ComicCurlCoordinator.swift:157-164` `rendered` 紧凑收集成功图再按 `enumerated()` 放槽，LTR `[1,2]` 第 1 页坏时第 2 页被画进左侧 `slot 0` 固化（RTL 同理）；`Task.detached` 不继承父取消，取消快照后仍分配整屏缓冲与上传 GPU；非 `.up` 图片 fallback 用 `@MainActor` `UIGraphicsImageRenderer` 在主线程全屏合成，违背 `docs/comic-reader.md:31` 离主线程约定。
  - 修：保留原 `(slot, index)` 映射或双页非边界单页缺失返回 nil 走降级；改可取消子任务并在合成关键步骤查 `Task.isCancelled`；兜底移出主线程。
  - 位置：`ComicCurlSupport.swift:8,37-55,98-111,121-153`、`ComicCurlCoordinator.swift:157-164`。
  - 验收：单测坏第 1 页时第 2 页不占左槽；取消后不继续上传纹理。

- [x] **CR-338 [高·M] 条漫触底保存「100% + 顶部页页码」，长图页内偏移丢失**（来源：§3.4 Comic 19）
  - 问题：`ComicVerticalViewController.swift:623-643`、`ComicReaderViewModel.swift:65-66,83,223-229`、`ReadingSession.swift:72-77` 滑到底 `atBottom = true` 时 `visibleProgress` 取末页（1.0 且触发 `finishedAt` 标已读完），但 `persist()` 写 `session.save` 的 `page` 是 `currentPageIndex`（顶部页如 95/100），冷启动按 `book.currentPageIndex` 恢复到第 96 页顶部；当前页只看顶部 `contentOffset.y + 8`，单张跨多屏长图滚动数屏页码进度不变，退出重进跳回该长图顶部。
  - 修：触底持久化末页（或存 `atBottom` 标记 + 页内比例 `offsetInPage`），恢复时还原对应偏移。
  - 位置：`ComicVerticalViewController.swift:623-643`、`ComicReaderViewModel.swift:65-66,83,223-229`、`ReadingSession.swift:72-77`。
  - 验收：单测/手动：滚到底退出重进停在书末；长图滚到中段退出重进还原页内位置。

- [x] **CR-339 [高·S] 条漫跳转尾页/近底页被 `maxY` 夹紧后页码不回校**（来源：§3.4 Comic 20）
  - 问题：`ComicVerticalViewController.swift:309-312,394-398,506-523,623-632` 目标页靠后 `targetY = min(frame.minY, maxY)` 夹在底部，`update` 却预先 `currentPage = 目标页`（如 99），实际顶部可见 96；非动画滚动结束 `isApplyingProgrammaticScroll` 立即复位不校准，用户轻推/橡皮筋回弹 1pt 算出 `topPage = 96 != currentPage` 回调 `onPageChanged(96)` 拉回页码。
  - 修：非动画结束与 `scrollViewDidEndScrollingAnimation` 按最终 `contentOffset.y` 统一校准上报页码。
  - 位置：`ComicVerticalViewController.swift:309-312,394-398,506-523,623-632`。
  - 验收：单测/手动：跳到末页后轻推无需回跳；页码与顶部可见页一致。

- [x] **CR-340 [高·L] 条漫首帧主线程逐页读盘、缩放每帧 O(N) 重建、裁白边后比例未更新**（来源：§3.4 Comic 21）
  - 问题：`ComicVerticalViewController.swift:44-69,264-266,525-598,680-690`、`ImageDirectoryComicPageSource.swift:49-56,218-221,238-249` `prepare()` 对 `0..<pageCount` 调 `aspectRatio` → `source.pageSize` 未命中主线程 `CGImageSourceCreateWithURL` + `CopyPropertiesAtIndex` 同步读文件，几千页首帧卡主线程；`sizeCache.countLimit = 2048` 之外每次捏合缩放 `invalidateLayout` 重扫磁盘；`pageAspect` 返回原始文件比例，裁白边后图片实际变窄，cell 按旧比例占位并 `scaleAspectFit` 居中，无缝 0 间距下也产生背景色条/伪缝隙。
  - 修：后台一次性解析裁剪后尺寸到不可变内存数组，`prepare` 只纯数值计算；裁剪完成/开关切换时更新比例并精确失效对应 index 区间。
  - 位置：`ComicVerticalViewController.swift:44-69,264-266,525-598,680-690`、`ImageDirectoryComicPageSource.swift:49-56,218-221,238-249`。
  - 验收：千页漫画首帧不阻塞主线程；捏合无磁盘重扫；裁剪后无伪缝隙。

- [x] **CR-341 [中·M] 条漫未实现 `cancelPrefetchingForItemsAt`、预取挤占可见页、缩放不重解码**（来源：§3.4 Comic 22）
  - 问题：`ComicVerticalViewController.swift:207-210,525-598,660-703,764-790`、`ImageDirectoryComicPageSource.swift:14-20,107-149` 只实现 `prefetchItemsAt` 漏掉 `cancelPrefetchingForItemsAt`（与 `docs/comic-reader.md:36`「取消离屏请求」不符）；手动 `prefetchAround` 与系统预取叠加；预取只执行前查一次 `op.isCancelled`，解码开始不可取消且照样写 160MB 缓存挤掉可见图；预取与当前屏 `image(at:)` 共用同一 3 并发队列，快速滑动可见页等预取让槽；`targetPixelSize` 宽度固定 `bounds.width` 不含 `zoomScale`，1×–3× 只拉伸原图，流畅模式 3× 明显模糊且放大结束不补高清图。
  - 修：实现预取取消并加 `cancelPrefetch` 接口、预取独立限流队列、移除手动重复预取；`targetPixelSize` 乘 `zoomScale`（或分档）并在捏合/双击结束时刷新可见 cell 目标尺寸。
  - 位置：`ComicVerticalViewController.swift:207-210,525-598,660-703,764-790`、`ImageDirectoryComicPageSource.swift:14-20,107-149`。
  - 验收：快速滑动离屏预取可取消、可见页不等预取；3× 放大后解码更高分辨率图。

- [x] **CR-342 [中·S] 条漫书签作用于顶部擦边页、目录残留 RTL 倒序**（来源：§3.4 Comic 23）
  - 问题：`ComicVerticalViewController.swift:625` 顶部 8pt 落在第 10 页（屏幕 2/3 是第 11 页）点书签标记第 10 页，同屏已有书签图标不高亮；书签跳回只到页顶；`ComicReaderViewModel.swift:150-163`、`ComicReaderScreen.swift:501`、`ComicBookmarksView.swift:209-220,327-331` 目录 `rightToLeft: settings.rightToLeft` 不看是否条漫模式，单页设过 RTL 后切条漫目录仍按 `[1,0],[3,2]` 两两倒序。
  - 修：书签按视口中心/最大可视面积页判定，条漫目录强制 `rightToLeft: false`（书签页判定与 CR-338 的中心页口径可统一）。
  - 位置：`ComicVerticalViewController.swift:625`、`ComicReaderViewModel.swift:150-163`、`ComicReaderScreen.swift:501`、`ComicBookmarksView.swift:209-220,327-331`。
  - 验收：单测/手动：同屏书签高亮与跳转位置符合口径；条漫目录正序。

- [x] **CR-343 [中·S] 目录网格 `prefetchTasks` 句柄覆盖竞态与筛选切换残留**（来源：§3.4 Comic 25）
  - 问题：`ComicBookmarksView.swift:464,574-588,777-800` 旧任务 A 被取消后闭包稍后返回仍执行 `self?.prefetchTasks[page] = nil`，清掉同页新任务 B 的槽位使 B 无法取消/去重；`slots` 筛选变化 `reloadData()` 不取消已不在结果的预取任务（仅 `deinit` 兜底取消）。
  - 修：字典值包 box/token 仅当引用仍是自己时删除；`slots` 变更时取消不在新 `slots` 集合中的任务。
  - 位置：`ComicBookmarksView.swift:464,574-588,777-800`。
  - 验收：单测旧 completion 不误删新任务。

- [x] **CR-344 [中·M] 预取字典 `completionBlock` 无身份校验误删新任务；正文与预取不共享在途任务**（来源：§3.4 Comic 6）
  - 问题：`PDFComicPageSource.swift:139-168`、`ImageDirectoryComicPageSource.swift:107-192`（调用放大点 `ComicPagedViewController.swift:846-866`）超额淘汰取消排队旧任务 A 后，A 的 `completionBlock` 调度到才执行，期间同 key 新任务 B 入队写字典，A 的 completion 无条件 `removeValue(key)` 把 B 删掉，后续反复重投绕过并发上限；正文 `image(at:)` 不查预取字典导致同页重复解码；分页预取前后最多铺 8 页高清大图（单张 30–50MB）挤爆 160MB `NSCache` 逐出当前页。
  - 修：字典 value 绑定 token/operation 标识仅自身匹配时删除；建立按缓存键共享的在途任务表让正文复用预取结果并提升优先级，预取范围收敛到前后各 1 对开。
  - 位置：`PDFComicPageSource.swift:139-168`、`ImageDirectoryComicPageSource.swift:107-192`、`ComicPagedViewController.swift:846-866`。
  - 验收：单测旧 completion 不删新任务；正文与预取同页只解码一次。

- [x] **CR-345 [中·M] 磁盘漫画页缓存无 LRU/容量管理，手动清理抽掉活动阅读器图片文件**（来源：§3.4 Comic 7）
  - 问题：`ComicCache.swift:115-186`、`LibraryChanges.swift:9-15`、`InterLine/Settings/StorageSettings.swift:157-167` 解包原图长期堆积 `Caches/ComicPages/<hash>` 无容量/LRU；`.old-<UUID>` 与中断残留暂存目录无启动清理；设置页手动清缓存只锁新 `open/rebuild`，不通知已打开阅读器 `ImageDirectoryComicPageSource`，其 `fileURLs` 指向已删文件，本次会话未进内存的页解码失败也不重建。
  - 修：加 LRU 和启动孤儿目录回收；手动清理排除当前阅读 hash，或清理后触发活动页源失效并在下次解码时自动单书重建。
  - 位置：`ComicCache.swift:115-186`、`LibraryChanges.swift:9-15`、`StorageSettings.swift:157-167`。
  - 验收：单测/手动：长期使用缓存受限；阅读中清理缓存后后续页仍可加载。

### 3D Bangumi 刮削

- [x] **CR-346 [高·M] 自动匹配无置信度门槛，误匹配写 `bangumiSubjectID` 后被永久视为已刮削**（来源：§3.5 Bangumi 18；D3-A 已定）
  - 问题：`BangumiBatchScraper.swift:106-135,180,563-575`、`Book.swift:115-119` `pickBestSeries` 取第一个平台匹配项或 `pool.first`，不比本地书名与 Bangumi 标题相似度，系列定错后按卷号对上的书批量写入另一作品元数据；回退 `pickBestStandaloneMatch` 无卷号直接返回 `ordered.first`，有卷号只比 `volumeNumber == targetVolume` 不验同系列；`mergeBookDraft` 写简介/作者/ISBN/标签并无条件设置 `next.bangumiSubjectID = detail.id`，`hasScrapedMetadata` 只看 `bangumiSubjectID != nil`，后续默认「跳过已刮削」永久跳过错配书。
  - 修：自动落库设最低置信度（规范化标题相似度阈值 + 平台匹配 + 卷号归属已确认系列；本地已有 ISBN 要求候选一致）；无卷号盲选 `first` 不自动落库改放「待人工确认」。按 D3-A 在 `Book`/`BookFolder` 增加可选确认字段（`bangumiMatchConfirmed: Bool?` 或 `bangumiMatchSource: String?`），备份 `Entry`/`Folder` 增加同名可选字段；自动匹配写 auto/false，用户手动选择/确认写 manual/true；批量「跳过已刮削」只跳过已确认（旧备份缺字段视为已确认）；`BookMetadataChanges.save` 支持显式置 nil 解除关联（与 CR-417 协同）。
  - 位置：`BangumiBatchScraper.swift:106-135,180,563-575`、`Packages/Sources/InterLineCore/Book.swift:115-119`、`Packages/Sources/InterLineCore/BookFolder.swift:18`、`BookMetadata.swift:113-177`、`LibraryBackup.swift:17,65`。
  - 验收：单测：低相似度/ISBN 冲突/无卷号候选不自动落库；自动写入 confirmed=false，手动确认后 true；跳过逻辑：已确认跳过、未确认可重跑；旧备份（缺字段）恢复后视为已确认；解除关联可保存。

- [x] **CR-347 [高·M] Bangumi 限流链失效、3 路并发绕过节流、429 失败写缓存污染整轮与封面主线程编码**（来源：§3.5 Bangumi 19、§3.1 Core 6）
  - 问题：`BangumiClient.swift:729-744,869-879` `searchBooksPage` 用 `withTaskGroup` 并发 3 个 `fetchRelatedSubjects`，均不经 `politePause`/`retryOnRateLimit`，错误 `try?` 吞掉形成突发；批量节流固定 `Task.sleep(320ms)`，429 后固定睡 2s 只重试 1 次不读 `Retry-After`；`BangumiBatchScraper.swift:644-695` `cachedVolumes`（`:648-656`）与 `cachedStandaloneSearch`（`:659-666`）用 `try?` 把 429/超时/5xx 转 `[]` 写缓存，本轮后续全拿到空卷表转逐本盲搜放大请求与误匹配；`downloadCover` 不受节流且缩放 JPEG 编码在 `MainActor.run`（`BangumiClient.swift:875-878`）批量卡 UI；`BangumiClient` 硬编码 `.shared`（`+:626,650,672,679`）不可注入测试。
  - 修：节流与 429 退避下沉 `BangumiClient` actor 统一执行（令牌桶间隔 ≥600ms，429 按 `Retry-After` 指数退避 3–4 次）；系列展开也走该通道并限并发 ≤2；缓存仅请求成功（HTTP 200 且 decode 成功）时写入；封面缩放编码移后台（含 Core `BookMetadata.swift:99,180-196` 的 `encodeCover` 非隔离化与 ImageIO 下采样）；`BangumiBatchScraper` 注入协议化 `BangumiClient` 以便 mock。
  - 位置：`Packages/Sources/RemoteSources/Metadata/BangumiClient.swift:729-744,869-879`、`BangumiBatchScraper.swift:626,644-695`、`Packages/Sources/InterLineCore/BookMetadata.swift:99,180-196`。
  - 验收：注入 mock client 单测 429 退避、失败不写缓存、封面编码不在主线程；并发受限。

- [x] **CR-348 [高·M] 批量控制器取消/重启生命周期竞态、陈旧草稿全字段覆盖、失败谎报未匹配**（来源：§3.5 Bangumi 20）
  - 问题：`BangumiBatchScraper.swift:261-314,330-332,338,350,360-371,447,468-469,613-641`、`InterLine/App/BangumiFolderAndBatchSheets.swift:569-572,585-589,705`、`BookMetadata.swift:123-125,144-153`：`startXxxBatch` 可重入，`resetCounters()` 取消旧 task 并立刻覆盖 `self.task`，旧任务仍写共享 `phase` 把新任务 `.running` 覆盖成 `.cancelled`，UI 提前停止放出并发任务；`cancel()` 立刻置 `.cancelled`；`scrapeAndSaveBook` 在封面下载返回后未再查取消于 `:637` `save`；草稿在封面下载前由旧快照构造，下载后 `BookMetadataChanges.save` 全字段回写覆盖用户期间手改的 `title/author/series/isbn/summary`；`LibraryChanges.begin()` 遇锁抛 `LibraryError.busy`、`fetchDetail` 遇 429/网络全被吞成 `return false` 计入「未找到精确匹配」；系列写入 `try? FolderChanges.updateMetadata`（`:363-365`）丢错仍无条件 `updatedFoldersCount += 1`（`:370`）；`totalCount`（`:472`）未按 `skipScraped` 扣除，开始时与按钮「待处理 N 项」跳变；全表 `context.fetch` 与排序在 `@MainActor`。
  - 修：每次运行分配 `generation: UUID`，写 `phase`/计数前校验；所有 `await`（含封面）后写库前再次 `try Task.checkCancellation()`，`phase = .cancelled` 等收尾退出后再置（或显示「正在停止…」）；落库前基于最新 fetch 按字段「仍为空才补」而非全字段覆盖；把「网络/限流失败」「存储忙/写库失败」「未匹配」分开计数展示；系列写入 `do/catch` 成功才计数；全量拉取排序移后台 actor。
  - 位置：`BangumiBatchScraper.swift:261-314,330-332,338,350,360-371,447,468-469,613-641`、`BangumiFolderAndBatchSheets.swift:569-572,585-589,705`、`BookMetadata.swift:123-125,144-153`。
  - 验收：单测（需 CR-347 注入 mock）：重入 start 后旧任务不覆盖新 phase；取消后不落库；失败分类计数正确；`totalCount` 与按钮一致。

### 3E Core 基础设施

- [x] **CR-349 [高·M] `DiagnosticsLog` 锁外读盘、锁内主线程逐条开关文件写盘**（来源：§3.1 Core 2）
  - 问题：`DiagnosticsLog.swift:250-258,293-310` `collectRecentEvents` 不持 `lock` 直接读盘并严格 UTF-8 `String(contentsOf:encoding:)` 解码，`try?` 失败整份丢弃；与 `appendToDisk` 写半行中文并发时 2MB 日志在导出报告整份消失；`fileExists(rotated)` 后若发生轮转漏批；`appendToDisk` 每条日志重新 open/seek/write/close 并查一次 `attributesOfItem`，在锁内由调用线程同步执行，落盘开启时 `CurlMetalRenderer` 纹理生成与翻页主线程路径争抢 I/O；`:254` 无大小上限读取已无写入方的旧 `curl-diag.log`。
  - 修：磁盘读写/轮转/清理收敛到同一串行队列，常驻 `FileHandle` 异步批量写；读盘改 `Data` + `String(decoding:as:)` 容错解码并限制最大读取字节数。
  - 位置：`Packages/Sources/InterLineCore/DiagnosticsLog.swift:250-258,293-310`。
  - 验收：新增单测（原报告 §5.2 #5 指出从未开启 `isFileLoggingEnabled` 测试）：开启落盘、2MB 轮转、并发生成与读取不丢日志、旧 curl-diag.log 有上限。

- [x] **CR-350 [中·M] `LibraryChanges.collect` 在 `@MainActor` 同步递归删除漫画解包目录**（来源：§3.1 Core 3）
  - 问题：`LibraryChanges.swift:62,117,121-150`（调用点 `RootTabView.swift:85`、`PendingDeletion.swift:100`）主线程 fetch 全表书籍并对整个 `Caches/ComicPages/<hash>/` 同步 `removeItem`，删除数千文件的大漫画或启动清理卡 UI，违背 `DEVELOPMENT.md:72` 后台文件 I/O 红线。
  - 修：主线程只完成 SwiftData 删除与引用快照，磁盘删除移入 `Task.detached` 异步执行后回写 pending 列表。
  - 位置：`LibraryChanges.swift:62,117,121-150`、`RootTabView.swift:85`、`PendingDeletion.swift:100`。
  - 验收：删除大漫画不阻塞主线程（可用耗时/Instrument 验证）。

- [x] **CR-351 [中·S] 自定义封面只按 `fileHash` 命名，同一 EPUB 分属书库与漫画时互相串改**（来源：§3.1 Core 4）
  - 问题：`BookStorage.swift:42-44`、`BookMetadata.swift:133-141`（同 hash 共存场景见 `Tests/LibraryAndShelfTests.swift:900-915`）两条不同 `Book` 记录共享 `Covers/<fileHash>.jpg`，改其中一本封面覆盖共享文件并使同 hash 缓存全失效；备份每个 hash 只导出一份封面。
  - 修：自定义封面路径包含 `book.id`（或 `contentKind + hash`），同步调整 `collect` 清理与备份逻辑。
  - 位置：`BookStorage.swift:42-44`、`BookMetadata.swift:133-141`。
  - 验收：单测同 hash 两本书各自封面独立、备份各自导出。

- [x] **CR-352 [中·S] `CoverImages.load` 与 `invalidate` 竞态使旧封面回填，缓存 cost 低估**（来源：§3.1 Core 5）
  - 问题：`CoverImages.swift:21-31,154-167` 后台解码完成无条件 `cache.setObject` 不校验任务是否已失效，`invalidate` 清缓存后早先解码任务完成又把旧图写回同键；`cost` 按当前高宽比估算低估约 31%。
  - 修：每 hash 维护加锁保护的单调 `generation`，回填前校验未变，并合并同键在途请求；`cost` 按实际高宽比估算。
  - 位置：`Packages/Sources/InterLineCore/CoverImages.swift:21-31,154-167`。
  - 验收：单测：invalidate 后旧解码完成不回填；cost 计算正确。

---

## 第四批：壳层体验、规范与性能（P2）

> **第四批实施记录（2027-01-02，进行中；未提交）**
> - CR-403：`FolderCover.onReceive(CoverImages.didInvalidate)`，播放任务 id 带 revision。
> - CR-405：`Book.matchesShelfSearch` 纳入 `series`，补系列匹配测试。
> - CR-406：`BangumiBatchScraper` 系列默认勾选按本地字段为空；编辑器以最新 draft 增量合并并校验未变；应用 Task 可取消、应用期间禁关闭、迟到结果丢弃。
> - CR-407：详情页移除非全出血隐藏导航玻璃；编辑器有改动时取消弹确认；详情页监听封面失效刷新主色；导入进度浮层补 `.accessibilityHidden`/`.isModal`；删除重复 `reloadDefaults` 赋值。
> - CR-408：脚注弹窗「查看原文」改为关闭回原位且保留返回；图片内联 `data:`（≤8MB）并跟随阅读器配色。
> - CR-410：`ReaderContentsIndex.currentEntry` 增加位置表回退（不超过当前位置的最晚锚点）；目录回写 `tocEntries`；`ReaderSettingsFlow` 误导参数改为 `openedDirectly`。
> - CR-413：`StorageBreakdown.measure` 过滤目录并统计 allocated size；存储页 `task(id: refreshGeneration)` + `onAppear` + `LibraryChanges.didChange` 刷新。
> - CR-414：`ReadingSession.save` 按本地日区间匹配；日明细按 `bookID` 聚合计数。
> - CR-419：`MetalCurlPager` 静止回调推迟到提交/轮转/退场完成之后；`CurlMetalRenderer` 按 `MTLDevice` 缓存 shader/管线/静态网格；`CurlLog.log` 改 `@autoclosure` 且关闭日志零开销。
> - 部分完成（未勾选）：CR-409（注册表/反注册/URL 判定/快捷设置已做，全库引用清洗待做）；CR-416（版本绑 Schema/硬链接/陈旧 tmp 清理已做，快照抓取移后台待做）；CR-417（wordCount 备份/解除关联/去重已做，Schema 冻结副本待定）；CR-418（日志移 Caches/排除备份/旧导出清理已做，ScrubPopover/方向锁/滑块待做）。
> - 2027-01-02 第三批收尾（CR-420/501/502/503）：删除 `CloudRemoteBookSource`/`makeRemoteSource` 死适配层及 `BaiduDeviceCode.qrcodeURL` 冗余字段、移除与注释矛盾的 `.all` 断言；删除 curl 卷页/队列/书签死代码；偏好键字面量统一收进 `AppConfigKeys`（reader.settings.v2/comic.settings.v1/reading.curl.log.enabled + 既有键），`ReaderSettingsStore`/`ComicSettingsStore` 注入 `defaults`（默认 .standard）并更新 `UIToolkitTests` 白名单为 31 键；`docs/curl-engine-review.md` 加历史归档说明；`docs/code-review-2027-01.md`、`docs/curl-engine-review.md` 保持本地未跟踪（已从索引移除并加入 `.gitignore`）。`xtool dev build` 通过（13.66 secs）。
> - 2027-01-02 CR-411：`ReaderSettingsStore`/`ComicSettingsStore` 的全局构造支持 `init(defaults:)` 注入偏好域；`ReaderViewModel` 新增 `defaults`（默认 `.standard`），`ReaderViewModel(+Navigation/+Curl)` 的边缘点击阈值改读注入域；新增 `testReaderSettingsStoreUsesInjectedDefaults` 与 `testComicSettingsStoreUsesInjectedDefaults`；`xtool dev build` 通过（19.18 secs）。
> - 2027-01-02 CR-412：`SettingsSearchIndex` 关键词补齐控件完整原标题（阅读主题/主题跟随系统、自动夜间、屏幕常亮/锁定竖屏、显示电量/显示进度、恢复默认设置等），匹配改为双向（keyword 包含查询词或查询词包含 keyword）；`SettingsSearchItem` 新增可选 `subpage`（`ebookAdvancedTypography`/`ebookImportedFonts`/`comicTapZones`），搜索命中先推入所属父页面再推三级页；校正 `comic.image`/`comic.zoom` 路径文案并新增 `ebook.reset`/`comic.reset`；`SettingsView` 新增 `SettingsSearchItem` 导航目的地并导入 `EpubFeature`；新增 `testSettingsSearchIndexMatchesControlTitlesAndSubpageRoutes`（含双向匹配与三级直达断言）；`xtool dev build` 通过（9.53 secs），改动文件 parse 0 错。
> - 2027-01-02 CR-415：`StatsView` 的全局 `@Query` 改为后台 `ModelContext` 一次取全表并聚合为 `StatsAggregates` 纯值快照（`ReadingActivityAggregator`：累计/日均/活跃天数/今日/连续天数/本周/上周），主线程只发布快照；月历与图表拆到 `MonthStatsSection`，按月谓词 `day >= start && day < end` 查询并随切月重建，图表/日历不再扫描历史全表；`ReadingSession.save` 成功后发 `ReadingActivityNotifications.didChange`，统计页结合 `LibraryChanges.didChange` 与 `onAppear` 刷新；新增 `testReadingActivityAggregatorMatchesLegacyTotalsAndStreaks`；`xtool dev build` 通过（24.98 secs），改动文件 parse 0 错。
> - 2027-01-02 CR-507：`AppConfigKeys` 新增 `allRawKeys`（全部 31 个注册键）与 `excludedFromBackupRawKeys`（显式排除 `reading.brightness`/`library.detailOnOpen`/`shelf.sort`/`shelf.filter`/`reading.curl.log.enabled` 并注释原因）；`PreferencesSnapshot.containsValue(forRawKey:)` 供覆盖测试逐键校验；`testAppConfigKeysRawKeysAreUnique` 改为遍历 `allRawKeys`，`testBackupSnapshotCapturesEveryRegisteredScalarKey` 遍历全集减排除集合断言全部进入快照且排除键不出现（并写入两份 Data 偏好）；`xtool dev build` 通过（24.88 secs），改动文件 parse 0 错。
> - 2027-01-02 CR-416 收尾：`LibraryBackup.init(context:defaults:)` 去掉 `@MainActor`、`Entry.init(_:)` 放开隔离，新增 `LibraryBackup.snapshot(container:defaults:)` 在 `Task.detached` 中用独立 `ModelContext` 后台抓取全库快照（清单版本绑 Schema、同卷硬链接优先/失败回退复制、`cleanupStaleExports` 启动清理此前已完成）；存储页「导出书架备份」改调 `LibraryBackup.snapshot(container:)` 不再在主线程整表 fetch；`xtool dev build` 通过（16.37 secs）。
> - 2027-01-02 CR-417 收尾：新增 `testCR417BackupKeepsWordCountSupportsClearingAssociationAndLegacyDecoding`（备份保留 `wordCount` 并兼容旧清单缺省字段；`clearBangumiAssociation` 同时清空 `bangumiSubjectID`/`bangumiMatchConfirmed`/`bangumiMatchSource` 且保留字数）；`docs/shelf-and-library.md` 补充 V1 未固化副本的既有说明、`currentPageOffsetFraction` 字段与 `resolvedContentKind`/`resolvedFileFormat` 强类型视图的写入/回退语义（原始字符串仍作为 SwiftData 谓词与兼容存储）；去重合并（`uniquingKeysWith`）与手册清关联入口（`clearBangumiAssociation`）此前已落盘。
> - 2027-01-02 CR-409 收尾：`ImportedFont.removeReferences(to:in:)` 删除前清洗全库 `Book.readingPreferences` 中指向已删字体文件的 `importedFont` 字段（保留其余样式）；`ImportedFontsView` 与 `ReaderFontPickerView` 删除时先清洗全库再反注册/删文件并改用 `importedFont?.url != nil` 判定勾选；新增 `testRemovingImportedFontCleansAllBookPreferencesAndKeepsOtherFields`；`xtool dev build` 通过（26.87 secs）。
> - 2027-01-02 CR-418 收尾：`ScrubPopover` 复用同一 `UIHostingController`，收起动画未结束时按令牌重试等 UIKit 空闲再 present（`Coordinator.attemptPresent(token:retriesLeft:)`），不再同 runloop dismiss 后立即 present；`ReadingOrientationLock` 通过 `WindowSceneReader` 取所在 `UIWindowScene`，`AppOrientation` 改为按场景令牌集合裁决（`setPortraitLock(token:on:)`/`removePortraitLock(token:)`/`effectiveMask(for:)`），多窗口方向锁互不影响并刷新场景全部窗口；`TapZoneRatioSlider` 增加 8pt 方向容差窗与抓握偏移相对位移；新增 `testOrientationPortraitLocksAreScopedByToken`；`xtool dev build` 通过（28.06 secs）。
> - 2027-01-02 CR-404 收尾：`LibraryView` 将全量 `Book` 查询拆为按 `contentKind` 谓词查询的 `bookShelf`/`comicShelf`，`bookItems` 与状态栏总数在 body 内一次算好，`folderNames` 字典替代每书线性 `allFolders.first`；`FolderBooksView` 自定义 `init` 用 `#Predicate` 固定 `folderID`+`contentKind` 查询；`LibrarySearchView` 改为 `makeResults()` 单遍计算 `SearchResults`（最近阅读、匹配书/漫画/系列、`folderNames`、`folderCounts`），搜索用折叠大小写/变音符/宽度的规范化字符串单遍匹配，`folderRow` 不再每行过滤；`swiftc -parse` 3 文件 0 错，`xtool dev build` 通过（12.07 secs）。验收中 Instruments 实测仍需真机/模拟器手工确认（V-4）。
> - 2027-01-02 CR-505 收尾：`InterLineCore/ReaderControls.swift` 抽出 `ReadingScrubberGeometry`（空轨起滑区 `allowsStart`、纵向分量拒绝 `isHorizontalDrag`、近滑块锚定 `initialProgress`、端到端映射 `anchoredSeek`），`ReadingScrubber` 手势两处判定与映射改为调用纯几何层；`InterLineCore/ReadingHUD.swift` 抽出 `ReadingHUDPresentation`（`statusProgress` 四种进度样式/夹紧/页码已含百分比、`batterySymbol` 分档、`clampedBatteryLevel`），`ReaderHUDStatus` 与 `BatteryMonitor` 复用；`Tests/ReaderControlsTests.swift` 新增 5 个用例（几何拒绝与锚定、音量键清除自写与抖动过滤、ScrubPopover 取消挂起幂等与 dismantle 清理、HUD 进度与电量分档）；`swiftc -parse` 3 文件 0 错，`xtool dev build` 通过（26.25 secs）。
> - 2027-01-02 CR-504（Bangumi 部分）收尾：`BangumiClient.swift` 新增 `public protocol BangumiClientProtocol: Sendable`（`searchBooks(keyword:preferSeries:limit:)`、`fetchRelatedSubjects(subjectID:inheritedPlatform:)`、`fetchDetail(id:)`、`downloadCover(from:)`），`BangumiClient` actor 显式遵循；`BangumiBatchScrapeController` 改为 `private let client: any BangumiClientProtocol` + `init(client: any BangumiClientProtocol = BangumiClient.shared)`，搜索调用显式 `limit: 25`；新增 `Tests/BangumiBatchTests.swift` 5 个用例（`retryDelay` 解析 Retry-After 秒数/上限与指数退避、429 后重试并返回 JPEG 编码封面、非 429/503 不重试、控制器网络失败不落库、取消后 `phase == .cancelled` 且不落库）；`swiftc -parse` 3 文件 0 错，`xtool dev build` 通过（12.10 secs）。
> - 验证：`swiftc -parse -swift-version 5` 全量 0 错；WSL `xtool dev build` 通过（16.58 secs；CR-419 后增量编译 0 error）。
> - 2027-01-02 第二批（CR-401/402）：`BookStorage.beginStaging` 在回调线程同步开启安全作用域并在后台任务中持有到拷贝结束、支持取消清理；`LibraryChanges` 增加 `waitUntilIdle/beginWaiting` 挂起排队（取消安全），`FolderChanges`/`BookMetadataChanges` 增加 `waitAnd*` 异步接口，`PendingDeletion.settle` 遇 `.busy` 挂起等待不再耗尽重试，UI 移动/新建/重命名/编辑/刮削落库统一改走 `waitAnd*`；新增 2 个回归单测（挂起移动遇锁等待、延迟删除遇锁不复活）。`xtool dev build` 通过（17.88 secs），改动文件 parse 0 错。

### 4A 书架 / 导入 / 刮削入口

- [x] **CR-401 [高·M] 安全作用域 URL 推迟到排队消费才 `startAccessing`，`.fileImporter` 回调未当场开启**（来源：§3.6 App 21）
  - 问题：`project.yml:53` 开 `LSSupportsOpeningDocumentsInPlace` 外部文件仍在提供方沙盒；`RootTabView.swift:86-91`、`ShelfView.swift:223-243,599-604` `onOpenURL` 只入队，轮到该项 `stageImport` 才 `startAccessingSecurityScopedResource`（成对 start/stop 本身无误但时机太晚）；`.fileImporter` 回调同样未当场开启；队列前有大文件时扩展可能已失效返回 false，`NSFileCoordinator` 读取失败归为 `needsReselection` 要求重选；`stageImport` 内 `Task.detached` 拷贝不继承取消，取消后大文件仍拷完（`BookStorage.swift:54-73`）。
  - 修：两个回调第一时刻同步 `startAccessing` 并立即把文件复制到沙盒暂存目录（或立即启动持有 scope 的后台 stage 任务完成后 `stop`），队列只接收沙盒 URL，staging 支持取消传播。
  - 位置：`project.yml:53`、`RootTabView.swift:86-91`、`ShelfView.swift:223-243,599-604`、`BookStorage.swift:54-73`。
  - 验收：手测从文件 App/云盘提供方导入大文件有足够时间读取；取消后停止拷贝并清理临时文件。

- [x] **CR-402 [中·L] 延迟删除撞全局锁重试耗尽放弃、普通移动/编辑遇锁直接报忙**（来源：§3.6 App 22）
  - 问题：`LibraryChanges.swift:64-76` 布尔 `writing` 锁遇忙抛 `.busy`；`BookImporter.swift:35-87`、`ComicCache.swift:168-184` 导入/解包持锁超 10s 时 `PendingDeletion.settle`（`PendingDeletion.swift:94-112`）最多重试 12×700ms（约 8.4s）即放弃并 `hiddenBookIDs.subtract` 让书重新出现；`LibraryView.swift:677-689` 移动系列/新建系列无重试直接弹错；批量刮削 `save` 遇忙失败被计为「未匹配」（与 CR-348 协同）。
  - 修：`LibraryChanges` 改可挂起排队的 actor/异步信号量，把哈希/解析/解包移出锁只留提交临界区；`PendingDeletion.settle` 区分 `.busy` 与普通错误采用更长退避。
  - 位置：`LibraryChanges.swift:64-76`、`BookImporter.swift:35-87`、`ComicCache.swift:168-184`、`PendingDeletion.swift:94-112`、`LibraryView.swift:677-689`。
  - 验收：单测：删除撞导入锁时最终成功不复活；移动/新建系列遇忙可等待完成。

- [x] **CR-403 [中·S] 系列卡片 `FolderCover` 换封面后不刷新**（来源：§3.6 App 23）
  - 问题：`FolderCover.swift:36,49-62,80-90` `@State cover` 优先短路显示，`playback` 只含 `hashes` 与 `active`，不监听 `CoverImages.didInvalidate`，重跑 task 时旧 `cover.hash` 仍在列表也不清空；换某书封面要等 6s 轮换或关闭轮换/单书系列/减弱动态效果下永远旧图直到视图销毁。
  - 修：`.onReceive(CoverImages.didInvalidate)` 匹配当前 hash 清空 `cover`；revision 纳入 task id 重载。
  - 位置：`InterLine/App/FolderCover.swift:36,49-62,80-90`。
  - 验收：手动：更换系列内书籍封面后立即刷新。

- [x] **CR-404 [中·M] `@Query` 全量含大 Data 列、body 多轮 O(N) 过滤与 O(F×N) 查找**（来源：§3.6 App 24）
  - 问题：`LibraryView.swift:15-16,114-141,333-343,524-527`、`FolderBooksView.swift:18,51-57`、`LibrarySearchView.swift:17-54,91-123`、`Book.swift:29-32` `@Query` 无 predicate 拉全库所有分区 `Book`（带 `locatorJSON`/`bookmarkData` Data 列）；`body` 每次求值全表 filter 多遍、`Dictionary(grouping:)`、找 max 再排序；`seriesName` 每本书线性扫 `allFolders.first`；搜索页计算属性 `matchedFolders/matchedBooks` 重复求值，`folderRow` 每系列行再跑 `visibleBooks.filter`（每击键 O(F×N) 多轮 `localizedStandardCompare`）；阅读翻页/同步更新 `lastOpenedAt` 触发全表刷新。
  - 修：`@Query` 加 `#Predicate`（`contentKind`、固定 `folderID`）按分区/文件夹查询；body 开头一次算好局部 `let` 分组字典、`folderCounts`、`id→name` 字典；搜索页缓存规范化小写字符串。
  - 位置：`LibraryView.swift:15-16,114-141,333-343,524-527`、`FolderBooksView.swift:18,51-57`、`LibrarySearchView.swift:17-54,91-123`、`Book.swift:29-32`。
  - 验收：大量书籍下列表滚动/搜索击键响应改善（Instruments 验证）。

- [x] **CR-405 [中·S] 搜索承诺搜「系列」但 `book.series` 不参与匹配**（来源：§3.6 App 25）
  - 问题：`LibrarySearchView.swift:5,63` prompt「搜索书名、作者或系列」vs `ShelfHeader.swift:113-115` 只匹配 `title` 与 `author`；未归入 `BookFolder` 的散书即使 `series` 有值也搜不到，文件夹内书 `series` 与文件夹名不同也搜不到。
  - 修：`matchesShelfSearch` 加入 `series` 字段匹配并补测试。
  - 位置：`LibrarySearchView.swift:5,63`、`ShelfHeader.swift:113-115`。
  - 验收：单测 `book.series` 可搜索。

- [x] **CR-406 [中·M] 单书刮削应用托管 Task/编辑器草稿保护；系列刮削默认不覆盖已有作者/出版社**（来源：§3.6 App 26；与 CR-108 协同）
  - 问题：`BangumiScraperSheet.swift:71,572-574,638-665`、`BookMetadataEditor.swift:91-96`、`BookDetailScreen.swift:179-181,532-535`、`BangumiFolderAndBatchSheets.swift:394,450-471`：应用 task 迟到覆盖编辑器中继续输入或详情页关闭后静默落库（取消检查见 CR-108）；编辑器回调应基于最新 draft 增量合并并校验未变；系列刮削 `applyAuthor`/`applyPublisher` 默认等于 `fetched.author != nil`，不看本地是否已有值，一键应用覆盖用户手改的作者/出版社（单书刮削已按本地为空才默认勾选，行为不一致）。
  - 修：系列刮削默认值改为对应本地字段为空；`applySelection` 回调改增量合并，详情页 sheet 已关闭丢弃迟到结果；`isApplying` 禁用取消/下拉关闭。
  - 位置：`BangumiScraperSheet.swift:71,572-574,638-665`、`BookMetadataEditor.swift:91-96`、`BookDetailScreen.swift:179-181,532-535`、`BangumiFolderAndBatchSheets.swift:394,450-471`。
  - 验收：单测/手动：系列应用默认不勾选覆盖已有字段；应用期间继续编辑+取消不丢新输入。

- [x] **CR-407 [中·M] 原生规范红线与详情页细节整改**（来源：§3.6 App 27；对照 `docs/native-ui-guidelines.md:26-30`）
  - 问题：`BookDetailScreen.swift:142,566-574`、`FolderBooksView.swift:118-120` 详情/系列页非全出血画布却隐藏导航栏背景与 `scrollEdgeEffectHidden`，滚动文字穿顶，绕过 Liquid Glass 过渡与降低透明度适配；`RootTabView.swift:47-63,200-205` 导入进度浮层手搓 `Color.black.opacity(0.32)` + 实色圆角卡片，底层 tabs 未 `.accessibilityHidden`、浮层未 `.isModal`，VoiceOver 穿透；`BookMetadataEditor.swift:64-67` 有改动时禁下拉关闭但左上角「取消」无二次确认一键丢弃；`BookDetailScreen` 只在 onAppear/刮削回调重算封面 `accent` 主色，编辑器换封面后 `ambientBackground` 仍旧色（漏 `didInvalidate`）；`AppDependencies.swift:44,53` 对 `reloadDefaults` 重复赋值（已核实无循环引用）。
  - 修：详情页去掉隐藏玻璃（氛围背景可放 `safeAreaBar`）；导入浮层改原生不可下滑 `.sheet` 或补 `.accessibilityHidden(shelf.progress != nil)` + `.isModal`；编辑器 `hasChanges` 时取消弹 `.confirmationDialog`；详情页监听 `CoverImages.didInvalidate` 刷新 accent；删除重复赋值。
  - 位置：`BookDetailScreen.swift:142,566-574`、`FolderBooksView.swift:118-120`、`RootTabView.swift:47-63,200-205`、`BookMetadataEditor.swift:64-67`、`AppDependencies.swift:44,53`。
  - 验收：手动 + VoiceOver 检查：浮层可聚焦隔离；取消编辑器有确认；换封面后背景主色同步；详情页滚动顶部有玻璃过渡。

### 4B Epub 控件与体验

- [x] **CR-408 [中·S] 脚注弹窗「查看原文」跳向注释本体并清返回位置；含图脚注被 CSP 拦截**（来源：§3.3 Epub 19）
  - 问题：`FootnotePopupView.swift:25,78,94-97`、`ReaderScreen.swift:282-286`、`ReaderViewModel.swift:28,33,720`、`ReaderViewModel+Navigation.swift:885` 按钮「查看原文」执行 `viewModel.go(to: footnote.link)`（`link` 是尾注目标 `notes.xhtml#note1`）把读者拉到书末尾注页且 `go(to:)` 先 `clearJumpBack()` 清掉工具栏「返回原位置」，`Footnote.referrer` 存了从未用；`loadHTMLString(wrappedHTML, baseURL: nil)` 使相对路径插图无基准 URL，CSP `img-src data:` 禁止非 data 图，含图脚注永远裂图；`:root { color-scheme: light dark; }` 跟系统而非阅读器 `controlsScheme` 可能黑字落深色底。
  - 修：「查看原文」直接关闭弹窗回原文或跳回打开时记录的 `currentLocator` 并保留 `jumpBack`；图片内联为 `data:` 或传受限 fileURL baseURL 并放行；配色跟随 `controlsScheme`。
  - 位置：`Controls/FootnotePopupView.swift:25,78,94-97`、`ReaderScreen.swift:282-286`、`ReaderViewModel.swift:28,33,720`、`ReaderViewModel+Navigation.swift:885`。
  - 验收：单测/手动：点「查看原文」回正文原位且返回按钮仍可用；含图脚注正常显示；深色弹窗配色正确。

- [x] **CR-409 [中·M] 自定义字体注册散落、删除不反注册 CoreText、其他书残留失效引用**（来源：§3.3 Epub 20）
  - 问题：`ImportedFont.swift:37-39,52-55`、`ReaderSettingsComponents.swift:296`、`ReaderSettingsView.swift:58-67`、`ReaderCustomizeSheet.swift:654,722`、`ReaderQuickSettings.swift:163-164`、`ReaderSettings.swift:370,813`：`CTFontManagerRegisterFontsForURL` 在 body/`updateUIView` 反复调用且忽略重复注册返回码；`delete()` 只删文件不 `CTFontManagerUnregisterFontsForURL`（字体驻留至重启），只把当前 store 的 `importedFont` 置 nil，其他书独立样式仍保留已删引用；渲染层 `preferences` 有 `url == nil` 兜底但 `currentFontLabel`/`ReaderFontChips`/`isActivePresetCustomized` 只看 `importedFont != nil`，继续显示已删字体名/星号；`ReaderQuickSettings.swift:164` 导入字体胶囊 action 空闭包 `{}` 且未 `registerPreview()`。
  - 修：进程内幂等注册表、启动与恢复后统一注册、删除前反注册并清洗全库引用，UI 判断统一用 `importedFont?.url != nil`，补全快捷设置导入 action 与预览注册。
  - 位置：`InterLineCore/ImportedFont.swift:37-39,52-55`、`Controls/ReaderSettingsComponents.swift:296`、`ReaderSettingsView.swift:58-67`、`ReaderCustomizeSheet.swift:654,722`、`ReaderQuickSettings.swift:163-164`、`ReaderSettings.swift:370,813`。
  - 验收：单测/手动：重复注册幂等；删除后其他书不再引用且重启前即失效；快捷设置导入可用。

- [x] **CR-410 [中·S] 目录同文件多锚点高亮固定回退第一节 & 参数死代码**（来源：§3.3 Epub 21）
  - 问题：`Engine/ReaderContentsIndex.swift:14`、`Controls/TableOfContentsView.swift:18-20,136-143` `currentEntry` 在 fragment 与 title 都不匹配时返回 `candidates.first`，读同一 XHTML 后半小节时目录始终高亮并滚回第一小节；`Controls/ReaderSettingsFlow.swift:127,132` `ReaderSettingsFlow(initialCategory:)` 仅判断 `!= nil` 设置 `openedDirectly`，具体 `.appearance`/`.typography` 被忽略（误导性参数）。
  - 修：回退用位置表/各候选起始 `totalProgression` 取「不超过当前位置的最晚一项」；实现 `initialCategory` 路由或删除参数。
  - 位置：`Engine/ReaderContentsIndex.swift:14`、`Controls/TableOfContentsView.swift:18-20,136-143`、`ReaderSettingsFlow.swift:127,132`。
  - 验收：单测同文件后半小节高亮正确；分类参数生效或已移除。

- [x] **CR-411 [中·M] 偏好键字面量散落直读 `.standard`、过期注释、死代码与目录 TOC 回写**（来源：§3.3 Epub 22；与 CR-502 协同）
  - 问题：`ReaderSettings.swift:736`（`"reader.settings.v2"`，另见 `LibraryBackup.swift:144,176`）、`ReaderViewModel.swift:170,273,422-424`、`ReaderViewModel+Navigation.swift:36`、过期注释 `Navigation.swift:61,105`、`Curl/ReaderViewModel+Curl.swift:1040` 等偏好键仍硬编码并直读 `UserDefaults.standard`（绕过注入 `defaults`）；`reloadFromDefaults`（`ReaderSettings.swift:753`、`ComicReaderSettings.swift:254`）固定读 `.standard`；翻页时长注释写「0.36s→0.085s / 0.30s→0.085s」与 `PageTurnPaceTracker.swift:80-88`（curl 0.24–0.42s、slide 0.22–0.36s）及 `docs/epub-reader.md:95` 不符；`TurnQueueCoordinator.clearPending`（`:68-70`）零调用、`maxPendingTurns` 未接入队列；目录视图自拉 TOC 不写回 `viewModel.tocEntries` 致 `adjacentScrollChapterInfo` 缺标题。
  - 修：偏好键统一常量化并走注入 `defaults`；清理死代码/未接参数；同步注释与文档；目录视图 TOC 回写 `viewModel.tocEntries`。
  - 位置：`ReaderSettings.swift:736,753`、`LibraryBackup.swift:144,176`、`ReaderViewModel.swift:170,273,422-424`、`ReaderViewModel+Navigation.swift:36,61,105`、`ComicReaderSettings.swift:254`、`ReaderViewModel+Curl.swift:1040`、`TurnQueueCoordinator.swift:68-70`、`PageTurnPaceTracker.swift:80-88`。
  - 验收：单测注入自定义 defaults 生效；注释与实现一致；目录切换章标题正常。

### 4C 设置 / 存储 / 统计

- [x] **CR-412 [中·M] 设置全文搜索单向子串匹配漏原名关键词、三级页不能直达**（来源：§3.6 App 28）
  - 问题：`SettingsComponents.swift:201-204,217,261-270`、`GlobalReadingSettings.swift:95,122,471,481`、`ReadingHUDSettings.swift:84,91` 匹配要求整个查询词是某条 keyword 子串但 keyword 比控件原名短：搜「背景颜色」只返回电子书或不全（漫画只有「漫画背景」）；搜「电量显示」「进度显示」（HUD 原名）关键词只有「电量」「进度」返回不到 `.hud`；电子书 `ebook.page` 关键词缺「卷页」「滑动」「快速淡入淡出」「颜色模式」，搜「卷页」反命中 `comic.zoom` 跳漫画设置；`comic.image` `path` 写「画面与缩放」实际 Section 标题「画面」；`comic.zoom` `path` 写「翻页与缩放」实际「适配与缩放」「翻页」；「漫画点击区域」「行距与段落」「管理导入字体」命中后只跳二级页（`.gestures`/`.ebook`），三级页需二次点击；路由枚举 `SettingsDestination` 无缺失分支（`SettingsView.swift:105-130`）。
  - 修：keyword 补齐所有控件完整原标题或改双向规范化匹配；`SettingsSearchItem` 增加可选子目标/锚点支持直达三级页并校正 `path` 文案；现有测试只测 6 精选词，补全部控件原标题召回断言。
  - 位置：`SettingsComponents.swift:201-204,217,261-270`、`GlobalReadingSettings.swift:95,122,471,481`、`ReadingHUDSettings.swift:84,91`。
  - 验收：单测遍历所有控件原标题可搜到且跳转目标正确（三级直达）。

- [x] **CR-413 [中·S] 存储分析不刷新、字节统计含目录自身**（来源：§3.6 App 29）
  - 问题：`StorageSettings.swift:18,116,203-205` `StorageBreakdown.measure()` 放 `Task.detached` 正确，但触发时机只有首次 `.task` 与本页 `perform` 收尾；Tab 保活期间书架删书/导入/WebDAV 恢复后不重测，存储条长期旧值；`SettingsComponents.swift:133-139` `bytes(in:)` 统计所有枚举 URL 的 `fileSizeKey`（含目录项 inode 大小，未用 `totalFileAllocatedSizeKey`）。
  - 修：加 `.onAppear` 节流刷新 + 书库变更/缓存清理通知驱动刷新；统计过滤目录并考虑 allocated size。
  - 位置：`StorageSettings.swift:18,116,203-205`、`SettingsComponents.swift:133-139`。
  - 验收：手动：删书/导入后切回存储页数字更新。

- [x] **CR-414 [中·M] `ReadingSession.save` 按绝对时间戳精确匹配 `day`，跨时区同书同日拆多条**（来源：§3.6 App 31）
  - 问题：`ReadingSession.swift:37,58-69`、`ReadingRecord.swift:12`、`LibraryBackup.swift:459-460`、`StatsView.swift:344,542-546` `day` 存「当地 00:00」对应绝对 `Date`（北京 00:00 是 16:00Z，纽约 00:00 是 05:00Z），备份恢复保留原 `row.day`；跨时区恢复或旅行继续读同书，`$0.day == day` 精确相等匹配不到同自然日旧记录新建第二条；`fetch.first` 只累加其中一条；`StatsView` 用 `calendar.startOfDay(for:)` 分组把两条放同一天，日明细出现同书两行且标题「\\(records.count) 本」虚增本数。
  - 修：查询改区间 `day >= startOfDay && day < endOfDay`（或持久化本地 `yyyy-MM-dd` 串作分桶键）；日明细按 `bookID` 聚合后统计本数；备份合并时按目标时区归一化（与 CR-102 协同）。
  - 位置：`Packages/Sources/InterLineCore/ReadingSession.swift:37,58-69`、`ReadingRecord.swift:12`、`LibraryBackup.swift:459-460`、`StatsView.swift:344,542-546`。
  - 验收：单测跨时区继续阅读合并到同一天、日明细本数正确。

- [x] **CR-415 [中·M] 统计页全量拉取历史记录且每次 body 跑十余趟全量遍历**（来源：§3.6 App 32）
  - 问题：`StatsView.swift:8,57-65,79,181-198,205-222,240-247` `@Query` 无 predicate/limit 全量拉 `ReadingRecord`；每次 body 构造 `ReadingSummary`/`ReadingChartData`/`todayDuration` 各全扫一遍；`activeDays` 每次访问分配 `Set<Date>` 被 `streak`/`streakHint` 间接调用 5–6 次；`weekTotals` 算 3 次；数年数万条后翻月/选图/动画每帧主线程十余遍全量扫描掉帧。
  - 修：按月 predicate 拉月历与日明细，全量指标后台算好缓存成单一纯值聚合结果一次发布。
  - 位置：`StatsView.swift:8,57-65,79,181-198,205-222,240-247`。
  - 验收：大数据量下统计页滚动/切月流畅（Instruments 验证）。

- [x] **CR-416 [低·S] 备份快照主线程全表抓取/物理复制、清单版本未绑 Schema、tmp 兜底清理**（来源：§3.6 App 30；核实项见报告）
  - 问题：`LibraryBackup.swift:275,291-331`、`StorageSettings.swift:100,139`、`InterLineSchema.swift:9`：`@MainActor init` 主线程 fetch 全表 map；`export()` 用 `copyItem` 把全部原书复制到 tmp（瞬时磁盘翻倍，同卷可用 `linkItem` 硬链接优先失败回退 copy），被强杀/未呈现时 tmp 目录需启动兜底清理；清单 `version = 1` 硬编码与 `InterLineSchemaV1.versionIdentifier` 无关联约束。
  - 修：快照抓取/复制移后台；同卷硬链接优先；启动清理陈旧导出目录；version 与 Schema 绑定。
  - 位置：`LibraryBackup.swift:275,291-331`、`StorageSettings.swift:100,139`、`InterLineSchema.swift:9`。
  - 验收：导出大库主线程不卡、磁盘占用下降（硬链接生效）、异常中断后下次启动清理残留。

### 4D Core / Curl / Cloud 低危项

- [x] **CR-417 [低·S] Core 数据低危项**（来源：§3.1 Core 11）
  - 问题：`LibraryBackup.Entry` 未含 `Book.wordCount`，恢复后字数 0；`BookMetadataChanges.save` 仅非 nil 写 `bangumiSubjectID` 但 `matches` 认为 `nil` 是差异，无法解除错误刮削关联（`BookMetadata.swift:68,154-156`）；`BookFolder.id` 无 `@Attribute(.unique)`，`LibraryBackup.swift:422` 与 `BangumiBatchScraper.swift:474` 用 `Dictionary(uniqueKeysWithValues:)`，重复 ID 脏数据 fatal（改 `uniquingKeysWith`）；`InterLineSchemaV1`（`InterLineSchema.swift:8-13`）直接引用 live `Book`/`ReadingRecord`/`BookFolder` 未固化副本，与 `docs/shelf-and-library.md:12` 宣称「V1 冻结」不符；强类型视图 `resolvedContentKind`/`resolvedFileFormat` 生产未用（业务比字符串，未知值静默回退 `.book`/`.epub`）。
  - 修：备份增加可选 `wordCount` 兼容解码；`save` 支持显式置 nil 解除关联；unique 键合并去重；视产品需求冻结 Schema V1 副本或更新文档；统一使用强类型视图或清理。
  - 位置：`LibraryBackup.swift:8-19,422,441-450`、`BookMetadata.swift:68,154-156`、`BangumiBatchScraper.swift:474`、`InterLineSchema.swift:8-13`、`InterLineCore/Book.swift`。
  - 验收：单测：恢复后 `wordCount` 保留；解除刮削关联可保存；重复 ID 不崩；未知 format/kind 行为符合文档。

- [x] **CR-418 [低·M] Core 控件与环境细节：ScrubPopover、方向锁、TapZone 滑块、诊断日志位置与隐私**（来源：§3.1 Core 12）
  - 问题：`ScrubPopover`（`ReaderControls.swift:494-534`）旧气泡收起动画未完成时同 runloop `dismiss` 后立刻 `present` 易被 UIKit 拒绝，`coordinator.presented` 已提前写无效实例后续只更新 `rootView` 不重 present，整段拖动无气泡；`ReadingOrientationLock`（`ReadingEnvironment.swift:76-86`）`connectedScenes.first` 多窗口无序，`keyWindow` nil 不刷新 VC 方向缓存，`onDisappear` 无条件清 `.allButUpsideDown` 清掉另一窗口锁；`TapZoneRatioSlider`（`ReaderTapZones.swift:417-449`）首帧方向判定后不再重判，斜起手 4pt 偏纵向整次不能横向拖，任意位置起拖直接用 `location.x` 分割线瞬移至手指（建议 8–10pt 容差 + 抓握偏移相对位移）；`DiagnosticsLog.swift:164-172,201-209` 日志放开启文件共享的 `Documents/` 随备份，`ReaderViewModel.swift:680` 回退记 `webView.url.path` 带沙盒完整路径；导出文件按秒命名从不清理旧导出。
  - 修：ScrubPopover 复用同一 `UIHostingController` 或 dismiss completion 后再 present；方向锁基于 `window?.windowScene` 与持有者 token 恢复；滑块加容差窗与抓握偏移；日志改 `Library/Caches/Diagnostics` 且 `isExcludedFromBackup = true`，清理旧导出文件。
  - 位置：`ReaderControls.swift:494-534`、`ReadingEnvironment.swift:76-86`、`ReaderTapZones.swift:417-449`、`DiagnosticsLog.swift:164-172,201-209`、`ReaderViewModel.swift:680`。
  - 验收：手动：连续拖动始终有气泡；多窗口方向锁互不影响；滑块斜起手可横向拖且不瞬移；日志不进备份。

- [x] **CR-419 [低·S] CurlEngine 收尾时序与 Shader/管线缓存**（来源：§3.2 Curl 8）
  - 问题：`MetalCurlPager.swift:714-715,1124-1130` `onAnimationSettled` 在提交和 `rotate` 之前触发，宿主依赖它判断「已静止」会在半卷态收到回调；Shader/管线/静态网格每次 `make()` 重新编译创建（`CurlMetalRenderer.swift:220-337`），开关卷页时主线程同步 `makeLibrary(source:)` 有百毫秒级卡顿风险；`CurlLog.log`（`CurlDiagnostics.swift:6-9`）参数非 `@autoclosure`，关闭落盘也先拼字符串、加锁写环形缓冲并读 `UserDefaults`（高频路径固定开销）。死代码部分见 CR-501。
  - 修：`onAnimationSettled` 移到提交与轮转完成后再发；Shader/管线按 `MTLDevice` 缓存共享；`CurlLog` 改 `@autoclosure`。
  - 位置：`MetalCurlPager.swift:714-715,1124-1130`、`CurlMetalRenderer.swift:220-337`、`CurlDiagnostics.swift:6-9`。
  - 验收：单测回调顺序；切换卷页无明显卡顿；关闭日志无字符串拼接开销。

- [x] **CR-420 [低·S] Cloud 内置凭证测试断言冲突、死适配层与冗余字段**（来源：§3.5 Cloud 8）
  - 问题：`CloudBuiltInApps.swift:10-16` 当前四项全空无 secret 泄露，但头注释鼓励填凭证重编，而 `Tests/CloudDriveTests.swift:872` 硬编码断言 `CloudBuiltInApps.all.isEmpty`，维护者按注释填凭证后测试必败（测试已支持 `builtIn:` 注入，建议删对全局静态 `.all` 的断言）；`RemoteSources/Core/RemoteBookSource+Providers.swift:38,62,82,138` `CloudRemoteBookSource`/`makeRemoteSource` 生产零调用（仅 `Tests/WebDAVTests.swift` 引用），生产走 `CloudClientFactory` + `CloudFileDownloader`，该适配层不共享缓存且 `listItems` 把传入 `path` 当阿里 `folder.id`（`file_id`）发送（`AliyunPanClient.swift:553`）未来传 `"/sub"` 报 `NotFound.FileId`；`BaiduDeviceCode.qrcodeURL`（`BaiduPanClient.swift:82`）解析后 UI 未使用。
  - 修：删除对全局 `.all` 的断言或改注入断言；适配层移除或修正阿里 id/path 后接入统一管线；删除未用字段（死代码汇总见 CR-501）。
  - 位置：`CloudBuiltInApps.swift:10-16`、`Tests/CloudDriveTests.swift:872`、`RemoteBookSource+Providers.swift:38,62,82,138`、`AliyunPanClient.swift:553`、`BaiduPanClient.swift:82`。
  - 验收：测试不再与注释矛盾；无生产死代码或已正确接线；编译无未用字段告警。

---

## 第五批：清理与测试补强（P3）

### 5A 顺手清理

- [x] **CR-501 [低·S] 删除死代码清单**（来源：原报告 §6「顺手清理」、§3.2 Curl 8）
  - 内容：`suppressCommit`（`MetalCurlPager.swift:154,718-726,794-795`——`reset` 先清 `activeProgrammaticID` 使 `finishProgrammaticTurn` 的 guard 先失败，`if suppressCommit` 不可达）；`CurlGeometry.coneTaper`（`CurlGeometry.swift:227-231` 零调用）；`MetalCurlPager` 11 个仅转发旧测试的静态兼容方法（`:484-521`，测试改直调 `CurlGeometry`）；`TurnQueueCoordinator.clearPending`（`:68-70`，或接入）；`ComicReaderViewModel.deleteBookmark(_:)`（全工程无调用方，书签页无侧滑删除入口——补 UI 或删除）；未接线的 `CloudRemoteBookSource` 适配层（或按 CR-420 修正后接入）；`AppDependencies.swift:53` 冗余 `reloadDefaults` 赋值。
  - 验收：全工程 grep 无引用后删除；交叉编译与 CI 单测通过。

- [x] **CR-502 [低·M] 硬编码偏好键统一走 `AppConfigKeys` 并消除 Store `reloadFromDefaults` 对 `.standard` 硬编码**（来源：原报告 §6「顺手清理」、§3.3 Epub 22；与 CR-411 协同）
  - 内容：`"reader.settings.v2"`、`"reading.edge"`、`"app.haptics"`、`"hud.show*"` 等键收进 `AppConfigKeys`；`ReaderSettings.reloadFromDefaults`、`ComicReaderSettings.reloadFromDefaults` 及 `LibraryBackup`、`ReaderViewModel(+Navigation/+Curl)` 等改用注入的 `defaults`；同步更新 `Tests/UIToolkitTests.swift` 偏好白名单。
  - 验收：grep 无上述字面量散落；注入非标准 suite 的单测通过。

- [x] **CR-503 [低·S] 文档与注释卫生**（来源：原报告 §3.2 旧稿复核、§6「顺手清理」）
  - 内容：给未跟踪的 `docs/curl-engine-review.md` 加显著「历史归档，路径与部分结论已过时」说明或移出发布文档目录（它引用已删除的 `PageCurlPager.swift` 与旧路径 `EpubFeature/Reader/MetalCurlPager.swift`）；更新过期注释（`ReaderViewModel+Navigation.swift:61,105` 翻页时长、全局设置页、`FolderCover`）；确认 `docs/code-review-2027-01.md` 与本清单是否随库提交（含内部路径与未修复安全细节）；同步 `docs/` 中与本轮修复后的行为差异。
  - 验收：文档不再误导；提交策略明确。

### 5B 测试补强（对应原报告 §5 盲区）

- [x] **CR-504 [中·M] 补齐零覆盖单元：PendingDeletion、CloudFileDownloader、EPUBWordCounter、ComicCurlCoordinator 与 Bangumi mock 注入**（来源：§5.1）
  - 内容：
    - `PendingDeletion`：撤销恢复隐藏集合、连续两次删除交错 flush、`.busy` 重试耗尽、`scenePhase` 触发时机。
    - `CloudFileDownloader`：HTTP 200 JSON 错误体、大小/哈希不符、直链过期重取、取消/断网临时文件清理、Range 200/206、磁盘满错误映射（对应 CR-207；目前只测了 `DownloadSpeedTracker`）。
    - `EPUBWordCounter`：OPF `./`/`%20`、GBK/Big5、数字实体、`<script>`/注释、CJK 扩展 B、超大 entry、重复 spine（对应 CR-311）。
    - `ComicCurlCoordinator`：看门狗中断后排空 `queuedTurn` 等（对应 CR-336）。
    - `BangumiClient` 网络层与 `BangumiBatchScrapeController`：构造函数注入协议化 client 替代硬编码 `.shared`，测 429 退避、缓存不污染、取消后不落库（对应 CR-347/CR-348）。
  - 位置：`Tests/` 对应模块测试文件（`Tests/WebDAVTests.swift`、`Tests/CloudDriveTests.swift`、新增文件）。
  - 验收：上述用例入 CI 并稳定通过。

- [x] **CR-505 [中·M] `ReaderControlsTests` 名实相符 + VolumeKeyControl 抽纯逻辑层测试**（来源：§5.1）
  - 内容：`Tests/ReaderControlsTests.swift` 当前大部分测 `ReaderSettings` 模型，几乎没测 `ReadingScrubber`（拖动方向拒绝、取消清理）、`ScrubPopover`（present/dismiss 状态机）、`VolumeKeyControl`（全工程零测试）、`ReadingHUD`/`BatteryMonitor`；把 `VolumeKeyControl` 自写过滤/恢复顺序抽纯逻辑层补测（对应 CR-221）。
  - 验收：新增用例覆盖上述控件核心分支。

- [x] **CR-506 [中·L] 高价值回归场景测试（7 类）**（来源：§5.2）
  - 内容：
    1. **翻页并发与 continuation 配对**：预置挂起 `turnContinuation` + 在飞 `pager` 动画时调用 `applyPreferences`/`invalidateCurlSnapshotsForVisualChange`，断言超时内以 false 恢复、`activeTask` 归零；`cancelPendingTurns` 后立即二次翻页交错（对应 CR-105/106）。
    2. **备份恢复边界**：同 hash 书 0/部分记录合并幂等；快照 nil 键清旧值（如 `comicTapZones`）；提交前字体失败回滚一致性；WebDAV 恢复含非空 entries/原书/封面/字体的端到端（现有 `testWebDAVRestoreLibraryInvokesReloadDefaults` 用空 entries）；远端半截书 `.part` 重传与单本损坏不否决全库（对应 CR-101~104、CR-214）。
    3. **OAuth 并发令牌轮换**：扩展 `MockCloudTransport` 支持并发/交错响应，测多实例 401 不重复刷新、不误删新 token，`performRefresh` 在途 `selectDrive`/`accountName` 不被回滚（对应 CR-205/206）。
    4. **WebDAV 网络与 XML**：真实 `URLSessionWebDAVTransport` 行为（HTTPS→HTTP 剥离 Authorization、跨端口、自签名对重定向 host、Digest 多轮、超大 `Retry-After` 不崩）；XML 含字面 `%`/`%2F`/`#`/`?`，重复 `<response>` 去重，仅 404 propstat 剔除，非 `DAV:` 命名空间干扰（对应 CR-215~217）。
    5. **日志与进度持久化**：开启 `isFileLoggingEnabled` 测 2MB 轮转与并发读（现有 `Tests/SettingsAndStatsTests.swift:383-417` 只测内存缓冲）；跨时区 `$0.day == day` 拆记录与重复恢复日明细本数（对应 CR-349、CR-414）。
    6. **漫画与阅读器控制器交互**：`ComicPagerHostController`（测试里只实例化断言纯函数配置）补转场 `finished == false` 锚点对账、Metal 拖拽中外部 `update`、双页含封面 `targetPixelSize` 与快照缓存键一致、开启双击放大后边缘单击延迟；MOBI 非单调偏移、ZIP 累计预算/坏魔数主体/本地头与中央目录不一致（对应 CR-224、CR-304、CR-328~337、CR-301/302）。
    7. **设置取消状态机**：初始独立→切非独立改全局→取消；面板改完下滑 vs 点 × 一致性；非独立子 Store 在 `shared` 外部 `reloadFromDefaults` 后立即跟随且不反向写回（对应 CR-201~204）。
  - 验收：按类落地，Xcode/CI 全量测试通过。
  - 进展（2027-01-02）：
    - 第 1 类：`CurlEngineTests.testCurlSyncInvalidateResumesPendingTurnContinuationAndTimeoutWaiters` 等已覆盖 continuation 配对与超时恢复（`e37b129` 等）。
    - 第 2 类：`LibraryAndShelfTests` 已有同 hash 书合并/0 记录/幂等/字体失败回滚/WebDAV 恢复端到端用例；快照 nil 键清旧值已有 `SettingsAndStatsTests.testPreferencesSnapshotMergeAndApplySemantics` 覆盖；新增 `WebDAVTests.testWebDAVRestoreRetriesPartialBookDownloadWithoutLeavingCorruptFile`（`634de17`，半截下载断网后清理暂存并重传为完整书）。
    - 第 3 类：`CloudDriveTests.testAliyunListRefreshesRotatedTokenOnAccessTokenExpired`、`testSelectDrivePersistsSelectionAndReReadsSession`、`testTokenRefreshHubCoalescesConcurrentRefreshesAndRetriesAfterFailure` 与 `testTwoAliyunClientsCoalesceConcurrent401RefreshesWithoutDroppingNewSession`（`a05ef5b`，两实例交错 401 只刷新一次且保留轮换后的会话）已覆盖核心；新增 `testSelectDriveMergesSelectionIntoNewerKeychainSessionWithoutRollingBackTokens`（`a525586`，刷新把新令牌写入钥匙串后、内存镜像回调尚未执行时切换存储盘，只合并 driveId/driveKey，不回滚新 accessToken/refreshToken/expiresAt）。
    - 第 4 类：新增 `WebDAVTests.testXMLParserPreservesPercentLiteralHrefsDedupesResponsesAndIgnoresForeignNamespaces`（`4734fa3`）；同文件已有 `URLSessionWebDAVTransport.redirectedRequest` 同源保留/跨 Host 与降级 HTTPS→HTTP 及跨端口剥离 Authorization 的断言（约 347-392 行）与 `WebDAVClient.retryAfterDelay` 秒数/HTTP 日期/超大值/负数/Infinity/非法值的断言（约 394-412 行）；真实 `URLSession` 委托下的 Digest 多轮认证待模拟器/真机复核。
    - 第 5 类：新增 `SettingsAndStatsTests.testDiagnosticsLogFileRotationAndConcurrentRead`（`8ba5137`）；跨时区 `day` 拆分已有 `testSessionSplitsAtMidnightAndRetryDoesNotDoubleCount`。
    - 第 6 类：新增 `ComicReaderTests.testMOBINonMonotonicRecordOffsetRejectedWithoutCacheArtifacts`（`bce36a1`）、`testLocalHeaderEncryptionNameMismatchAndBadSignatureAreReported`（本地头加密位/文件名不一致/魔数损坏）、`testDeclaredEntrySizeOverSinglePageLimitIsRejected`（声明单页大小超 32MB 上限拒绝）、`testCumulativeExtractionBudgetAndPageLimitAbortWithoutLeavingCache`（`45aea5d`，注入小预算验证累计写出超限清理缓存与页数上限拒绝）、`CurlEngineTests.testSingleTapIsNotDelayedByDoubleTapWhenNotZoomed`、`testPagerDidFinishAnimatingReconcilesVisibleControllerAnchor`（`621ad2a`）、`testComicCurlSnapshotComposerTargetPixelSizeMatchesDoubleSpreadSizingAndCoverAlone`（`659c1e9`，双页对开含封面按半宽目标尺寸、封面单页按适宽×缩放的请求与 `ComicPagedSizing.targetPixelSize` 一致）；ZIP 累计预算与双页快照目标尺寸已覆盖。
    - 第 7 类：新增 `ReaderControlsTests.testReaderSettingsDraftCancelRevertsIndependentSwitchAndGlobalPreferenceChanges`（`d6e6c22`），加上原有 `testReaderSettingsStoreFollowsSharedChangesAndDrafts`/`testAppConfigStoreDraftsDoNotWriteUntilCommit`；下滑与点 × 的 UI 一致性待真机/模拟器验证。
    - 备注：以上新增用例均已通过本地 `swiftc -parse`；2027-01-02 全量 CI（run `53200893214`，提交 `c00ba44`）303 个单测 0 失败，覆盖本批新增用例。真实 `URLSession` 委托下的 Digest 多轮认证与面板下滑/× UI 一致性仍需模拟器/真机复核（见 V-4）。

- [x] **CR-507 [低·S] 偏好键覆盖测试改为遍历 `AppConfigKeys` 全集减显式不备份集合**（来源：§5.2 #7；与 §4 联动总表）
  - 内容：`Tests/UIToolkitTests.swift:283-408` 目前手列键名白名单，建议遍历 `AppConfigKeys` 注册全集减去显式声明的不备份集合（设计排除项：`reading.brightness`、`library.detailOnOpen` 等设备本地状态需注释/文档说明，见 `AppConfigStore.swift:123` 注释只标了 `shelf.sort/filter` 不备份、UI 无提示）。
  - 验收：新增键若遗漏快照/索引/热更新会被测试暴露；设计排除项在文档/注释中显式列表。

---

## 回归与验证（每批次合并前执行）

- [x] **V-1 交叉编译**（2027-01-01 通过）：WSL `Ubuntu-24.04` 中 `/home/fzy/interline-xtool` 执行 `xtool dev build` 成功；**无需手工设置 `DEVELOPER_DIR`**（xtool 自带工具链，显式指向 bundle 反而报 `platform 'com.apple.platform.macosx' already registered`）；构建脚本与缓存不要放 `/tmp`（WSL tmpfs 空闲退出会清空）。
- [x] **V-2 语法检查**（2027-01-02 复跑通过）：`swiftc -parse -swift-version 5` 覆盖 146 个 Swift 文件，0 错（含 P2 新增 `ReadingPositionIndex.swift` 与测试更新）。
- [x] **V-3 单元测试**（2027-01-01 通过）：GitHub Actions `Build` 全量执行 232 个单测 0 失败（run `53150459794`，提交 `39f8b71`）；WSL 无 iOS UIKit/Metal 运行时，本地未执行 XCTest。
- [ ] **V-4 手工冒烟（按批次）**（本环境无 iOS 模拟器/真机运行时，待人工在设备上执行）：
  - 批次一：篡改 WebDAV 清单恢复被拒；已有书恢复记录保留；主题/字号修改中翻页不卡死；导入收尾窗口追加文件不丢。
  - 批次二：备份恢复/WebDAV 同步后阅读页设置热更新；网盘并发刷新不登出；跨设备进度/书签正确合并；通知中心下拉不误翻页。
  - 批次三：导入恶意/极端 MOBI/EPUB/PDF 不失控；纯白页正常卷页；后台返回无重建闪烁；漫画拖拽中外部跳页不错位；条漫触底重进位置正确。
  - 批次四：外部文件导入正常；刮削取消不落库；脚注/设置搜索/统计正常。
- [x] **V-5 CI 核实**（2027-01-02 更新）：`v1.7.1` 标签 Release 流水线基线成功（run `53125171774`）；`main` 推送 `Build`（含单测）绿：P0 提交 `39f8b71` run `53150459794`；P1 提交 `799dd05` run `53169623712` attempt 5 成功（2027-01-02 02:13）；P2/P3 及其后修复提交随 `c00ba44` 在 run `53200893214` 全量通过（303 个单测 0 失败，2027-01-02 05:26 +08；期间托管 runner 排队/取消的中间运行不计）。

---

## 附录 A：原报告 §6 路线图 → 本清单映射

| 原路线图条目 | 对应任务 |
| --- | --- |
| 第一批 1：WebDAV 恢复下载前预校验 | CR-101 |
| 第一批 2：备份恢复三项修复 | CR-102、CR-103、CR-104 |
| 第一批 3：翻页 continuation 与槽位契约 | CR-105、CR-106 |
| 第一批 4：导入队列与延迟删除窗口 + RootTabView | CR-107、CR-108、CR-109 |
| 第二批 5：Epub/Comic 设置 Store 与面板语义 | CR-201、CR-202、CR-203 |
| 第二批 6：Cloud TokenManager 收口等 | CR-205、CR-206、CR-207 |
| 第二批 7：WebDAV 同步健壮性 | CR-212、CR-213、CR-214 |
| 第二批 8：音量键、高刷、边缘热区 | CR-221、CR-222、CR-223、CR-224 |
| 第三批 9：文件解析与导出安全（S4、Epub #9–15、Comic #1–5） | CR-301 ~ CR-311（另 CR-303 来自 Core #10、CR-305 覆盖 Comic #4/5） |
| 第三批 10：阅读器与漫画宿主状态机 | CR-312 ~ CR-345 |
| 第三批 11：Bangumi 匹配与限流收口 | CR-346、CR-347、CR-348 |
| 第三批 12：壳层体验与规范收口 | CR-401 ~ CR-415 |
| 顺手清理 | CR-501、CR-502、CR-503 |
| 报告未编入路线图的高/中项（Core #2 DiagnosticsLog、Core #3–5、Epub 控件 #19–21、Curl #1–7、Cloud #8、WebDAV #16–17） | 已分别归入 CR-349~CR-352、CR-408~CR-411、CR-321~CR-327、CR-420、CR-219~CR-220 |
| 测试盲区（§5） | CR-504 ~ CR-507 |

## 附录 B：已核实无问题 / 不要误报或误改的点（回归保护）

以下条目原报告已核实当前实现正确，修复相关任务时不应引入回归，也无需重复排查：

- 条漫 cell 图片防串页到位：`ComicVerticalViewController.swift:753-762,801-803` `prepareForReuse` 取消任务并清 `currentKey`，回调同时校验 `!Task.isCancelled && self.currentKey == key`。
- 漫画书签不会悬空：存于 `book.bookmarkData` 随 `Book` 实体生命周期销毁（`ComicReaderViewModel.swift:84-88`）。
- PDFKit 未跨线程并发访问：`PDFComicPageSource` 在 `init` 缓存 `pageCount`/`pageSizes`，渲染集中在 `maxConcurrentOperationCount = 1` 队列。
- ZIP bit 3 与路径穿越：`extractEntry` 尺寸取自中央目录，本地头 bit 3 为 0 不影响数据定位；输出文件名固定 `%06d.<白名单扩展名>`，`../` 不参与落盘路径；裁白边像素扫描有界。
- WebDAV 密码只存 Keychain（service `com.interline.webdav`），`UserDefaults` 只存元数据与同步开关，不进 `LibraryBackup`（有单测 `WebDAVTests.swift:301-305`）。
- WebDAV 恢复暂存目录布局（原书/封面在根、`fonts/` 子目录）与 `LibraryBackup.export`/`read` 一致，无层级错位；`LibraryBackup.read` 在真正写库前做 SHA-256 与 hash/format/字体名校验（下载阶段的越界问题见 CR-101）。
- `CloudBuiltInApps` 当前四项全空，无 secret 泄露。
- 旧 `curl-engine-review.md` 中已修复项不重复修：非 sRGB 偏暗（已统一 `.bgra8Unorm`）、程序化翻页方向读错、`PageCurlPager` 已移除、松手折痕跳变（弹簧积分）、多重缠绕/透字镜像、看门狗固定 1500ms、`rotate` RTL 重复分支。
- 项目 ATS 只开 `NSAllowsLocalNetworking` 正确（未滥用 `NSAllowsArbitraryLoads`），仅需改进提示文案（CR-219）。

## 附录 C：静态审查验证边界与风险提示

- 原报告验证方式为「按模块并行静态审查 + 主审交叉复核 + WSL 交叉编译验证」，**未在真机/模拟器运行单元测试**（Linux 无 iOS UIKit/Metal 运行时）。代码路径确定的硬伤（如 CR-101、CR-102、CR-215、CR-304 等）可信度高；涉及时序/UIKit 回调/系统通知的条目（如 CR-105、CR-312、CR-334、CR-336、CR-223）以修复时补写的回归测试为准。
- D1-A 已定：`PreferencesSnapshot` 整库恢复走替换语义（nil → `removeObject` 回默认），WebDAV 走逐字段非 nil 合并；切勿把整库恢复的清理语义直接用于 WebDAV 增量同步。
- CR-203/CR-308/CR-309/CR-402/CR-328/CR-340 等为中型及以上重构，建议独立分支/PR，不与第一批补丁版本混发。
- 本清单生成时（2027-01-01）未改动任何仓库源码；`docs/code-review-2027-01.md`、`docs/curl-engine-review.md` 与本清单均为工作区文件，提交策略见 CR-503。
