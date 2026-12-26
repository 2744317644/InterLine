import SwiftUI
import UIKit

/// 漫画页面网格与书签视图（1:1 复刻 Apple Books 固定版式网格）：
/// 顶部悬浮液态玻璃图标分段胶囊（全部页面网格 / 书签）与右侧圆形 `×` 关闭按钮，
/// 下方 2 列对开缩略图网格，每页右下角显示白底黑字页码，已加书签页右上角显示红色书签丝带。
struct ComicBookmarksView: View {
    enum Tab: Hashable {
        case pages
        case bookmarks
    }

    @ObservedObject var viewModel: ComicReaderViewModel
    let rightToLeft: Bool
    let background: ComicBackground
    var onSelectPage: ((Int) -> Void)? = nil
    var onClose: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTab: Tab = .pages

    private var bookmarkedSet: Set<Int> { Set(viewModel.bookmarks) }

    /// 计算指定页在 2 列网格中所处的列（用于从当前阅读页缩放到目录页对应列的锚点）。
    static func zoomAnchor(forPage page: Int, rightToLeft: Bool) -> UnitPoint {
        let spreadIndex = max(0, page) / 2
        let isSecondInRow = spreadIndex % 2 == 1
        let onLeftColumn = rightToLeft ? isSecondInRow : !isSecondInRow
        return UnitPoint(x: onLeftColumn ? 0.27 : 0.73, y: 0.50)
    }

