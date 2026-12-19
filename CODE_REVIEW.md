# 行间 InterLine · iOS 代码审查报告

| 审查基线 | 范围 | 验证条件 |
| --- | --- | --- |
| 2026-12-19 · v1.2.9 · `1686257` | 43 个应用 Swift 文件、2 个测试文件、CJK 样式、XcodeGen 与 CI 配置 | Windows 静态审查，另用内存 ZIP 样本和翻页算法脚本交叉验证 |

**建议暂缓发布下一版，先处理共享文件误删与漫画 EPUB 导入失败。** 两项需要一起排期。当前漫画 EPUB 导入失败限制了共享条目的形成，一旦修通导入，同一文件出现在两个分区就会成为正常使用路径。应先修复删除逻辑，或与导入修复一起交付。

共列出 **16 项**，其中 P0 两项、P1 四项、P2 八项、P3 两项。优先级是本次审查建议。以下代码位置均对应上述提交，行号从 1 开始。

| 优先级 | 编号 | 主要影响 | 建议安排 |
| --- | --- | --- | --- |
| P0 | 01–02 | 误删另一分区的原书、标准 EPUB 漫画无法导入 | 发布前阻断 |
| P1 | 03–06 | 保存失败后数据不一致、备份无法补回原书、漫画进度被残缺缓存覆盖 | 与 P0 同批修复 |
| P2 | 07–14 | 阅读方向、页序、进度、时长、排版切换及大文件资源占用 | 下一轮功能修复 |
| P3 | 15–16 | 书架滚动与统计页计算成本 | 先测量，再优化 |

**证据口径。** “样本验证”和“算法验证”均为独立复现，未执行 Swift 二进制。“代码确认”表示可从当前分支和调用顺序推出结果。“待实测”表示已定位具体风险，发生频率或界面表现仍需设备验证。本机没有 Swift、XcodeGen、Xcode 或 iOS 模拟器，未运行编译、XCTest、真机测试或 Instruments。以 [README](README.md) 和应用内说明的本地阅读功能为审查边界，未把后端规划中的同步功能列为缺陷。

## P0 · 发布前处理

### 01 · 删除一本书会清掉另一分区仍在使用的文件

