import ReadiumShared
import SwiftUI

struct TableOfContentsView: View {
    @ObservedObject var viewModel: ReaderViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var entries: [TOCEntry] = []
    @State private var isLoading = true
    @State private var showingBookmarks = false

    var body: some View {
        NavigationStack {
            Group {
                if showingBookmarks {
                    bookmarkList
                } else if isLoading {
                    ProgressView()
                } else if entries.isEmpty {
                    Text("本书没有目录")
                        .foregroundStyle(.secondary)
                } else {
                    List(entries) { entry in
                        Button {
                            viewModel.go(to: entry.link)
                            dismiss()
                        } label: {
                            Text(entry.title)
                                .lineLimit(2)
                                .padding(.leading, CGFloat(entry.depth) * 16)
                        }
                        .foregroundStyle(.primary)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("目录与书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    Picker("导航", selection: $showingBookmarks) {
                        Text("目录").tag(false)
                        Text("书签").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 164)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
            }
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
        } message: {
            Text(viewModel.bookmarkError ?? "")
        }
    }

    @ViewBuilder
    private var bookmarkList: some View {
        if viewModel.bookmarks.isEmpty {
            ContentUnavailableView("暂无书签", systemImage: "bookmark",
                                   description: Text("点阅读页右上角的书签，保存当前位置。"))
        } else {
            List {
                ForEach(viewModel.bookmarks, id: \.self) { mark in
                    Button {
                        viewModel.go(to: mark)
                        dismiss()
                    } label: {
                        HStack {
                            Image(systemName: "bookmark.fill")
                                .foregroundStyle(.secondary)
                            Text(mark.title ?? viewModel.book.title)
                                .lineLimit(2)
                            Spacer()
                            if let position = mark.locations.position {
                                Text("位置 \(position)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .foregroundStyle(.primary)
                }
                .onDelete(perform: viewModel.deleteBookmarks)
            }
            .listStyle(.plain)
        }
    }
}
