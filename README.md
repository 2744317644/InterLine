<div align="center">

<img src="docs/assets/app-icon.png" width="128" alt="行间 InterLine 图标" />

# 行间 · InterLine

**纯本地优先的 iOS EPUB 电子书与漫画阅读器**

原生 SwiftUI / UIKit 交互 · 适配 iOS 26 Liquid Glass · 无账号、无后端、无遥测

<p>
  <img src="https://img.shields.io/badge/Platform-iOS%2017.0%2B-1C1C1E?style=flat-square&logo=apple&logoColor=white" alt="iOS 17.0+" />
  <img src="https://img.shields.io/badge/UI-SwiftUI%20%2B%20UIKit-0A84FF?style=flat-square&logo=swift&logoColor=white" alt="SwiftUI + UIKit" />
  <img src="https://img.shields.io/badge/Readium-3.11.1-5856D6?style=flat-square" alt="Readium 3.11.1" />
  <a href="https://github.com/2744317644/InterLine/releases/latest">
    <img src="https://img.shields.io/github/v/release/2744317644/InterLine?style=flat-square&label=Release&color=7C83FD" alt="Latest Release" />
  </a>
  <a href="https://github.com/2744317644/InterLine/actions/workflows/build.yml">
    <img src="https://github.com/2744317644/InterLine/actions/workflows/build.yml/badge.svg" alt="Build Status" />
  </a>
</p>

<p>
  <a href="#界面预览">界面预览</a> ·
  <a href="#核心特性">核心特性</a> ·
  <a href="#支持格式与引擎">支持格式与引擎</a> ·
  <a href="#网盘导入与元数据刮削">网盘与元数据</a> ·
  <a href="#构建与安装">构建与安装</a> ·
  <a href="DEVELOPMENT.md">开发文档</a>
</p>

</div>

---

**行间（InterLine）** 是一款面向 iOS 的离线优先阅读器，书籍、封面、阅读进度、书签与阅读时长全部保存在本机沙盒与 SwiftData 中。应用坚持 **iOS 原生组件优先** 理念，在 iOS 26 上原生呈现 Liquid Glass 材质与系统动效，并在 iOS 17–25 自动平滑回退。

- **应用名称**：行间（InterLine）
- **Bundle ID**：`com.interline`
- **隐私边界**：无内置账号、无后端服务器、无 CloudKit、无数据上报；仅在用户主动操作时直连百度网盘 / 阿里云盘开放平台或 Bangumi 公开元数据接口；此外，若用户配置了 WebDAV 服务器并开启自动同步，会在退出阅读、切到后台或回到前台时连接其自建 WebDAV 同步进度与备份清单。
- **架构与开发规范**：维护与贡献请查阅 [DEVELOPMENT.md](DEVELOPMENT.md)。

---

## 界面预览

<div align="center">
  <table>
    <tr>
      <td align="center" width="33%">
        <img src="docs/assets/preview-light-appearance.png" width="240" alt="浅色模式 · 外观与独立亮度" />
        <br />
        <sub><b>浅色 · 外观与独立亮度</b></sub>
      </td>
      <td align="center" width="33%">
        <img src="docs/assets/preview-dark-typography.png" width="240" alt="深色模式 · 排版与实时预览" />
        <br />
        <sub><b>深色 · 排版与实时预览</b></sub>
      </td>
      <td align="center" width="33%">
        <img src="docs/assets/preview-dark-sheet.png" width="240" alt="深色模式 · Liquid Glass 半屏面板" />
        <br />
        <sub><b>深色 · Liquid Glass 半屏面板</b></sub>
      </td>
    </tr>
  </table>
</div>

---

## 核心特性

