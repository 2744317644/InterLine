# 构建、测试、CI 与发版流程

> **返回总文档**：[DEVELOPMENT.md](../DEVELOPMENT.md)

本文档说明 XcodeGen 工程管理、单元测试与回归截图测试体系、GitHub Actions CI/CD 流水线以及标准发版操作步骤。

---

## 1. 本地与云端工程生成（`project.yml`）

工程完全由 [XcodeGen](../project.yml) 声明式管理：App target（`InterLine`）的 `sources` 仅扫描 `InterLine/`，独立的单元测试 target（`InterLineTests`，`bundle.unit-test`）扫描 `Tests/`，两者分别自动纳入对应 target：
- **新增或删除 `.swift` 文件后无需手动维护 `.xcodeproj`**；`Tests/` 与 `docs/` 均不在 App target 的 `sources` 列表内，不会进入 App 安装包体积。
- 最低系统版本为 `iOS 17.0`，Readium Swift Toolkit 精确锁定 `3.11.1`。
- 本地生成并打开工程：
  ```sh
  brew install xcodegen
  xcodegen generate
  open InterLine.xcodeproj   # Xcode 27+，iOS 17.0+ 模拟器或真机
  ```

---

## 2. 测试体系（`Tests/`，按模块一对一对应）

`Tests/` 按业务模块一一对应拆分为 9 个核心测试套件与 1 个公共固件（`EPUBFixture.swift`）。凡涉及业务逻辑、解析器、几何、持久化或交互状态机改动，必须补充或更新对应模块的 `XCTest` 用例：

| 测试文件 | 对应代码模块 | 覆盖范围 |
| --- | --- | --- |
| `LibraryAndShelfTests.swift` | `InterLine/App/` & `Packages/Sources/InterLineCore/` | 书架排序/筛选/搜索/卡片布局、封面取色、书籍元数据编辑、系列管理、Bangumi 刮削与原子入库/删除/批量重试。 |
| `EpubReaderTests.swift` | `Packages/Sources/EpubFeature/Reader/Engine/` | EPUB 封面导航与繁中阅读方向、出版商彩底与装帧保护、章节分页测算、目录折叠与索引、`applyCanvasColor` iOS 26 浮层防遮挡。 |
| `CurlEngineTests.swift` | `Packages/Sources/CurlEngine/` | Metal shader 运行时编译、64×64 纯白检测、实体书脊前/后翻离屏渲染、缩放不变性、RTL 轮转、弹簧交接、点击高度倾角、`applyPreferences` 视觉失效、空闲透传显隐、漫画缩放拖拽门槛与漫画快照合成。 |
| `ReaderControlsTests.swift` | `Packages/Sources/EpubFeature/Reader/Controls/` | 真实模拟器加载 `ReaderSettingsFlow` 导出 `reader-panels` 截图、阅读主题/排版/字距/进度单位/自动翻页/单书覆盖与 HUD 留白模型。 |
| `ComicReaderTests.swift` | `Packages/Sources/ComicFeature/` | PDF/MOBI/EPUB 多格式解包与诊断、自动裁白边、分页/条漫/对开/胶片条/UIKit 目录网格几何、漫画阅读状态与翻页效果（滑动/卷页/无动画）编解码。 |
| `UIToolkitTests.swift` | `Packages/Sources/InterLineCore/` | 九宫格点击热区、自定义行高/列宽比例条、漫画独立热区覆盖、全局 ProMotion 刷新率锁与 `AppConfigStore` 键注册表/短路写入一致性。 |
| `SettingsAndStatsTests.swift` | `InterLine/Settings/` & `InterLine/Stats/` | `LibraryBackup` 整库备份与恢复（含 `reloadDefaults` 刷新回调契约）、EPUB 带元数据导出、`SettingsSearchIndex` 全文搜索、阅读会话跨零点拆分与月历图表统计。 |
| `CloudDriveTests.swift` | `Packages/Sources/RemoteSources/Cloud/` | 百度网盘 / 阿里云盘 OAuth 协议、令牌刷新、内置与自定义凭证优先级、文件大小汇总与下载测速。 |
| `WebDAVTests.swift` | `Packages/Sources/RemoteSources/WebDAV/` | WebDAV 目录解析与下载、双向进度合并、远端偏好同步与整库恢复后 `reloadDefaults` 回调链路。 |
| `EPUBFixture.swift` | 公共固件 | 内存合成流式/图片/繁中 EPUB 测试样本，供多个测试套件共用。 |

---

## 3. GitHub Actions CI/CD（`.github/workflows/`）

### 3.1 持续集成（`build.yml`）
- **触发条件**：推送至 `main`、发起 PR 或手动触发（`xcode-27` runner，Xcode 27.3）。
- **执行步骤**：`xcodegen generate` → 选取可用 iPhone 模拟器 → `xcodebuild build-for-testing`（无签名）→ `xcodebuild test-without-building` 全量单测 → `xcresulttool` 导出 `reader-panels`（含阅读面板与卷页离屏帧截图）制品。
- **队列超时处理**：若 macOS runner 队列拥挤触发约 15 分钟超时（表现为 job `steps == 0` 且结论为 `failure`），属平台调度排队超时而非代码故障，直接 `gh run rerun <id>` 重跑即可。
- **纯文档提交**：仅修改 `.md` 或 `docs/` 资源时，可在推送后取消冗余的 `Build` 队列以免占用代码构建/发版 runner。

### 3.2 标准发版流程（`release.yml`）
> **硬性约束（由发版人人工确认）**：打标签发版前，最新代码提交对应的 `Build` 工作流必须**全绿通过**（编译 + 全量单测），不得跳过测试直接发版。`release.yml` 本身只执行 archive、打包 IPA 与创建 Release，既不重复运行单测，也不自动查询 `Build` 工作流的结论。

1. 在 [project.yml](../project.yml) 中递增 `MARKETING_VERSION`（例如 `"1.3.32"`）。
2. 在 `.github/release-notes/vX.Y.Z.md` 编写简洁面向用户的中文更新日志与 GitHub `compare` 链接。
3. 提交版本变更并打标签推送：
   ```sh
   git add project.yml .github/release-notes/vX.Y.Z.md
   git commit -m "chore: 发布 vX.Y.Z"
   git tag vX.Y.Z
   git push origin main vX.Y.Z
   ```
4. `.github/workflows/release.yml` 自动归档未签名包 `InterLine-X.Y.Z-unsigned.ipa` 并发布至 GitHub Releases（可顺手取消该版本提交在 `main` 上触发的冗余 `Build`）。
