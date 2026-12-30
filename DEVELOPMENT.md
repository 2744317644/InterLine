# 行间 · InterLine 开发总文档

本文档是 **InterLine（行间）** 的架构总览与开发规范索引入口，供维护者与 AI 编程助手快速定位全局原则及各模块独立维护文档。

---

## 1. 项目定位与技术栈

- **产品定位**：纯本地优先的 iOS EPUB 电子书与漫画阅读器（无后端服务器、无遥测；仅在用户主动操作时直连百度网盘/阿里云盘开放平台或 Bangumi 公开 v0 元数据接口）。
- **最低系统版本**：iOS 17.0+，全面适配 iOS 26/27 Liquid Glass 设计语言并在 iOS 17–25 自动平滑回退。
- **核心技术栈**：
  - **UI 层**：SwiftUI + UIKit 混合架构（坚持**原生组件优先**，详见 [原生组件与交互规范](docs/native-ui-guidelines.md)）。
  - **持久化**：SwiftData（`Book`、`BookFolder`、`ReadingRecord`）、`UserDefaults` / `@AppStorage`、Keychain、沙盒文件系统。
  - **阅读引擎**：Readium Swift Toolkit `3.11.1`（EPUB）+ 自研 Metal 卷页引擎（`InterLine/Reader/Engine/Curl/`，电子书与漫画分页共用，支持系统 `UIPageViewController(.pageCurl)` 回退）+ 漫画 UIKit 原生双控制器（`UIPageViewController` 分页 / `UICollectionView` 条漫）。
  - **工程与 CI**：XcodeGen（[project.yml](project.yml)）+ GitHub Actions（`build.yml`、`release.yml`）。

---

## 2. 总体分层架构

```mermaid
flowchart TD
    UI["界面层：App / Reader(Controls) / Comic / Settings / Stats / Cloud / UI"]
    VM["状态与业务层：ShelfModel / ReaderViewModel / ComicReaderViewModel / SettingsStore / CloudDriveStore"]
    Service["引擎与服务层：ReadiumService / CurlMetalRenderer / ComicPageSource / BookImporter / ComicImporter / BangumiClient / CloudDriveClient"]
    Storage["持久化层：SwiftData (Book, BookFolder, ReadingRecord) / BookStorage / UserDefaults / Keychain"]

    UI --> VM
    VM --> Service
    Service --> Storage
    VM --> Storage
```

---

## 3. 核心通用红线（所有模块共同遵守）

1. **原生组件优先**：能用 SwiftUI 原生组件或 UIKit 原生控制器解决的，绝不手搓替代品；iOS 26+ 的 `.sheet` 不覆盖 `.presentationBackground`，UIKit Popover 的 `UIHostingController` 必须设 `backgroundColor = .clear` 以遵循系统液态玻璃透明度设置。详细清单见 [原生组件与交互规范](docs/native-ui-guidelines.md)。
2. **原子化变更与后台 I/O**：文件与 SwiftData 联动必须经 `LibraryChanges` / `FolderChanges` / `BookMetadataChanges` 执行；哈希、解包、字数统计、解码与磁盘测算一律放后台，UI 仅在 `@MainActor` 更新。
3. **偏好设置三处联动**：新增偏好必须同步核对「整库备份恢复」「设置全文搜索索引」「阅读器热更新」。详见 [全局设置、统计与整库备份](docs/settings-and-stats.md)。
4. **零死代码与测试先行**：重构或替换旧界面后同步清理无用参数、环境键与旧测试；`Tests/` 按业务模块一对一对应维护，CI 全绿后方可发版。

---

## 4. 模块文档导航（按模块独立维护）

后续改动某个业务域时，直接查阅并同步更新对应的模块文档即可：

| 模块文档 | 对应代码目录 | 维护内容摘要 |
| --- | --- | --- |
| [**原生组件与交互规范**](docs/native-ui-guidelines.md) | `InterLine/UI/` 及全应用 | 三级选型优先级、iOS 26/27 Liquid Glass 边界与透明度、Popover/Sheet/手势零延迟/触觉反馈对照表及通用 UI 基础设施。 |
| [**书架、详情与数据层**](docs/shelf-and-library.md) | `InterLine/App/`、`InterLine/Library/` | SwiftData 模型、原子变更与沙盒存储、书架/系列/底部搜索、原生 `.sheet` 书籍详情页与 Bangumi 元数据刮削。 |
| [**EPUB 电子书阅读器**](docs/epub-reader.md) | `InterLine/Reader/`（`Engine/` + `Engine/Curl/` + `Controls/`）、`InterLine/Resources/cjk.css` | Readium `3.11.1` 桥接、热提交与重建边界、东亚排版 CSS、彩底延伸、纯图居中、Apple Books 风格设置流、目录/脚注与自研 Metal 空闲透传卷页引擎。 |
| [**漫画阅读器**](docs/comic-reader.md) | `InterLine/Comic/` | PDF/MOBI/EPUB 图片包解析与裁白边、`UIPageViewController` / `UICollectionView` 双原生引擎、分页模式 Metal 卷页、UIKit 网格目录浮窗转场、0ms 热区与胶片进度条。 |
| [**全局设置、统计与整库备份**](docs/settings-and-stats.md) | `InterLine/Settings/`、`InterLine/Stats/` | iOS 系统设置风格规范、新增偏好三处联动清单、存储分析与 `LibraryBackup`、卷页诊断日志、Swift Charts 统计与阅读月历。 |
| [**网盘直连导入**](docs/cloud-drive.md) | `InterLine/Cloud/` | 百度网盘 / 阿里云盘开放接口直连、内置与自定义凭证优先级、Keychain 令牌自动刷新、目录浏览与测速下载。 |
| [**WebDAV 导入与同步**](docs/webdav.md) | `InterLine/WebDAV/` | 零依赖 RFC 4918 WebDAV 客户端、独立多服务器目录浏览导入、退出阅读自动双向进度/书签同步与按 SHA-256 增量整库备份恢复。 |
| [**构建、测试、CI 与发版**](docs/build-ci-release.md) | `project.yml`、`Tests/`、`.github/` | XcodeGen 工程生成、按模块一对一对应的 `Tests/` 测试矩阵、GitHub Actions `Build`/`Release` 流水线与标准发版步骤。 |
