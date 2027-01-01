import SwiftData
import SwiftUI
import InterLineCore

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

    /// CR-404：一次 body 求值只遍历一遍可见书与系列，避免计算属性重复过滤与每行再做 O(N) 统计。
    private struct SearchResults {
        let recentBooks: [Book]
        let matchedFolders: [BookFolder]
        let matchedBooks: [Book]
        let matchedComics: [Book]
        let folderNames: [UUID: String]
        let folderCounts: [UUID: Int]
    }

    private static func normalize(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
    }

    private func makeResults() -> SearchResults {
        let allBooks = self.allBooks
        let allFolders = self.allFolders
        let hiddenBookIDs = pendingDeletion.hiddenBookIDs
        let hiddenFolderIDs = pendingDeletion.hiddenFolderIDs
        let visibleBooks = allBooks.filter { !hiddenBookIDs.contains($0.id) }
        let visibleFolders = allFolders.filter { !hiddenFolderIDs.contains($0.id) }
        let folderNames = Dictionary(
            visibleFolders.map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
        var folderCounts: [UUID: Int] = [:]
        folderCounts.reserveCapacity(visibleFolders.count)
        for book in visibleBooks {
            guard let folderID = book.folderID else { continue }
            folderCounts[folderID, default: 0] += 1
        }
        let normalizedQuery = Self.normalize(query)
        guard !normalizedQuery.isEmpty else {
            let recent = visibleBooks
                .filter { $0.lastOpenedAt != nil }
                .sorted { ($0.lastOpenedAt ?? .distantPast) > ($1.lastOpenedAt ?? .distantPast) }
                .prefix(8)
                .map { $0 }
            return SearchResults(
                recentBooks: recent,
                matchedFolders: [],
                matchedBooks: [],
                matchedComics: [],
                folderNames: folderNames,
                folderCounts: folderCounts
            )
        }
        let matchedFolders = visibleFolders.filter { Self.normalize($0.name).contains(normalizedQuery) }
        var matchedBooks: [Book] = []
        var matchedComics: [Book] = []
        for book in visibleBooks {
            let haystack = Self.normalize(book.title + "\n" + book.author + "\n" + (book.series ?? ""))
            guard haystack.contains(normalizedQuery) else { continue }
            if book.contentKind == "comic" {
                matchedComics.append(book)
            } else if book.contentKind == "book" {
                matchedBooks.append(book)
            }
        }
        matchedBooks.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        matchedComics.sort { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return SearchResults(
            recentBooks: [],
            matchedFolders: matchedFolders,
            matchedBooks: matchedBooks,
            matchedComics: matchedComics,
            folderNames: folderNames,
            folderCounts: folderCounts
        )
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
        .bookOpenPresenter(selectedBook: $selectedBook)
    }

    @ViewBuilder
    private var content: some View {
        let results = makeResults()
        if query.isEmpty {
            if results.recentBooks.isEmpty {
                ContentUnavailableView(
                    "搜索书架",
                    systemImage: "magnifyingglass",
                    description: Text("输入书名、作者或系列名称即可检索书库与漫画。")
                )
            } else {
                List {
                    Section("最近阅读") {
                        ForEach(results.recentBooks) { book in
                            bookRow(book, folderNames: results.folderNames)
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        } else if results.matchedFolders.isEmpty && results.matchedBooks.isEmpty && results.matchedComics.isEmpty {
            ContentUnavailableView.search(text: query)
        } else {
            List {
                if !results.matchedFolders.isEmpty {
                    Section("系列") {
                        ForEach(results.matchedFolders) { folder in
                            folderRow(folder, bookCount: results.folderCounts[folder.id] ?? 0)
                        }
                    }
                }
                if !results.matchedBooks.isEmpty {
                    Section("书库") {
                        ForEach(results.matchedBooks) { book in
                            bookRow(book, folderNames: results.folderNames)
                        }
                    }
                }
                if !results.matchedComics.isEmpty {
                    Section("漫画") {
                        ForEach(results.matchedComics) { book in
                            bookRow(book, folderNames: results.folderNames)
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func folderRow(_ folder: BookFolder, bookCount: Int) -> some View {
        let section: ShelfSection = folder.contentKind == "comic" ? .comics : .books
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
                    Text("\(section.rawValue) · \(bookCount) 本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func bookRow(_ book: Book, folderNames: [UUID: String]) -> some View {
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
