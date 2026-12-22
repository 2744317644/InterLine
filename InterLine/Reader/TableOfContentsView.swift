import ReadiumShared
import SwiftUI

struct TableOfContentsView: View {
    @ObservedObject var viewModel: ReaderViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [TOCEntry] = []
    @State private var isLoading = true
    @State private var showingBookmarks = false
    @State private var search = ""
    @State private var searchActive = false
    @State private var detent: PresentationDetent = .medium
    @State private var infoExpanded = false
    @State private var collapsedIDs: Set<UUID> = []

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var currentID: UUID? { ReaderContentsIndex.currentEntry(in: entries, locator: viewModel.currentLocator)?.id }
    private var visibleEntries: [TOCEntry] {
        entries.filter { query.isEmpty || $0.title.localizedStandardContains(query) }
    }
    /// 折叠时隐藏子层级；搜索时平铺全部匹配，保证折叠层级内的条目也能找到。
    private var displayEntries: [TOCEntry] {
        query.isEmpty
            ? ReaderContentsIndex.displayEntries(entries, collapsed: collapsedIDs)
            : visibleEntries
    }
    @State private var parentIDs: Set<UUID> = []
    private var visibleBookmarks: [Locator] {
        viewModel.bookmarks.filter {
            query.isEmpty || ($0.title ?? viewModel.book.title).localizedStandardContains(query)
                || ($0.text.highlight ?? "").localizedStandardContains(query)
        }
    }