### 书架、系列与书籍详情
- **书库 / 漫画双分区**：支持书库（EPUB）与漫画（PDF / MOBI / EPUB 图片包）独立分区浏览，自动记忆上次退出所在分区；首页顶部「继续阅读」卡片支持封面智能取色。
- **系列归类与多选**：支持多选批量移入/移出系列与删除（带延迟撤销提示），系列封面采用扇形堆叠展示，删除系列时自动保留书籍并归还书架。
- **原生书籍详情页**：以原生 `.sheet` 模态卡片呈现封面光晕、阅读进度、字数/页数信息与可展开简介，支持直接开读、编辑元数据与 Bangumi 一键刮削。
- **底部原生搜索与秒传去重**：集成底部独立搜索页签；本地或网盘批量导入自动按 SHA-256 分区去重，跳过重复文件并给出导入汇总。

### EPUB 电子书阅读（Readium 3.11.1）
- **细腻东亚排版**：内置 `cjk.css` 东亚排版规则（限定 `:lang(zh*)/:lang(ja)`），支持避头尾、两端对齐、首行缩进、着重号代替斜体、图片防溢出与纯图页自动居中；深色模式下自动提亮透明插画中的深色笔画。
- **高度可定制样式**：支持浅色 / 米黄 / 深色、跟随系统、定时自动夜间、字号/行距/字间距/上下左右边距、导入自定义字体、`原始排版`（`publisherStyles`）开关，以及**本书独立样式**覆写。
- **流畅阅读交互**：横滑分页与连续滚动双模式、可自定义比例的九宫格点击热区、独立阅读亮度（支持跟随系统）、实体音量键翻页、弹窗式脚注（`noteref` 拦截）、底部自定义 HUD（时间/电量/进度）与拖动实时跟随的章节进度气泡。

### 漫画双原生渲染引擎（UIKit）
- **单页 / 双页对开**：基于 UIKit 原生 `UIPageViewController(.scroll)` + 每页独立 `UIScrollView`，提供 120Hz 原生跟手物理与苹果相册式焦点缩放，支持封面单页、LTR / RTL 阅读方向与前后页离屏预取。
- **连续纵向条漫**：基于 UIKit 原生 `UICollectionView` + `UICollectionViewDataSourcePrefetching`，支持 1×–3× 缩放、自动切白边与原生触底翻章。
- **零延迟操控体验**：底部内置胶片缩略图进度条；默认关闭双击放大以保证点击呼出菜单与翻页 **0ms 零延迟**（双指缩放始终可用，亦可按需开启双击放大）。

### 统计、系统级设置与整库备份
- **阅读统计与月历**：按「书籍 + 日期」自动累计阅读时长（进度达 99% 记为已读完），内置 Swift Charts 趋势图与阅读日历。
- **iOS 系统设置风格**：首页采用 iOS 原生分组列表与 `.searchable` 全文搜索直达，二级页采用统一彩色图标徽章、说明头卡与彩色分段存储空间条。
- **整库导出与恢复**：支持将书架数据、偏好设置与阅读进度打包备份并一键还原，并支持 ProMotion 高刷管理与全局触觉反馈开关。

---

## 支持格式与引擎

| 分区 | 支持格式 | 解析与渲染方式 | 导入渠道 |
| --- | --- | --- | --- |
| **书库** | `.epub`（EPUB 2 / 3） | Readium Swift Toolkit `3.11.1`（`AssetRetriever` + `PublicationOpener` + `EPUBNavigatorViewController`） | 文件选择器 / 其他应用打开 / 百度网盘 / 阿里云盘 / WebDAV |
| **漫画** | `.pdf` | `PDFKit` 离屏按目标分辨率渲染 + `NSCache` 缓存 + 邻居预取 | 文件选择器 / 其他应用打开 / 百度网盘 / 阿里云盘 / WebDAV |
| **漫画** | `.mobi` | 纯 Swift 解析 PDB/MOBI/EXTH 头部与图片流，自动识别并拦截 DRM 加密文件 | 文件选择器 / 其他应用打开 / 百度网盘 / 阿里云盘 / WebDAV |
| **漫画** | `.epub`（漫画图片包） | 纯 Swift ZIP（系统 `Compression`）提取图集并按需切白边缓存 | 文件选择器 / 百度网盘 / 阿里云盘 / WebDAV |

---

## 网盘导入与元数据刮削

