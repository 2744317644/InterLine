import Foundation
import ReadiumNavigator
import ReadiumShared
import UIKit
import WebKit
import InterLineCore
import CurlEngine

/// 整页装帧底色与章节分页查询协调器：
/// 从 `ReaderViewModel` 抽离，独占管理全书章节路径规范化缓存、出版商彩底/黑底映射、
/// 120Hz 翻页动画期间的底色推迟同步、视图树画布着色以及异步 JS 章节分页测量。
@MainActor
public final class PageCanvasCoordinator {
    /// 当前页面声明的整页装帧底色（如简介红底、扉页黑底），nil 表示使用主题默认画布色。
    public private(set) var currentBackground: PageCanvasBackground?
    private var pageBackgrounds: [String: PageCanvasBackground] = [:]
    /// 预规范化并按长度降序排好的全书章节路径（初始化计算一次，避免每次底色消息/截图做 O(C log C) 排序）。
    private let sortedNormalizedOrderHrefs: [String]
    private var matchedHrefCache: [String: String] = [:]
    /// 120Hz 翻页动画或拖拽期间推迟的整页底色同步标记，等动画收敛后再一次性应用以防掉帧。
    public private(set) var hasDeferredBackgroundSync = false
    /// 上次实际涂刷到 navigator.view 的底色与装帧状态，用于跳过同色重复子视图树遍历。
    private var lastSyncedCanvasColor: UIColor?
    private var lastSyncedPreservesPublisherCanvas = false

    private var paginationTask: Task<Void, Never>?
    private var paginationHref: String?

    public init(readingOrderHrefs: [String]) {
        self.sortedNormalizedOrderHrefs = PublisherPanel.sortedNormalizedHrefs(readingOrderHrefs)
    }

    deinit {
        paginationTask?.cancel()
    }

    /// 将 `WKWebView` 路径匹配至全书 `readingOrder` 的规范化 href（O(1) 缓存命中）。
    public func matchedReadingOrderHref(forWebViewPath rawPath: String) -> String? {
        guard !rawPath.isEmpty else { return nil }
        if let cached = matchedHrefCache[rawPath] {
            return cached.isEmpty ? nil : cached
        }
        let matched = PublisherPanel.matchedHref(
            forWebViewPath: rawPath,
            sortedNormalizedHrefs: sortedNormalizedOrderHrefs
        )
        matchedHrefCache[rawPath] = matched ?? ""
        return matched
    }

    /// 查询某个具体 WKWebView 所属章节声明的整页装帧底色。
    public func pageBackground(for webView: WKWebView) -> PageCanvasBackground? {
        guard let rawPath = webView.url?.path, !rawPath.isEmpty else { return nil }
        guard let key = matchedReadingOrderHref(forWebViewPath: rawPath) else {
            return nil
        }
        return pageBackgrounds[key]
    }

    /// 解析某个具体 WKWebView 自身应使用的画布底色：有单页装帧底色用其自身底色，否则用主题底色，绝不串用相邻页底色。
    public func canvasColor(for webView: WKWebView, themeColor: UIColor) -> UIColor {
        pageBackground(for: webView)?.uiColor ?? themeColor
    }

    /// 当前页面的有效整页底色：单页装帧底色优先，否则与当前阅读主题背景色一致。
    public func effectiveCanvasColor(themeColor: UIColor) -> UIColor {
        currentBackground?.uiColor ?? themeColor
    }

    /// 记录出版商页面脚本上报的单页整页底色，返回规范化匹配键。
    @discardableResult
    public func recordPublisherBackground(_ background: PageCanvasBackground?, forWebViewPath rawPath: String) -> String? {
        let matchedKey = matchedReadingOrderHref(forWebViewPath: rawPath)
        if let key = matchedKey {
            pageBackgrounds[key] = background
        }
        return matchedKey
    }

    /// 根据主可见 `WKWebView` 实时 URL（优先）或当前 `Locator` 同步 `currentBackground`。
    /// 返回 `true` 表示 `currentBackground` 实际发生了变更，调用方应同步视图层与卷页引擎画布色。
    @discardableResult
    public func syncCurrentBackground(
        visibleWebViewPath: String?,
        currentLocator: Locator?,
        deferSync: Bool,
        forceImmediate: Bool = false
    ) -> Bool {
        // 优先从主可见 WKWebView 的实时 URL 解析当前章节底色（同步准确，与屏幕真实画面 1:1 一致），
        // 避免 Readium 异步滞后的 currentLocator 仍停在上一黑底章，导致停在白底章时闪黑 300ms 再闪白。
        let visibleKey = visibleWebViewPath.flatMap { matchedReadingOrderHref(forWebViewPath: $0) }
        let href = visibleKey ?? currentLocator.map { PublisherPanel.normalizedHref($0.href.string) }
        let next = href.flatMap { pageBackgrounds[$0] }
        guard currentBackground != next else {
            hasDeferredBackgroundSync = false
            return false
        }
        // 120Hz 翻页动画、拖拽或连续翻页队列进行中：推迟 @Published pageBackground 触发的 SwiftUI 整树与
        // Liquid Glass 深浅色重建，等停手动画收敛后 0ms 立即同步。
        if !forceImmediate && deferSync {
            hasDeferredBackgroundSync = true
            return false
        }
        hasDeferredBackgroundSync = false
        let prevDesc = currentBackground.map { "(\($0.red),\($0.green),\($0.blue))" } ?? "none"
        let nextDesc = next.map { "(\($0.red),\($0.green),\($0.blue))" } ?? "none"
        DiagnosticsLog.log(.canvas, "syncPageBg: href=\(href ?? "nil") prev=\(prevDesc) next=\(nextDesc)")
        currentBackground = next
        return true
    }

