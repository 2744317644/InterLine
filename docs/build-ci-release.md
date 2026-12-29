# 构建、测试、CI 与发版流程

> **返回总文档**：[DEVELOPMENT.md](../DEVELOPMENT.md)

本文档说明 XcodeGen 工程管理、单元测试与回归截图测试体系、GitHub Actions CI/CD 流水线以及标准发版操作步骤。

---

## 1. 本地与云端工程生成（`project.yml`）

工程完全由 [XcodeGen](../project.yml) 声明式管理，自动扫描 `InterLine/` 与 `Tests/` 下的全部源文件：
- **新增或删除 `.swift` 文件后无需手动维护 `.xcodeproj`**；`docs/` 目录不在 `sources` 列表内，不进入 App 打包体积。
- 最低系统版本为 `iOS 17.0`，Readium Swift Toolkit 精确锁定 `3.11.1`。
- 本地生成并打开工程：
  ```sh
  brew install xcodegen
  xcodegen generate
  open InterLine.xcodeproj   # Xcode 27+，iOS 17.0+ 模拟器或真机
  ```

---

## 2. 测试体系（`Tests/`）

凡涉及纯业务逻辑、解析器、布局几何或状态持久化改动，必须补充或更新对应 `XCTest` 用例：

| 测试文件 | 覆盖范围 |
| --- | --- |
| `SettingsAndBackupTests.swift` | 阅读/漫画偏好编解码、全局 ProMotion 刷新率锁、漫画目录网格几何、`applyCanvasColor` 浮层保护、`LibraryBackup` 整库备份恢复、`SettingsSearchIndex` 搜索索引、Bangumi 书名清洗与 infobox 解析。 |
| `CurlEngineTests.swift` | Metal 卷页 shader 运行时编译、64×64 纯白检测、前/后翻实体书脊离屏帧渲染、坐标与速度缩放不变性、RTL 轮转、拖拽中断与弹簧提交交接、点击高度倾角映射、`applyPreferences` 视觉变更快照失效与 WebView 加载时序门。 |
| `BookMetadataTests.swift` | 书籍元数据草稿与原子化修改回滚。 |
| `ShelfTests.swift` / `ShelfCardLayoutTests.swift` / `CoverColorTests.swift` | 书架排序/筛选/搜索、卡片排版与封面取色算法。 |
| `ComicFolderAndContentsTests.swift` | 漫画多格式解包、目录页序、分页/条漫布局与系列管理。 |
| `EPUBCoverNavigationTests.swift` / `EPUBImportDiagnosticsTests.swift` / `PublisherPanelTests.swift` / `ReaderBackendReviewTests.swift` | EPUB 解析、导入诊断、封面导航、彩底延伸与 Readium 后端逻辑。 |
| `ReaderTapZonesTests.swift` | 3×3 点击热区与自定义行高/列宽比例映射。 |
| `CloudDriveTests.swift` | 百度网盘 / 阿里云盘协议解码、内置与自定义凭证切换逻辑。 |
| `ReaderPanelTests.swift` | 真实模拟器加载 `ReaderSettingsFlow`（浅色/深色 × 半屏/展开两档高度），验证 sheet 高度比例并导出 `reader-panels` 截图制品。 |
| `ReviewRegressionTests.swift` / `UIReviewP1Tests.swift`–`UIReviewRemainingTests.swift` | 历史审查修复与 UI 回归保护用例。 |

---

## 3. GitHub Actions CI/CD（`.github/workflows/`）

### 3.1 持续集成（`build.yml`）
- **触发条件**：推送至 `main`、发起 PR 或手动触发（`xcode-27` runner，Xcode 27.3）。
- **执行步骤**：`xcodegen generate` → 选取可用 iPhone 模拟器 → `xcodebuild build-for-testing`（无签名）→ `xcodebuild test-without-building` 全量单测 → `xcresulttool` 导出 `reader-panels`（含阅读面板与卷页离屏帧截图）制品。
- **队列超时处理**：若 macOS runner 队列拥挤触发约 15 分钟超时（表现为 job `steps == 0` 且结论为 `failure`），属平台调度排队超时而非代码故障，直接 `gh run rerun <id>` 重跑即可。
- **纯文档提交**：仅修改 `.md` 或 `docs/` 资源时，可在推送后取消冗余的 `Build` 队列以免占用代码构建/发版 runner。

### 3.2 标准发版流程（`release.yml`）
> **硬性约束**：打标签发版前，最新代码提交对应的 `Build` 工作流必须**全绿通过**（编译 + 全量单测），不得跳过测试直接发版。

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
