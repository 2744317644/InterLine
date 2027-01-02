# 书架、详情与数据层（`InterLine/App/` & `Packages/Sources/InterLineCore/`）

> **返回总文档**：[DEVELOPMENT.md](../DEVELOPMENT.md)

本文档说明应用入口、根导航、书架/系列/搜索/书籍详情界面、Bangumi 元数据刮削，以及 SwiftData 模型与本地文件系统原子化管理机制。

---

## 1. 数据模型与持久化约定（`Packages/Sources/InterLineCore/`）

### 1.1 SwiftData 核心模型
- **`InterLineSchema.swift`**：冻结 `InterLineSchemaV1`（`1.0.0`，匹配 `v1.6.0`–`v1.7.1` 已发布模型的嵌套 `@Model` 副本，严禁再原地改动），新增 `InterLineSchemaV2`（`2.0.0`，指向当前 live 模型 `Book`/`ReadingRecord`/`BookFolder`，新增 7 个可选列）与 `InterLineMigrationPlan` 的 `.lightweight` V1→V2 迁移阶段；由 `InterLineModelContainer.make(inMemory:/url:)` 统一创建容器。后续若再做结构变更，须新增 V3 并在 `stages` 中追加迁移步骤。
- **`Book.swift`**：纯 Foundation + SwiftData 书籍主模型（零 Readium 依赖，Readium `Locator` 桥接独立收敛于 `EpubFeature` 模块的 `Packages/Sources/EpubFeature/Reader/Engine/Book+Readium.swift`），记录 `id`、`fileHash`（SHA-256）、`contentKind`（强类型包装 `resolvedContentKind`）、`fileFormat`（强类型包装 `resolvedFileFormat`）、元数据（`title`、`author`、`summary`、`publisher`、`publishDate`、`isbn`、`series`）、阅读状态（`locatorJSON`、`totalProgression`、`currentPageIndex`、`currentPageOffsetFraction`、`pageCount`、`wordCount`、`lastOpenedAt`、`readingStatus`）、`folderID`、书签与单书阅读偏好（`bookmarkData`、`readingPreferences`）。持久化仍以字符串 `contentKind`/`fileFormat` 为准（便于 SwiftData `#Predicate` 与旧库兼容），`resolvedContentKind`/`resolvedFileFormat` 是强类型读写视图：未知取值读取时回退为 `.book` / `.epub`，写入时落为规范小写字符串。
- **`BookFolder.swift`**：系列/文件夹模型，按 `contentKind` 区分书库与漫画分区；删除系列时仅清空成员书的 `folderID`，不删除原书。
- **`ReadingRecord.swift` & `ReadingSession.swift`**：按「书籍 + 自然日」累计阅读时长并落盘，进度达 99% 记为已读完。
- **`RemoteBookSource.swift`**：仅定义统一远端书籍来源协议与值类型（`RemoteFileItem`、`RemoteFilePage`、`RemoteBookSource`）。网盘（`CloudRemoteBookSource`）与 WebDAV（`WebDAVRemoteBookSource`）的具体适配器定义在 `RemoteSources` 模块的 `Packages/Sources/RemoteSources/Core/RemoteBookSource+Providers.swift`，不在 `InterLineCore` 中。

### 1.2 文件沙盒与原子化变更规则
- **`BookStorage.swift`**：统一管理原书文件（按扩展名存储）、封面 JPEG 与漫画解包缓存（`Caches/ComicPages/<sha256>/`）路径；删除书籍时同步清理所有关联缓存。
- **原子变更与回滚（强制规范）**：
  - `LibraryChanges.swift`：全局写锁保护（`begin()`/`end()`）、书籍与系列删除（`delete(books:folders:in:)`，删除系列时保留成员书并仅置空其 `folderID`）及无引用磁盘资源垃圾回收（`collect(_:in:)`，清理失败留待下次启动重试）。
  - `FolderChanges.swift`：系列创建（`create`）、重命名（`rename`）、批量移入/移出（`move`）与系列元数据编辑/清除（`updateMetadata`/`clearMetadata`），**不负责删除**。
  - `BookMetadata.swift`：`BookMetadataDraft` 与 `BookMetadataChanges`（修改书名/作者/简介/封面时的并发锁与失败回滚）。
  - **规则**：禁止在 SwiftUI View 中直接散落 `FileManager` 写/删操作，凡涉及「文件 + SwiftData」联动变更必须经过上述协调器。

### 1.3 导入与封面管线
- **`ReadiumService.swift` & `BookImporter.swift`（位于 `Packages/Sources/EpubFeature/Service/`） & `ImportDiagnostics.swift`（位于 `InterLineCore`）**：EPUB 2/3 解析（`AssetRetriever` + `PublicationOpener`）、封面提取、按分区 SHA-256 秒传去重、失败诊断与批量汇总（漫画侧入库与格式解包由 `Packages/Sources/ComicFeature/ComicImporter.swift` 负责）。
- **`Packages/Sources/EpubFeature/Service/EPUBWordCounter.swift`**：后台异步统计 EPUB 有效字数，供书籍详情页回填展示。
- **`CoverImages.swift`**：封面缩略图缓存与主色提取（供首页「继续阅读」顶卡底色与书籍详情页顶部氛围光使用）。

