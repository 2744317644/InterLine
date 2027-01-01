import SwiftData
import SwiftUI
import InterLineCore
import ComicFeature
import EpubFeature
import RemoteSources

/// 直接进入阅读器（电子书或漫画）的统一分发视图。
struct BookReaderDestination: View {
    let book: Book
    @EnvironmentObject private var webdav: WebDAVStore

    var body: some View {
        if book.contentKind == "book" && book.fileFormat.lowercased() == "epub" {
            ReaderScreen(book: book, sync: webdav)
        } else {
            ComicReaderScreen(book: book, sync: webdav)
        }
    }
}

/// 统一的书籍打开呈现器：开启「打开书籍时先显示详情页」时以原生 `.sheet` 大卡片弹出详情页（非全屏），
/// 关闭时直接以 `.fullScreenCover` 进入沉浸阅读器；无论哪种方式进入，退出阅读都直接回到当前书架/文件夹。
private struct BookOpenPresenterModifier: ViewModifier {
    @Binding var selectedBook: Book?
    @Environment(AppConfigStore.self) private var config
    private var detailOnOpen: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.libraryDetailOnOpen] }
    }

    private var sheetBook: Binding<Book?> {
        Binding(
            get: { detailOnOpen ? selectedBook : nil },
            set: { if $0 == nil { selectedBook = nil } }
        )
    }

    private var directReaderBook: Binding<Book?> {
        Binding(
            get: { detailOnOpen ? nil : selectedBook },
            set: { if $0 == nil { selectedBook = nil } }
        )
    }

    func body(content: Content) -> some View {
        content
            .sheet(item: sheetBook) { book in
                BookDetailScreen(book: book, onExitReading: { selectedBook = nil })
            }
            .fullScreenCover(item: directReaderBook) { book in
                BookReaderDestination(book: book)
                    .environment(\.exitReader, { selectedBook = nil })
            }
    }
}

extension View {
    func bookOpenPresenter(selectedBook: Binding<Book?>) -> some View {
        modifier(BookOpenPresenterModifier(selectedBook: selectedBook))
    }
}

