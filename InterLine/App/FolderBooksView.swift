import Combine
import SwiftData
import SwiftUI
import UIKit

/// 系列详情页：顶部扇形封面与开始阅读，下方网格展示系列内书籍。
struct FolderBooksView: View {
    let folderID: UUID
    let folderName: String
    var section: ShelfSection = .books
    private var folderLabel: String { section.folderLabel }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var pendingDeletion: PendingDeletion
    @Query(sort: \Book.addedAt, order: .reverse) private var allBooks: [Book]
    @Query(sort: \BookFolder.createdAt) private var folders: [BookFolder]

    @State private var isSelecting = false
    @State private var selectedBookIDs: Set<UUID> = []
    @State private var deletionError: String?
    @State private var selectedBook: Book?
    @State private var editingBook: Book?
    @State private var movingBookIDs: Set<UUID> = []
    @State private var pendingDeleteBook: Book?
    @State private var isMoveSheetPresented = false
    @State private var isDeleteConfirmPresented = false
    @State private var isDeleteFolderConfirmPresented = false
    @State private var isRenamePresented = false
    @State private var renameText = ""
    @State private var fanIndex = 0
    @State private var backdropImage: UIImage?
    @State private var backdropHash: String?
    @State private var coverRevision = 0
    @State private var deleteFeedback = 0

