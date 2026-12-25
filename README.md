# 行间 · 纯本地 iOS EPUB 阅读器

离线优先，书籍、进度与书签全部保存在本机，主要通过本地导入（文档选择器 + 「用其他应用打开」）。
无内置账号、无后端服务器、无 CloudKit、无遥测；仅在用户主动使用「网盘导入」时通过官方开放接口直连百度网盘 / 阿里云盘。

- 显示名：行间
- 英文名：InterLine
- Bundle ID：`com.interline`
- 架构与开发规范：见 [DEVELOPMENT.md](DEVELOPMENT.md)

## 阅读核心（Readium Swift Toolkit 3.11.1，SPM 精确锁版本）

- EPUB 2/3 解析（`AssetRetriever` + `PublicationOpener`）
- 封面提取（`coverFitting`，JPEG 存沙盒）与 SHA-256 本地去重「秒传」（重复导入轻提示，自动清理沙盒临时文件）
- 目录跳转（`tableOfContents`，无目录时回退 spine）
- 横滑分页 / 连续滚动（`scroll` preference + `DirectionalNavigationAdapter`，边缘点击翻页带动画）
- 主题（跟随系统/浅/米黄/深）、字号、字体、行距、页边距、「原始排版」开关（`publisherStyles`）
- 流式 EPUB 的纯图片章节水平垂直居中。深色模式下自动提亮大面积透明图片中的深色笔画。
- 东亚排版 CSS 注入（`Resources/cjk.css`）：规则限定 `:lang(zh*)/:lang(ja)`，
  避头尾/两端对齐/首行缩进（排除标题、图注、居中段落）/着重号代替斜体（保护混排西文斜体）/图片防溢出与图文防跨页截断；
  开关切换时重建 navigator（保留阅读位置），当前、预加载与后续章节一致生效
- 弹窗式脚注骨架（`shouldNavigateToNoteAt` 拦截 noteref，弹窗展示 + 可跳原文）
- 防抖进度持久化（800ms 防抖，`Locator.jsonData()` 官方序列化写入 SwiftData；退页/进后台强制落盘）

## 目录

```
InterLine/
├── App/          App 入口、根 TabView（书架/统计/设置）、书架（导入/删除/onOpenURL）、UIKit 文档选择器
├── Library/      Book/ReadingRecord(SwiftData)、沙盒文件管理、SHA-256、Readium 解析栈、导入管线
├── Reader/       阅读 ViewModel、SwiftUI 桥接、设置、目录、脚注弹窗、CJK 注入、图片页居中
├── Stats/        统计页（统计卡片 + 阅读月历）
├── Settings/     设置页与关于
├── Cloud/        网盘导入（百度网盘 / 阿里云盘开放平台客户端、授权、钥匙串存储、目录浏览与下载）
├── UI/           自适应 Liquid Glass 样式（iOS 26+ glassEffect，旧系统材质回退）
└── Resources/    cjk.css、Assets
```

## 统计与设置

- 统计页：书籍数量、在读书籍、已读书籍、笔记数量、累计时间、平均时间；
  月历按天展示当天阅读过的书籍，支持月份切换并高亮今天。
- 阅读时长在阅读页内按「书籍 + 天」累计落库（ReadingRecord），进度达到 99% 记为已读完。
- 设置页复用阅读设置表单并展示版本信息；iOS 26+ 使用 Liquid Glass 与悬浮胶囊标签栏，
  旧系统回退为系统材质与标准标签栏。

## 书架与批量导入

- 点「书架」左上角按钮切换书库和漫画，点右上角 + 可多选文件。书库支持 EPUB，漫画支持 EPUB 图片包、PDF 和 MOBI。
- 文件依次导入，在各自分区内去重。导入失败时继续处理其余文件，结束后汇总结果。
- 从其他应用打开时，EPUB 进入书库，PDF 和 MOBI 进入漫画。
- `Comic/` 模块抽象 `ComicPageSource`：
  - `PDFComicPageSource`：PDFKit 离屏按目标尺寸渲染 + NSCache 缓存 + 前后页预取；
  - `MOBIImageExtractor` + `ImageDirectoryComicPageSource`：纯 Swift 解析 PDB/MOBI 头与 EXTH（书名/作者/封面），检测 encryption 字段拦截 DRM（“暂不支持 DRM 保护的 MOBI”），按图片魔数提取 JPEG/PNG/GIF/WebP 记录到 `Caches/ComicPages/<sha256>/`；
  - `EPUBImageExtractor`：纯 Swift ZIP（系统 Compression 解压）提取 EPUB 图片到同一缓存目录。
