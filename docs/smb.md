# SMB 局域网共享导入

> 对应目录：`Packages/Sources/RemoteSources/SMB/`；单元测试：[SMBTests.swift](../Tests/SMBTests.swift)。

---

## 1. 功能定位与入口

- **纯 Swift SMB2/3**：基于零外部依赖的 `kishikawakatsumi/SMBClient 0.3.1`（仅挂载在 `RemoteSources` Target），兼容群晖、极空间、绿联 NAS、Windows 共享文件夹与 macOS 文件共享。
- **独立入口 + 统一底层浏览器与下载队列**：
  - **书架 `+` 菜单 & 空书架页**：独立的「从 SMB 共享导入」入口（位于 WebDAV 下方），打开 `SMBBrowserView`；
  - **设置 → SMB 共享**：管理多台 SMB 服务器、Bonjour 局域网自动发现与共享盘测试；
  - **复用统一抽象**：`SMBBrowserView` 与 `WebDAVBrowserView` 共享 `RemoteFolderBrowserContent` 与 `RemoteSelectionBar`（位于 `Packages/Sources/RemoteSources/Core/RemoteBrowserView.swift`），勾选后统一进入 `ShelfModel.enqueueRemote`（`.remote(item:source:)`）流式测速下载并入库；
  - 范围边界：SMB 专注局域网浏览与导入，跨设备进度同步与增量整库备份继续由 WebDAV 专责。

---

## 2. 模块文件结构

| 文件 | 职责 |
| --- | --- |
| `Packages/Sources/RemoteSources/SMB/SMBModels.swift` | `SMBServer` 配置模型（自动剥离 `smb://`、提取 `host:port` 与共享名、拆分 `DOMAIN\user`、端口 1–65535 严格校验防崩溃、虚拟路径 `"/<share>/<subpath>"` 拆分）与 `SMBError` 本地化错误映射。 |
| `Packages/Sources/RemoteSources/SMB/SMBServiceClient.swift` | `SMBTransport` 协议（支持单测 Mock）、`SMBSessionActor`（隔离非 `Sendable` 的 `SMBClient`）、`LiveSMBTransport`（过滤 `IPC$` 与 `.`/`..`、目录优先排序、流式临时落盘下载）与 `SMBRemoteBookSource`。 |
| `Packages/Sources/RemoteSources/SMB/SMBStore.swift` | `@MainActor ObservableObject`：元数据存于 `UserDefaults`（`smb.servers.v1`），密码严格存入本机 Keychain（`com.interline.smb`），支持 `testConnection` 枚举可用共享盘。 |
| `Packages/Sources/RemoteSources/SMB/SMBBonjourScanner.swift` | 基于 `Network.NWBrowser` 扫描局域网 `_smb._tcp` 服务，发现附近 NAS / 电脑后一键填入主机名。 |
| `Packages/Sources/RemoteSources/SMB/SMBSettingsView.swift` | 原生 `Form` 设置页与服务器编辑弹窗（内置自动发现列表、访客开关、共享盘一键选择菜单）。 |
| `Packages/Sources/RemoteSources/SMB/SMBBrowserView.swift` | 独立的「从 SMB 导入」浏览器，底层完全复用 `RemoteFolderBrowserContent` 与 `RemoteSelectionBar`。 |

---

## 3. 权限与安全说明

- `project.yml` 已声明 `NSLocalNetworkUsageDescription` 与 `NSBonjourServices: [_smb._tcp]`，供 iOS 弹出局域网设备发现权限提示。
- 密码仅保存于 Keychain（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`），绝不进入 `UserDefaults`、整库备份或诊断日志。
- 端口校验在构造 `SMBClient` 前强制拦截 `0` 或越界端口，杜绝底层库强制解包崩溃。