/// 书籍详情页（原生 `.sheet` 大卡片 + 原生 `.toolbar` 液态玻璃按钮）：
/// 封面取色顶部柔和氛围光、Hero 封面与主阅读按钮、紧凑 4 列横向数据条、可展开简介卡（内置 Bangumi 刮削）与书籍信息卡。
struct BookDetailScreen: View {
    let book: Book
    var onExitReading: (() -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Query private var folders: [BookFolder]

    @State private var accent: UIColor?
    @State private var readingSeconds: Double = 0
    @State private var isReading = false
    @State private var isEditing = false
    @State private var isMoving = false
    @State private var isScraping = false
    @State private var isSummaryExpanded = false
    @State private var errorMessage: String?

    private var isComic: Bool { book.contentKind == "comic" }
    private var section: ShelfSection { isComic ? .comics : .books }
    private var sectionFolders: [BookFolder] { folders.filter { $0.contentKind == book.contentKind } }
    private var folder: BookFolder? { sectionFolders.first { $0.id == book.folderID } }
    private var author: String { book.author.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var trimmedSummary: String? {
        guard let raw = book.summary?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var progressFraction: Double {
        if book.readingStatus == .finished { return 1 }
        if book.readingStatus == .unread { return 0 }
        return min(1, max(0, book.totalProgression))
    }

    private var infoRows: [(label: String, value: String)] {
        var rows: [(String, String)] = []
        if let publisher = cleaned(book.publisher) { rows.append(("出版社", publisher)) }
        if let publishDate = cleaned(book.publishDate) { rows.append(("出版日期", publishDate)) }
        if let isbn = cleaned(book.isbn) { rows.append(("ISBN", isbn)) }
        if let series = cleaned(book.series), folder == nil {
            let label = cleaned(book.seriesIndex).map { "\(series) · 第 \($0) 卷" } ?? series
            rows.append(("系列", label))
        } else if let idx = cleaned(book.seriesIndex) {
            rows.append(("系列卷号", "第 \(idx) 卷"))
        }
        if !book.subjectList.isEmpty {
            rows.append(("标签分类", book.subjectList.joined(separator: " / ")))
        }
        return rows
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    heroSection
                    metricsStripCard
                    summarySectionCard
                        .geometryGroup()
                    if !infoRows.isEmpty {
                        bookInfoCard
                            .geometryGroup()
                    }
                }
                .animation(reduceMotion ? nil : .snappy(duration: 0.28, extraBounce: 0), value: isSummaryExpanded)
                .padding(.horizontal, 20)
                .padding(.top, 10)
                .padding(.bottom, 32)
            }
            .scrollIndicators(.hidden)
            .background { ambientBackground }
            .navigationTitle("书籍详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { dismiss() } label: {
                        Label("关闭", systemImage: "xmark")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { isEditing = true } label: {
                        Label("编辑信息", systemImage: "square.and.pencil")
                    }
                    Button { isMoving = true } label: {
                        Label("移动至系列", systemImage: "folder")
                    }
                }
            }
            .navigationDestination(for: FolderRoute.self) { route in
                FolderBooksView(folderID: route.id, folderName: route.name, section: route.section)
            }
        }
        .presentationDragIndicator(.visible)
        .fullScreenCover(isPresented: $isReading) {
            BookReaderDestination(book: book)
                .environment(\.exitReader, onExitReading)
        }
        .sheet(isPresented: $isEditing) {
            BookMetadataEditor(book: book)
        }
        .sheet(isPresented: $isMoving) {
            moveSheet
        }
        .sheet(isPresented: $isScraping) {
            BangumiScraperSheet(
                initialQuery: book.title,
                currentDraft: BookMetadataDraft(book: book),
                hasExistingCover: book.hasCover,
                parentFolderID: book.folderID
            ) { updatedDraft in
                applyScrapedDraft(updatedDraft)
            }
        }
        .alert("操作未完成", isPresented: Binding(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
            .task { await loadAccent() }
            // CR-407：封面在编辑器/刮削中更换后刷新详情页主色。
            .onReceive(NotificationCenter.default.publisher(for: CoverImages.didInvalidate)) { _ in
                Task { await loadAccent() }
            }
        .task { await loadReadingSeconds() }
        .task { await backfillWordCount() }
        .onChange(of: isReading) { _, active in
            if !active {
                Task { await loadReadingSeconds() }
            }
        }
    }

    // MARK: - 顶部封面、标题、进度与主按钮

    private var heroSection: some View {
        VStack(spacing: 14) {
            ShelfCover(book: book, width: 176, icon: isComic ? "photo" : "book.closed")
                .frame(width: 176, height: 256)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.22), radius: 18, y: 10)
                .padding(.top, 4)

            VStack(spacing: 6) {
                if let folder {
                    NavigationLink(value: FolderRoute(id: folder.id, name: folder.name, section: section)) {
                        HStack(spacing: 3) {
                            Text(folder.name)
                                .font(.subheadline.weight(.medium))
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                } else if let series = cleaned(book.series) {
                    Text(series)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Text(book.title)
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)

                if !author.isEmpty {
                    Text(author)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }

            VStack(spacing: 6) {
                ProgressView(value: progressFraction)
                    .progressViewStyle(.linear)
                    .tint(Color.accentColor)
                Text(progressLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
            .padding(.horizontal, 8)
            .padding(.top, 2)

            Button { isReading = true } label: {
                Label(primaryActionTitle, systemImage: "book.pages.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: 220)
                    .padding(.vertical, 4)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.regular)
            .padding(.top, 2)
        }
    }

    // MARK: - 4 列横向元数据条

    private var metricsStripCard: some View {
        HStack(spacing: 0) {
            metricColumn(title: "格式", value: book.fileFormat.uppercased())
            metricDivider
            if isComic {
                metricColumn(title: "页数", value: book.pageCount > 0 ? "\(book.pageCount)页" : "—")
            } else {
                metricColumn(title: "总字数", value: wordCountText)
            }
            metricDivider
            metricColumn(title: "阅读时间", value: ReadingTimeFormat.string(from: readingSeconds))
            metricDivider
            metricColumn(title: "状态", value: statusText)
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 6)
        .contentCard(cornerRadius: 20)
    }

    private func metricColumn(title: String, value: String) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
    }

    private var metricDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(width: 0.5, height: 28)
    }

    // MARK: - 简介卡（内置 Bangumi 刮削入口）

    private var summarySectionCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("简介")
                    .font(.headline)
                Spacer()
                if trimmedSummary != nil {
                    Button {
                        isScraping = true
                    } label: {
                        Label("Bangumi 刮削", systemImage: "sparkles")
                            .font(.caption.weight(.medium))
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                }
            }

            if let summary = trimmedSummary {
                let expandable = summary.count > 95 || summary.filter({ $0 == "\n" }).count >= 3
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineSpacing(3)
                    .lineLimit(isSummaryExpanded ? nil : 4)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if expandable {
                    HStack {
                        Spacer()
                        Button {
                            isSummaryExpanded.toggle()
                        } label: {
                            HStack(spacing: 3) {
                                Text(isSummaryExpanded ? "收起" : "展开")
                                Image(systemName: isSummaryExpanded ? "chevron.up" : "chevron.down")
                                    .font(.caption2.weight(.semibold))
                            }
                            .font(.subheadline.weight(.medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("这本书还没有简介，可从 Bangumi 一键刮削简介与出版信息。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button {
                        isScraping = true
                    } label: {
                        Label("从 Bangumi 刮削简介", systemImage: "sparkles")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                }
                .padding(.top, 2)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCard(cornerRadius: 20)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - 书籍信息卡

    private var bookInfoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("书籍信息")
                .font(.headline)

            VStack(spacing: 0) {
                ForEach(Array(infoRows.enumerated()), id: \.offset) { idx, row in
                    LabeledContent {
                        Text(row.value)
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.trailing)
                    } label: {
                        Text(row.label)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 8)
                    if idx < infoRows.count - 1 {
                        Divider()
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCard(cornerRadius: 20)
    }

    // MARK: - 柔和顶部封面取色氛围光

    private var ambientBackground: some View {
        ZStack(alignment: .top) {
            Color(.systemGroupedBackground)
            if let accent {
                LinearGradient(
                    stops: [
                        .init(color: topGlowColor(for: accent), location: 0),
                        .init(color: topGlowColor(for: accent).opacity(0.45), location: 0.45),
                        .init(color: Color(.systemGroupedBackground).opacity(0), location: 1)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 360)
            }
        }
        .ignoresSafeArea()
    }

    private func topGlowColor(for accent: UIColor) -> Color {
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        accent.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        if colorScheme == .dark {
            return Color(hue: Double(h), saturation: Double(min(s, 0.72) * 0.75), brightness: 0.34).opacity(0.85)
        }
        return Color(hue: Double(h), saturation: Double(min(s, 0.70) * 0.65), brightness: 0.94).opacity(0.75)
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

    /// 中文习惯的字数：85000 → 8.5万字 / 8万字，1234 → 1234字。
    private var wordCountText: String {
        let count = book.wordCount
        guard count > 0 else { return "—" }
        guard count >= 10_000 else { return "\(count)字" }
        let value = Double(count) / 10_000.0
        let rounded = (value * 10).rounded() / 10
        if rounded.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(rounded))万字"
        }
        return String(format: "%.1f万字", rounded)
    }

    private func cleaned(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy/MM/dd HH:mm"
        return formatter
    }()

    // MARK: - 行为

    private var moveSheet: some View {
        MoveToFolderSheet(
            folders: sectionFolders,
            showsRemoveOption: book.folderID != nil,
            folderLabel: section.folderLabel,
            onMove: { folder in
                let container = context.container
                let folderID = folder?.id
                Task { @MainActor in
                    do {
                        try await FolderChanges.waitAndMove([book.id], into: folderID, in: container)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            },
            onCreate: { name in
                let container = context.container
                let kind = book.contentKind
                Task { @MainActor in
                    do {
                        try await FolderChanges.waitAndCreate(name, kind: kind, moving: [book.id], in: container)
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
        )
    }

    private func applyScrapedDraft(_ draft: BookMetadataDraft) {
        let container = context.container
        let bookID = book.id
        let hasCover = draft.coverData != nil
        Task { @MainActor in
            do {
                try await BookMetadataChanges.waitAndSave(bookID: bookID, draft: draft, in: container)
                if hasCover {
                    await loadAccent()
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadAccent() async {
        guard book.hasCover, let color = await CoverImages.accentColor(forHash: book.fileHash, bookID: book.id) else { return }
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

private extension View {
    @ViewBuilder
    func topScrollEdgeEffectHidden() -> some View {
        if #available(iOS 26.0, *) {
            scrollEdgeEffectHidden(true, for: .top)
        } else {
            self
        }
    }
}