---

## 2. 应用入口与书架界面（`InterLine/App/`）

| 文件 | 职责说明 |
| --- | --- |
| `InterLineApp.swift` & `AppDependencies.swift` | 应用入口与根级依赖装配容器（`AppDependencies` 统一管理版本化 `ModelContainer`、`AppConfigStore`、`ReaderSettingsStore`、`ComicSettingsStore`、`ReaderInteractionStore`、`WebDAVStore`、`SMBStore`、`CloudDriveStore` 与 `HighRefreshManager`，支持内存容器单测装配）。 |
| `RootTabView.swift` | 根标签栏（书架 / 统计 / 设置 + iOS 18+ 原生底部 `.search` 搜索页签）、全局导入进度浮层与完成弹窗、`onOpenURL` 外部文件接收。 |
| `ShelfView.swift` | 定义 `ShelfModel`（`ObservableObject`，实例由 `RootTabView` 经 `@StateObject` 创建并 `.environmentObject` 注入）与书架根容器 `ShelfView`：挂载文档选择器 `EpubDocumentPicker`、网盘/WebDAV/SMB 弹窗（WebDAV 与 SMB 共享统一 `onImport` 闭包调 `enqueueRemote`）、底部 Toast 与延迟撤销提示、失败明细 `ImportReportView`（全局导入进度浮层与完成汇总弹窗挂在 `RootTabView`）。 |
| `LibraryView.swift` | 书库/漫画双分区主界面（记忆上次退出分区，支持左右滑动与左上角菜单双向切换并保留底栏液态玻璃原生穿透）、封面取色「继续阅读」卡片、右上角导入/多选/更多工具栏、网格/列表布局与底部多选悬浮条（文件夹不参与多选）。 |
| `FolderBooksView.swift` | 系列详情页：顶部扇形封面轮播（`SeriesCoverFan`）、系列元信息与可展开系列简介卡、原生胶囊主按钮、卷册网格与多选管理，右上角菜单支持 Bangumi 系列刮削与本系列单行本批量刮削。 |
| `ShelfHeader.swift` | 系列详情页排序菜单 `ShelfSortMenu`、「更多」菜单 `ShelfMoreMenu`（书架主页右上角使用，排序/筛选/布局 + 触觉反馈）与状态行 `ShelfStatusBar`。 |
| `ShelfBookCell.swift` / `ShelfCardDetails.swift` / `ShelfCoverBadges.swift` / `FolderCover.swift` / `SeriesCoverFan.swift` | 书架卡片组件：封面叠层书名、底部进度细条、可选格式/百分比角标、多选蒙版（配合 `NoFlashButtonStyle` 防止按压闪变）、文件夹封面自动轮换与数量角标。 |
| `LibrarySearchView.swift` | 底部独立搜索页签，支持书名/作者实时检索，默认展开搜索框，点击后走统一的 `bookOpenPresenter`。 |
| `MoveToFolderSheet.swift` | 批量移动书籍到已有系列或新建系列的原生弹窗。 |

---

## 3. 书籍详情页与 Bangumi 元数据刮削

| 文件 | 职责说明 |
| --- | --- |
| `BookDetailScreen.swift` | 通过 `bookOpenPresenter(selectedBook:)` 统一承接书架、系列、搜索、统计页的开书动作：当 `library.detailOnOpen` 开启时以原生 `.sheet` 弹出大卡片（柔和封面氛围光、居中精巧胶囊「开始/继续阅读」主按钮、4 列元数据条、可展开简介卡、书籍信息卡、原生 `.toolbar` 关闭/编辑/移入系列），点击阅读后再以 `.fullScreenCover` 进入全屏阅读器；关闭 `detailOnOpen` 时直达阅读器。退出阅读时通过 `EnvironmentValues.exitReader` 一次性关闭阅读器与底层详情 `.sheet`，直接回到当前书架或文件夹。 |
| `BookMetadataEditor.swift` | 书籍元数据编辑 `.sheet`（书名、作者、系列、出版社、出版日期、ISBN、简介、本地/相册换封面，顶部内置 Bangumi 一键刮削入口）。 |
| `Packages/Sources/RemoteSources/Metadata/BangumiClient.swift` & `Packages/Sources/RemoteSources/Metadata/BangumiBatchScraper.swift` & `BangumiScraperSheet.swift` & `BangumiFolderAndBatchSheets.swift` | 前两者位于 `RemoteSources` 模块（`Packages/Sources/RemoteSources/Metadata/`），后两者位于壳层 `InterLine/App/`。对接 Bangumi 公开 v0 API（无须登录或密钥）：单书刮削保留卷号提示并自动展开系列「单行本」置顶目标卷，支持直接粘贴 `bgm.tv` / `bangumi.tv` / `chii.in` 链接或 ID 精准定位；文件夹支持刮削「系列主条目」信息（简介/作者/出版社/类型/评分）并一键批量刮削文件夹内全部单行本；设置「数据与存储」支持整库一键刮削并自动跳过已刮削书籍。 |
