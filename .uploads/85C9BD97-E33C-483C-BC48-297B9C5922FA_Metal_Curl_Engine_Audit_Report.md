# InterLine Metal 卷页引擎审查与修复报告

基于 `2744317644/InterLine`（`main` 分支 `781a73f`）完整源码审查，定位出导致真机不跟手、高进度穿模、RTL 错页及拖拽闪回的 **4 项 P0 高危根因**、**4 项 P1 竞态与色彩隐患**及若干 **P2 管线清理项**。全部修复已整理至复核通过的补丁文件 `fix-metal-curl-engine.patch`（3 个文件，`+287 / -71` 行），并补齐 5 项 `CurlEngineTests` 回归测试。

## 1. 全量问题矩阵

| 级别 | 缺陷项与源码位置 | 真机表现症状 | 根因定位与修复策略 |
| :--- | :--- | :--- | :--- |
| **P0-1** | 手势 `pt` 与渲染 `px` 混用（`MetalCurlPager.swift` L520–577） | 3x 屏捏下页角误判上页角；折痕不跟手；甩页极难触发 | `UIPanGestureRecognizer` 返回点坐标（pt），却直接与像素级 `drawableSize`（px）做运算，甩页阈值 `vx > 0.9` 被放大 2–3 倍。新增 `pixelPoint` 与 `normalizedSwipeVelocity` 统一换算到像素空间。 |
| **P0-2** | RTL 逻辑/物理槽位双重翻转（`MetalCurlPager.swift` L286–298, L510, L777, L815） | RTL / 竖排书籍翻页后页面回跳、闪现错误页或长期缺邻居 | `ReaderViewModel` 与 `PageCurlPager` 均约定 `next/previous` 为逻辑顺序，而 `MetalCurlPager` 内部二次按 `isRTL` 翻转。统一收敛为纯逻辑槽位，`isRTL` 仅映射物理方向与页角。 |
| **P0-3** | 取消手势提前清空 `curlForward`（`MetalCurlPager.swift` L592, L776） | 前翻拖拽被来电或系统手势打断，回弹期间底层闪现成上一页 | `.cancelled/.failed` 立即置空 `curlForward`，导致 `render()` 回退为 `false`。修复为保留方向至回弹弹簧在 `stepFrame` 收敛后再清空。 |
| **P0-4** | Shader `phi` 无上界与透字拉丝（`MetalCurlPager.swift` L881, L929） | 大跨度卷页出现多圈自穿模条纹；斜折痕靠近页边拉出长条彩带 | `phi = b / r` 超过 π 后法向反复翻转。改为 `0 <= phi <= π` 圆柱 + `phi > π` 切线平铺背面；透字坐标 `muv` 超出 `[0, 1]` 直接回退纸色；底层页改用 `flatDepthState` 禁写深度防 Z-Fighting。 |
| **P1-5** | 异步 `setCurrent` 打断拖拽（`MetalCurlPager.swift` L212–224） | 预捕获刚完成瞬间开始拖页，页面被强行打回平铺静止态 | 新增 `pendingCurrentView` / `hasPendingCurrent`，拖拽或手势回弹期间暂存新快照，待 `target == 0` 收敛或无邻居松手后补应用。 |
| **P1-6** | 弹簧动画大初速度超调（`MetalCurlPager.swift` L655–674） | 快速甩页收尾时页角短暂跳出边界、局部闪烁 | 积分后将 `progress` 钳制在 `[0, 1]`，触及边界时归零外向速度，保证 `fingerPath` 始终位于有效视口内。 |
| **P1-7** | `canvasColor` 灰度/P3 分量误读（`MetalCurlPager.swift` L710, L762） | 纯白/纯黑等 2 分量灰度色或 Display P3 背景清屏偏色 | 提取 `rgbaComponents(of:)`，统一通过 `getRed` / `getWhite` 安全读取标准 sRGB RGBA，并覆盖 `render`、`makeUniforms` 与 `debugRenderFrame`。 |
| **P1-8** | 无效 DisplayLink 与边缘手势冲突（`MetalCurlPager.swift` L535, L615） | 起手多跑一帧空转；边缘侧滑返回与卷页手势同时抢占 | 移除 `.began` 中无意义的 `startDisplayLink()`；在 `shouldRecognizeSimultaneouslyWith` 中显式拒绝 `UIScreenEdgePanGestureRecognizer`，保留工具栏收起手势并发。 |
| **P2** | 管线清理与注释同步（3 处文件细节） | 长动画看门狗误杀、顶点缓冲冗余与像素取整抖动 | 看门狗改为 `max(1.5, duration + 0.5)`；去除冗余 UV 属性与未用 `backTex`；`layoutSubviews` 用 `round` 整数像素对齐；同步 `ReaderViewModel` L506 注释（4 次 → 8 次）。 |

## 2. 关键根因深度解析

