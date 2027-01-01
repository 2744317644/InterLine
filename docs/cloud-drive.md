# 网盘直连导入模块（`Packages/Sources/RemoteSources/Cloud/`）

> **返回总文档**：[DEVELOPMENT.md](../DEVELOPMENT.md)

本文档说明百度网盘与阿里云盘的直连开放接口架构、应用凭证优先级、钥匙串令牌管理以及目录浏览与下载管线。

---

## 1. 安全与架构原则

- **零第三方中转**：所有 OAuth 授权与文件拉取均直连官方开放平台端点（`openapi.baidu.com`、`pan.baidu.com`、`openapi.alipan.com`），不依赖 OpenList 或任何中转服务。
- **最小持久化范围**：应用凭证与访问/刷新令牌统一存入 iOS Keychain（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`），绝不写入 `UserDefaults` 或明文日志。
- **凭证切换自动隔离**：当用户在「内置应用」与「自定义开放平台凭证」之间切换导致应用标识变化时，自动清除旧会话令牌，避免错配报错。

---

## 2. 模块文件职责

| 文件 | 职责说明 |
| --- | --- |
| `CloudDriveModels.swift` | 统一网盘平台枚举 `CloudProvider`（百度网盘 / 阿里云盘）、目录条目 `CloudEntry`、凭证/令牌/会话模型与统一错误定义。 |
| `CloudBuiltInApps.swift` | 可选维护者内置开放平台应用配置（若用户填写了完整自定义凭证则优先使用自定义凭证；仅填写起始目录 / 根文件夹 ID 时在沿用内置应用的同时限定浏览范围）。 |
| `CloudDriveStore.swift` | 持有 `credentialStore` 管理双平台凭证与登录会话落盘（本身不直接封装 Keychain）：凭证切换（`clientId`/`clientSecret` 变化，含内置与自定义切换）时清除旧会话，仅改起始目录/根文件夹 ID 时保留会话。 |
| `CloudDriveTransport.swift` | **钥匙串读写封装**（`CloudSecretStore` 协议、`KeychainSecretStore`、`CloudCredentialStore`）与**统一网络传输**（`CloudHTTPTransport` / `URLSessionCloudTransport`：负责 `URLSession` 请求、响应类型检查与取消/网络错误映射；**不在这里做 2xx 校验**，2xx 状态码校验与业务错误 JSON 解码由各客户端和下载器执行）。 |
| `BaiduPanClient.swift` | 百度网盘开放平台客户端：设备码 OAuth 授权、令牌过期自动刷新（检查与刷新在客户端触发，刷新成功后经 `CloudDriveStore.saveSession` 落盘）、目录列举（支持自定义起始目录，默认兼容 `/apps/应用名称`）、直链获取与下载的 2xx 校验及错误解码。 |
| `AliyunPanClient.swift` | 阿里云盘开放平台客户端：扫码 + PKCE 授权、令牌过期自动刷新（刷新令牌单次有效，轮换成功后立即经 `CloudDriveStore.saveSession` 覆盖落盘）、空间切换（默认空间 / 资源库 / 备份盘）、自定义根文件夹 ID 与下载链接获取（含 2xx 校验与错误解码）。 |
| `CloudAccountView.swift` & `CloudAuthSheet.swift` | 「设置 → 网盘导入」账号配置页与设备码/扫码授权弹窗。 |
| `CloudBrowserView.swift` & `CloudFileDownloader.swift` | 远端模块只负责「浏览与下载原语」：`CloudBrowserView` 提供目录浏览（顶部平台分段切换 + 触觉反馈）与按分区过滤的多选（书库 `.books` 仅 `epub`，漫画 `.comics` 支持 `epub`/`pdf`/`mobi`），选中后通过 **`onImport` 闭包**回调给壳层；`CloudFileDownloader` 仅流式下载到调用方指定目标路径并提供速率计算工具 `DownloadSpeedTracker`。**下载到临时目录、实时测速展示、复用 `BookImporter` / `ComicImporter` 入库并清理临时文件**均在 App 壳层的 `ShelfModel` 管线完成（由 `ShelfView.swift` 注入 `onImport` 调用 `shelf.enqueueCloud`）。 |
