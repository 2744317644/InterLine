import ReadiumShared
import SwiftUI

struct TableOfContentsView: View {
    @ObservedObject var viewModel: ReaderViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [TOCEntry] = []
    @State private var isLoading = true
    @State private var showingBookmarks = false
    @State private var search = ""

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var currentID: UUID? { ReaderContentsIndex.currentEntry(in: entries, locator: viewModel.currentLocator)?.id }
    private var visibleEntries: [TOCEntry] {
        entries.filter { query.isEmpty || $0.title.localizedStandardContains(query) }
    }
    private var visibleBookmarks: [Locator] {
        viewModel.bookmarks.filter {
            query.isEmpty || ($0.title ?? viewModel.book.title).localizedStandardContains(query)
                || ($0.text.highlight ?? "").localizedStandardContains(query)
        }
    }

    var body: some View {
        ReadingSettingsPanel(title: "目录与书签") {
            VStack(spacing: 0) {
                header
                navigationControls
                contents
            }
            .toolbarBackground(.hidden, for: .navigationBar)
        }
        .task {
            entries = await viewModel.tableOfContents()
            isLoading = false
        }
        .alert("书签", isPresented: Binding(
            get: { viewModel.bookmarkError != nil },
            set: { if !$0 { viewModel.bookmarkError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: { Text(viewModel.bookmarkError ?? "") }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "book.closed.fill")
                .font(.title2).foregroundStyle(Color.accentColor)
                .frame(width: 48, height: 56)
                .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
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
        }
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 16)
    }

    private var navigationControls: some View {
        VStack(spacing: 12) {
            Picker("导航", selection: $showingBookmarks) {
                Text("目录").tag(false)
                Text("书签 · \(viewModel.bookmarks.count)").tag(true)
            }
            .pickerStyle(.segmented)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField(showingBookmarks ? "搜索书签或摘录" : "搜索章节", text: $search)
                    .textFieldStyle(.plain).submitLabel(.search)
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(.secondary).accessibilityLabel("清除搜索")
                }
            }
            .font(.subheadline).padding(.horizontal, 12).frame(minHeight: 44)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12))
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
            List(visibleEntries) { entry in
                chapterRow(entry, active: entry.id == selected)
                    .id(entry.id)
                    .listRowInsets(EdgeInsets(top: 3, leading: 16, bottom: 3, trailing: 16))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            .listStyle(.plain).scrollContentBackground(.hidden)
            .onChange(of: selected, initial: true) { _, id in
                if query.isEmpty, let id { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private func chapterRow(_ entry: TOCEntry, active: Bool) -> some View {
        return Button {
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
