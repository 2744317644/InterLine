import SwiftData
import SwiftUI

/// 底部「搜索」页签：跨书库与漫画检索书名、作者与系列，支持直接打开阅读或进入系列详情。
struct LibrarySearchView: View {
    @Query private var allBooks: [Book]
    @Query(sort: \BookFolder.createdAt) private var allFolders: [BookFolder]
    @EnvironmentObject private var pendingDeletion: PendingDeletion

    @State private var search = ""
    @State private var path: [FolderRoute] = []
    @State private var selectedBook: Book?

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var visibleBooks: [Book] {
        allBooks.filter { !pendingDeletion.hiddenBookIDs.contains($0.id) }
    }

    private var visibleFolders: [BookFolder] {
        allFolders.filter { !pendingDeletion.hiddenFolderIDs.contains($0.id) }
    }

    private var folderNames: [UUID: String] {
        Dictionary(uniqueKeysWithValues: visibleFolders.map { ($0.id, $0.name) })
    }

    private var recentBooks: [Book] {
        visibleBooks
            .filter { $0.lastOpenedAt != nil }
            .sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
            .prefix(8)
            .map { $0 }
    }

    private var matchedFolders: [BookFolder] {
        guard !query.isEmpty else { return [] }
        return visibleFolders.filter { $0.matchesShelfSearch(query) }
    }

    private var matchedBooks: [Book] {
        guard !query.isEmpty else { return [] }
        return visibleBooks
            .filter { $0.contentKind == "book" && $0.matchesShelfSearch(query) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private var matchedComics: [Book] {
        guard !query.isEmpty else { return [] }
        return visibleBooks
            .filter { $0.contentKind == "comic" && $0.matchesShelfSearch(query) }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    var body: some View {
        NavigationStack(path: $path) {
            content
                .navigationTitle("搜索")
                .searchable(
                    text: $search,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "搜索书名、作者或系列"
                )
                .navigationDestination(for: FolderRoute.self) { route in
                    FolderBooksView(folderID: route.id, folderName: route.name, section: route.section)
                }
        }
        .fullScreenCover(item: $selectedBook) { book in
            if book.contentKind == "book" && book.fileFormat.lowercased() == "epub" {
                ReaderScreen(book: book)
            } else {
                ComicReaderScreen(book: book)
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if query.isEmpty {
            if recentBooks.isEmpty {
                ContentUnavailableView(
                    "搜索书架",
                    systemImage: "magnifyingglass",
                    description: Text("输入书名、作者或系列名称即可检索书库与漫画。")
                )
            } else {
                List {
                    Section("最近阅读") {
                        ForEach(recentBooks) { book in
                            bookRow(book)
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        } else if matchedFolders.isEmpty && matchedBooks.isEmpty && matchedComics.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            List {
                if !matchedFolders.isEmpty {
                    Section("系列") {
                        ForEach(matchedFolders) { folder in
                            folderRow(folder)
                        }
                    }
                }
                if !matchedBooks.isEmpty {
                    Section("书库") {
                        ForEach(matchedBooks) { book in
                            bookRow(book)
                        }
                    }
                }
                if !matchedComics.isEmpty {
                    Section("漫画") {
                        ForEach(matchedComics) { book in
                            bookRow(book)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func folderRow(_ folder: BookFolder) -> some View {
        let section: ShelfSection = folder.contentKind == "comic" ? .comics : .books
        let count = visibleBooks.filter { $0.folderID == folder.id }.count
        return NavigationLink(value: FolderRoute(id: folder.id, name: folder.name, section: section)) {
            HStack(spacing: 12) {
                Image(systemName: section == .comics ? "photo.stack" : "books.vertical")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(width: 38, height: 52)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                VStack(alignment: .leading, spacing: 3) {
                    Text(folder.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Text("\(section.rawValue) · \(count) 本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func bookRow(_ book: Book) -> some View {
        let isComic = book.contentKind == "comic"
        let series = book.folderID.flatMap { folderNames[$0] }
        let subtitle = rowSubtitle(for: book, isComic: isComic, series: series)
        return Button {
            selectedBook = book
        } label: {
            HStack(spacing: 12) {
                ShelfCover(book: book, width: 38, icon: isComic ? "photo" : "book.closed")
                    .frame(width: 38, height: 54)
                    .shelfCoverStyle()
                VStack(alignment: .leading, spacing: 3) {
                    Text(book.title)
                        .font(.body.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func rowSubtitle(for book: Book, isComic: Bool, series: String?) -> String {
        var parts: [String] = []
        if isComic {
            parts.append("漫画")
            if book.pageCount > 0 { parts.append("\(book.pageCount) 页") }
        } else {
            let author = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
            if !author.isEmpty { parts.append(author) }
        }
        if let series, !series.isEmpty { parts.append(series) }
        if book.readingStatus == .finished {
            parts.append("已读完")
        } else if book.readingStatus == .reading {
            let pct = Int((min(1, max(0, book.totalProgression)) * 100).rounded())
            parts.append("已读 \(pct)%")
        }
        return parts.joined(separator: " · ")
    }
}
