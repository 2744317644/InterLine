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
| `CloudDriveStore.swift` | 钥匙串读写封装、双平台登录态管理与令牌过期自动刷新（阿里云盘刷新令牌单次有效，刷新成功后立即覆盖落盘）。 |
| `CloudDriveTransport.swift` | 统一网络请求封装、状态码校验与错误解码。 |
| `BaiduPanClient.swift` | 百度网盘开放平台客户端：设备码 OAuth 授权、目录列举（支持自定义起始目录，默认兼容 `/apps/应用名称`）与文件直链获取。 |
| `AliyunPanClient.swift` | 阿里云盘开放平台客户端：扫码 + PKCE 授权、空间切换（默认空间 / 资源库 / 备份盘）、自定义根文件夹 ID 与下载链接获取。 |
| `CloudAccountView.swift` & `CloudAuthSheet.swift` | 「设置 → 网盘导入」账号配置页与设备码/扫码授权弹窗。 |
| `CloudBrowserView.swift` & `CloudFileDownloader.swift` | 网盘目录浏览（支持顶部平台分段切换 + 触觉反馈）、多选 EPUB/PDF/MOBI、流式下载至临时目录并实时计算下载速率，下载完成后复用本地 `BookImporter` / `ComicImporter` 管线入库并清理临时文件。 |
