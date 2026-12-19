import Foundation
import ReadiumNavigator
import ReadiumShared
import SwiftData
import WebKit

struct TOCEntry: Identifiable {
    let id = UUID()
    let title: String
    let link: Link
    let depth: Int
}

struct Footnote: Identifiable {
    let id = UUID()
    let link: Link
    /// 注释正文 HTML（Readium 从 EPUB 中提取的 aside/section 内容）。
    let html: String
    /// 触发脚注的引用元素 HTML。
    let referrer: String?
}

@MainActor
final class ReaderViewModel: ObservableObject {
    let book: Book
    let publication: Publication
    /// CJK 注入开关切换时会重建 navigator（保留阅读位置），因此是可变的。
    @Published private(set) var navigator: EPUBNavigatorViewController

    @Published var currentLocator: Locator?
    @Published var totalProgression: Double
    @Published var chapterTitle: String?
    @Published var isChromeVisible = true
    @Published var footnote: Footnote?

    private let context: ModelContext
    private let settingsStore: ReaderSettingsStore
    private let navigationAdapter = DirectionalNavigationAdapter(animatedTransition: true)
    private var saveTask: Task<Void, Never>?
    private var tapToken: InputObservableToken?
    private var systemIsDark: Bool
    private var isSceneActive = true

    /// 本次阅读会话起点与尚未落库的累计秒数。
    private var sessionStart: Date?
    private var pendingReadingSeconds: TimeInterval = 0
    /// 短于该时长的会话不计入统计（避免误触进出一闪而过）。
    private let minimumSession: TimeInterval = 5

    /// 进度持久化防抖间隔。
    private let saveDebounce: Duration = .milliseconds(800)

    init(
        book: Book,
        publication: Publication,
        context: ModelContext,
        settingsStore: ReaderSettingsStore,
        systemIsDark: Bool
    ) throws {
        self.book = book
        self.publication = publication
        self.context = context
        self.settingsStore = settingsStore
        self.systemIsDark = systemIsDark
        currentLocator = book.locator
        totalProgression = book.totalProgression
        chapterTitle = book.locator?.title

        navigator = try EPUBNavigatorViewController(
            publication: publication,
            initialLocation: book.locator,
            config: .init(preferences: settingsStore.preferences(for: publication, systemIsDark: systemIsDark))
        )
        bind(navigator)

        book.lastOpenedAt = .now
        try? context.save()
        sessionStart = .now
    }

    /// 挂 delegate、翻页适配器与中央点击手势。
    private func bind(_ navigator: EPUBNavigatorViewController) {
        navigator.delegate = self
        // 边缘点击 / 键盘方向键翻页，优先于自定义 tap 处理。
        navigationAdapter.bind(to: navigator)
        // 点击正文中央切换工具栏。
        tapToken = navigator.addObserver(.tap { [weak self] _ in
            self?.isChromeVisible.toggle()
            return true
        })
    }

    // MARK: - 设置

    private func currentPreferences() -> EPUBPreferences {
        settingsStore.preferences(for: publication, systemIsDark: systemIsDark)
    }

    func applyPreferences() {
        navigator.submitPreferences(currentPreferences())
    }

    /// 系统外观变化（主题「跟随系统」时重新提交）。
    /// 后台期间不提交偏好，避免 WebView 在非激活状态重排；回前台时随重建一起生效。
    func updateSystemAppearance(isDark: Bool) {
        guard systemIsDark != isDark else { return }
        systemIsDark = isDark
        guard isSceneActive else { return }
        if settingsStore.settings.theme == .auto {
            applyPreferences()
        }
    }

    /// 前后台切换。回到前台时重建 navigator：iOS 在后台生成快照 /
    /// 切换外观时可能让 WKWebView 以错误尺寸重排或重载，导致页面错位、
    /// 四周出现空白。重建会使用当前视口重新排版，并保留阅读位置。
    func scenePhaseChanged(isActive: Bool) {
        let wasActive = isSceneActive
        isSceneActive = isActive
        if isActive && !wasActive {
            sessionStart = .now
        } else if !isActive && wasActive {
            finishSession()
        }
        guard isActive, !wasActive else { return }
        if let window = navigator.view.window {
            systemIsDark = window.traitCollection.userInterfaceStyle == .dark
        }
        rebuildNavigator()
    }

    /// 重建 navigator，使 CJK 注入开关对当前章节、已预加载章节和后续新章节
    /// 全部一致生效（setupUserScripts 在每个 WebView 创建时读取最新开关）。
    /// 通过 currentLocation 保留阅读位置。
    func rebuildNavigator() {
        let location = navigator.currentLocation ?? currentLocator
        guard let rebuilt = try? EPUBNavigatorViewController(
            publication: publication,
            initialLocation: location,
            config: .init(preferences: currentPreferences())
        ) else { return }
        bind(rebuilt)
        navigator = rebuilt
    }

    // MARK: - 目录