    @AppStorage("shelf.sort") private var sort: ShelfSort = .title
    private var books: [Book] {
        allBooks.filter {
            $0.folderID == folderID
                && $0.contentKind == section.contentKind
                && !pendingDeletion.hiddenBookIDs.contains($0.id)
        }
    }
    private var orderedBooks: [Book] { sort.ordered(books) }
    private var fanBooks: [Book] { ShelfSort.title.ordered(books) }
    private var fanCenterBook: Book? {
        guard !fanBooks.isEmpty else { return nil }
        return fanBooks[min(max(fanIndex, 0), fanBooks.count - 1)]
    }
    private var backdropKey: String {
        "\(fanCenterBook?.fileHash ?? "")-\(fanCenterBook?.hasCover ?? false)-\(coverRevision)"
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
    private var canSwipeBack: Bool {
        !isMoveSheetPresented
            && editingBook == nil
            && selectedBook == nil
            && !isDeleteConfirmPresented
            && pendingDeleteBook == nil
            && !isDeleteFolderConfirmPresented
            && !isRenamePresented
            && deletionError == nil
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color(.systemGroupedBackground).ignoresSafeArea()
            if books.isEmpty {
                emptyState
            } else {
                contentScroll
            }
            topBar
                .padding(.horizontal, 12)
                .padding(.top, 6)
        }
        .background {
            EdgeSwipeBack(enabled: canSwipeBack) {
                dismiss()
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbar(.hidden, for: .navigationBar)
        .modifier(LegacyTabBarHiddenModifier())
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                selectionBar
            }
        }
        .task(id: backdropKey) { await loadBackdrop() }
        .onReceive(NotificationCenter.default.publisher(for: CoverImages.didInvalidate)) { _ in
            backdropImage = nil
            backdropHash = nil
            coverRevision += 1
        }
        .sensoryFeedback(.selection, trigger: selectedBookIDs.count)
        .sensoryFeedback(.impact(weight: .medium), trigger: deleteFeedback)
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
            Text("将删除《\(pendingDeleteBook?.title ?? "")》及其阅读记录，删除后 6 秒内可撤销。再次删除或切出应用会提前生效。")
        }
        .alert("删除\(folderLabel)？", isPresented: $isDeleteFolderConfirmPresented) {
            Button("删除\(folderLabel)", role: .destructive) { deleteFolder() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("\(folderLabel)「\(displayName)」中的书籍会保留并移回\(section.rawValue)，删除后 6 秒内可撤销。再次删除或切出应用会提前生效。")
        }
        .alert("重命名\(folderLabel)", isPresented: $isRenamePresented) {
            TextField("\(folderLabel)名称", text: $renameText)
            Button("保存") { renameFolder() }
            Button("取消", role: .cancel) {}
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
        .alert("操作未完成", isPresented: Binding(
            get: { deletionError != nil }, set: { if !$0 { deletionError = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(deletionError ?? "") }
        .fullScreenCover(item: $selectedBook) { book in
            readerDestination(for: book)
        }
        .sheet(item: $editingBook) { book in
            BookMetadataEditor(book: book)
        }
    }

    @ViewBuilder
    private func readerDestination(for book: Book) -> some View {
        if book.contentKind == "book" && book.fileFormat.lowercased() == "epub" {
            ReaderScreen(book: book)
        } else {
            ComicReaderScreen(book: book)
        }
    }

    // MARK: - 页面内容

    private var contentScroll: some View {
        ScrollView {
            VStack(spacing: 0) {
                hero
                grid
            }
        }
        .scrollIndicators(.hidden)
        .ignoresSafeArea(edges: .top)
        .shelfDynamicType()
    }

    private var hero: some View {
        VStack(spacing: 0) {
            Color.clear.frame(height: 112)
            SeriesCoverFan(
                books: fanBooks,
                placeholderIcon: placeholderIcon,
                currentIndex: $fanIndex,
                onTapCenter: isSelecting ? nil : {
                    if let book = fanCenterBook { open(book) }
                }
            )
            .padding(.horizontal, 12)
            Text(displayName)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.78)
                .padding(.horizontal, 28)
                .padding(.top, 10)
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
                              systemImage: "book.fill")
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 52)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .toolbarGlass(in: Capsule(), interactive: true)
                    .padding(.horizontal, 44)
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
        .background { heroBackground }
        .onAppear { positionFanAtLastRead() }
        .onChange(of: books.map(\.id)) { _, _ in positionFanAtLastRead() }
    }

    /// 默认把封面轮播定位到上次阅读的卷；没有阅读记录时停在书名排序第一卷。
    private func positionFanAtLastRead() {
        guard let start = startBook,
              let index = fanBooks.firstIndex(where: { $0.id == start.id }) else { return }
        fanIndex = index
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
        .animation(.easeInOut(duration: 0.3), value: backdropHash)
    }

    private var grid: some View {
        LazyVGrid(columns: gridColumns, spacing: 14) {
            ForEach(orderedBooks) { book in
                bookCell(book)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 16)
        .padding(.bottom, 40)
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "\(folderLabel)是空的",
            systemImage: "rectangle.stack",
            description: Text("在书架中长按书籍选择「移入\(folderLabel)…」，或多选后移入即可加入。")
        )
        .padding(.top, 90)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .shelfDynamicType()
    }

    // MARK: - 顶栏

    private var topBar: some View {
        GlassToolbar {
            HStack(spacing: 8) {
                if !isSelecting {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel("返回")
                    .toolbarGlass(in: Circle(), interactive: true)
                }

                Spacer(minLength: 0)

                if isSelecting {
                    Text("已选择 \(selectedBookIDs.count) 项")
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .toolbarGlass(in: Capsule())
                    Button(allSelected ? "取消全选" : "全选") { toggleSelectAll() }
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .toolbarGlass(in: Capsule(), interactive: true)
                    Button("完成") { exitSelection() }
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                        .toolbarGlass(in: Capsule(), interactive: true)
                } else {
                    HStack(spacing: 0) {
                        ShelfSortMenu(showsFilter: false)
                        Button {
                            isSelecting = true
                        } label: {
                            Image(systemName: "checkmark.circle")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("选择")
                        Menu {
                            Button {
                                renameText = displayName
                                isRenamePresented = true
                            } label: {
                                Label("重命名\(folderLabel)", systemImage: "pencil")
                            }
                            Button(role: .destructive) {
                                isDeleteFolderConfirmPresented = true
                            } label: {
                                Label("删除\(folderLabel)", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("更多操作")
                    }
                    .font(.system(size: 17, weight: .medium))
                    .toolbarGlass(in: Capsule(), interactive: true)
                }
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .shelfDynamicType()
    }

    // MARK: - 书籍

    @ViewBuilder
    private func bookCell(_ book: Book) -> some View {
        Button {
            tapBook(book)
        } label: {
            SeriesBookTile(book: book)
                .overlay(alignment: .topTrailing) {
                    if isSelecting {
                        SelectionBadge(isSelected: selectedBookIDs.contains(book.id))
                    }
                }
        }
        .buttonStyle(ShelfPressStyle())
        .opacity(isSelecting && selectedBookIDs.contains(book.id) ? 0.72 : 1)
        .contextMenu {
            if !isSelecting {
                bookMenu(book)
            }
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
                    guard enabled else { return }
                    beginMove(selectedBookIDs)
                } label: {
                    selectionLabel("移动至…", systemImage: "arrow.turn.up.right", color: enabled ? .primary : .secondary)
                }
                .buttonStyle(.plain)
                .allowsHitTesting(enabled)
                .toolbarGlass(in: Capsule(), interactive: true)

                Button {
                    guard enabled else { return }
                    isDeleteConfirmPresented = true
                } label: {
                    selectionLabel("删除", systemImage: "trash", color: enabled ? .red : .secondary)
                }
                .buttonStyle(.plain)
                .allowsHitTesting(enabled)
                .toolbarGlass(in: Capsule(), interactive: true)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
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
        guard let hash = fanCenterBook?.fileHash else {
            backdropImage = nil
            backdropHash = nil
            return
        }
        if backdropHash == hash, backdropImage != nil { return }
        let image = await CoverImages.load(hash, pixels: 600)
        guard !Task.isCancelled else { return }
        backdropImage = image
        backdropHash = hash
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

    private func toggleSelection(_ id: UUID) {
        if selectedBookIDs.contains(id) {
            selectedBookIDs.remove(id)
        } else {
            selectedBookIDs.insert(id)
        }
    }

    private func toggleSelectAll() {
        if allSelected {
            selectedBookIDs.removeAll()
        } else {
            selectedBookIDs = Set(books.map(\.id))
        }
    }

    private func exitSelection() {
        isSelecting = false
        selectedBookIDs.removeAll()
    }

    private func beginEditing(_ book: Book) {
        exitSelection()
        editingBook = book
    }

    // MARK: - 数据操作

    private func removeBooksFromFolder(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        do {
            try FolderChanges.move(ids, into: nil, in: context.container)
            finishMove()
        } catch { deletionError = error.localizedDescription }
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
        do {
            try FolderChanges.move(ids, into: folder.id, in: context.container)
            finishMove()
        } catch { deletionError = error.localizedDescription }
    }

    private func createFolder(named name: String, moving ids: Set<UUID>) {
        do {
            try FolderChanges.create(name, kind: section.contentKind,
                                     moving: ids, in: context.container)
            if !ids.isEmpty { finishMove() }
        } catch { deletionError = error.localizedDescription }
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
        do { try FolderChanges.rename(folder.id, to: name, in: context.container) }
        catch { deletionError = error.localizedDescription }
    }
}
