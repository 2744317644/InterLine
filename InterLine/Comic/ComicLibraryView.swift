import SwiftData
import SwiftUI
import UIKit

struct ComicLibraryView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Book.addedAt, order: .reverse) private var allBooks: [Book]

    @State private var selectedBook: Book?
    @State private var pendingDeleteBook: Book?

    @AppStorage("shelf.style") private var shelfStyle = "标准"
    private var columns: [GridItem] { AppAppearance.columns(shelfStyle) }

    private var comics: [Book] { allBooks.filter { $0.contentKind == "comic" } }

    var body: some View {
        NavigationStack {
            Group {
                if comics.isEmpty {
                    emptyState
                } else {
                    grid
                }
            }
            .navigationTitle("漫画")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { ShelfSwitchButton() }
                ToolbarItem(placement: .topBarTrailing) { ShelfImportButton() }
            }
            .alert("删除漫画？", isPresented: Binding(
                get: { pendingDeleteBook != nil },
                set: { if !$0 { pendingDeleteBook = nil } }
            )) {
                Button("删除", role: .destructive) {
                    if let book = pendingDeleteBook {
                        delete(book)
                    }
                    pendingDeleteBook = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeleteBook = nil
                }
            } message: {
                Text(pendingDeleteBook.map { "将删除《\($0.title)》及其阅读记录，此操作不可撤销。" } ?? "")
            }
        }
        .fullScreenCover(item: $selectedBook) { book in
            ComicReaderScreen(book: book)
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(comics) { book in
                    ComicCell(book: book)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedBook = book
                        }
                        .onLongPressGesture(minimumDuration: 0.35) {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            pendingDeleteBook = book
                        }
                }
            }
            .padding()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.stack")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("漫画是空的")
                .font(.headline)
            Text("点右上角 + 批量导入 EPUB、PDF 或 MOBI 漫画，\n或用其他应用打开 PDF / MOBI。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private func delete(_ book: Book) {
        BookStorage.deleteFiles(forHash: book.fileHash)
        let bookID = book.id
        let descriptor = FetchDescriptor<ReadingRecord>(
            predicate: #Predicate<ReadingRecord> { $0.bookID == bookID }
        )
        if let records = try? context.fetch(descriptor) {
            for record in records {
                context.delete(record)
            }
        }
        context.delete(book)
        try? context.save()
    }
}

private struct ComicCell: View {
    @AppStorage("shelf.style") private var style = "标准"
    private var width: CGFloat { AppAppearance.width(style) }
    let book: Book

    var body: some View {
        let layout = style == "列表" ? AnyLayout(HStackLayout(spacing: 14)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        return layout {
            ZStack(alignment: .topLeading) {
                cover
                    .frame(width: width, height: width * 1.45)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .shadow(radius: 2, y: 1)
                Text(book.fileFormat.uppercased())
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                    .padding(5)
            }

            VStack(alignment: .leading, spacing: 5) {
                Text(book.title)
                    .font(style == "列表" ? .body : .caption)
                    .fontWeight(.medium)
                    .lineLimit(2)
                if book.pageCount > 0 {
                    Text("\(book.pageCount) 页")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if book.totalProgression > 0 {
                    ProgressView(value: book.totalProgression)
                        .progressViewStyle(.linear)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: style == "列表" ? .infinity : width)
    }

    @ViewBuilder private var cover: some View {
        if book.hasCover, let image = BookStorage.coverImage(forHash: book.fileHash) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Rectangle().fill(Color(.secondarySystemBackground))
                VStack(spacing: 8) {
                    Image(systemName: "photo")
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text(book.title)
                        .font(.caption2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 6)
                        .lineLimit(4)
                }
            }
        }
    }
}
