import SwiftData
import SwiftUI

/// 打开书籍的统一入口：开启「打开书籍时先显示详情页」时先展示详情页，否则直接进入阅读器。
struct BookOpenDestination: View {
    let book: Book
    @AppStorage("library.detailOnOpen") private var detailOnOpen = true

    var body: some View {
        if detailOnOpen {
            BookDetailScreen(book: book)
        } else if book.contentKind == "book" && book.fileFormat.lowercased() == "epub" {
            ReaderScreen(book: book)
        } else {
            ComicReaderScreen(book: book)
        }
    }
}

/// 书籍详情页：封面、书名作者、阅读进度与开始阅读入口、阅读统计与简介。
struct BookDetailScreen: View {
    let book: Book

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Query private var folders: [BookFolder]

    @State private var accent: UIColor?
    @State private var readingSeconds: Double = 0
    @State private var isReading = false
    @State private var isEditing = false
    @State private var isMoving = false
    @State private var errorMessage: String?

    private var isComic: Bool { book.contentKind == "comic" }
    private var section: ShelfSection { isComic ? .comics : .books }
    private var sectionFolders: [BookFolder] { folders.filter { $0.contentKind == book.contentKind } }
    private var folder: BookFolder? { sectionFolders.first { $0.id == book.folderID } }
    private var author: String { book.author.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    cover
                    header
                    progressCard
                    statsGrid
                    if let summary = book.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
                        summaryCard(summary)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.top, 64)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .toolbar(.hidden, for: .navigationBar)
            .background { background }
            .navigationDestination(for: FolderRoute.self) { route in
                FolderBooksView(folderID: route.id, folderName: route.name, section: route.section)
            }
            .overlay(alignment: .top) { topBar }
        }
        .fullScreenCover(isPresented: $isReading) { reader }
        .sheet(isPresented: $isEditing) { BookMetadataEditor(book: book) }
        .sheet(isPresented: $isMoving) { moveSheet }
        .alert("操作未完成", isPresented: Binding(
            get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(errorMessage ?? "") }
        .task { await loadAccent() }
        .task { await loadReadingSeconds() }
        .task { await backfillWordCount() }
    }

    // MARK: - 顶栏

    private var topBar: some View {
        HStack(spacing: 0) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .medium))
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .toolbarGlass(in: Circle(), interactive: true)
            .accessibilityLabel("关闭")

            Spacer(minLength: 0)

            HStack(spacing: 2) {
                iconButton("square.and.pencil", label: "编辑信息") { isEditing = true }
                iconButton("folder", label: "移动至系列") { isMoving = true }
            }
            .padding(3)
            .toolbarGlass(in: Capsule(), interactive: true)
        }
        .padding(.horizontal, 16)
        .padding(.top, 6)
    }

    private func iconButton(_ icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 40, height: 40)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    // MARK: - 主体

    private var cover: some View {
        ShelfCover(book: book, width: 200, icon: isComic ? "photo" : "book.closed")
            .frame(width: 200, height: 290)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.24), radius: 20, y: 12)
    }

    private var header: some View {
        VStack(spacing: 8) {
            if let folder {
                NavigationLink(value: FolderRoute(id: folder.id, name: folder.name, section: section)) {
                    HStack(spacing: 4) {
                        Text(folder.name)
                            .font(.subheadline)
                            .underline()
                        Image(systemName: "chevron.right")
                            .font(.caption2)
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            } else if let series = book.series?.trimmingCharacters(in: .whitespacesAndNewlines), !series.isEmpty {
                Text(series)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Text(book.title)
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)

            if !author.isEmpty {
                Text(author)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var progressCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("阅读进度")
                    .font(.headline)
                Text(progressLine)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            Button { isReading = true } label: {
                Text(primaryActionTitle)
                    .font(.headline)
                    .foregroundStyle(Color.accentColor)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(Color(.systemBackground).opacity(0.92), in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var statsGrid: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                statCell("阅读时间", icon: "clock", value: ReadingTimeFormat.string(from: readingSeconds))
                Divider().frame(height: 46)
                statCell("书籍格式", icon: "doc", value: book.fileFormat.uppercased())
            }
            Divider()
            HStack(spacing: 0) {
                if isComic {
                    statCell("页数", icon: "book.pages", value: book.pageCount > 0 ? "\(book.pageCount) 页" : "—")
                } else {
                    statCell("总字数", icon: "textformat.size", value: wordCountText)
                }
                Divider().frame(height: 46)
                statCell("阅读状态", icon: "book", value: statusText)
            }
        }
        .padding(.vertical, 6)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func statCell(_ title: String, icon: String, value: String) -> some View {
        VStack(spacing: 6) {
            Text(title)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Image(systemName: icon)
                .font(.system(size: 18, weight: .light))
            Text(value)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .padding(.horizontal, 8)
    }

    private func summaryCard(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("简介")
                .font(.headline)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var background: some View {
        Group {
            if let accent {
                LinearGradient(colors: backgroundColors(for: accent), startPoint: .top, endPoint: .bottom)
            } else {
                Color(.systemBackground)
            }
        }
        .ignoresSafeArea()
    }

    /// 与「继续阅读」卡片同一套主色渐变口径：按浅色/深色模式压低饱和度与亮度，保证文字对比度。
    private func backgroundColors(for accent: UIColor) -> [Color] {
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        accent.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        if colorScheme == .dark {
            let sat = min(s, 0.80)
            return [
                Color(hue: Double(h), saturation: Double(sat * 0.70), brightness: 0.22),
                Color(hue: Double(h), saturation: Double(sat * 0.85), brightness: 0.12)
            ]
        }
        let sat = min(s, 0.72)
        return [
            Color(hue: Double(h), saturation: Double(sat * 0.50), brightness: 0.93),
            Color(hue: Double(h), saturation: Double(sat * 0.66), brightness: 0.82)
        ]
    }

    // MARK: - 文案

    private var progressLine: String {
        let percent = Int((min(1, max(0, book.totalProgression)) * 100).rounded())
        let status: String
        switch book.readingStatus {
        case .unread:
            status = "尚未开始"
        case .reading:
            status = isComic && book.pageCount > 0
                ? "第 \(book.currentPageIndex + 1)/\(book.pageCount) 页 · 已读 \(percent)%"
                : "已读 \(percent)%"
        case .finished:
            status = "已读完"
        }
        guard let date = book.lastOpenedAt else { return status }
        return "\(Self.dateFormatter.string(from: date)) · \(status)"
    }

    private var statusText: String {
        switch book.readingStatus {
        case .unread: return "未读"
        case .reading: return "阅读中"
        case .finished: return "已读完"
        }
    }

    private var primaryActionTitle: String {
        switch book.readingStatus {
        case .unread: return "开始阅读"
        case .reading: return "继续阅读"
        case .finished: return "再读一遍"
        }
    }

    /// 中文习惯的字数：85000 → 8万5千字，1234 → 1234字。
    private var wordCountText: String {
        let count = book.wordCount
        guard count > 0 else { return "—" }
        guard count >= 10_000 else { return "\(count)字" }
        let wan = count / 10_000
        let qian = (count % 10_000) / 1000
        return qian > 0 ? "\(wan)万\(qian)千字" : "\(wan)万字"
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter
    }()

    // MARK: - 行为

    @ViewBuilder
    private var reader: some View {
        if book.contentKind == "book" && book.fileFormat.lowercased() == "epub" {
            ReaderScreen(book: book)
        } else {
            ComicReaderScreen(book: book)
        }
    }

    private var moveSheet: some View {
        MoveToFolderSheet(
            folders: sectionFolders,
            showsRemoveOption: book.folderID != nil,
            folderLabel: section.folderLabel,
            onMove: { folder in
                do {
                    try FolderChanges.move([book.id], into: folder?.id, in: context.container)
                } catch {
                    errorMessage = error.localizedDescription
                }
            },
            onCreate: { name in
                do {
                    try FolderChanges.create(name, kind: book.contentKind, moving: [book.id], in: context.container)
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
        )
    }

    private func loadAccent() async {
        guard book.hasCover, let color = await CoverImages.accentColor(forHash: book.fileHash) else { return }
        accent = color
    }

    private func loadReadingSeconds() async {
        let id = book.id
        let descriptor = FetchDescriptor<ReadingRecord>(predicate: #Predicate { $0.bookID == id })
        let records = (try? context.fetch(descriptor)) ?? []
        readingSeconds = records.reduce(0) { $0 + $1.duration }
    }

    /// 早于字数统计功能导入的书：首次打开详情页时补算一次并写回。
    private func backfillWordCount() async {
        guard !isComic, book.wordCount == 0, book.fileFormat.lowercased() == "epub" else { return }
        let url = BookStorage.fileURL(forHash: book.fileHash, fileFormat: book.fileFormat)
        let count = await Task.detached { EPUBWordCounter.count(fileURL: url) }.value
        guard count > 0, !Task.isCancelled else { return }
        book.wordCount = count
        try? context.save()
    }
}
