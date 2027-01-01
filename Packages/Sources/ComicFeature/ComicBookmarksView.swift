import SwiftUI
import UIKit
import InterLineCore

/// 漫画目录网格的数据分组模型（纯函数，支持单元测试）。
public struct ComicGridSpread: Identifiable, Hashable {
    public let id: Int
    public let pages: [Int]

    public init(
        id: Int,
        pages: [Int]
    ) {
        self.id = id
        self.pages = pages
    }
}

public enum ComicBookmarksGridLayoutModel {
    /// 将漫画页面组织为对开卡片（尊重 RTL / LTR 顺序，与 Apple Books 固定版式一致）。
    public static func allSpreads(pageCount: Int, rightToLeft: Bool) -> [ComicGridSpread] {
        guard pageCount > 0 else { return [] }
        var spreads: [ComicGridSpread] = []
        spreads.reserveCapacity((pageCount + 1) / 2)
        var index = 0
        while index < pageCount {
            if index + 1 < pageCount {
                let first = index
                let second = index + 1
                let ordered = rightToLeft ? [second, first] : [first, second]
                spreads.append(ComicGridSpread(id: first, pages: ordered))
                index += 2
            } else {
                spreads.append(ComicGridSpread(id: index, pages: [index]))
                index += 1
            }
        }
        return spreads
    }

    /// 按行重排 2 列网格：RTL 漫画每行从右往左排（如 [27|26] [25|24]），LTR 从左往右排。
    public static func orderedForTwoColumnGrid(
        _ spreads: [ComicGridSpread],
        rightToLeft: Bool
    ) -> [ComicGridSpread?] {
        guard rightToLeft else { return spreads.map { Optional($0) } }
        var result: [ComicGridSpread?] = []
        result.reserveCapacity(spreads.count + 1)
        var i = 0
        while i < spreads.count {
            if i + 1 < spreads.count {
                result.append(spreads[i + 1])
                result.append(spreads[i])
            } else {
                // 单张尾项在 RTL 下靠右对齐，与 Apple Books 一致。
                result.append(nil)
                result.append(spreads[i])
            }
            i += 2
        }
        return result
    }

    /// 查找指定页码在 2 列网格槽位数组中的索引。
    public static func slotIndex(containingPage page: Int, in slots: [ComicGridSpread?]) -> Int? {
        slots.firstIndex { spread in
            spread?.pages.contains(page) == true
        }
    }
}

/// 纯几何辅助：计算 `.scaleAspectFit` 真实画面矩形与目录居中滚动偏移。
public enum ComicHeroGeometry {
    public static func aspectFitRect(imageSize: CGSize, in bounds: CGRect) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0,
              bounds.width > 0, bounds.height > 0 else {
            return bounds
        }
        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let width = imageSize.width * scale
        let height = imageSize.height * scale
        return CGRect(
            x: bounds.minX + (bounds.width - width) * 0.5,
            y: bounds.minY + (bounds.height - height) * 0.5,
            width: width,
            height: height
        )
    }

    /// 计算将目标卡片居中显示于可视区域（扣除顶部悬浮玻璃栏与安全区）时的精确 `contentOffset.y`。
    public static func centeredOffsetY(
        forItemFrame itemFrame: CGRect,
        contentHeight: CGFloat,
        viewportHeight: CGFloat,
        topInset: CGFloat,
        bottomInset: CGFloat
    ) -> CGFloat {
        let minOffset = -topInset
        let maxOffset = max(minOffset, contentHeight + bottomInset - viewportHeight)
        let visibleHeight = max(1, viewportHeight - topInset - bottomInset)
        let desired = itemFrame.midY - (topInset + visibleHeight * 0.5)
        return min(max(desired, minOffset), maxOffset)
    }
}

/// 单页/对开页在 UIWindow 全局坐标系中的浮窗转场快照。
public struct ComicHeroCapture {
    public struct SinglePageFallback {
        public let page: Int
        public let image: UIImage
        public let windowFrame: CGRect

    public init(
        page: Int,
        image: UIImage,
        windowFrame: CGRect
    ) {
        self.page = page
        self.image = image
        self.windowFrame = windowFrame
    }
    }

    public let image: UIImage
    public let windowFrame: CGRect
    public let matchedPages: [Int]
    public let cropAlignment: Alignment
    public let singlePageFallback: SinglePageFallback?

    public init(
        image: UIImage,
        windowFrame: CGRect,
        matchedPages: [Int],
        cropAlignment: Alignment = .center,
        singlePageFallback: SinglePageFallback? = nil
    ) {
        self.image = image
        self.windowFrame = windowFrame
        self.matchedPages = matchedPages
        self.cropAlignment = cropAlignment
        self.singlePageFallback = singlePageFallback
    }
}