- `ComicReaderScreen`：单页横滑、双页对开（可设封面单独一页）、连续纵向滚动；RTL/LTR 切换
  （横滑方向、点击热区、进度条同步适配）；单页支持 1×–4× 缩放与双击放大/还原；
  防抖保存 `currentPageIndex` 与 `totalProgression`。
- `Book` 新增 `fileFormat`、`contentKind`、`currentPageIndex`、`pageCount`；
  `BookStorage` 按扩展名存储原文件，并清理封面与 `Caches/ComicPages/<sha256>/` 缓存。

## 系列与多选

- 书架支持系列归类：长按书籍弹出菜单，或点击右上角选择按钮进入多选，可批量「移入系列」、
  在系列内「移出系列 / 移入系列」、批量删除；支持全选 / 取消全选。
- 系列详情页展示扇形封面堆叠、「开始阅读 / 继续阅读」与三列封面网格，支持重命名与删除系列（删除系列时书籍保留并移回书架）。

## 网盘导入

- 支持百度网盘（设备码授权）与阿里云盘（扫码 + PKCE 授权）。行间不内置任何第三方（如 OpenList）或开发者的凭证，
  默认需要在「设置 → 网盘导入」填写自己在对应开放平台申请的应用凭证（百度 AppKey/SecretKey；阿里云盘 AppID，可选 AppSecret）。
- 可选「内置应用」：维护者在 `InterLine/Cloud/CloudBuiltInApps.swift` 填写自己在开放平台申请的应用凭证并重新构建后，
  其他用户无需填写凭证即可直接登录授权（扫码 / 设备码）；用户自己填写了完整凭证时优先使用自定义凭证，
  只填写起始目录 / 根文件夹 ID 时则在沿用内置应用的同时限定浏览范围。内置凭证会随安装包公开，请只使用愿意公开、权限受限的应用。
- 应用标识变化（内置应用与自定义凭证切换）会自动清除旧会话，避免令牌与当前应用不匹配。
- 凭证与访问/刷新令牌仅保存在本机钥匙串（`AfterFirstUnlockThisDeviceOnly`），请求直连 `openapi.baidu.com`、
  `pan.baidu.com` 与 `openapi.alipan.com`，不经过第三方服务器。
- 在书架右上角加号（或空书架状态）选择「从网盘导入」，浏览目录、勾选 EPUB/PDF/MOBI 后下载到临时目录，
  再复用现有导入管线入库并清理临时文件。阿里云盘可在默认空间、资源库、备份盘之间切换，并可设置根文件夹 ID（默认 `root`）；
  百度网盘 2026 年起新建应用默认只能访问 `/apps/应用名称`，可在设置中配置起始目录。
- 令牌过期时自动刷新（阿里云盘刷新令牌单次有效，刷新后覆盖保存）；仍需重新授权时提示重新登录。

## 在 GitHub 上编译

工程用 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 描述（`project.yml`），
`.github/workflows/build.yml` 会在 push / PR / 手动触发时自动执行（`xcode-27` runner，Xcode 27.3）：

1. `xcodegen generate` 生成 `InterLine.xcodeproj`（Info.plist 一并生成）
2. `xcodebuild` 以 iOS Simulator 目标、免签名方式编译（含 SPM 解析 Readium）

推送 `v*` tag（如 `v1.1.0`）会触发 `.github/workflows/release.yml`，
构建未签名 IPA 并自动发布 GitHub Release。

## 本地编译（可选）

```sh
brew install xcodegen
xcodegen generate
open InterLine.xcodeproj   # Xcode 27+，iOS 17+ 模拟器
```