### 网盘直连导入（百度网盘 / 阿里云盘）
- 支持 **百度网盘**（设备码授权）与 **阿里云盘**（扫码 + PKCE 授权），请求直连 `openapi.baidu.com`、`pan.baidu.com` 与 `openapi.alipan.com`，不经任何第三方中转。
- 应用凭证与 OAuth 令牌仅保存在本机钥匙串（`AfterFirstUnlockThisDeviceOnly`），支持令牌自动刷新与下载实时测速。
- 默认可在「设置 → 网盘导入」填写自己在开放平台申请的凭证；维护者也可在 `Packages/Sources/RemoteSources/Cloud/CloudBuiltInApps.swift` 配置可选内置应用凭证（自定义凭证始终优先）。
- 阿里云盘支持切换默认空间 / 资源库 / 备份盘及根文件夹 ID；百度网盘支持自定义起始目录（默认兼容 `/apps/应用名称`）。

### Bangumi 元数据刮削
- 在书籍详情页或「编辑信息」页可调用 **Bangumi 公开 v0 API** 搜索并一键补全作品简介、作者、标签与封面，同样无须登录或配置额外服务。

---

## 项目结构

```text
InterLine/                    App 壳层（根装配 + 书架 / 设置 / 统计）
├── App/                     应用入口、根 TabView、书架与系列、底部搜索、原生书籍详情与 Bangumi 刮削
├── Settings/                iOS 系统设置风格全局设置、设置全文搜索索引、存储分析
├── Stats/                   阅读统计概览、Swift Charts 图表与阅读月历
└── Resources/               Assets（AppIcon）
Packages/                    本地 Swift Package，编译期强制单向依赖（见 Packages/Package.swift）
├── Sources/InterLineCore/   SwiftData 模型与 Schema、原子变更与回滚、沙盒存储、配置仓库、通用 UI 原语
├── Sources/CurlEngine/      Metal 3D 卷页引擎与纯物理状态机（零业务依赖）
├── Sources/EpubFeature/     EPUB 阅读器（Readium 3.11.1）、设置面板、东亚排版注入、目录、脚注、HUD
├── Sources/ComicFeature/    漫画 UIKit 分页/条漫双引擎、PDF/MOBI/EPUB 解析、白边裁剪、缩略图进度条
└── Sources/RemoteSources/   百度网盘 / 阿里云盘、WebDAV 客户端与 Bangumi 元数据刮削
Tests/                       XCTest 单元测试与阅读面板 UI 截图导出（经 XCTAttachment 写入测试结果）
```

> 详细的分层架构图、双引擎设计要点及 **iOS 原生 SwiftUI / UIKit 强制开发规范**，请参阅 [**DEVELOPMENT.md**](DEVELOPMENT.md)。

---

## 构建与安装

### 直接下载 IPA
前往 [GitHub Releases](https://github.com/2744317644/InterLine/releases/latest) 下载最新的未签名安装包 `InterLine-x.y.z-unsigned.ipa`，通过自签工具或 TrollStore 安装至 iOS 17.0+ 设备。

### 本地源码编译
工程由 [XcodeGen](https://github.com/yonaskolb/XcodeGen)（[project.yml](project.yml)）管理：App target 的 `sources` 扫描 `InterLine/`，独立的 `InterLineTests` 单元测试 target 扫描 `Tests/`，业务模块由本地 Swift Package（[Packages/Package.swift](Packages/Package.swift)）提供：

```sh
brew install xcodegen
xcodegen generate
open InterLine.xcodeproj   # Xcode 27+，iOS 17.0+ 模拟器或真机
```

### GitHub Actions CI / CD
- **持续集成**（`.github/workflows/build.yml`）：推送到 `main` 或发起 PR 时自动在 `xcode-27` runner 上执行 `xcodegen generate` → 无签名 iOS Simulator 编译 → 全量单元测试 → 导出阅读面板截图制品。
- **自动发版**（`.github/workflows/release.yml`）：推送 `v*` 标签后自动归档未签名 IPA 并发布至 GitHub Release。