**代码确认，触发条件为两条记录共享同一哈希。** [BookImporter.swift](InterLine/Library/BookImporter.swift#L34-L43) 34–43 和 [ComicImporter.swift](InterLine/Comic/ComicImporter.swift#L32-L41) 32–41 按分区去重。[BookStorage.swift](InterLine/Library/BookStorage.swift#L60-L70) 60–70、107–112 则按哈希共享、删除文件。三个删除入口都无条件清理同哈希的全部扩展名、封面和漫画页缓存。

| 删除入口 | 位置 |
| --- | --- |
| 书库根目录及搜索结果 | [LibraryView.swift 323–349](InterLine/App/LibraryView.swift#L323-L349) |
| 书夹内多选 | [FolderBooksView.swift 260–275](InterLine/App/FolderBooksView.swift#L260-L275) |
| 漫画长按删除 | [ComicLibraryView.swift 81–94](InterLine/Comic/ComicLibraryView.swift#L81-L94) |

- **影响**　另一条记录仍显示在书架上，打开时缺少原书。导出全部书架时复制该文件也会失败。当前可通过恢复含两个分区条目的备份或直接构造测试数据验证，避免被 02 挡住。
- **修复**　将三个入口统一交给删除服务。先按本次删除的全部书籍 ID 提交数据变更，再检查剩余引用。原书按 `(fileHash, fileFormat)` 判断，封面按哈希判断，漫画缓存仅在没有漫画引用后清理。清理前再次确认引用，和导入、恢复串行协调。
- **验收**　为同一 EPUB 建立两个不同 ID 的条目，各自保留进度与记录。分别从三个入口删除一侧，断言另一侧仍可打开、导出，进度不变。删除最后一个引用后才回收文件。

### 02 · 漫画 EPUB 解析器按大端读取小端 ZIP 字段

**样本验证。** [EPUBImageExtractor.swift 80–135](InterLine/Comic/EPUBImageExtractor.swift#L80-L135) 用 [ComicBinaryReader.swift 5–19](InterLine/Comic/ComicBinaryReader.swift#L5-L19) 的大端方法读取 ZIP 签名、条目数、偏移、压缩方法及长度。[PKWARE ZIP 规范 §4.3.3](https://pkware.cachefly.net/webdocs/casestudies/APPNOTE.TXT) 规定这些字段采用小端序。错误发生在解压前，影响漫画分区导入及清缓存后的重建。文字书库走 Readium。

用 .NET `ZipArchive` 在内存生成含 mimetype、容器描述、OPF、导航、正文和 PNG 共 6 项的 1,371 字节样本。标准读取器能读出全部条目。按项目的移位和反向搜索算法复算，目录结束记录位置为 `-1`，实际偏移为 1,349。

| 字段 | 样本字节 | 当前大端结果 | 正确小端结果 |
| --- | --- | --- | --- |
| 本地文件头 | `50 4B 03 04` | `0x504B0304` | `0x04034B50` |
| 中央目录头 | `50 4B 01 02` | `0x504B0102` | `0x02014B50` |
| 目录结束记录 | `50 4B 05 06` | `0x504B0506` | `0x06054B50` |
| 总条目数 | `06 00` | 1,536 | 6 |

- **修复**　给 ZIP 增加专用的 `readUInt16LE` 和 `readUInt32LE`，完整替换中央目录和本地头的数值读取，保留 MOBI 的大端实现。也可复用成熟的 ZIP 读取组件。只交换三个签名常量仍会读错长度和偏移。
- **验收**　固定两个小型 EPUB 样本，分别包含存储和 Deflate 压缩的图片。断言图片数、内容、封面以及清缓存后重开均正确，另加 MOBI 样本验证大端解析未受影响。

## P1 · 保护原书与阅读数据

### 03 · 删除先清文件，数据库保存失败后无法恢复原书

**代码确认。** 01 所列三个入口均在 `context.save()` 前删除文件，获取阅读记录和保存又使用 `try?`。即使只有一本独立书籍，也可能出现保存失败后原记录还在、原书已丢失，或查询失败后遗留阅读时长。批量删除时还会按书逐次扫描整个原书目录。

- **修复**　在独立 `ModelContext` 中先获取受影响记录，统一删除记录、书籍并处理书夹关系。查询或保存失败时回滚本次操作，保留选择并显示错误。提交成功后执行 01 的引用检查和按明确路径清理，清理失败可重试。不要在共享主上下文上无条件回滚其他编辑。[Apple 对 rollback 的说明](https://developer.apple.com/documentation/swiftdata/modelcontext/rollback%28%29)涵盖该上下文的所有待提交修改。
- **验收**　分别模拟查询失败、保存失败和文件清理失败，用新上下文重查。前两种应完整保留原书、记录和封面，最后一种只留下可重试的清理工作。

### 04 · 批量导入和恢复失败后，文件与模型可能只写入一部分

**代码确认。** [BookImporter.swift 42–82](InterLine/Library/BookImporter.swift#L42-L82) 和 [ComicImporter.swift 40–112](InterLine/Comic/ComicImporter.swift#L40-L112) 只覆盖部分解析错误。漫画缓存目录创建在清理分支外，两者均未处理最终保存失败，封面写入失败也会标记为已存在。[ShelfView.swift 46–69](InterLine/App/ShelfView.swift#L46-L69) 随后使用同一上下文继续下一本。[LibraryBackup.swift 119–146、171](InterLine/Settings/LibraryBackup.swift#L119-L171) 先复制文件，后续失败没有清理本次已复制的文件。

- **影响**　可能留下占用空间的原书和缓存。若失败的插入仍在上下文中，下一本的保存可能一并提交它，导致失败汇总与书架不一致。[SwiftData 的 save 语义](https://developer.apple.com/documentation/swiftdata/modelcontext/save%28%29)是提交该上下文的待保存变更。
- **修复**　每本导入使用独立写入上下文，恢复按一次操作隔离。用临时目录准备文件，记录本次新建或替换的路径。失败时回滚模型并仅撤销本次文件变动，保护之前已存在的共享文件。封面写入成功后再置 `hasCover`，缺图可降级。
- **验收**　批量导入 A、B，令 A 保存失败、B 成功。重开后只应有 B，且统计与结果一致。恢复第二本时中断复制，核对既有文件未被改动、本次新增文件已清理。

### 05 · 原书缺失时，重新导入或恢复备份都可能跳过修复

**代码确认。** [BookImporter.swift 34–43](InterLine/Library/BookImporter.swift#L34-L43)、[ComicImporter.swift 32–41](InterLine/Comic/ComicImporter.swift#L32-L41) 命中记录即返回重复。[LibraryBackup.swift 95–116、136–146](InterLine/Settings/LibraryBackup.swift#L95-L146) 校验了备份文件，但只给新记录安装文件。已有记录因此无法利用有效备份补回原书。

- **修复**　分别判断记录和文件是否完整。相同分区与哈希命中时保留本地 ID、书签、进度和排版，原书缺失则从通过校验的副本补齐。文件存在但内容不匹配时，先在临时目录验证替换文件。结果区分“新增、修复、跳过、失败”。
- **验收**　先导出一份有效备份，再在隔离测试目录中移除本地原书并保留进度 80%。分别重导和恢复，断言可打开、只有一条记录、进度仍为 80%。再次恢复不产生副作用。
- **现有测试盲区**　[SettingsAndBackupTests.swift 72–111](Tests/SettingsAndBackupTests.swift#L72-L111) 的两个容器共用同一个磁盘根目录，恢复前原书仍存在。建议给存储层注入独立根目录，并断言目标文件的字节内容。

### 06 · 漫画缓存只剩一张图也会被当成完整书籍

**代码确认。** [ComicReaderScreen.swift 58–73](InterLine/Comic/ComicReaderScreen.swift#L58-L73) 只检查 `pageCount > 0`。[MOBIImageExtractor.swift 144–157](InterLine/Comic/MOBIImageExtractor.swift#L144-L157) 和 [EPUBImageExtractor.swift 39–54](InterLine/Comic/EPUBImageExtractor.swift#L39-L54) 在正式目录逐页写入。[ComicReaderViewModel.swift 17–30、63–79](InterLine/Comic/ComicReaderViewModel.swift#L17-L79) 据此截断当前位置、覆盖页数并计算完读状态。

- **影响**　例如原书 100 页读到第 60 页，清缓存后重建中断，只留下前 10 页。下次打开会定位到第 10 页，退出时可把进度写成 100% 并标为已读。
- **修复**　在同一文件系统的临时目录重建，完成后写入含原书哈希、提取器版本、页序和页数的清单，验证通过再替换正式目录。没有清单的旧缓存至少先比对已知页数。重建失败保留书籍状态，提供重试。
- **验收**　覆盖中途退出、缺一张中间页、空目录和正常缓存命中。缺页应重建，失败不得改变原有页码、进度和完读时间。

## P2 · 阅读体验与运行成本

### 07 · 双页模式最后一屏需要多翻一次才更新到末页

**算法验证。** [ComicReaderScreen.swift 389–421](InterLine/Comic/ComicReaderScreen.swift#L389-L421) 按跨页首尾计算下一页，并把越界目标截到末页。[ComicReaderViewModel.swift 63–79](InterLine/Comic/ComicReaderViewModel.swift#L63-L79) 只用当前索引算进度。末屏有两页时，同一画面可对应两个进度。

| 总页数 | 封面单独 | 首次到达最后一屏 | 此时进度 | 再点下一页 |
| --- | --- | --- | --- | --- |
| 6 | 否 | 第 5、6 页 | 4/5 = 80% | 仍是第 5、6 页，变为 100% |
| 7 | 是 | 第 6、7 页 | 5/6 ≈ 83.3% | 仍是第 6、7 页，变为 100% |

用 JavaScript 按 Swift 的整数除法和边界条件复算总页数 2 至 100、封面单独开关两种情况。198 种组合中 99 种出现了索引改变但展示页组相同的末屏。该数字描述枚举范围，不代表用户发生率。

- **修复**　抽取独立的页组计算逻辑。用首个可见页作为恢复锚点，用最后可见页计算已展示进度，末屏的“下一页”直接返回当前锚点。工具栏显示页码范围，切换单双页时统一换算。
- **验收**　覆盖 1、2、6、7 页及 RTL。正常翻页每次都应改变页组，到达末屏即可完读，再点下一页不触发重复保存。

### 08 · 连续纵向滚动到底后，末页可能仍未计入进度

**待实测。** [ComicReaderScreen.swift 464–506](InterLine/Comic/ComicReaderScreen.swift#L464-L506) 用 `.scrollPosition(id:anchor: .top)` 同时接收可见页和发出跳转指令，进度仅取这个 ID。[Apple 对滚动锚点的说明](https://developer.apple.com/documentation/swiftui/view/scrollposition%28id%3Aanchor%3A%29)指出锚点会影响可见项选择和程序滚动位置。末页比视口短时，滚到底仍可能有上一页占据顶部。

- **修复**　区分恢复锚点、用户主动跳转与到底状态。用末页底边相对视口的位置判断是否读到末尾，保留原有顶部锚点用于重开，避免把到底事件再写回滚动指令。iOS 17 可用命名坐标空间和几何偏好值测量。
- **验收**　在小屏 iPhone 和横屏 iPad 上用末页较短、末页超长及整本不足一屏的样本测试。拖到底、松手、退出、重开后对比当前页和完读状态，确认无自动回跳。

### 09 · 将书籍语言当作用户偏好，可能覆盖 EPUB 指定的翻页方向

**代码与依赖源码确认。** [ReaderSettings.swift 133–145](InterLine/Reader/ReaderSettings.swift#L133-L145) 显式传入 `language: publication.metadata.language`，未指定 `readingProgression`。[Readium 3.11.1 的 EPUBSettings 102–134、269–277 行](https://github.com/readium/swift-toolkit/blob/3.11.1/Sources/Navigator/EPUB/Preferences/EPUBSettings.swift#L102-L134) 会优先从用户语言偏好推断方向，其次才读书内方向。若语言推断为 LTR，书内显式 RTL 会被覆盖，也会影响[中日韩竖排判断](https://github.com/readium/swift-toolkit/blob/3.11.1/Sources/Navigator/EPUB/Preferences/EPUBSettings.swift#L269-L277)。

- **修复**　用户没有手动指定语言和方向时，省略 `language` 参数，让 Readium 从出版物读取语言和方向。保留显式覆盖入口时，将其与默认值分开存储。
- **验收**　准备相同语言、不同 `page-progression-direction` 的两本日文 EPUB。检查最终导航设置、左右热区和竖排表现，再用普通中文横排书回归。

### 10 · 漫画 EPUB 以路径排序，可能把装饰图当正文或打乱页序

**代码确认，需先修复 02。** [EPUBImageExtractor.swift 26–62](InterLine/Comic/EPUBImageExtractor.swift#L26-L62) 收集所有支持扩展名的图片后按路径排序，[ComicImporter.swift 72–79](InterLine/Comic/ComicImporter.swift#L72-L79) 取第一张作封面。纯图片包可能符合这个约定，但 [EPUB 3.3 §5.7.1](https://www.w3.org/TR/epub-33/#sec-spine-elem) 以 spine 确定默认阅读顺序。正文先引用 `B.jpg` 再引用 `A.jpg` 时，当前算法会反排，未引用的图标也会混入。

- **修复**　优先按 Readium 的 `readingOrder` 遍历章节，解析正文和 SVG 引用，按出现顺序建立页清单。封面优先使用出版物标注。只有无法取得有效阅读顺序的图片包才回退到文件名排序。页序算法升级时同步更新缓存版本。
- **验收**　用逆文件名页序、未引用缩略图、重复使用同一幅图和独立封面的样本核对页序、总页数与封面。

### 11 · 漫画未计入阅读时长，跨午夜的文字阅读全部记在次日

**代码确认。** [StatsView.swift 6–45、65–73](InterLine/Stats/StatsView.swift#L6-L73) 汇总所有书籍，时长和月历依赖 `ReadingRecord`。[ComicReaderViewModel.swift 46–80](InterLine/Comic/ComicReaderViewModel.swift#L46-L80) 仅保存进度。文字阅读在 [ReaderViewModel.swift 321–358](InterLine/Reader/ReaderViewModel.swift#L321-L358) 将累积秒数统一记到保存当天。

- **影响**　只读漫画可能出现已读数量增加、累计时长仍为零。23:55 连续读到次日 00:10，当前逻辑把 15 分钟全部记给次日，影响月历、阅读天数和平均时长。
- **修复**　两种阅读器共用会话计时服务，进入前台开始，失活或退出结算，同一段只结算一次。先判断整段是否达到最短时长，再按本地日历的下一日边界切分，按书籍和日期累计。若产品只统计文字书，应统一指标范围并说明。
- **验收**　注入可控时钟，验证上述场景分别记 5 和 10 分钟。漫画阅读 60 秒后退出应新增 60 秒，后台停留不计时，连续失活和退出不重复累计。

### 12 · 进度和时长保存失败时，界面仍按成功退出

**代码确认。** [ReaderViewModel.swift 295–318、330–358](InterLine/Reader/ReaderViewModel.swift#L295-L358) 把 `try? locator.jsonData()` 直接赋给现有位置，序列化失败会将其设为 nil。待写入秒数在查询和保存前已清零，查询出错又会走新建记录路径。[ComicReaderViewModel.swift 63–79](InterLine/Comic/ComicReaderViewModel.swift#L63-L79) 同样忽略保存错误。

- **修复**　先完成序列化，再更新模型。将查询失败与查询为空分别处理。为待保存的会话保留唯一标识和原始时间段，成功后再移除，重试前回滚失败的增量，避免重复入账。主动返回时提示保存失败并提供重试，后台失败留待恢复时处理。可参考已有的[书签保存错误处理](InterLine/Reader/ReaderViewModel.swift#L221-L235)。
- **验收**　模拟序列化、查询和保存分别失败，再恢复成功。旧位置可用、新位置最终落盘、同一会话时长只累计一次。通过新上下文读取结果，避免仅断言当前内存对象。

### 13 · 每次短暂失活都重建阅读器，旧回调缺少来源检查

**待实测。** [ReaderScreen.swift 87–109](InterLine/Reader/ReaderScreen.swift#L87-L109) 将所有非活跃状态合并处理。[ReaderViewModel.swift 137–164、365–372](InterLine/Reader/ReaderViewModel.swift#L137-L164) 在重新活跃时重建导航器，接收位置变化时未确认来源是否仍为当前实例。拉开再关闭控制中心也可能触发重建。若旧实例延迟报告位置，可能覆盖新位置并安排一次保存。

- **修复**　保留失活时立即保存的行为，单独追踪是否真正进入后台。仅在需要恢复布局时重建，替换前解除旧代理、清理观察和待处理导航请求，位置回调按当前实例或代次过滤。
- **验收**　记录导航器创建次数。短暂失活不应无条件重建，真正回前台仍需检查原先的 WebView 错位问题。快速切换 CJK 和字体后模拟旧回调，断言当前页与重开位置一致。

### 14 · 大图漫画导入同时持有整包和所有解压图片

**代码确认，峰值待测。** [EPUBImageExtractor.swift 26–54、139–150](InterLine/Comic/EPUBImageExtractor.swift#L26-L54) 一次性读取原书，收集全部图片数据后才排序、写盘。切到后台任务只能转移执行位置。另见 [ComicImporter.swift 20–21、70–79、115–130](InterLine/Comic/ComicImporter.swift#L70-L130)，封面读取、绘制缩放和 JPEG 编码位于主执行器。

- **修复**　先排列条目元数据，再逐页读取、解压并写入 06 的临时目录，及时释放每页缓冲区。使用 ImageIO 按目标尺寸生成封面缩略图，在后台完成文件处理，主执行器只提交模型和界面状态。
- **验收**　修复 02 后，在同一设备上比较 50 页与 500 页同分辨率样本。用 Allocations 和 Time Profiler 记录峰值内存、主线程耗时、导入时间及进度刷新，确认不再常驻整本解压图片。

## P3 · 先测量再优化

### 15 · 书架在 SwiftUI 计算视图时同步读取封面

**待实测。** [LibraryView.swift 431–435](InterLine/App/LibraryView.swift#L431-L435) 和 [ComicLibraryView.swift 140–144](InterLine/Comic/ComicLibraryView.swift#L140-L144) 在构建视图时调用 [BookStorage.swift 50–52](InterLine/Library/BookStorage.swift#L50-L52) 的文件加载方法。滚动、搜索及多选刷新可能重复读取同一文件。

- **修复**　复用 [FolderCover.swift 80–109](InterLine/App/FolderCover.swift#L80-L109) 仅传哈希给异步任务的思路。按哈希和目标像素尺寸缓存缩略图，使用 `.task(id:)` 加载，取消后丢弃过期结果。封面替换时使缓存失效。
- **验收**　在 500 本带封面的书架快速滚动、搜索和切换列表，比较主线程文件读取次数和卡顿，检查单元复用后没有错图。

### 16 · 月历每个日期都重复过滤全部历史记录

**代码确认，耗时待测。** [StatsView.swift 27–45、132–134、216–250](InterLine/Stats/StatsView.swift#L216-L250) 多次计算总时长、天数和当月汇总，每个日期格又过滤所有记录并排序。若有 10,000 条历史记录，完整计算 31 个日期格约执行 31 万次记录筛选，尚未计入排序和汇总。

- **修复**　按月份范围查询月历数据，按本地自然日一次分组，复用每日时长、条数及最长的两本书。全局累计和日均值单独计算，在记录改变时更新。避免将同一聚合放入每个格子的计算属性。
- **验收**　用 10,000 条跨年记录对照优化前后的翻月耗时，核对闰日、空月份、每天超过两本书以及跨月阅读的总数和时长。

## 建议的回归顺序

现有 [SettingsAndBackupTests](Tests/SettingsAndBackupTests.swift) 和 [ShelfTests](Tests/ShelfTests.swift) 共 11 个测试方法，覆盖设置兼容、临时副本、批量失败、备份、排序、书夹封面和搜索。[构建工作流 45–54](.github/workflows/build.yml#L45-L54) 已运行 `InterLineTests` 方案，可直接在现有测试目标中补充下表用例。

| 顺序 | 测试范围 | 通过条件 |
| --- | --- | --- |
| 1 | 独立存储根目录、共享引用、删除与保存失败（01、03–05） | 未选中的书始终可读，失败可重试，干净目标目录能完整恢复 |
| 2 | 标准 EPUB、页序与不完整缓存（02、06、10） | 正常导入、清缓存重开、残缺缓存重建后页序一致，失败不写坏进度 |
| 3 | 页组计算、方向与会话计时（07、09、11–12） | 翻页不重复，方向遵循书内配置，跨日拆分准确，重试不重复计时 |
| 4 | iOS 17 与较新系统的 iPhone、iPad（08、13–16） | 核对末页、横竖屏、失活恢复、字体与 CJK 切换，留存性能对照数据 |

**交付建议。** 第一批先完成 01–06 的自动化回归，并用同一份 EPUB 做一次完整流程。分别导入两个分区，删除一侧，打开剩余条目，导出备份，恢复到全新目录，再清缓存重开。这个流程同时验证原书所有权、文件复制、页源重建和进度保留。


## v1.2.10 修订记录

保留以上原始审查结论。以下为实施状态，自动化结果以 GitHub Build 为准，未进行真机或 Instruments 测量。

| 编号 | 代码处理 | 验证及剩余边界 |
| --- | --- | --- |
| 01、03 | 三处入口共用删除服务，独立上下文先提交、再按格式和分区检查引用，清理失败持久化重试 | 共享 EPUB、保存失败、剩余条目导出及最后引用清理回归 |
| 02 | ZIP 专用小端读取，保留 MOBI 大端方法 | 存储与 Deflate EPUB、端序回归 |
| 04 | 导入逐本独立上下文，原书、封面和缓存记录本次变更，保存失败回退 | 注入漫画导入与恢复提交失败，确认无模型或文件泄漏 |
| 05 | 已有记录重导和恢复均校验原书，必要时修复，保留进度和 ID | 独立目标目录、删除原书后恢复和重导回归 |
| 06 | 临时目录生成页清单，验证后安装，旧目录在完成前保留 | 缺中间页、缓存重建回归，失败不创建阅读模型 |
| 07 | 独立 ComicSpread，锚点使用首个可见页、进度使用最后可见页 | 枚举 1 至 100 页和封面开关，无重复末屏 |
| 08 | 底边几何判断到底，顶部锚点仍用于恢复 | 小屏与横屏设备末页手势待实测 |
| 09 | 移除默认语言覆盖 | RTL 样本导入可验证，实际竖排与热区待真机回归 |
| 10 | OPF spine、XHTML/SVG 引用顺序，支持重复引用、排除未引用图片 | 合成 EPUB 样本回归 |
| 11、12 | 共用 ReadingSession，跨日切分，成功后清除待提交时长，保存失败恢复本次增量并提示 | 可控时间、重复结算、保存失败及重试回归，进程在失败后被系统终止仍可能丢失尚未提交的内存会话 |
| 13 | 真正后台后才重建，解除旧代理并过滤旧位置回调，取消待处理任务 | 控制中心、字体/CJK 快速切换与后台 WebView 布局待真机回归 |
| 14 | EPUB 映射原包、逐页解压写盘，ImageIO 缩略图在异步任务生成 | 单页设置解压大小上限，50/500 页峰值和导入耗时尚未测量，MOBI 仍保留原有记录扫描方式 |
| 15 | 文字、漫画和书夹共用异步封面缓存，按像素尺寸区分 | 500 本书的 Instruments 对照尚未进行 |
| 16 | 全局累计及当月每日分组每次视图更新集中计算，各日期格不再重复扫描 | 尚未改成数据库月份范围查询，10,000 条记录的耗时对照尚未进行 |

### 用户报告的文件选择器问题

移除内嵌在 SwiftUI sheet 中的文档选择器和 onDismiss 队列依赖，改为 UIKit 从当前窗口展示并立即交付选中文件。允许文件提供器仅标为 data 的文件进入选择，随后由导入器按格式校验。应用声明支持原位打开，默认使用复制模式，长按加号菜单提供原位导入。文件提供器的灰色打开按钮属于系统界面行为，本机无法模拟用户的真机提供器，需确认这一改动是否解决原场景。

[Apple 文件选择器打开与复制模式说明](https://developer.apple.com/documentation/uikit/uidocumentpickerviewcontroller/init(foropeningcontenttypes:ascopy:))
