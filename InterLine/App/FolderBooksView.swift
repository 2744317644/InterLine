import Combine
import SwiftData
import SwiftUI
import UIKit
import InterLineCore

/// 系列详情页：顶部扇形封面与开始阅读，下方网格展示系列内书籍。
struct FolderBooksView: View {
    let folderID: UUID
    let folderName: String
    let section: ShelfSection
    private var folderLabel: String { section.folderLabel }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var pendingDeletion: PendingDeletion
    /// CR-404：仅查询本系列、本分区的书，避免拉取全库所有含 Data 列的 Book。
    @Query private var allBooks: [Book]
    @Query(sort: \BookFolder.createdAt) private var folders: [BookFolder]

    init(folderID: UUID, folderName: String, section: ShelfSection = .books) {
        self.folderID = folderID
        self.folderName = folderName
        self.section = section
        let targetFolderID: UUID? = folderID
        let targetKind = section.contentKind
        _allBooks = Query(
            filter: #Predicate<Book> { book in
                book.folderID == targetFolderID && book.contentKind == targetKind
            },
            sort: \Book.addedAt,
            order: .reverse
        )
    }

    @State private var isSelecting = false
    @State private var selectedBookIDs: Set<UUID> = []
    /// 仅在用户真正切换选中状态时递增，用于选择态触觉反馈（程序性清空不再震动）。
    @State private var selectionFeedback = 0
    @State private var deletionError: String?
    @State private var selectedBook: Book?
    @State private var editingBook: Book?
    @State private var movingBookIDs: Set<UUID> = []
    @State private var pendingDeleteBook: Book?
    @State private var isMoveSheetPresented = false
    @State private var isDeleteConfirmPresented = false
    @State private var isDeleteFolderConfirmPresented = false
    @State private var isClearMetadataConfirmPresented = false
    @State private var isFolderScraperPresented = false
    @State private var isBatchScraperPresented = false
    @State private var isSummaryExpanded = false
    @State private var isRenamePresented = false
    @State private var renameText = ""
    @State private var fanIndex = 0
    /// 当前居中的卷 id：增删书籍后用它保持浏览位置，而不是跳回「上次阅读卷」。
    @State private var fanCenteredID: UUID?
    @State private var backdropImage: UIImage?
    @State private var backdropBookID: UUID?
    @State private var coverRevision = 0
    @State private var deleteFeedback = 0

    @Environment(AppConfigStore.self) private var config
    private var sort: ShelfSort {
        MainActor.assumeIsolated { config[AppConfigKeys.shelfSort] }
    }
    private var books: [Book] {
        allBooks.filter { !pendingDeletion.hiddenBookIDs.contains($0.id) }
    }
    private var orderedBooks: [Book] { sort.ordered(books) }
    private var fanBooks: [Book] { ShelfSort.title.ordered(books) }
    private var fanCenterBook: Book? {
        guard !fanBooks.isEmpty else { return nil }
        return fanBooks[min(max(fanIndex, 0), fanBooks.count - 1)]
    }
    private var backdropKey: String {
        "\(fanCenterBook?.id.uuidString ?? "")-\(fanCenterBook?.fileHash ?? "")-\(fanCenterBook?.hasCover ?? false)-\(coverRevision)"
    }
    private var currentFolder: BookFolder? { folders.first { $0.id == folderID } }
    private var displayName: String { currentFolder?.name ?? folderName }
    private var otherFolders: [BookFolder] { folders.filter { $0.id != folderID && $0.contentKind == section.contentKind } }
    private var placeholderIcon: String { section == .comics ? "photo" : "book.closed" }
    private var gridColumns: [GridItem] {
        [GridItem(.adaptive(minimum: 104, maximum: 132), spacing: 12, alignment: .top)]
    }
    /// 默认阅读目标：上次阅读的卷，没有记录时按书名排序第一卷。
    static func defaultStartBook(in books: [Book]) -> Book? {
        if let recent = books.filter({ $0.lastOpenedAt != nil })
            .max(by: { ($0.lastOpenedAt ?? .distantPast) < ($1.lastOpenedAt ?? .distantPast) }) {
            return recent
        }
        return ShelfSort.title.ordered(books).first
    }
    private var startBook: Book? { Self.defaultStartBook(in: books) }
    private var fanPosition: Int {
        guard !fanBooks.isEmpty else { return 0 }
        return min(max(fanIndex, 0), fanBooks.count - 1)
    }
    private var allSelected: Bool { !books.isEmpty && selectedBookIDs.count == books.count }
    private var singleSelectedBook: Book? {
        guard selectedBookIDs.count == 1, let id = selectedBookIDs.first else { return nil }
        return books.first { $0.id == id }
    }
    private var unscrapedBookCount: Int {
        books.filter { !$0.hasScrapedMetadata }.count
    }
    private var hasSeriesMetaLine: Bool {
        guard let folder = currentFolder else { return false }
        return folder.trimmedAuthor != nil || folder.trimmedPlatform != nil || (folder.bangumiScore ?? 0) > 0
    }
    private var hasSeriesSummaryCard: Bool {
        guard let folder = currentFolder else { return false }
        return folder.trimmedSummary != nil || folder.trimmedPublisher != nil
    }
    var body: some View {
        applySheets(to: applyAlerts(to: baseBody))
    }

    private var baseBody: some View {
        ZStack(alignment: .top) {
            Color(.systemGroupedBackground).ignoresSafeArea()
            if books.isEmpty {
                emptyState
            } else {
                contentScroll
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isSelecting)
        .toolbar { folderToolbar }
        .toolbar(.hidden, for: .tabBar)
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                selectionBar
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .task(id: backdropKey) { await loadBackdrop() }
        .onReceive(NotificationCenter.default.publisher(for: CoverImages.didInvalidate)) { note in
            if let changed = note.object as? String, !books.contains(where: { $0.fileHash == changed }) {
                return
            }
            backdropImage = nil
            backdropBookID = nil
            coverRevision += 1
        }
        .appSensoryFeedback(.selection, trigger: selectionFeedback)
        .appSensoryFeedback(.impact(weight: .medium), trigger: deleteFeedback)
    }

    private func applyAlerts<Content: View>(to content: Content) -> some View {
        let pendingTitle = pendingDeleteBook?.title ?? ""
        return content
            .alert("删除所选书籍？", isPresented: $isDeleteConfirmPresented) {
                Button("删除", role: .destructive) { deleteSelectedBooks() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除所选 \(selectedBookIDs.count) 本书及其阅读记录，删除后 6 秒内可撤销；连续删除或切出应用会立即生效。")
            }
            .alert("删除书籍？", isPresented: Binding(
                get: { pendingDeleteBook != nil },
                set: { if !$0 { pendingDeleteBook = nil } }
            )) {
                Button("删除", role: .destructive) { deletePendingBook() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将删除《\(pendingTitle)》及其阅读记录，删除后 6 秒内可撤销。再次删除或切出应用会提前生效。")
            }
            .alert("删除\(folderLabel)？", isPresented: $isDeleteFolderConfirmPresented) {
                Button("删除\(folderLabel)", role: .destructive) { deleteFolder() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("\(folderLabel)「\(displayName)」中的书籍会保留并移回\(section.rawValue)，删除后 6 秒内可撤销。再次删除或切出应用会提前生效。")
            }
            .alert("清除系列信息？", isPresented: $isClearMetadataConfirmPresented) {
                Button("清除", role: .destructive) { clearFolderMetadata() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("将清除\(folderLabel)「\(displayName)」的简介、作者、出版社与评分，不会影响其中的书籍。")
            }
            .alert("重命名\(folderLabel)", isPresented: $isRenamePresented) {
                TextField("\(folderLabel)名称", text: $renameText)
                Button("保存") { renameFolder() }
                Button("取消", role: .cancel) {}
            }
            .alert("操作未完成", isPresented: Binding(
                get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
            )) { Button("好", role: .cancel) {} } message: { Text(deletionError ?? "") }
    }

    private func applySheets<Content: View>(to content: Content) -> some View {
        content
            .sheet(isPresented: $isFolderScraperPresented) {
                if let folder = currentFolder {
                    BangumiFolderScraperSheet(folder: folder) { updatedDraft in
                        saveFolderMetadata(updatedDraft)
                    }
                }
            }
            .sheet(isPresented: $isBatchScraperPresented) {
                BangumiBatchScrapeSheet(
                    mode: .folder(
                        folderID: folderID,
                        folderName: displayName,
                        totalBooks: books.count,
                        unscrapedBooks: unscrapedBookCount,
                        folderHasMetadata: currentFolder?.hasScrapedMetadata ?? false
                    )
                )
            }
            .sheet(isPresented: $isMoveSheetPresented, onDismiss: { movingBookIDs.removeAll() }) {
                MoveToFolderSheet(
                    folders: otherFolders,
                    showsRemoveOption: true,
                    folderLabel: folderLabel,
                    onMove: { folder in
                        guard let folder else {
                            removeBooksFromFolder(movingBookIDs)
                            return
                        }
                        moveBooks(movingBookIDs, to: folder)
                    },
                    onCreate: { name in
                        createFolder(named: name, moving: movingBookIDs)
                    }
                )
            }
            .bookOpenPresenter(selectedBook: $selectedBook)
            .sheet(item: $editingBook) { book in
                BookMetadataEditor(book: book)
            }
    }


    // MARK: - 页面内容

    private var contentScroll: some View {
        ScrollView {
            VStack(spacing: 0) {
                hero
                if hasSeriesSummaryCard {
                    seriesSummaryCard
                        .padding(.horizontal, 14)
                        .padding(.top, 2)
                }
                grid
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.28, extraBounce: 0), value: isSummaryExpanded)
        }
        .scrollIndicators(.hidden)
        .shelfDynamicType()
    }

    private var hero: some View {
        VStack(spacing: 0) {
            SeriesCoverFan(
                books: fanBooks,
                placeholderIcon: placeholderIcon,
                currentIndex: $fanIndex,
                onTapCenter: isSelecting ? nil : {
                    if let book = fanCenterBook { open(book) }
                }
            )
            .padding(.top, 8)
            .padding(.horizontal, 12)
            Text(displayName)
                .font(.system(.title, design: .rounded, weight: .bold))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.78)
                .padding(.horizontal, 28)
                .padding(.top, 10)
            if hasSeriesMetaLine, let folder = currentFolder {
                HStack(spacing: 6) {
                    if let author = folder.trimmedAuthor {
                        Text(author)
                            .lineLimit(1)
                    }
                    if let platform = folder.trimmedPlatform {
                        if folder.trimmedAuthor != nil {
                            Text("·").foregroundStyle(.tertiary)
                        }
                        Text(platform)
                    }
                    if let score = folder.bangumiScore, score > 0 {
                        if folder.trimmedAuthor != nil || folder.trimmedPlatform != nil {
                            Text("·").foregroundStyle(.tertiary)
                        }
                        Label(String(format: "%.1f", score), systemImage: "star.fill")
                            .foregroundStyle(.orange)
                    }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 28)
                .padding(.top, 4)
            }
            if let current = fanCenterBook {
                Text(current.title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 28)
                    .padding(.top, 6)
                Text("\(fanPosition + 1) / \(fanBooks.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
                if !isSelecting {
                    Button {
                        open(current)
                    } label: {
                        Label(current.lastOpenedAt != nil ? "继续阅读本卷" : "阅读本卷",
                              systemImage: "book.pages.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: 220)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.regular)
                    .padding(.top, 12)
                    .accessibilityLabel("\(current.lastOpenedAt != nil ? "继续阅读" : "阅读")《\(current.title)》")
                    if let last = startBook, last.id != current.id, last.lastOpenedAt != nil {
                        Button {
                            open(last)
                        } label: {
                            Text("继续上次阅读 · 《\(last.title)》")
                                .font(.footnote.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                                .padding(.horizontal, 28)
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .padding(.top, 2)
                        .accessibilityLabel("继续上次阅读《\(last.title)》")
                    }
                }
            }
        }
        .padding(.bottom, 18)
        .frame(maxWidth: .infinity)
        .background {
            heroBackground
                .padding(.top, -200)
        }
        .onAppear { positionFanAtLastRead() }
        .onChange(of: fanIndex) { _, _ in fanCenteredID = fanCenterBook?.id }
        .onChange(of: books.map(\.id)) { _, _ in keepFanPosition() }
    }

    @ViewBuilder
    private var seriesSummaryCard: some View {
        if let folder = currentFolder {
            let summary = folder.trimmedSummary
            let publisher = folder.trimmedPublisher
            let expandable = summary.map { $0.count > 68 || $0.filter({ $0 == "\n" }).count >= 2 } ?? false
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("系列简介", systemImage: "text.alignleft")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if expandable {
                        Button {
                            isSummaryExpanded.toggle()
                        } label: {
                            HStack(spacing: 3) {
                                Text(isSummaryExpanded ? "收起" : "展开")
                                Image(systemName: isSummaryExpanded ? "chevron.up" : "chevron.down")
                                    .font(.caption2.weight(.semibold))
                            }
                            .font(.caption.weight(.medium))
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                }
                if let summary {
                    Text(summary)
                        .font(.subheadline)
                        .foregroundStyle(.primary.opacity(0.88))
                        .lineSpacing(4)
                        .lineLimit(isSummaryExpanded ? nil : 3)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                if let publisher {
                    Text("出版社：\(publisher)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground))
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
            .geometryGroup()
        }
    }

    /// 默认把封面轮播定位到上次阅读的卷；没有阅读记录时停在书名排序第一卷。
    private func positionFanAtLastRead() {
        guard let start = startBook,
              let index = fanBooks.firstIndex(where: { $0.id == start.id }) else { return }
        fanIndex = index
        fanCenteredID = start.id
    }

    /// 增删书籍后保持当前浏览的卷：它还在列表里就只修正索引，
    /// 只有它被移除（或索引越界）才就近落位，不再无条件跳回「上次阅读卷」。
    private func keepFanPosition() {
        guard !fanBooks.isEmpty else { return }
        if let id = fanCenteredID, let index = fanBooks.firstIndex(where: { $0.id == id }) {
            if index != fanIndex { fanIndex = index }
        } else {
            fanIndex = min(max(fanIndex, 0), fanBooks.count - 1)
        }
        fanCenteredID = fanCenterBook?.id
    }

    private var heroBackground: some View {
        ZStack {
            if let image = backdropImage {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .blur(radius: 40, opaque: true)
                    .scaleEffect(1.25)
                    // 换卷时按 id 重建并交叉淡化：原地替换 Image 内容不是可动画属性，否则背景会硬切。
                    .id(backdropBookID)
                    .transition(.opacity)
            } else {
                LinearGradient(
                    colors: [Color.accentColor.opacity(0.22), Color(.systemGroupedBackground)],
                    startPoint: .top, endPoint: .bottom
                )
            }
            LinearGradient(
                stops: [
                    .init(color: Color(.systemGroupedBackground).opacity(0.25), location: 0),
                    .init(color: Color(.systemGroupedBackground).opacity(0.55), location: 0.55),
                    .init(color: Color(.systemGroupedBackground), location: 1)
                ],
                startPoint: .top, endPoint: .bottom
            )
        }
        .clipped()
        .allowsHitTesting(false)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: backdropBookID)
    }

    private var grid: some View {
        LazyVGrid(columns: gridColumns, spacing: 14) {
            ForEach(orderedBooks) { book in
                bookCell(book)
            }
        }
        .animation(nil, value: isSummaryExpanded)
        .padding(.horizontal, 14)
        .padding(.top, 16)
        .padding(.bottom, 40)
        .geometryGroup()
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "\(folderLabel)是空的",
            systemImage: "rectangle.stack",
            description: Text("在书架中长按书籍选择「移入\(folderLabel)…」，或多选后移入即可加入。")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .shelfDynamicType()
    }

    // MARK: - 顶栏

    @ToolbarContentBuilder
    private var folderToolbar: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(allSelected ? "取消全选" : "全选") { toggleSelectAll() }
            }
            ToolbarItem(placement: .principal) {
                Text("已选择 \(selectedBookIDs.count) 项")
                    .font(.headline)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: selectedBookIDs.count)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { exitSelection() }
                    .fontWeight(.semibold)
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShelfSortMenu()
                Button {
                    withAnimation(selectionAnimation) {
                        isSelecting = true
                    }
                } label: {
                    Label("选择", systemImage: "checkmark.circle")
                }
                .accessibilityLabel("选择")
                Menu {
                    Button {
                        isFolderScraperPresented = true
                    } label: {
                        Label(
                            currentFolder?.hasScrapedMetadata == true ? "重新刮削系列信息…" : "Bangumi 刮削系列信息…",
                            systemImage: "sparkles"
                        )
                    }
                    if !books.isEmpty {
                        Button {
                            isBatchScraperPresented = true
                        } label: {
                            Label("批量刮削本系列单行本…", systemImage: "square.stack.3d.down.right")
                        }
                    }
                    Divider()
                    Button {
                        renameText = displayName
                        isRenamePresented = true
                    } label: {
                        Label("重命名\(folderLabel)", systemImage: "pencil")
                    }
                    if currentFolder?.hasScrapedMetadata == true {
                        Button(role: .destructive) {
                            isClearMetadataConfirmPresented = true
                        } label: {
                            Label("清除系列信息", systemImage: "eraser")
                        }
                    }
                    Button(role: .destructive) {
                        isDeleteFolderConfirmPresented = true
                    } label: {
                        Label("删除\(folderLabel)", systemImage: "trash")
                    }
                } label: {
                    Label("更多操作", systemImage: "ellipsis")
                }
                .accessibilityLabel("更多操作")
            }
        }
    }

    // MARK: - 书籍

    @ViewBuilder
    private func bookCell(_ book: Book) -> some View {
        let previewShape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        let selected = isSelecting && selectedBookIDs.contains(book.id)
        Button {
            tapBook(book)
        } label: {
            SeriesBookTile(book: book)
                .overlay {
                    ZStack {
                        previewShape
                            .fill(Color.black.opacity(0.24))
                        previewShape
                            .strokeBorder(Color.accentColor, lineWidth: 2.5)
                    }
                    .compositingGroup()
                    .opacity(selected ? 1 : 0)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: selected)
                    .allowsHitTesting(false)
                }
                .overlay(alignment: .topTrailing) {
                    if isSelecting {
                        SelectionBadge(isSelected: selected)
                            .transition(reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
                    }
                }
        }
        .buttonStyle(NoFlashButtonStyle())
        .contentShape(.interaction, previewShape)
        .contentShape(.contextMenuPreview, previewShape)
        .contextMenu {
            if !isSelecting {
                bookMenu(book)
            }
        }
        .background {
            previewShape
                .fill(Color(.secondarySystemBackground))
                .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
        }
    }

    @ViewBuilder
    private func bookMenu(_ book: Book) -> some View {
        Button {
            beginEditing(book)
        } label: {
            Label("编辑元数据…", systemImage: "pencil")
        }
        Button {
            beginMove([book.id])
        } label: {
            Label("移动至…", systemImage: "arrow.turn.up.right")
        }
        Divider()
        Button(role: .destructive) {
            pendingDeleteBook = book
        } label: {
            Label("删除…", systemImage: "trash")
        }
    }

    private var selectionBar: some View {
        let enabled = !selectedBookIDs.isEmpty
        return GlassToolbar {
            HStack(spacing: 8) {
                if let book = singleSelectedBook {
                    Button {
                        beginEditing(book)
                    } label: {
                        selectionLabel("编辑", systemImage: "pencil", color: .primary)
                    }
                    .buttonStyle(.plain)
                    .toolbarGlass(in: Capsule(), interactive: true)
                }
                Button {
                    beginMove(selectedBookIDs)
                } label: {
                    selectionLabel("移动至…", systemImage: "arrow.turn.up.right", color: enabled ? .primary : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .toolbarGlass(in: Capsule(), interactive: true)

                Button {
                    isDeleteConfirmPresented = true
                } label: {
                    selectionLabel("删除", systemImage: "trash", color: enabled ? .red : .secondary)
                }
                .buttonStyle(.plain)
                .disabled(!enabled)
                .toolbarGlass(in: Capsule(), interactive: true)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: selectedBookIDs.count)
        }
        .shelfDynamicType()
    }

    private func selectionLabel(_ title: String, systemImage: String, color: Color) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .font(.footnote.weight(.medium))
        .foregroundStyle(color)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .contentShape(Capsule())
    }

    @MainActor
    private func loadBackdrop() async {
        guard let book = fanCenterBook, book.hasCover else {
            backdropImage = nil
            backdropBookID = nil
            return
        }
        let bookID = book.id
        if backdropBookID == bookID, backdropImage != nil { return }
        let image = await CoverImages.load(book.fileHash, bookID: bookID, pixels: 600)
        guard !Task.isCancelled else { return }
        backdropImage = image
        backdropBookID = bookID
    }

    private func open(_ book: Book) {
        selectedBook = book
    }

    // MARK: - 选择

    private func tapBook(_ book: Book) {
        if isSelecting {
            toggleSelection(book.id)
        } else {
            selectedBook = book
        }
    }

    private var selectionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : .smooth(duration: 0.25)
    }

    private func toggleSelection(_ id: UUID) {
        if selectedBookIDs.contains(id) {
            selectedBookIDs.remove(id)
        } else {
            selectedBookIDs.insert(id)
        }
        selectionFeedback += 1
    }

    private func toggleSelectAll() {
        if allSelected {
            selectedBookIDs.removeAll()
        } else {
            selectedBookIDs = Set(books.map(\.id))
        }
        selectionFeedback += 1
    }

    private func exitSelection() {
        guard isSelecting else { return }
        withAnimation(selectionAnimation) {
            isSelecting = false
            selectedBookIDs.removeAll()
        }
    }

    private func beginEditing(_ book: Book) {
        exitSelection()
        editingBook = book
    }

    // MARK: - 数据操作

    private func removeBooksFromFolder(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let container = context.container
        Task { @MainActor in
            do {
                try await FolderChanges.waitAndMove(ids, into: nil, in: container)
                finishMove()
            } catch { deletionError = error.localizedDescription }
        }
    }

    private func beginMove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        movingBookIDs = ids
        isMoveSheetPresented = true
    }

    private func finishMove() {
        movingBookIDs.removeAll()
        if isSelecting { exitSelection() }
    }

    private func moveBooks(_ ids: Set<UUID>, to folder: BookFolder) {
        let container = context.container
        let folderID = folder.id
        Task { @MainActor in
            do {
                try await FolderChanges.waitAndMove(ids, into: folderID, in: container)
                finishMove()
            } catch { deletionError = error.localizedDescription }
        }
    }

    private func createFolder(named name: String, moving ids: Set<UUID>) {
        let container = context.container
        let kind = section.contentKind
        Task { @MainActor in
            do {
                try await FolderChanges.waitAndCreate(name, kind: kind, moving: ids, in: container)
                if !ids.isEmpty { finishMove() }
            } catch { deletionError = error.localizedDescription }
        }
    }

    private func deleteSelectedBooks() {
        let ids = selectedBookIDs
        let container = context.container
        let message = "已删除 \(ids.count) 本书"
        deleteFeedback += 1
        exitSelection()
        pendingDeletion.schedule(message: message, bookIDs: ids) {
            try LibraryChanges.delete(books: ids, in: container)
        }
    }

    private func deletePendingBook() {
        guard let book = pendingDeleteBook else { return }
        pendingDeleteBook = nil
        let container = context.container
        let id = book.id
        deleteFeedback += 1
        pendingDeletion.schedule(message: "已删除《\(book.title)》", bookIDs: [id]) {
            try LibraryChanges.delete(books: [id], in: container)
        }
    }

    private func deleteFolder() {
        let container = context.container
        let id = folderID
        let label = folderLabel
        let name = displayName
        deleteFeedback += 1
        dismiss()
        pendingDeletion.schedule(message: "已删除\(label)「\(name)」", folderIDs: [id]) {
            try LibraryChanges.delete(books: [], folders: [id], in: container)
        }
    }

    private func renameFolder() {
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let folder = currentFolder else { return }
        let container = context.container
        Task { @MainActor in
            do { try await FolderChanges.waitAndRename(folder.id, to: name, in: container) }
            catch { deletionError = error.localizedDescription }
        }
    }

    private func saveFolderMetadata(_ draft: FolderMetadataDraft) {
        let container = context.container
        Task { @MainActor in
            do {
                try await FolderChanges.waitAndUpdateMetadata(folderID, draft: draft, in: container)
            } catch {
                deletionError = error.localizedDescription
            }
        }
    }

    private func clearFolderMetadata() {
        let container = context.container
        Task { @MainActor in
            do {
                try await FolderChanges.waitAndClearMetadata(folderID, in: container)
                isSummaryExpanded = false
            } catch {
                deletionError = error.localizedDescription
            }
        }
    }
}