/// 目录网格目标页的同步坐标查询结果。
public struct ComicDirectoryTargetMatch {
    public let windowFrame: CGRect
    public let matchedPages: [Int]
    public let isWholeSpread: Bool

    public init(
        windowFrame: CGRect,
        matchedPages: [Int],
        isWholeSpread: Bool
    ) {
        self.windowFrame = windowFrame
        self.matchedPages = matchedPages
        self.isWholeSpread = isWholeSpread
    }
}

/// 桥接 SwiftUI 阅读器与 UIKit 目录网格控制器，提供同步坐标读取与飞行期间槽位隐身控制。
@MainActor
public final class ComicBookmarksGridBridge {
    fileprivate weak var controller: ComicBookmarksGridController?

    public func visibleTarget(forPages pages: [Int]) -> ComicDirectoryTargetMatch? {
        controller?.visibleTarget(forPages: pages)
    }

    public func thumbnailImage(for page: Int) -> UIImage? {
        controller?.thumbnailImage(for: page)
    }

    public func setHiddenPages(_ pages: Set<Int>) {
        controller?.setHiddenPages(pages)
    }

    public init() {
    }
}

/// 漫画页面网格与书签视图（1:1 复刻 Apple Books 固定版式网格）：
/// 顶部悬浮液态玻璃图标分段胶囊（全部页面网格 / 书签）与右侧圆形 `×` 关闭按钮，
/// 下方使用原生 UIKit `UICollectionView` 承载 2 列对开缩略图网格，支持同步精准定位进入页与 120Hz 预取滚动。
public struct ComicBookmarksView: View {
    public enum Tab: Hashable {
        case pages
        case bookmarks
    }

    public let viewModel: ComicReaderViewModel
    public let rightToLeft: Bool
    public let background: ComicBackground
    public let initialScrollPage: Int
    public let initialMatchedPages: [Int]
    public let hiddenPages: Set<Int>
    public let gridBridge: ComicBookmarksGridBridge?
    public var onInitialLayoutReady: ((ComicDirectoryTargetMatch?) -> Void)? = nil
    public var onSelectPage: ((Int) -> Void)? = nil
    public var onClose: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTab: Tab = .pages

    private var bookmarkedSet: Set<Int> { Set(viewModel.bookmarks) }

    private var allSpreads: [ComicGridSpread] {
        ComicBookmarksGridLayoutModel.allSpreads(
            pageCount: viewModel.pageCount,
            rightToLeft: rightToLeft
        )
    }

    private var bookmarkedSpreads: [ComicGridSpread] {
        allSpreads.filter { spread in
            spread.pages.contains(where: { bookmarkedSet.contains($0) })
        }
    }

