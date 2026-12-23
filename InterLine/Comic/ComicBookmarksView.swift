import SwiftUI

/// 漫画书签面板：与电子书目录面板同一套卡片样式，按页码升序排列。
struct ComicBookmarksView: View {
    @ObservedObject var viewModel: ComicReaderViewModel
    @Environment(\.dismiss) private var dismiss

    private var count: Int { max(viewModel.pageCount, 1) }

    var body: some View {
        ReadingSettingsPanel(title: "书签") {
            VStack(spacing: 0) {
                header
                if viewModel.bookmarks.isEmpty {
                    ContentUnavailableView("暂无书签", systemImage: "bookmark",
                                           description: Text("点阅读页右上角的书签，保存当前页。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    bookmarkList
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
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
            ShelfCover(book: viewModel.book, width: 52, icon: "photo")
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
                    Text("第 \(viewModel.currentPageIndex + 1) 页").lineLimit(1)
                    Spacer(minLength: 4)
                    Text(progress(of: viewModel.currentPageIndex).formatted(.percent.precision(.fractionLength(1))))
                        .monospacedDigit()
                }
                .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 16)
    }

    private var bookmarkList: some View {
        List {
            ForEach(viewModel.bookmarks, id: \.self) { page in
                bookmarkRow(page)
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    .swipeActions(edge: .trailing) {
                        Button("删除", role: .destructive) { viewModel.deleteBookmark(page) }
                    }
                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .contextMenu {
                        Button(role: .destructive) { viewModel.deleteBookmark(page) } label: {
                            Label("删除书签", systemImage: "trash")
                        }
                    }
            }
        }
        .listStyle(.plain).scrollContentBackground(.hidden)
    }

    private func bookmarkRow(_ page: Int) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return Button {
            viewModel.setPage(page)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "bookmark.fill").foregroundStyle(Color.accentColor)
                    .frame(width: 32, height: 36)
                    .background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 7) {
                    Text("第 \(page + 1) 页").font(.subheadline.weight(.medium))
                    Text("共 \(count) 页 · \(progress(of: page).formatted(.percent.precision(.fractionLength(1))))")
                        .font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary)
                    .padding(.top, 10).accessibilityHidden(true)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: shape)
            .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
            .clipShape(shape)
            .contentShape(shape)
        }
        .buttonStyle(NoFlashButtonStyle()).foregroundStyle(.primary)
        .accessibilityHint("跳转到此书签，左滑或长按可删除")
    }

    private func progress(of page: Int) -> Double {
        viewModel.pageCount > 1 ? Double(page) / Double(viewModel.pageCount - 1) : 1
    }
}