### 2.1 坐标系错配（`pt` vs `px`）
在 2x/3x Retina 屏幕上，`drawableSize` 是 `bounds.size * scale`，但 `handlePan` 直接用点坐标计算角点分区（`point.y < size.y / 2`）、折痕距离 `length(curlCorner - finger)` 以及归一化甩页速度 `vx`：
- 3x 屏上 `point.y < size.y / 2` 几乎永远为真，捏右下角容易被误判为捏右上角。
- `vx` 分母放大 `scale` 倍，导致原本设计为 `0.9` 屏宽/秒的甩页阈值在 2x/3x 屏上实际需要 `1.8` / `2.7` 屏宽/秒的手速。
- **修复**：引入 `MetalCurlPager.pixelPoint(_:bounds:drawableSize:)` 与 `MetalCurlPager.normalizedSwipeVelocity(_:normal:bounds:drawableSize:)`，在 1x/2x/3x 屏下保持完全一致的归一化坐标与速度响应。

### 2.2 Shader `phi > π` 分段建模与透字越界保护
原顶点着色器对所有 `b > 0` 顶点直接计算 `phi = b / r`、`z = r * (1 - cos(phi))`、`normal = float3(nDir * sin(phi), cos(phi))`，当 `b > πr` 时纸张继续绕筒多圈回卷，法向 `z` 分量正负交替翻转产生花屏条纹。

修复后的分段公式在 `phi = π` 处保持位置与一阶导数连续（C¹）：
- **`0 < phi <= π`（圆柱卷曲段）**：`wp = origin + dDir * a + nDir * (r * sin(phi))`，`z = r * (1 - cos(phi))`，`normal = float3(nDir * sin(phi), cos(phi))`。
- **`phi > π`（背面切线平铺段）**：`extra = b - π * r`，`wp = origin + dDir * a - nDir * extra`，`z = 2 * r`，`normal = float3(0, 0, -1)`，`shade = 1.0`。

同时在片元着色器中：
- 对背面反射坐标 `muv = (pixel - 2 * b * nDir) / viewport` 增加 `[0, 1]` 越界检查，越界时直接输出纯纸色 `u.paper.rgb`，消除 `clamp_to_edge` 引起的边缘拖影。
- 底层邻页绘制切换为 `flatDepthState`（`depthCompareFunction = .always`、`isDepthWriteEnabled = false`），彻底消除与当前页平铺区在 `zNdc = 1.0` 处的 Z-Fighting 隐患。

### 2.3 槽位语义统一与状态机防竞态
对照 `ReaderViewModel.swift`（`refreshCurlSnapshots`、`finishCurlPrefetch`）与 `PageCurlPager.swift` 确认：宿主层始终按**逻辑阅读顺序**调用 `setNext`（`goForward`）与 `setPrevious`（`goBackward`）。
- 移除 `MetalCurlPager` 在 `targetTexture`、`rotate(forward:)`、`render()` 和 `debugRenderFrame` 中的二次 `isRTL` 翻转，使其与宿主契约完全一致。
- 手势 `.cancelled`/`.failed` 期间保留 `curlForward` 直至回弹弹簧结束；拖拽或回弹期间到达的异步 `setCurrent` 暂存到 `pendingCurrentView`，交互结束后再应用。

## 3. 补丁复核与回归测试覆盖

补丁已基于 `main`（`781a73f`）在洁净工作树上通过 `git apply --check --verbose` 校验，并核对了 `progress = 0 / 0.5 / 0.92 / 1.0` 下的几何投影占比。`Tests/CurlEngineTests.swift` 新增 5 项回归用例：

| 新增测试方法 | 守护缺陷 | 验证重点 |
| :--- | :--- | :--- |
| `testCoordinateScaleInvarianceAcrossScreenScales` | P0-1 | 1x / 2x / 3x 屏下归一化像素点与甩页速度 `vx` 完全一致 |
| `testRTLRotateMaintainsLogicalSlots` | P0-2 | `isRTL = true` 连续前翻/后翻，`needsNext`/`needsPrevious` 与渲染帧颜色精确匹配 |
| `testCancelDragPreservesForwardAndDefersSetCurrent` | P0-3 / P1-5 | 拖拽中 `setCurrent` 延迟暂存，取消回弹期间 `curlForward` 不被提前清空 |
| `testCanvasColorRGBAHandlesGrayscaleAndDisplayP3` | P1-7 | `.white`、`.black`、`white: 0.25` 与 Display P3 颜色均返回准确 RGBA |
| `testHighProgressCurlRendersWithoutWrapStriping` | P0-4 | `progress = 0.92` 下底层蓝页占比 > 70%，正面红页无回卷穿模（< 15%） |

## 4. 本地应用与真机验证清单

1. **创建修复分支并应用补丁**
   ```bash
   git checkout -b fix/metal-curl-engine
   git apply fix-metal-curl-engine.patch
   ```
2. **运行单元测试**：在 Xcode 或 `xcodebuild` 中执行 `CurlEngineTests`（共 9 个用例），确认全部通过并检查 `curl-p50` / `curl-p100` 截图附件无条纹或边缘拉丝。
3. **3x 真机手感冒烟**：分别测试右下角/右上角慢拖、轻甩翻页、大跨度斜折痕拖拽，以及拖拽中途呼出控制中心触发 `.cancelled` 回弹。
4. **RTL 与主题复测**：使用竖排或 RTL EPUB 连续前后翻页确认槽位无错位，并在纯黑/护眼纸色主题下核对清屏与背面透字观感。

## 5. 相关源码参考

- `InterLine/Reader/MetalCurlPager.swift`（`main` `781a73f`）
- `InterLine/Reader/PageCurlPager.swift`
- `InterLine/Reader/ReaderViewModel.swift`
- `Tests/CurlEngineTests.swift`