    private func closeView() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    public var body: some View {
        ZStack(alignment: .top) {
            background.color.ignoresSafeArea()

            contentArea

            floatingTopBar
        }
        .alert("书签", isPresented: Binding(
            get: { viewModel.bookmarkError != nil },
            set: { if !$0 { viewModel.bookmarkError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(viewModel.bookmarkError ?? "")
        }
    }

    // MARK: - 顶部悬浮液态玻璃控制栏

    private var floatingTopBar: some View {
        GlassToolbar {
            ZStack {
                HStack(spacing: 4) {
                    tabButton(tab: .pages, icon: "square.grid.3x2", label: "全部页面")
                    tabButton(tab: .bookmarks, icon: "bookmark", label: "书签")
                }
                .padding(4)
                .frame(height: 48)
                .toolbarGlass(in: Capsule(), interactive: true)

                HStack {
                    Spacer(minLength: 0)
                    Button(action: closeView) {
                        Image(systemName: "xmark")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.primary)
                            .frame(width: 48, height: 48)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .toolbarGlass(in: Circle(), interactive: true)
                    .accessibilityLabel("关闭")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
        .padding(.bottom, 8)
        .appSensoryFeedback(.selection, trigger: selectedTab)
    }

    private func tabButton(tab: Tab, icon: String, label: String) -> some View {
        let active = selectedTab == tab
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                selectedTab = tab
            }
        } label: {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(active ? .primary : .secondary)
                .frame(width: 48, height: 40)
                .background {
                    if active {
                        Circle()
                            .fill(Color.primary.opacity(0.18))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    // MARK: - 2 列缩略图网格

    @ViewBuilder
    private var contentArea: some View {
        if selectedTab == .bookmarks && bookmarkedSpreads.isEmpty {
            ContentUnavailableView(
                "暂无书签",
                systemImage: "bookmark",
                description: Text("点阅读页右上角的书签，保存当前页。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 66)
        } else if allSpreads.isEmpty {
            ContentUnavailableView(
                "暂无页面",
                systemImage: "photo",
                description: Text("未能读取这本漫画的页面。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.top, 66)
        } else {
            let spreads = selectedTab == .pages ? allSpreads : bookmarkedSpreads
            let slots = ComicBookmarksGridLayoutModel.orderedForTwoColumnGrid(
                spreads,
                rightToLeft: rightToLeft
            )

            ComicBookmarksGridRepresentable(
                source: viewModel.source,
                slots: slots,
                currentPage: viewModel.currentPageIndex,
                initialScrollPage: initialScrollPage,
                initialMatchedPages: initialMatchedPages,
                bookmarkedPages: bookmarkedSet,
                hiddenPages: hiddenPages,
                background: background,
                isShowingBookmarksTab: selectedTab == .bookmarks,
                bridge: gridBridge,
                onInitialLayoutReady: onInitialLayoutReady,
                onSelectPage: { page in
                    if let onSelectPage {
                        onSelectPage(page)
                    } else {
                        viewModel.setPage(page)
                        closeView()
                    }
                },
                onToggleBookmark: { page in
                    viewModel.toggleBookmark(at: page)
                }
            )
            .ignoresSafeArea()
        }
    }

    public init(
        viewModel: ComicReaderViewModel,
        rightToLeft: Bool,
        background: ComicBackground,
        initialScrollPage: Int,
        initialMatchedPages: [Int],
        hiddenPages: Set<Int>,
        gridBridge: ComicBookmarksGridBridge? = nil,
        onInitialLayoutReady: ((ComicDirectoryTargetMatch?) -> Void)? = nil,
        onSelectPage: ((Int) -> Void)? = nil,
        onClose: (() -> Void)? = nil
    ) {
        self.viewModel = viewModel
        self.rightToLeft = rightToLeft
        self.background = background
        self.initialScrollPage = initialScrollPage
        self.initialMatchedPages = initialMatchedPages
        self.hiddenPages = hiddenPages
        self.gridBridge = gridBridge
        self.onInitialLayoutReady = onInitialLayoutReady
        self.onSelectPage = onSelectPage
        self.onClose = onClose
    }
}

// MARK: - UIKit UICollectionView 桥接

private struct ComicBookmarksGridRepresentable: UIViewControllerRepresentable {
    let source: ComicPageSource
    let slots: [ComicGridSpread?]
    let currentPage: Int
    let initialScrollPage: Int
    let initialMatchedPages: [Int]
    let bookmarkedPages: Set<Int>
    let hiddenPages: Set<Int>
    let background: ComicBackground
    let isShowingBookmarksTab: Bool
    let bridge: ComicBookmarksGridBridge?
    let onInitialLayoutReady: ((ComicDirectoryTargetMatch?) -> Void)?
    let onSelectPage: (Int) -> Void
    let onToggleBookmark: (Int) -> Void

    func makeUIViewController(context: Context) -> ComicBookmarksGridController {
        let controller = ComicBookmarksGridController(
            source: source,
            slots: slots,
            currentPage: currentPage,
            initialScrollPage: initialScrollPage,
            initialMatchedPages: initialMatchedPages,
            bookmarkedPages: bookmarkedPages,
            hiddenPages: hiddenPages,
            background: background,
            onInitialLayoutReady: onInitialLayoutReady,
            onSelectPage: onSelectPage,
            onToggleBookmark: onToggleBookmark
        )
        bridge?.controller = controller
        return controller
    }

    func updateUIViewController(_ controller: ComicBookmarksGridController, context: Context) {
        bridge?.controller = controller
        controller.update(
            slots: slots,
            currentPage: currentPage,
            bookmarkedPages: bookmarkedPages,
            hiddenPages: hiddenPages,
            background: background,
            isShowingBookmarksTab: isShowingBookmarksTab,
            onSelectPage: onSelectPage,
            onToggleBookmark: onToggleBookmark
        )
    }
}

private final class ComicBookmarksGridController: UIViewController,
    UICollectionViewDataSource,
    UICollectionViewDelegateFlowLayout,
    UICollectionViewDataSourcePrefetching
{
    private static let topBarInset: CGFloat = 66
    private static let horizontalPadding: CGFloat = 14
    private static let columnSpacing: CGFloat = 14
    private static let rowSpacing: CGFloat = 16
    private static let cardAspectRatio: CGFloat = 1.38

    private let source: ComicPageSource
    private var slots: [ComicGridSpread?]
    private var currentPage: Int
    private let initialScrollPage: Int
    private let initialMatchedPages: [Int]
    private var bookmarkedPages: Set<Int>
    private var hiddenPages: Set<Int>
    private var background: ComicBackground
    private var isShowingBookmarksTab = false
    private var onInitialLayoutReady: ((ComicDirectoryTargetMatch?) -> Void)?
    private var onSelectPage: (Int) -> Void
    private var onToggleBookmark: (Int) -> Void

    private let flowLayout = UICollectionViewFlowLayout()
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: flowLayout)
    private var lastLayoutWidth: CGFloat = 0
    private var hasPositionedInitialPage = false
    private final class ComicPrefetchToken {
        let page: Int
        init(page: Int) { self.page = page }
    }
    private var prefetchTasks: [Int: (token: ComicPrefetchToken, task: Task<Void, Never>)] = [:]

    init(
        source: ComicPageSource,
        slots: [ComicGridSpread?],
        currentPage: Int,
        initialScrollPage: Int,
        initialMatchedPages: [Int],
        bookmarkedPages: Set<Int>,
        hiddenPages: Set<Int>,
        background: ComicBackground,
        onInitialLayoutReady: ((ComicDirectoryTargetMatch?) -> Void)?,
        onSelectPage: @escaping (Int) -> Void,
        onToggleBookmark: @escaping (Int) -> Void
    ) {
        self.source = source
        self.slots = slots
        self.currentPage = currentPage
        self.initialScrollPage = initialScrollPage
        self.initialMatchedPages = initialMatchedPages
        self.bookmarkedPages = bookmarkedPages
        self.hiddenPages = hiddenPages
        self.background = background
        self.onInitialLayoutReady = onInitialLayoutReady
        self.onSelectPage = onSelectPage
        self.onToggleBookmark = onToggleBookmark
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        for entry in prefetchTasks.values {
            entry.task.cancel()
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = background.uiColor

        flowLayout.scrollDirection = .vertical
        flowLayout.minimumInteritemSpacing = Self.columnSpacing
        flowLayout.minimumLineSpacing = Self.rowSpacing
        flowLayout.sectionInset = UIEdgeInsets(
            top: 8,
            left: Self.horizontalPadding,
            bottom: 28,
            right: Self.horizontalPadding
        )

        collectionView.backgroundColor = .clear
        collectionView.alwaysBounceVertical = true
        collectionView.showsVerticalScrollIndicator = true
        collectionView.contentInsetAdjustmentBehavior = .always
        collectionView.contentInset = UIEdgeInsets(top: Self.topBarInset, left: 0, bottom: 0, right: 0)
        collectionView.verticalScrollIndicatorInsets = UIEdgeInsets(top: Self.topBarInset, left: 0, bottom: 0, right: 0)
        collectionView.dataSource = self
        collectionView.delegate = self
        collectionView.prefetchDataSource = self
        collectionView.register(ComicSpreadGridCell.self, forCellWithReuseIdentifier: ComicSpreadGridCell.reuseID)
        collectionView.frame = view.bounds
        collectionView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(collectionView)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateItemSizeIfNeeded()
        positionInitialPageIfReady()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        updateItemSizeIfNeeded()
        positionInitialPageIfReady()
    }

    func update(
        slots newSlots: [ComicGridSpread?],
        currentPage newCurrentPage: Int,
        bookmarkedPages newBookmarks: Set<Int>,
        hiddenPages newHiddenPages: Set<Int>,
        background newBackground: ComicBackground,
        isShowingBookmarksTab newIsBookmarksTab: Bool,
        onSelectPage: @escaping (Int) -> Void,
        onToggleBookmark: @escaping (Int) -> Void
    ) {
        self.onSelectPage = onSelectPage
        self.onToggleBookmark = onToggleBookmark

        if background != newBackground {
            background = newBackground
            view.backgroundColor = newBackground.uiColor
        }

        let slotsChanged = slots != newSlots
        let tabChanged = isShowingBookmarksTab != newIsBookmarksTab
        let stateChanged = currentPage != newCurrentPage || bookmarkedPages != newBookmarks
        let hiddenChanged = hiddenPages != newHiddenPages

        slots = newSlots
        currentPage = newCurrentPage
        bookmarkedPages = newBookmarks
        hiddenPages = newHiddenPages
        isShowingBookmarksTab = newIsBookmarksTab

        if slotsChanged {
            let newPages = Set(newSlots.compactMap { $0 }.flatMap(\.pages))
            let stalePages = prefetchTasks.keys.filter { !newPages.contains($0) }
            for page in stalePages {
                prefetchTasks[page]?.task.cancel()
                prefetchTasks[page] = nil
            }
            if !stalePages.isEmpty {
                source.cancelPrefetch(indices: stalePages)
            }
            collectionView.reloadData()
            collectionView.layoutIfNeeded()
            if tabChanged {
                if !newIsBookmarksTab {
                    scrollToPageSynchronously(currentPage)
                } else {
                    let topOffset = CGPoint(x: 0, y: -collectionView.adjustedContentInset.top)
                    collectionView.setContentOffset(topOffset, animated: false)
                }
            }
        } else if stateChanged || hiddenChanged {
            refreshVisibleCells()
        }
    }

    func setHiddenPages(_ pages: Set<Int>) {
        guard hiddenPages != pages else { return }
        hiddenPages = pages
        refreshVisibleCells()
    }

    /// 同步查询目标页集合在 UIWindow 全局坐标系中的精确卡片/单页位置（仅当目标位于当前可视范围内时返回）。
    func visibleTarget(forPages pages: [Int]) -> ComicDirectoryTargetMatch? {
        guard !pages.isEmpty, view.window != nil, collectionView.bounds.width > 1 else {
            return nil
        }
        collectionView.layoutIfNeeded()
        let viewportInWindow = view.convert(view.bounds, to: nil)

        // 1. 双页对开：优先匹配目录中恰好包含同一对页码的整张对开卡片。
        if pages.count >= 2 {
            let requestedSet = Set(pages)
            if let slotIndex = slots.firstIndex(where: { spread in
                guard let spread else { return false }
                return spread.pages.count == requestedSet.count && Set(spread.pages) == requestedSet
            }) {
                let indexPath = IndexPath(item: slotIndex, section: 0)
                if let cell = collectionView.cellForItem(at: indexPath) as? ComicSpreadGridCell {
                    cell.layoutIfNeeded()
                    let rect = cell.cardFrameInWindow()
                    if rect.width > 10, rect.height > 10, rect.intersects(viewportInWindow) {
                        return ComicDirectoryTargetMatch(
                            windowFrame: rect,
                            matchedPages: pages,
                            isWholeSpread: true
                        )
                    }
                }
            }
        }

        // 2. 单页（或双页跨卡回退）：精确匹配单页缩略图格。
        let targetPage = pages[0]
        guard let slotIndex = ComicBookmarksGridLayoutModel.slotIndex(containingPage: targetPage, in: slots) else {
            return nil
        }
        let indexPath = IndexPath(item: slotIndex, section: 0)
        if let cell = collectionView.cellForItem(at: indexPath) as? ComicSpreadGridCell {
            cell.layoutIfNeeded()
            if let rect = cell.tileFrameInWindow(forPage: targetPage),
               rect.width > 10,
               rect.height > 10,
               rect.intersects(viewportInWindow) {
                return ComicDirectoryTargetMatch(
                    windowFrame: rect,
                    matchedPages: [targetPage],
                    isWholeSpread: false
                )
            }
        }

        // 3. 若 cell 尚未实例化但布局位置已在视口内，按精确布局属性推导该单页格位置。
        if let spread = slots[slotIndex],
           let attrs = flowLayout.layoutAttributesForItem(at: indexPath),
           let tileIdx = spread.pages.firstIndex(of: targetPage) {
            let cardRect = collectionView.convert(attrs.frame, to: nil)
            let count = CGFloat(max(1, spread.pages.count))
            let tileWidth = cardRect.width / count
            let rect = CGRect(
                x: cardRect.minX + CGFloat(tileIdx) * tileWidth,
                y: cardRect.minY,
                width: tileWidth,
                height: cardRect.height
            )
            if rect.width > 10, rect.height > 10, rect.intersects(viewportInWindow) {
                return ComicDirectoryTargetMatch(
                    windowFrame: rect,
                    matchedPages: [targetPage],
                    isWholeSpread: false
                )
            }
        }

        return nil
    }

    func thumbnailImage(for page: Int) -> UIImage? {
        if let cached = source.cachedThumbnail(at: page) {
            return cached
        }
        if let slotIndex = ComicBookmarksGridLayoutModel.slotIndex(containingPage: page, in: slots),
           let cell = collectionView.cellForItem(at: IndexPath(item: slotIndex, section: 0)) as? ComicSpreadGridCell {
            return cell.renderedThumbnail(forPage: page)
        }
        return nil
    }

    // MARK: - 布局与同步定位

    private func updateItemSizeIfNeeded() {
        let width = collectionView.bounds.width
        guard width > 1 else { return }
        guard abs(width - lastLayoutWidth) > 0.5 else { return }
        lastLayoutWidth = width
        let usableWidth = max(1, width - Self.horizontalPadding * 2 - Self.columnSpacing)
        let itemWidth = floor(usableWidth / 2)
        let itemHeight = round(itemWidth / Self.cardAspectRatio)
        flowLayout.itemSize = CGSize(width: itemWidth, height: itemHeight)
        flowLayout.invalidateLayout()
        collectionView.layoutIfNeeded()
    }

    private func positionInitialPageIfReady() {
        guard !hasPositionedInitialPage,
              view.window != nil,
              collectionView.bounds.width > 1,
              collectionView.bounds.height > 1 else {
            return
        }
        hasPositionedInitialPage = true
        scrollToPageSynchronously(initialScrollPage)
        let match = visibleTarget(forPages: initialMatchedPages)
            ?? visibleTarget(forPages: [initialScrollPage])
        let callback = onInitialLayoutReady
        onInitialLayoutReady = nil
        if let callback {
            DispatchQueue.main.async {
                callback(match)
            }
        }
    }

    private func scrollToPageSynchronously(_ page: Int) {
        guard let slotIndex = ComicBookmarksGridLayoutModel.slotIndex(containingPage: page, in: slots) else {
            return
        }
        collectionView.layoutIfNeeded()
        let indexPath = IndexPath(item: slotIndex, section: 0)
        guard let attrs = flowLayout.layoutAttributesForItem(at: indexPath) else { return }
        let targetY = ComicHeroGeometry.centeredOffsetY(
            forItemFrame: attrs.frame,
            contentHeight: flowLayout.collectionViewContentSize.height,
            viewportHeight: collectionView.bounds.height,
            topInset: collectionView.adjustedContentInset.top,
            bottomInset: collectionView.adjustedContentInset.bottom
        )
        collectionView.setContentOffset(CGPoint(x: collectionView.contentOffset.x, y: targetY), animated: false)
        collectionView.layoutIfNeeded()
    }

    private func refreshVisibleCells() {
        for cell in collectionView.visibleCells {
            guard let spreadCell = cell as? ComicSpreadGridCell,
                  let indexPath = collectionView.indexPath(for: cell),
                  indexPath.item < slots.count else { continue }
            configure(cell: spreadCell, slot: slots[indexPath.item])
        }
    }

    private func configure(cell: ComicSpreadGridCell, slot: ComicGridSpread?) {
        let displayScale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        cell.configure(
            spread: slot,
            source: source,
            displayScale: displayScale,
            currentPage: currentPage,
            bookmarkedPages: bookmarkedPages,
            hiddenPages: hiddenPages,
            onSelectPage: { [weak self] page in
                self?.onSelectPage(page)
            },
            onToggleBookmark: { [weak self] page in
                self?.onToggleBookmark(page)
            }
        )
    }

    // MARK: - UICollectionViewDataSource & Prefetching

    func collectionView(_ collectionView: UICollectionView, numberOfItemsInSection section: Int) -> Int {
        slots.count
    }

    func collectionView(_ collectionView: UICollectionView, cellForItemAt indexPath: IndexPath) -> UICollectionViewCell {
        let cell = collectionView.dequeueReusableCell(
            withReuseIdentifier: ComicSpreadGridCell.reuseID,
            for: indexPath
        ) as! ComicSpreadGridCell
        configure(cell: cell, slot: slots[indexPath.item])
        return cell
    }

    func collectionView(_ collectionView: UICollectionView, prefetchItemsAt indexPaths: [IndexPath]) {
        let displayScale = traitCollection.displayScale > 0 ? traitCollection.displayScale : 3
        let maxPixel = Int((220 * displayScale).rounded(.up))
        for indexPath in indexPaths where indexPath.item >= 0 && indexPath.item < slots.count {
            guard let spread = slots[indexPath.item] else { continue }
            for page in spread.pages {
                guard source.cachedThumbnail(at: page) == nil, prefetchTasks[page] == nil else { continue }
                let token = ComicPrefetchToken(page: page)
                let task = Task { [weak self] in
                    _ = await self?.source.thumbnail(at: page, maxPixelSize: maxPixel)
                    if self?.prefetchTasks[page]?.token === token {
                        self?.prefetchTasks[page] = nil
                    }
                }
                prefetchTasks[page] = (token, task)
            }
        }
    }

    func collectionView(_ collectionView: UICollectionView, cancelPrefetchingForItemsAt indexPaths: [IndexPath]) {
        for indexPath in indexPaths where indexPath.item >= 0 && indexPath.item < slots.count {
            guard let spread = slots[indexPath.item] else { continue }
            for page in spread.pages {
                prefetchTasks[page]?.task.cancel()
                prefetchTasks[page] = nil
            }
        }
    }
}

// MARK: - 对开缩略图单元格与单页格视图

private final class ComicSpreadGridCell: UICollectionViewCell {
    static let reuseID = "ComicSpreadGridCell"

    private let cardView = UIView()
    private let dividerView = UIView()
    private let borderOverlay = UIView()
    private var tileViews: [ComicGridPageTileView] = []
    private var spread: ComicGridSpread?
    private var containsCurrent = false
    private var isWholeCardHidden = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentView.backgroundColor = .clear

        cardView.backgroundColor = .white
        cardView.layer.cornerRadius = 8
        cardView.layer.cornerCurve = .continuous
        cardView.clipsToBounds = true
        contentView.addSubview(cardView)

        dividerView.backgroundColor = UIColor.black.withAlphaComponent(0.14)
        dividerView.isUserInteractionEnabled = false
        cardView.addSubview(dividerView)

        borderOverlay.backgroundColor = .clear
        borderOverlay.isUserInteractionEnabled = false
        borderOverlay.layer.cornerRadius = 8
        borderOverlay.layer.cornerCurve = .continuous
        contentView.addSubview(borderOverlay)

        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
            self.updateBorderAppearance()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        spread = nil
        containsCurrent = false
        isWholeCardHidden = false
        cardView.alpha = 1
        borderOverlay.alpha = 1
        for tile in tileViews {
            tile.cancelLoading()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        cardView.frame = contentView.bounds
        borderOverlay.frame = contentView.bounds

        let count = tileViews.count
        guard count > 0 else {
            dividerView.isHidden = true
            return
        }
        let width = cardView.bounds.width
        let height = cardView.bounds.height
        if count == 1 {
            tileViews[0].frame = CGRect(x: 0, y: 0, width: width, height: height)
            dividerView.isHidden = true
        } else {
            let dividerWidth: CGFloat = 0.5
            let leftWidth = (width - dividerWidth) * 0.5
            let rightWidth = width - dividerWidth - leftWidth
            tileViews[0].frame = CGRect(x: 0, y: 0, width: leftWidth, height: height)
            dividerView.frame = CGRect(x: leftWidth, y: 0, width: dividerWidth, height: height)
            dividerView.isHidden = false
            tileViews[1].frame = CGRect(x: leftWidth + dividerWidth, y: 0, width: rightWidth, height: height)
            cardView.bringSubviewToFront(dividerView)
        }
    }

    override func tintColorDidChange() {
        super.tintColorDidChange()
        updateBorderAppearance()
    }

    func configure(
        spread: ComicGridSpread?,
        source: ComicPageSource,
        displayScale: CGFloat,
        currentPage: Int,
        bookmarkedPages: Set<Int>,
        hiddenPages: Set<Int>,
        onSelectPage: @escaping (Int) -> Void,
        onToggleBookmark: @escaping (Int) -> Void
    ) {
        self.spread = spread
        guard let spread, !spread.pages.isEmpty else {
            isHidden = true
            isUserInteractionEnabled = false
            return
        }
        isHidden = false
        isUserInteractionEnabled = true
        containsCurrent = spread.pages.contains(currentPage)
        isWholeCardHidden = spread.pages.allSatisfy { hiddenPages.contains($0) }

        ensureTileCount(spread.pages.count)
        for (idx, page) in spread.pages.enumerated() {
            let tile = tileViews[idx]
            tile.configure(
                page: page,
                source: source,
                displayScale: displayScale,
                isBookmarked: bookmarkedPages.contains(page),
                isHiddenForTransition: hiddenPages.contains(page),
                onSelect: { onSelectPage(page) },
                onToggleBookmark: { onToggleBookmark(page) }
            )
        }

        cardView.alpha = isWholeCardHidden ? 0 : 1
        borderOverlay.alpha = isWholeCardHidden ? 0 : 1
        updateBorderAppearance()
        setNeedsLayout()
        layoutIfNeeded()
    }

    func cardFrameInWindow() -> CGRect {
        cardView.convert(cardView.bounds, to: nil)
    }

    func tileFrameInWindow(forPage page: Int) -> CGRect? {
        guard let tile = tileViews.first(where: { $0.pageIndex == page }) else { return nil }
        return tile.convert(tile.bounds, to: nil)
    }

    func renderedThumbnail(forPage page: Int) -> UIImage? {
        tileViews.first(where: { $0.pageIndex == page })?.renderedImage
    }

    private func ensureTileCount(_ count: Int) {
        while tileViews.count < count {
            let tile = ComicGridPageTileView()
            cardView.addSubview(tile)
            tileViews.append(tile)
        }
        while tileViews.count > count {
            let removed = tileViews.removeLast()
            removed.cancelLoading()
            removed.removeFromSuperview()
        }
    }

    private func updateBorderAppearance() {
        if containsCurrent {
            borderOverlay.layer.borderColor = tintColor.cgColor
            borderOverlay.layer.borderWidth = 2
        } else {
            borderOverlay.layer.borderColor = UIColor.label
                .resolvedColor(with: traitCollection)
                .withAlphaComponent(0.14)
                .cgColor
            borderOverlay.layer.borderWidth = 0.5
        }
    }
}

private final class ComicGridPageTileView: UIView, UIContextMenuInteractionDelegate {
    private(set) var pageIndex: Int = -1
    var renderedImage: UIImage? { imageView.image }

    private let slotBackgroundView = UIView()
    private let contentContainer = UIView()
    private let imageView = UIImageView()
    private let pageBadgeContainer = UIView()
    private let pageBadgeLabel = UILabel()
    private let bookmarkIconView = UIImageView()

    private var isBookmarked = false
    private var onSelect: (() -> Void)?
    private var onToggleBookmark: (() -> Void)?
    private var loadTask: Task<Void, Never>?
    private var loadedPageKey: Int?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        clipsToBounds = true

        slotBackgroundView.backgroundColor = .secondarySystemFill
        addSubview(slotBackgroundView)

        contentContainer.backgroundColor = .white
        contentContainer.clipsToBounds = true
        addSubview(contentContainer)

        imageView.contentMode = .scaleAspectFill
        imageView.clipsToBounds = true
        imageView.backgroundColor = .secondarySystemBackground
        contentContainer.addSubview(imageView)

        pageBadgeContainer.backgroundColor = UIColor.white.withAlphaComponent(0.92)
        pageBadgeContainer.layer.cornerRadius = 4
        pageBadgeContainer.layer.cornerCurve = .continuous
        pageBadgeContainer.isUserInteractionEnabled = false
        contentContainer.addSubview(pageBadgeContainer)

        pageBadgeLabel.font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        pageBadgeLabel.textColor = .black
        pageBadgeLabel.textAlignment = .center
        pageBadgeContainer.addSubview(pageBadgeLabel)

        let symbolConfig = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        bookmarkIconView.image = UIImage(systemName: "bookmark.fill", withConfiguration: symbolConfig)
        bookmarkIconView.tintColor = .systemRed
        bookmarkIconView.contentMode = .scaleAspectFit
        bookmarkIconView.layer.shadowColor = UIColor.black.cgColor
        bookmarkIconView.layer.shadowOpacity = 0.25
        bookmarkIconView.layer.shadowRadius = 2
        bookmarkIconView.layer.shadowOffset = CGSize(width: 0, height: 1)
        bookmarkIconView.isHidden = true
        bookmarkIconView.isUserInteractionEnabled = false
        contentContainer.addSubview(bookmarkIconView)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)

        let contextInteraction = UIContextMenuInteraction(delegate: self)
        addInteraction(contextInteraction)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        loadTask?.cancel()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        slotBackgroundView.frame = bounds
        contentContainer.frame = bounds
        imageView.frame = contentContainer.bounds

        let labelSize = pageBadgeLabel.sizeThatFits(bounds.size)
        let badgeW = ceil(labelSize.width) + 10
        let badgeH = ceil(labelSize.height) + 4
        pageBadgeContainer.frame = CGRect(
            x: max(4, bounds.width - badgeW - 4),
            y: max(4, bounds.height - badgeH - 4),
            width: badgeW,
            height: badgeH
        )
        pageBadgeLabel.frame = pageBadgeContainer.bounds

        let iconSize = CGSize(width: 18, height: 22)
        bookmarkIconView.frame = CGRect(
            x: max(0, bounds.width - iconSize.width - 5),
            y: -2,
            width: iconSize.width,
            height: iconSize.height
        )
    }

    func cancelLoading() {
        loadTask?.cancel()
        loadTask = nil
    }

    func configure(
        page: Int,
        source: ComicPageSource,
        displayScale: CGFloat,
        isBookmarked: Bool,
        isHiddenForTransition: Bool,
        onSelect: @escaping () -> Void,
        onToggleBookmark: @escaping () -> Void
    ) {
        self.pageIndex = page
        self.isBookmarked = isBookmarked
        self.onSelect = onSelect
        self.onToggleBookmark = onToggleBookmark

        pageBadgeLabel.text = "\(page + 1)"
        bookmarkIconView.isHidden = !isBookmarked
        contentContainer.alpha = isHiddenForTransition ? 0 : 1
        setNeedsLayout()

        if let cached = source.cachedThumbnail(at: page) {
            loadTask?.cancel()
            loadTask = nil
            loadedPageKey = page
            imageView.image = cached
            return
        }

        if loadedPageKey == page, imageView.image != nil {
            return
        }

        loadTask?.cancel()
        loadedPageKey = page
        imageView.image = nil

        let maxPixel = Int((220 * displayScale).rounded(.up))
        loadTask = Task { [weak self] in
            let loaded = await source.thumbnail(at: page, maxPixelSize: maxPixel)
            guard !Task.isCancelled, let self, self.loadedPageKey == page else { return }
            self.imageView.image = loaded
        }
    }

    @objc private func handleTap() {
        onSelect?()
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard pageIndex >= 0 else { return nil }
        let page = pageIndex
        let marked = isBookmarked
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { [weak self] _ in
            let action = UIAction(
                title: marked ? "移除第 \(page + 1) 页书签" : "收藏第 \(page + 1) 页",
                image: UIImage(systemName: marked ? "bookmark.slash" : "bookmark")
            ) { _ in
                self?.onToggleBookmark?()
            }
            return UIMenu(children: [action])
        }
    }
}