    func tableOfContents() async -> [TOCEntry] {
        let links = (try? await publication.tableOfContents().get()) ?? []
        var entries: [TOCEntry] = []
        func flatten(_ links: [Link], depth: Int) {
            for link in links {
                entries.append(TOCEntry(
                    title: link.title ?? link.url().string,
                    link: link,
                    depth: depth
                ))
                flatten(link.children, depth: depth + 1)
            }
        }
        flatten(links, depth: 0)

        // 没有目录时回退到 spine（readingOrder）。
        if entries.isEmpty {
            entries = publication.readingOrder.enumerated().map { index, link in
                TOCEntry(
                    title: link.title ?? "第 \(index + 1) 节",
                    link: link,
                    depth: 0
                )
            }
        }
        return entries
    }

    func go(to link: Link) {
        Task { await navigator.go(to: link) }
    }

    func go(to locator: Locator) {
        Task { await navigator.go(to: locator) }
    }

    func seek(toProgression progression: Double) {
        Task {
            if let locator = await publication.locate(progression: progression) {
                await navigator.go(to: locator)
            }
        }
    }

    // MARK: - 防抖进度持久化

    private func scheduleSave(of locator: Locator) {
        saveTask?.cancel()
        let delay = saveDebounce
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.persist(locator)
        }
    }

    private func persist(_ locator: Locator) {
        // Readium 3.x 官方序列化：键排序、确定性输出，适合落库。
        book.locatorJSON = try? locator.jsonData()
        if let progression = locator.locations.totalProgression {
            book.totalProgression = progression
            if progression >= 0.99 {
                if book.finishedAt == nil { book.finishedAt = .now }
            } else if progression < 0.95 {
                book.finishedAt = nil
            }
        }
        book.lastOpenedAt = .now
        try? context.save()
    }

    /// 退出阅读页 / 进后台时立即落盘，避免丢最后一段进度。
    func flushProgress() {
        saveTask?.cancel()
        saveTask = nil
        if let locator = currentLocator {
            persist(locator)
        }
        finishSession()
        persistReadingTime()
    }

    // MARK: - 阅读时长统计

    private func finishSession() {
        guard let start = sessionStart else { return }
        pendingReadingSeconds += max(0, Date().timeIntervalSince(start))
        sessionStart = nil
    }

    /// 把待落库的阅读时长累加到「当天 + 当前书籍」的 ReadingRecord。
    private func persistReadingTime() {
        guard pendingReadingSeconds >= minimumSession else {
            pendingReadingSeconds = 0
            return
        }
        let seconds = pendingReadingSeconds
        pendingReadingSeconds = 0
        let bookID = book.id
        let day = Calendar.current.startOfDay(for: .now)
        let descriptor = FetchDescriptor<ReadingRecord>(
            predicate: #Predicate<ReadingRecord> { record in
                record.bookID == bookID && record.day == day
            }
        )
        if let existing = (try? context.fetch(descriptor))?.first {
            existing.duration += seconds
            existing.bookTitle = book.title
            existing.bookAuthor = book.author
            existing.updatedAt = .now
        } else {
            context.insert(ReadingRecord(
                bookID: bookID,
                bookTitle: book.title,
                bookAuthor: book.author,
                day: day,
                duration: seconds
            ))
        }
        try? context.save()
    }
}

// MARK: - EPUBNavigatorDelegate

extension ReaderViewModel: EPUBNavigatorDelegate {
    func navigator(_ navigator: Navigator, locationDidChange locator: Locator) {
        currentLocator = locator
        chapterTitle = locator.title
        if let progression = locator.locations.totalProgression {
            totalProgression = progression
        }
        scheduleSave(of: locator)
    }

    /// 弹窗式脚注骨架：拦截 noteref 点击，用弹窗展示注释内容而不是跳转。
    func navigator(
        _ navigator: Navigator,
        shouldNavigateToNoteAt link: Link,
        content: String,
        referrer: String?
    ) -> Bool {
        footnote = Footnote(link: link, html: content, referrer: referrer)
        return false
    }

    /// 纯离线：不在阅读器内打开外部链接。
    func navigator(_ navigator: Navigator, presentExternalURL url: URL) {}

    func navigator(_ navigator: Navigator, presentError error: NavigatorError) {}

    /// 为每个 EPUB 资源 WebView 注入用户脚本（每次新 WebView 创建时调用，读取实时开关状态）。
    /// - 图片页居中：流式排版书籍始终注入；
    /// - 东亚排版 CSS：仅在开启 CJK 优化且关闭「原始排版」时注入。
    func navigator(
        _ navigator: EPUBNavigatorViewController,
        setupUserScripts userContentController: WKUserContentController
    ) {
        if book.layoutType != "fixed" {
            userContentController.addUserScript(ImageCentering.userScript())
        }
        guard settingsStore.settings.isCJKStyleEnabled else { return }
        userContentController.addUserScript(EastAsianCSS.userScript())
    }
}