# WebDAV 接入、跨设备进度同步与增量备份

> 对应目录：`Packages/Sources/RemoteSources/WebDAV/`；单元测试：[WebDAVTests.swift](../Tests/WebDAVTests.swift)。

---

## 1. 功能定位与入口

- **零第三方依赖**：纯 Swift 实现 RFC 4918 WebDAV 客户端（`URLSession` + `Foundation.XMLParser`），兼容坚果云、群晖 / 飞牛 / 极空间 NAS、AList / OpenList、Nextcloud 等标准服务。
- **独立入口设计**：
  - **书架 `+` 菜单 & 空书架页**：独立的「从 WebDAV 导入」入口，不与百度网盘 / 阿里云盘混排，直接打开 `WebDAVBrowserView` 浏览多台服务器目录并批量流式下载入库。
  - **设置 → WebDAV**：集中管理多台服务器（增删改查 + 连通测试）、配置退出阅读自动同步，以及执行 WebDAV 增量整库备份/恢复。

---

## 2. 模块文件结构

| 文件 | 职责 |
| --- | --- |
| `Packages/Sources/RemoteSources/WebDAV/WebDAVModels.swift` | 服务器配置（不含密码）、目录条目、同步设置、错误映射、`WebDAVSyncSnapshot` 轻量清单与纯函数双向合并器 `WebDAVSyncMerger`。 |
| `Packages/Sources/RemoteSources/WebDAV/WebDAVXMLParser.swift` | RFC 4918 `PROPFIND` 多状态 XML 解析器：屏蔽 `D:`/`d:`/`lp1:`/无前缀差异，仅采纳 HTTP 200 `propstat`，支持双重百分号解码、自身目录去重与目录优先排序。 |
| `Packages/Sources/RemoteSources/WebDAV/WebDAVClient.swift` | `WebDAVHTTPTransport` 协议（支持单测 Mock）、`URLSessionWebDAVTransport`（Basic/Digest 鉴权、跨 Host 重定向剥离 `Authorization`、可选单服自签名证书、流式上传/下载）与 `WebDAVClient`（429 限流退避重试、递归 `MKCOL`）。 |
| `Packages/Sources/RemoteSources/WebDAV/WebDAVStore.swift` | `@MainActor ObservableObject`：管理服务器元数据（`UserDefaults`）与密码（Keychain `com.interline.webdav`），驱动退出阅读自动静默同步、手动同步及复用 `LibraryBackup` 的增量整库备份/恢复。 |
| `Packages/Sources/RemoteSources/WebDAV/WebDAVBrowserView.swift` | 独立的「从 WebDAV 导入」浏览器（多服务器分段切换）：底层复用统一 `RemoteFolderBrowserContent` 与 `RemoteSelectionBar`（`Core/RemoteBrowserView.swift`），多选后通过注入的 `onImport` 闭包交给 `ShelfModel.enqueueRemote` 统一测速流式下载。 |
| `Packages/Sources/RemoteSources/WebDAV/WebDAVSettingsView.swift` | 原生 `Form` 设置页与服务器编辑弹窗（带 `PROPFIND Depth: 0` 实时连通测试）。 |

---

## 3. 安全与网络边界

1. **凭证隔离**：服务器密码仅通过 `KeychainSecretStore(service: "com.interline.webdav")` 以 `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` 存入本机钥匙串，绝不写入 `UserDefaults`、`LibraryBackup` 备份包或诊断日志。
2. **局域网明文 HTTP**：`project.yml` 已声明 `NSAppTransportSecurity.NSAllowsLocalNetworking = true`，局域网 NAS（如 `http://192.168.x.x:5244/dav`）无需关闭全局 ATS 即可直连；公网明文仍受 iOS ATS 保护。
3. **跨 Host 重定向防泄密**：`URLSessionWebDAVTransport.redirectedRequest(proposed:originalHost:)` 在 302 跳转至不同 Host（如 AList / OpenList 跳向 OSS/S3 签名直链）时自动剥离 `Authorization` 请求头，防止鉴权泄露及对象存储返回 400/403。
4. **自签名证书**：单服务器开关 `allowUntrustedCertificate` 默认关闭，仅用户显式启用后放行。

---

## 4. Phase 2：轻量双向同步与增量整库备份

### 4.1 轻量跨设备进度同步（`<syncPath>/InterLine-sync.json`）

- **触发时机**：
  - 手动点击「设置 → WebDAV → 立即同步进度与书签」；
  - 开启「自动同步阅读进度」后，三道时机自动静默触发：
    1. **退出阅读**：退出 EPUB（`ReaderScreen`）或漫画（`ComicReaderScreen`）在本地 `flush` 完成后经 `triggerAutoSyncOnExit` 防抖 350ms 静默同步；
    2. **切到后台 / 多任务卡片**：阅读中 `scenePhase` 离开 `.active`（上滑进多任务或切后台/锁屏）时先完成本地落盘，随后 `triggerAutoSyncOnBackground` 无延迟申请 `UIApplication.shared.beginBackgroundTask` 抢在卡片被划掉前完成上传（5 秒内防重复）；
    3. **启动与回到前台**：`RootTabView` 在 `scenePhase == .active` 时调用 `triggerAutoSyncOnForeground`（60 秒冷却），既兜底补传上次极速划掉或断网时未发出的本地进度，也自动拉取其他设备的最新阅读进度。
- **冲突合并策略（`WebDAVSyncMerger`）**：
  - **书籍进度/书签/单书偏好**：按 `(contentKind, fileHash)` 匹配，比较 `lastOpenedAt`（1 秒容差内比较 `totalProgression`），较新一方胜出；云端独有的其他设备书籍完整保留，绝不误删。
  - **每日阅读时长**：按 `(bookKey, 自然日)` 归并，取较大时长，避免多端同日阅读互相覆盖。
  - **全局阅读设置（可选开关）**：开启「同时同步全局阅读设置」后按清单 `updatedAt` 决定合并方向，写回 `UserDefaults` 后调用注入的 `reloadDefaults` 闭包（由壳层 `AppDependencies.makeReloadDefaults` 构建）热刷新全部 **5 处**活实例：`ReaderSettingsStore` / `ComicSettingsStore` / `ReaderInteractionStore`（含漫画点击热区覆盖）/ `HighRefreshManager` / `AppConfigStore`。

### 4.2 WebDAV 增量整库备份与恢复

- 远端目录结构：
  - `<syncPath>/InterLine.json`（完全复用 `LibraryBackup` 清单格式）
  - `<syncPath>/books/<sha256>.<ext>`
  - `<syncPath>/covers/<sha256>.jpg`
  - `<syncPath>/fonts/<fontfile>`
- **增量上传**：先列举远端 `books/`、`covers/`、`fonts/` 已有文件名，按 SHA-256 跳过已存在原书与封面，仅流式上传新增文件，最后覆盖上传 `InterLine.json`。
- **增量恢复**：下载 `InterLine.json` 后，本机已存在且 SHA-256 校验通过的原书直接本地复用免重复下载，缺失原书、封面与字体流式下载至临时 `stagingDir`（按 `LibraryBackup` 包结构拼装子目录与清单文件）后交给 `LibraryBackup.restore` 原子校验并入库。