    var body: some View {
        ReadingSettingsPanel(title: "目录与书签", selectedDetent: $detent) {
            VStack(spacing: 0) {
                header
                navigationControls
                contents
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .task {
            entries = await viewModel.tableOfContents()
            parentIDs = ReaderContentsIndex.parentIDs(in: entries)
            isLoading = false
        }
        .onChange(of: detent) { _, newValue in
            infoExpanded = newValue == .large
        }
        .alert("书签", isPresented: Binding(
            get: { viewModel.bookmarkError != nil },
            set: { if !$0 { viewModel.bookmarkError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: { Text(viewModel.bookmarkError ?? "") }
    }

    // MARK: - 书籍信息（半屏紧凑，展开完整）

    @ViewBuilder
    private var header: some View {
        if infoExpanded {
            fullHeader
        } else {
            compactHeader
        }
    }

    private var compactHeader: some View {
        HStack(spacing: 10) {
            ShelfCover(book: viewModel.book, width: 34, icon: "book.closed.fill")
                .frame(width: 34, height: 49)
                .shelfCoverStyle()
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.book.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                HStack(spacing: 5) {
                    Text(viewModel.chapterTitle ?? "当前阅读位置").lineLimit(1)
                    Spacer(minLength: 4)
                    Text(viewModel.totalProgression.formatted(.percent.precision(.fractionLength(1))))
                        .monospacedDigit()
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            Button {
                setInfoExpanded(true)
            } label: {
                Image(systemName: "chevron.down")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("展开书籍信息")
        }
        .padding(.horizontal, 20).padding(.top, 6).padding(.bottom, 10)
    }

    private var fullHeader: some View {
        HStack(alignment: .top, spacing: 12) {
            ShelfCover(book: viewModel.book, width: 52, icon: "book.closed.fill")
                .frame(width: 52, height: 75)
                .shelfCoverStyle()
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(viewModel.book.title).font(.headline).lineLimit(2)
                if !viewModel.book.author.isEmpty {
                    Text(viewModel.book.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
                HStack(spacing: 6) {
                    Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                    Text(viewModel.chapterTitle ?? "当前阅读位置").lineLimit(1)
                    Spacer(minLength: 4)
                    Text(viewModel.totalProgression.formatted(.percent.precision(.fractionLength(1))))
                        .monospacedDigit()
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
            Button {
                setInfoExpanded(false)
            } label: {
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("收起书籍信息")
        }
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 16)
    }

    private func setInfoExpanded(_ expanded: Bool) {
        infoExpanded = expanded
        detent = expanded ? .large : .medium
    }

    // MARK: - 导航与搜索

    private var navigationControls: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Picker("导航", selection: $showingBookmarks) {
                    Text("目录").tag(false)
                    Text("书签 · \(viewModel.bookmarks.count)").tag(true)
                }
                .pickerStyle(.segmented)
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        searchActive.toggle()
                        if !searchActive { search = "" }
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(searchActive ? Color.accentColor : .secondary)
                        .frame(width: 36, height: 36)
                        .background(searchActive ? Color.accentColor.opacity(0.15) : Color.primary.opacity(0.06),
                                    in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(searchActive ? "收起搜索" : "展开搜索")
            }
            if searchActive {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField(showingBookmarks ? "搜索书签或摘录" : "搜索章节", text: $search)
                        .textFieldStyle(.plain).submitLabel(.search)
                    if !search.isEmpty {
                        Button { search = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .foregroundStyle(.secondary).accessibilityLabel("清除搜索")
                    }
                }
                .font(.subheadline).padding(.horizontal, 12).frame(minHeight: 44)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 20).padding(.bottom, 12)
    }

    @ViewBuilder
    private var contents: some View {
        if showingBookmarks {
            bookmarkList
        } else if isLoading {
            ProgressView("正在载入目录").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if entries.isEmpty {
            ContentUnavailableView("暂无目录", systemImage: "list.bullet",
                                   description: Text("可使用阅读页底部的进度条跳转。"))
        } else if visibleEntries.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            chapterList
        }
    }

    private var chapterList: some View {
        let selected = currentID
        return ScrollViewReader { proxy in
            List(displayEntries) { entry in
                chapterRow(entry, active: entry.id == selected)
                    .id(entry.id)
                    .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .contentMargins(.bottom, 58, for: .scrollContent)
            .overlay(alignment: .bottomTrailing) {
                if let selected {
                    Button {
                        search = ""
                        searchActive = false
                        expandAncestors(of: selected)
                        DispatchQueue.main.async {
                            withAnimation { proxy.scrollTo(selected, anchor: .center) }
                        }
                    } label: {
                        Label("定位当前章节", systemImage: "scope")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 12)
                            .frame(minHeight: 34)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .adaptiveGlass(in: Capsule(), interactive: true)
                    .padding(12)
                    .accessibilityHint("滚动到正在阅读的章节")
                }
            }
            .onChange(of: selected, initial: true) { _, id in
                if query.isEmpty, let id {
                    expandAncestors(of: id)
                    DispatchQueue.main.async { proxy.scrollTo(id, anchor: .center) }
                }
            }
        }
    }

    private func chapterRow(_ entry: TOCEntry, active: Bool) -> some View {
        let isParent = parentIDs.contains(entry.id)
        let collapsed = collapsedIDs.contains(entry.id)
        return HStack(spacing: 0) {
            Button {
                viewModel.go(to: entry.link)
                dismiss()
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: entry.depth == 0 ? "text.alignleft" : "arrow.turn.down.right")
                        .font(.caption).foregroundStyle(active ? Color.accentColor : Color.secondary)
                        .frame(width: 18).accessibilityHidden(true)
                    Text(entry.title)
                        .font(.subheadline.weight(active ? .semibold : .regular)).lineLimit(3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if active {
                        Text("正在读").font(.caption2.weight(.medium)).foregroundStyle(Color.accentColor)
                    }
                }
                .padding(14)
                .background(active ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.035),
                            in: RoundedRectangle(cornerRadius: 14))
                .padding(.leading, CGFloat(min(entry.depth, 4)) * 12)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).foregroundStyle(.primary)
            .accessibilityAddTraits(active ? .isSelected : [])
            if isParent && query.isEmpty {
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if collapsed {
                            collapsedIDs.remove(entry.id)
                        } else {
                            collapsedIDs.insert(entry.id)
                        }
                    }
                } label: {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(collapsed ? "展开「\(entry.title)」子目录" : "折叠「\(entry.title)」子目录")
            }
        }
    }

    /// 定位当前章节前展开其全部上级，避免目标被折叠隐藏。
    private func expandAncestors(of id: UUID) {
        for ancestor in ReaderContentsIndex.ancestors(of: id, in: entries) {
            collapsedIDs.remove(ancestor)
        }
    }

    @ViewBuilder
    private var bookmarkList: some View {
        if viewModel.bookmarks.isEmpty {
            ContentUnavailableView("暂无书签", systemImage: "bookmark",
                                   description: Text("点阅读页右上角的书签，保存当前位置。"))
        } else if visibleBookmarks.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            List {
                ForEach(visibleBookmarks, id: \.self) { mark in
                    bookmarkRow(mark)
                        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing) {
                            Button("删除", role: .destructive) { viewModel.deleteBookmark(mark) }
                        }
                        .contextMenu {
                            Button(role: .destructive) { viewModel.deleteBookmark(mark) } label: {
                                Label("删除书签", systemImage: "trash")
                            }
                        }
                }
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
        }
    }

    private func bookmarkRow(_ mark: Locator) -> some View {
        Button {
            viewModel.go(to: mark)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "bookmark.fill").foregroundStyle(Color.accentColor)
                    .frame(width: 32, height: 36)
                    .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 7) {
                    Text(mark.title ?? viewModel.book.title).font(.subheadline.weight(.medium)).lineLimit(2)
                    if let excerpt = mark.text.highlight?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !excerpt.isEmpty {
                        Text(excerpt).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                    HStack(spacing: 8) {
                        if let position = mark.locations.position { Text("位置 \(position)") }
                        if let progress = mark.locations.totalProgression {
                            Text(progress.formatted(.percent.precision(.fractionLength(1))))
                        }
                    }
                    .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    .padding(.top, 10).accessibilityHidden(true)
            }
            .padding(14)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).foregroundStyle(.primary)
        .accessibilityHint("跳转到此书签，左滑或长按可删除")
    }
}
