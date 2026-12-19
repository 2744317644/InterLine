# 行间 · 纯本地 iOS EPUB 阅读器

离线优先，仅支持本地导入（`.fileImporter` 替代的 UIKit 文档选择器 + 「用其他应用打开」）。
无登录、无网络请求、无 CloudKit、无后端同步代码。

- 显示名：行间
- 英文名：InterLine
- Bundle ID：`com.interline`

## 阅读核心（Readium Swift Toolkit 3.11.1，SPM 精确锁版本）

- EPUB 2/3 解析（`AssetRetriever` + `PublicationOpener`）
- 封面提取（`coverFitting`，JPEG 存沙盒）与 SHA-256 本地去重「秒传」（重复导入轻提示，自动清理沙盒临时文件）
- 目录跳转（`tableOfContents`，无目录时回退 spine）
- 横滑分页 / 连续滚动（`scroll` preference + `DirectionalNavigationAdapter`，边缘点击翻页带动画）
- 主题（跟随系统/浅/米黄/深）、字号、字体、行距、页边距、「原始排版」开关（`publisherStyles`）
- 插画页（纯图片章节）水平垂直居中；回到前台重建 navigator 防止版面错位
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
├── UI/           自适应 Liquid Glass 样式（iOS 26+ glassEffect，旧系统材质回退）
└── Resources/    cjk.css、Assets
```

## 统计与设置

- 统计页：书籍数量、在读书籍、已读书籍、笔记数量、累计时间、平均时间；
  月历按天展示当天阅读过的书籍，支持月份切换并高亮今天。
- 阅读时长在阅读页内按「书籍 + 天」累计落库（ReadingRecord），进度达到 99% 记为已读完。
- 设置页复用阅读设置表单并展示版本信息；iOS 26+ 使用 Liquid Glass 与悬浮胶囊标签栏，
  旧系统回退为系统材质与标准标签栏。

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