    /// 同步更新 navigator 与 WKWebView 祖先容器背景色，消除切换主题时正文与上下留白不同步变色的延迟。
    /// 仅修改包含 WKWebView 的祖先层级，绝不给 iOS 26 UIScrollView 内部浮层/指示器等兄弟视图涂上不透明底色，防止切回前台后遮挡正文变空白。
    public func syncCanvasBackgroundColor(in rootView: UIView, themeColor: UIColor, force: Bool = false) {
        let canvasColor = effectiveCanvasColor(themeColor: themeColor)
        let preservesPublisherCanvas = currentBackground != nil
        if !force,
           lastSyncedCanvasColor == canvasColor,
           lastSyncedPreservesPublisherCanvas == preservesPublisherCanvas {
            return
        }
        lastSyncedCanvasColor = canvasColor
        lastSyncedPreservesPublisherCanvas = preservesPublisherCanvas
        UIView.performWithoutAnimation {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            defer { CATransaction.commit() }
            rootView.backgroundColor = canvasColor
            rootView.superview?.backgroundColor = canvasColor
            _ = Self.applyCanvasColor(
                canvasColor,
                in: rootView,
                preservesPublisherCanvas: preservesPublisherCanvas,
                webViewColor: { [weak self] webView in
                    self?.canvasColor(for: webView, themeColor: themeColor) ?? canvasColor
                }
            )
        }
    }

    @discardableResult
    public static func applyCanvasColor(
        _ color: UIColor,
        in root: UIView,
        preservesPublisherCanvas: Bool,
        webViewColor: ((WKWebView) -> UIColor)? = nil
    ) -> Bool {
        var containsWebView = false
        for child in root.subviews {
            if let webView = child as? WKWebView {
                containsWebView = true
                if #available(iOS 26.0, *) {
                    webView.scrollView.topEdgeEffect.isHidden = true
                    webView.scrollView.bottomEdgeEffect.isHidden = true
                }
                if let resolved = webViewColor?(webView) {
                    webView.superview?.backgroundColor = resolved
                    webView.scrollView.backgroundColor = resolved
                    webView.underPageBackgroundColor = resolved
                } else if !preservesPublisherCanvas {
                    webView.superview?.backgroundColor = color
                    webView.scrollView.backgroundColor = color
                    webView.underPageBackgroundColor = color
                }
            } else {
                let childHasWebView = applyCanvasColor(
                    color,
                    in: child,
                    preservesPublisherCanvas: preservesPublisherCanvas,
                    webViewColor: webViewColor
                )
                if childHasWebView {
                    containsWebView = true
                    if let scrollView = child as? UIScrollView {
                        if #available(iOS 26.0, *) {
                            scrollView.topEdgeEffect.isHidden = true
                            scrollView.bottomEdgeEffect.isHidden = true
                        }
                        scrollView.backgroundColor = color
                    } else if webViewColor == nil, !preservesPublisherCanvas {
                        child.backgroundColor = color
                    }
                }
            }
        }
        return containsWebView
    }

    // MARK: - 章节分页测量

    public func refreshPagination(
        enabled: Bool,
        navigator: EPUBNavigatorViewController,
        currentLocator: Locator?,
        isCurrentNavigator: @escaping (EPUBNavigatorViewController) -> Bool,
        onUpdate: @escaping (ChapterPagination?) -> Void
    ) {
        paginationTask?.cancel()
        guard enabled, let current = currentLocator else {
            paginationHref = nil
            onUpdate(nil)
            return
        }
        let href = current.href.string
        // 同章翻页保留旧页码直到异步测量返回，避免 HUD 在「本章页码」和「位置」间闪烁。
        if paginationHref != href {
            paginationHref = nil
            onUpdate(nil)
        }
        paginationTask = Task { [weak self, navigator] in
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            let script = """
            (() => {
              const root = document.scrollingElement;
              if (!root || getComputedStyle(document.documentElement)
                  .getPropertyValue('--USER__view').trim() === 'readium-scroll-on') return [];
              return [window.innerWidth, root.scrollWidth, Math.abs(window.scrollX)];
            })()
            """
            guard case let .success(result) = await navigator.evaluateJavaScript(script),
                  let values = result as? [NSNumber],
                  values.count == 3,
                  !Task.isCancelled,
                  let self,
                  isCurrentNavigator(navigator),
                  navigator.viewport?.resources.first?.href == current.href else { return }
            let computed = ChapterPagination(
                width: values[0].doubleValue,
                content: values[1].doubleValue,
                offset: values[2].doubleValue
            )
            self.paginationHref = computed != nil ? href : nil
            onUpdate(computed)
        }
    }

    public func cancelPagination() {
        paginationTask?.cancel()
        paginationTask = nil
    }

    /// 重建 Navigator 时清空所有页面底色与分页缓存。
    public func reset() {
        cancelPagination()
        paginationHref = nil
        pageBackgrounds.removeAll()
        currentBackground = nil
        hasDeferredBackgroundSync = false
        lastSyncedCanvasColor = nil
        lastSyncedPreservesPublisherCanvas = false
    }

    #if DEBUG
    public func debugRegisterPageBackground(_ background: PageCanvasBackground?, forHref href: String) {
        let key = PublisherPanel.normalizedHref(href)
        pageBackgrounds[key] = background
    }
    #endif
}
