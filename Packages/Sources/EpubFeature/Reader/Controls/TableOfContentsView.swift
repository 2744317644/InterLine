import ReadiumShared
import SwiftUI
import InterLineCore

/// 小说目录与书签弹窗：1:1 复刻 Apple Books 样式——
/// 顶部左玻璃 `×` + 居中书名与页码副标题、原生胶囊分段控件（章节 / 书签）、
/// 极简分隔线章节列表（左侧章节标题、右侧起始页码）与同风格书签列表。
public struct TableOfContentsView: View {
    public let viewModel: ReaderViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [TOCEntry] = []
    @State private var isLoading = true
    @State private var showingBookmarks = false
    @State private var collapsedIDs: Set<UUID> = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var parentIDs: Set<UUID> = []

    private var currentID: UUID? {
        ReaderContentsIndex.currentEntry(
            in: entries,
            locator: viewModel.currentLocator,
            positions: viewModel.tocStartingPositions
        )?.id
    }

    private var displayEntries: [TOCEntry] {
        ReaderContentsIndex.displayEntries(entries, collapsed: collapsedIDs)
    }

    public var body: some View {
        VStack(spacing: 0) {
            headerBar
            segmentControl
            contents
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .presentationDetents([.large])
        .presentationDragIndicator(.hidden)
        .modifier(LegacyTOCSheetBackground())
        .task {
            await viewModel.loadPositionCount()
            entries = await viewModel.tableOfContents()
            // CR-411：目录视图自拉 TOC 时回写共享目录，滚动到下一章时标题不再缺失。
            if viewModel.tocEntries.isEmpty { viewModel.tocEntries = entries }
            parentIDs = ReaderContentsIndex.parentIDs(in: entries)
            isLoading = false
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

    // MARK: - 顶部标题栏（1:1 Apple Books：左 × + 居中书名与页码）

    private var headerBar: some View {
        HStack(spacing: 12) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .adaptiveGlass(in: Circle(), interactive: true)
            .accessibilityLabel("关闭")

            VStack(spacing: 2) {
                Text(viewModel.book.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text(viewModel.headerPageSummary)
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)

            Color.clear
                .frame(width: 44, height: 44)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 10)
    }

    // MARK: - 分段控件（章节 / 书签）

    private var segmentControl: some View {
        Picker("目录分类", selection: $showingBookmarks) {
            Text("章节").tag(false)
            Text("书签").tag(true)
        }
        .pickerStyle(.segmented)
        .appSensoryFeedback(.selection, trigger: showingBookmarks)
        .padding(.horizontal, 20)
        .padding(.bottom, 10)
    }

    // MARK: - 列表主体

    @ViewBuilder
    private var contents: some View {
        if showingBookmarks {
            bookmarkList
        } else if isLoading {
            ProgressView("正在载入目录")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if entries.isEmpty {
            ContentUnavailableView(
                "暂无目录",
                systemImage: "list.bullet",
                description: Text("可使用阅读页底部的进度条跳转。")
            )
        } else {
            chapterList
        }
    }

    private var chapterList: some View {
        let selected = currentID
        return ScrollViewReader { proxy in
            List {
                ForEach(displayEntries) { entry in
                    chapterRow(entry, active: entry.id == selected)
                        .id(entry.id)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .onChange(of: selected, initial: true) { _, id in
                if let id {
                    expandAncestors(of: id)
                    DispatchQueue.main.async {
                        proxy.scrollTo(id, anchor: .center)
                    }
                }
            }
        }
    }

    private func chapterRow(_ entry: TOCEntry, active: Bool) -> some View {
        let isParent = parentIDs.contains(entry.id)
        let collapsed = collapsedIDs.contains(entry.id)
        let pageNumber = viewModel.startingPosition(for: entry)

        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    viewModel.go(to: entry.link)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        Text(entry.title)
                            .font(.system(size: 16, weight: active ? .bold : .semibold))
                            .foregroundStyle(active ? Color.accentColor : .primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, CGFloat(min(entry.depth, 4)) * 16)

                        if let pageNumber {
                            Text("\(pageNumber)")
                                .font(.system(size: 15))
                                .foregroundStyle(active ? Color.accentColor : .secondary)
                                .monospacedDigit()
                        }
                    }
                    .frame(minHeight: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(active ? .isSelected : [])

                if isParent {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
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
                            .frame(width: 32, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(collapsed ? "展开「\(entry.title)」子目录" : "折叠「\(entry.title)」子目录")
                }
            }

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    private func expandAncestors(of id: UUID) {
        for ancestor in ReaderContentsIndex.ancestors(of: id, in: entries) {
            collapsedIDs.remove(ancestor)
        }
    }

    @ViewBuilder
    private var bookmarkList: some View {
        if viewModel.bookmarks.isEmpty {
            ContentUnavailableView(
                "暂无书签",
                systemImage: "bookmark",
                description: Text("点阅读页右上角的书签，保存当前位置。")
            )
        } else {
            List {
                ForEach(viewModel.bookmarks, id: \.self) { mark in
                    bookmarkRow(mark)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                        .swipeActions(edge: .trailing) {
                            Button("删除", role: .destructive) {
                                viewModel.deleteBookmark(mark)
                            }
                        }
                        .contextMenu {
                            Button(role: .destructive) {
                                viewModel.deleteBookmark(mark)
                            } label: {
                                Label("删除书签", systemImage: "trash")
                            }
                        }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
        }
    }

    private func bookmarkRow(_ mark: Locator) -> some View {
        VStack(spacing: 0) {
            Button {
                viewModel.go(to: mark)
                dismiss()
            } label: {
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(mark.title ?? viewModel.book.title)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        if let excerpt = mark.text.highlight?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !excerpt.isEmpty {
                            Text(excerpt)
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let position = mark.locations.position {
                        Text("\(position)")
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    } else if let progress = mark.locations.totalProgression {
                        Text(progress.formatted(.percent.precision(.fractionLength(1))))
                            .font(.system(size: 14))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .padding(.vertical, 14)
                .frame(minHeight: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("跳转到此书签，左滑或长按可删除")

            Rectangle()
                .fill(Color.primary.opacity(0.08))
                .frame(height: 0.5)
        }
    }

    public init(
        viewModel: ReaderViewModel
    ) {
        self.viewModel = viewModel
    }
}

private struct LegacyTOCSheetBackground: ViewModifier {
    func body(content: Self.Content) -> some View {
        if #available(iOS 26.0, *) {
            content
        } else {
            content.presentationBackground {
                ReadingSheetBackground()
            }
        }
    }
}
