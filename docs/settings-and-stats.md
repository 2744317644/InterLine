# 全局设置、统计与整库备份（`InterLine/Settings/` & `InterLine/Stats/`）

> **返回总文档**：[DEVELOPMENT.md](../DEVELOPMENT.md)

本文档说明 iOS 系统设置风格的全局设置架构、新增偏好的联动检查清单、存储分析与整库备份恢复机制，以及阅读统计与月历模块。

---

## 1. 全局设置架构（`InterLine/Settings/`）

全局「设置」页对齐 **iOS 18/26 系统设置** 规范，与阅读器内半屏面板职责彻底解耦：

| 文件 | 职责说明 |
| --- | --- |
| `SettingsView.swift` | 设置首页（`.large` 导航标题 + 常驻 `.searchable` 检索 + 3 组紧凑 `.listSectionSpacing(.compact)` 列表，保持干净 `图标 + 标题` 一级行；首组含网盘导入、WebDAV、SMB 共享、数据与存储），以及「外观（含全局 ProMotion 刷新率锁）」「书架」「手势与操作」「阅读目标」「关于行间（含卷页诊断日志开关与导出）」各二级页。 |
| `Packages/Sources/InterLineCore/AppConfigStore.swift` | 类型安全的 `UserDefaults` 配置键注册表（`AppConfigKey<Value>` / `AppConfigKeys`）与集中读写仓库 `AppConfigStore`（`@Observable`，按 key 独立 `KeyObserverSlot` 细粒度观察避免广播重绘，支持 `beginDraft`/`commitDraft`/`discardDraft` 草稿事务、`binding(_:)` 与 `reloadFromDefaults()`）；根视图经 `.environment(dependencies.configStore)` 注入，视图层用 `@Environment(AppConfigStore.self)` 直接读写 `config[AppConfigKeys.x]` / `config.binding(AppConfigKeys.x)`（取代 `@AppStorage`），支持测试隔离注入。 |
| `SettingsComponents.swift` | 系统设置通用视觉原语：设置行对齐辅助、全局检索索引 `SettingsSearchIndex` 与异步磁盘体积测算；图标徽章 `SettingsIconBadge` / `SettingsBadgeStyle` 已下沉 `Packages/Sources/InterLineCore/SettingsIconBadge.swift` 供远端模块复用。 |
| `GlobalReadingSettings.swift` | 全局「电子书」（`GlobalEbookSettingsView` + 高级排版三级页 `EbookAdvancedTypographyView`）与全局「漫画」（`GlobalComicSettingsView`）纯多级 `Form` 设置页。 |
| `StorageSettings.swift` & `BookExportSheet.swift` | 「数据与存储」页：彩色分段存储空间条 `StorageUsageCard`、一键清理漫画缓存、整库 Bangumi 批量刮削（跳过已刮削书籍）、带元数据 EPUB 导出（`EPUBMetadataExporter`，支持全部/按系列/自选导出，写入系列卷号与标签分类等全部 OPF 元数据）、整库备份与恢复。 |
| `Packages/Sources/InterLineCore/LibraryBackup.swift` | 整库未加密备份与恢复引擎：打包/恢复原书、封面、系列、书签、进度、单书排版、阅读记录、导入字体与 `PreferencesSnapshot`（全部全局偏好）。 |

### 新增偏好设置三处联动检查清单（强制规范）
每次新增 `AppConfigKeys`（`UserDefaults`）或 `ReaderSettings` / `ComicReaderSettings` 字段时，**必须同步检查以下三处**：
1. **整库备份与恢复（`Packages/Sources/InterLineCore/LibraryBackup.swift`）**：纳入 `PreferencesSnapshot`（键名统一引用 `AppConfigKeys`）；恢复与远端同步写回偏好后统一调用 App 壳层强制注入的 `reloadDefaults` 闭包（`LibraryBackup.restore` 与 `WebDAVStore.init` 均无默认空闭包，防止漏传静默不刷新）。该闭包由唯一工厂 `AppDependencies.makeReloadDefaults(settings:comics:interaction:highRefresh:config:)` 生成，同时刷新 `ReaderSettingsStore`、`ComicSettingsStore`、`ReaderInteractionStore`（覆盖电子书与漫画点击热区）、`HighRefreshManager` 与 `AppConfigStore` 五处 `reloadFromDefaults()`，WebDAV 同步与「数据与存储」手动恢复共用同一实现，避免内核/远端模块反向依赖特性层。
2. **设置全文搜索（`SettingsComponents.swift`）**：将新设置项及常用中英文关键词补充至 `SettingsSearchIndex.allItems`，确保用户搜索直达目标子页。
3. **阅读器热更新**：若该偏好影响正在阅读的画面（如 HUD、亮度、点击区域、翻页动画等），确认阅读器视图监听变化并立即生效，不得要求退出重进书籍。

---

## 2. 阅读统计与月历（`InterLine/Stats/`）

| 文件 | 职责说明 |
| --- | --- |
| `StatsView.swift` | 统计主页：书籍概览指标（书籍数量 / 在读书籍 / 已读书籍 / 阅读天数 / 累计时间 / 阅读日均）、每日阅读目标进度与快捷编辑器（`DailyGoalEditorSheet`，预设按钮与设置页统一采用 `Capsule` + `NoFlashButtonStyle`）、可翻月阅读月历（辅助功能超大字号自动退化为按日列表）与单日阅读明细弹窗。 |
| `StatsCharts.swift` | 基于原生 **Swift Charts** 的阅读趋势柱状/折线图卡片与交互标注胶囊（使用语义实底避免深色模式透色）。 |