    private func closeView() {
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    /// 将漫画页面组织为对开卡片（尊重 RTL / LTR 顺序，与 Apple Books 图一图二一致）。
    private var allSpreads: [ComicGridSpread] {
        let count = viewModel.pageCount
        guard count > 0 else { return [] }
        var spreads: [ComicGridSpread] = []
        var index = 0
        while index < count {
            if index + 1 < count {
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

    /// 书签页：仅展示包含书签的对开卡片。
    private var bookmarkedSpreads: [ComicGridSpread] {
        allSpreads.filter { spread in
            spread.pages.contains(where: { bookmarkedSet.contains($0) })
        }
    }

    /// 按行重排 2 列网格：RTL 漫画每行从右往左排（如 [27|26] [25|24]），LTR 从左往右排。
    private func orderedForTwoColumnGrid(_ spreads: [ComicGridSpread]) -> [ComicGridSpread?] {
        guard rightToLeft else { return spreads.map { Optional($0) } }
        var result: [ComicGridSpread?] = []
        var i = 0
        while i < spreads.count {
            if i + 1 < spreads.count {
                result.append(spreads[i + 1])
                result.append(spreads[i])
            } else {
                // 单张尾项在 RTL 下靠右对齐，与 Apple Books 图二一致。
                result.append(nil)
                result.append(spreads[i])
            }
            i += 2
        }
        return result
    }

    private var currentSpreadID: Int? {
        allSpreads.first(where: { $0.pages.contains(viewModel.currentPageIndex) })?.id
    }

    var body: some View {
        ZStack {
            background.color.ignoresSafeArea()

            contentGrid
        }
        .safeAreaInset(edge: .top, spacing: 0) {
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
                // 中间：悬浮玻璃分段胶囊（全部页面网格 / 书签）
                HStack(spacing: 4) {
                    tabButton(tab: .pages, icon: "square.grid.3x2", label: "全部页面")
                    tabButton(tab: .bookmarks, icon: "bookmark", label: "书签")
                }
                .padding(4)
                .frame(height: 48)
                .toolbarGlass(in: Capsule(), interactive: true)

                // 右侧：圆形玻璃关闭按钮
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
    private var contentGrid: some View {
        if selectedTab == .bookmarks && bookmarkedSpreads.isEmpty {
            ContentUnavailableView(
                "暂无书签",
                systemImage: "bookmark",
                description: Text("点阅读页右上角的书签，保存当前页。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if allSpreads.isEmpty {
            ContentUnavailableView(
                "暂无页面",
                systemImage: "photo",
                description: Text("未能读取这本漫画的页面。")
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let spreads = selectedTab == .pages ? allSpreads : bookmarkedSpreads
            let slots = orderedForTwoColumnGrid(spreads)
            let columns = [
                GridItem(.flexible(), spacing: 14),
                GridItem(.flexible(), spacing: 14),
            ]

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(Array(slots.enumerated()), id: \.offset) { item in
                            if let spread = item.element {
                                ComicSpreadGridCard(
                                    spread: spread,
                                    source: viewModel.source,
                                    currentPage: viewModel.currentPageIndex,
                                    bookmarkedPages: bookmarkedSet,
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
                                .id(spread.id)
                            } else {
                                Color.clear
                                    .aspectRatio(1.38, contentMode: .fit)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
                .onAppear {
                    if selectedTab == .pages, let target = currentSpreadID {
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
    }
}

private struct ComicGridSpread: Identifiable, Hashable {
    let id: Int
    let pages: [Int]
}

private struct ComicSpreadGridCard: View {
    let spread: ComicGridSpread
    let source: ComicPageSource
    let currentPage: Int
    let bookmarkedPages: Set<Int>
    let onSelectPage: (Int) -> Void
    let onToggleBookmark: (Int) -> Void

    @Environment(\.displayScale) private var displayScale
    @State private var images: [Int: UIImage] = [:]

    private var containsCurrent: Bool {
        spread.pages.contains(currentPage)
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

        HStack(spacing: 0) {
            ForEach(Array(spread.pages.enumerated()), id: \.element) { item in
                let page = item.element
                let isBookmarked = bookmarkedPages.contains(page)
                Button {
                    onSelectPage(page)
                } label: {
                    pageTile(page: page, bookmarked: isBookmarked)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button {
                        onToggleBookmark(page)
                    } label: {
                        Label(
                            isBookmarked ? "移除第 \(page + 1) 页书签" : "收藏第 \(page + 1) 页",
                            systemImage: isBookmarked ? "bookmark.slash" : "bookmark"
                        )
                    }
                }

                if item.offset < spread.pages.count - 1 {
                    Rectangle()
                        .fill(Color.black.opacity(0.14))
                        .frame(width: 0.5)
                }
            }
        }
        .aspectRatio(1.38, contentMode: .fit)
        .background(Color.white)
        .clipShape(shape)
        .overlay {
            shape.strokeBorder(
                containsCurrent ? Color.accentColor : Color.primary.opacity(0.14),
                lineWidth: containsCurrent ? 2 : 0.5
            )
        }
        .task(id: spread.pages) {
            await loadThumbnails()
        }
    }

    private func pageTile(page: Int, bookmarked: Bool) -> some View {
        let image = source.cachedThumbnail(at: page) ?? images[page]
        return ZStack {
            Color.white
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
            } else {
                Color(.secondarySystemBackground)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .overlay(alignment: .topTrailing) {
            if bookmarked {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Color.red)
                    .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                    .padding(.trailing, 5)
                    .offset(y: -2)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            Text("\(page + 1)")
                .font(.system(size: 12, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(Color.black)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                .padding(4)
        }
        .background {
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ComicGridPageFramesKey.self,
                    value: [page: proxy.frame(in: .named("comicReaderCanvas"))]
                )
            }
        }
        .contentShape(Rectangle())
    }

    @MainActor
    private func loadThumbnails() async {
        let maxPixel = Int((220 * displayScale).rounded(.up))
        for page in spread.pages {
            guard !Task.isCancelled else { return }
            if source.cachedThumbnail(at: page) != nil || images[page] != nil { continue }
            if let loaded = await source.thumbnail(at: page, maxPixelSize: maxPixel), !Task.isCancelled {
                images[page] = loaded
            }
        }
    }
}

/// 上报目录缩略图网格中每个可见页在阅读器画布坐标系中的精确位置，供进出目录页的窗口飞入/展开动画对齐目标页。
struct ComicGridPageFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]

    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}
