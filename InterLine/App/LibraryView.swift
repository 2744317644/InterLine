import SwiftData
import SwiftUI
import UIKit
import InterLineCore
import RemoteSources

struct FolderRoute: Hashable {
    let id: UUID
    let name: String
    let section: ShelfSection
}

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    /// CR-404：按分区谓词查询，避免书架页为另一分区与搜索页反复拉取全库含 Data 列的 Book。
    @Query(filter: #Predicate<Book> { $0.contentKind == "book" }) private var bookShelf: [Book]
    @Query(filter: #Predicate<Book> { $0.contentKind == "comic" }) private var comicShelf: [Book]
    @Query(sort: \BookFolder.createdAt) private var allFolders: [BookFolder]

    @EnvironmentObject private var shelf: ShelfModel
    @EnvironmentObject private var pendingDeletion: PendingDeletion
    @State private var path: [FolderRoute] = []
    @State private var deletionError: String?
    @State private var selectedBook: Book?
    @State private var editingBook: Book?
    @State private var movingBookIDs: Set<UUID> = []
    @State private var pendingDeleteBook: Book?
    @State private var pendingDeleteFolder: BookFolder?
    @State private var renamingFolder: BookFolder?
    @State private var scrapingFolder: BookFolder?
    @State private var renameText = ""

    @State private var isSelecting = false
    @State private var selectedBookIDs: Set<UUID> = []
    /// 仅在用户真正切换选中状态时递增，用于选择态触觉反馈（程序性清空不再震动）。
    @State private var selectionFeedback = 0
    @State private var isMoveSheetPresented = false
    @State private var isDeleteConfirmPresented = false
    @State private var deleteFeedback = 0

    @Environment(AppConfigStore.self) private var config
    private var shelfStyle: String {
        MainActor.assumeIsolated { config[AppConfigKeys.shelfStyle] }
    }
    private var showLastRead: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.shelfLastReadCard] }
    }
    private var rotateFolderCover: Bool {
        MainActor.assumeIsolated { config[AppConfigKeys.shelfRotateFolderCover] }
    }
    private var columns: [GridItem] { AppAppearance.columns(shelfStyle) }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var sort: ShelfSort {
        MainActor.assumeIsolated { config[AppConfigKeys.shelfSort] }
    }
    private var filter: ShelfReadingFilter {
        get { MainActor.assumeIsolated { config[AppConfigKeys.shelfFilter] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.shelfFilter] = newValue } }
    }

    private var sectionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : .snappy(duration: 0.28, extraBounce: 0)
    }

    private func sectionTransition(for target: ShelfSection) -> AnyTransition {
        guard !reduceMotion else { return .opacity }
        let edge: Edge = target == .books ? .leading : .trailing
        return .asymmetric(
            insertion: .move(edge: edge).combined(with: .opacity),
            removal: .move(edge: edge).combined(with: .opacity)
        )
    }

    @GestureState private var isHorizontalSwiping = false
    @State private var lastHorizontalSwipeAt: Date = .distantPast

    private var shouldSuppressTapAfterSwipe: Bool {
        isHorizontalSwiping || Date().timeIntervalSince(lastHorizontalSwipeAt) < 0.25
    }

    private var sectionSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 14, coordinateSpace: .local)
            .updating($isHorizontalSwiping) { value, state, _ in
                guard !isSelecting, path.isEmpty else { return }
                let dx = abs(value.translation.width)
                let dy = abs(value.translation.height)
                if dx > 14 && dx > dy * 1.2 {
                    state = true
                }
            }
            .onChanged { value in
                guard !isSelecting, path.isEmpty else { return }
                let dx = abs(value.translation.width)
                let dy = abs(value.translation.height)
                if dx > 14 && dx > dy * 1.2 {
                    lastHorizontalSwipeAt = Date()
                }
            }
            .onEnded { value in
                guard !isSelecting, path.isEmpty else { return }
                let dx = value.translation.width
                let dy = value.translation.height
                if abs(dx) > 14 && abs(dx) > abs(dy) * 1.2 {
                    lastHorizontalSwipeAt = Date()
                }
                guard abs(dx) > 54, abs(dx) > abs(dy) * 1.4 else { return }
                if dx < 0, shelf.section == .books {
                    shelf.section = .comics
                } else if dx > 0, shelf.section == .comics {
                    shelf.section = .books
                }
            }
    }

    private var sectionBooks: [Book] {
        shelf.section == .books ? bookShelf : comicShelf
    }
    private var bookItems: [Book] {
        sectionBooks.filter { !pendingDeletion.hiddenBookIDs.contains($0.id) }
    }
    private var folders: [BookFolder] {
        allFolders.filter {
            $0.contentKind == shelf.section.contentKind && !pendingDeletion.hiddenFolderIDs.contains($0.id)
        }
    }
    /// 状态筛选生效时收起系列卡片，只平铺符合条件的书。
    private var visibleFolders: [BookFolder] {
        filter == .all ? folders : []
    }
    private var rootBooks: [Book] {
        bookItems.filter { book in
            guard filter.matches(book) else { return false }
            return filter == .all ? book.folderID == nil : true
        }
    }
    private var selectionCount: Int { selectedBookIDs.count }
    private var hasSelection: Bool { !selectedBookIDs.isEmpty }
    private var singleSelectedBook: Book? {
        guard selectedBookIDs.count == 1, let id = selectedBookIDs.first else { return nil }
        return bookItems.first { $0.id == id }
    }
    private var allSelected: Bool {
        !rootBooks.isEmpty && selectedBookIDs.count == rootBooks.count
    }
    private var deleteMessage: String {
        "将删除所选 \(selectedBookIDs.count) 本书及其阅读记录。删除后 6 秒内可撤销；连续删除或切出应用会立即生效。"
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                if shelf.section == .books {
                    shelfPage(.books, sourceBooks: bookShelf)
                        .transition(sectionTransition(for: .books))
                } else {
                    shelfPage(.comics, sourceBooks: comicShelf)
                        .transition(sectionTransition(for: .comics))
                }
            }
            .animation(sectionAnimation, value: shelf.section)
            .simultaneousGesture(sectionSwipeGesture)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { shelfToolbar }
            .toolbar(isSelecting ? .hidden : .visible, for: .tabBar)
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    selectionBar
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .alert("删除所选项目？", isPresented: $isDeleteConfirmPresented) {
                Button("删除", role: .destructive) { deleteSelection() }
                Button("取消", role: .cancel) {}
            } message: {
                Text(deleteMessage)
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
            .alert("删除\(shelf.section.folderLabel)？", isPresented: Binding(
                get: { pendingDeleteFolder != nil },
                set: { if !$0 { pendingDeleteFolder = nil } }
            )) {
                Button("删除\(shelf.section.folderLabel)", role: .destructive) { deletePendingFolder() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("\(shelf.section.folderLabel)「\(pendingDeleteFolder?.name ?? "")」中的书籍会保留并移回\(shelf.section.rawValue)，删除后 6 秒内可撤销。再次删除或切出应用会提前生效。")
            }
            .alert("重命名\(shelf.section.folderLabel)", isPresented: Binding(
                get: { renamingFolder != nil },
                set: { if !$0 { renamingFolder = nil } }
            )) {
                TextField("\(shelf.section.folderLabel)名称", text: $renameText)
                Button("保存") { renameFolder() }
                Button("取消", role: .cancel) {}
            }
            .navigationDestination(for: FolderRoute.self) { route in
                FolderBooksView(folderID: route.id, folderName: route.name, section: route.section)
            }
        }
        .onChange(of: shelf.section) { _, _ in
            path.removeAll()
            if isSelecting { exitSelection() }
        }
        .appSensoryFeedback(.selection, trigger: shelf.section)
        .appSensoryFeedback(.selection, trigger: selectionFeedback)
        .appSensoryFeedback(.impact(weight: .medium), trigger: deleteFeedback)
        .sheet(isPresented: $isMoveSheetPresented, onDismiss: { movingBookIDs.removeAll() }) {
            MoveToFolderSheet(
                folders: folders,
                showsRemoveOption: false,
                folderLabel: shelf.section.folderLabel,
                onMove: { folder in
                    guard let folder else {
                        finishMove()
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
        .bookOpenPresenter(selectedBook: $selectedBook)
        .sheet(item: $editingBook) { book in
            BookMetadataEditor(book: book)
        }
        .sheet(item: $scrapingFolder) { folder in
            BangumiFolderScraperSheet(folder: folder) { updatedDraft in
                let container = context.container
                Task { @MainActor in
                    do {
                        try await FolderChanges.waitAndUpdateMetadata(folder.id, draft: updatedDraft, in: container)
                    } catch {
                        deletionError = error.localizedDescription
                    }
                }
            }
        }
    }

    @ToolbarContentBuilder
    private var shelfToolbar: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(allSelected ? "取消全选" : "全选", action: toggleSelectAll)
            }
            ToolbarItem(placement: .principal) {
                Text("已选择 \(selectionCount) 项")
                    .font(.headline)
                    .lineLimit(1)
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: selectionCount)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成", action: exitSelection)
                    .fontWeight(.semibold)
            }
        } else {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("分区", selection: $shelf.section) {
                        Label(ShelfSection.books.rawValue, systemImage: "books.vertical")
                            .tag(ShelfSection.books)
                        Label(ShelfSection.comics.rawValue, systemImage: "photo.stack")
                            .tag(ShelfSection.comics)
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(shelf.section.rawValue)
                            .font(.headline)
                            .contentTransition(.opacity)
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                    .fixedSize()
                    .animation(sectionAnimation, value: shelf.section)
                }
                .accessibilityLabel("切换分区，当前为\(shelf.section.rawValue)")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShelfImportButton()
                Button(action: enterSelection) {
                    Label("多选", systemImage: "checkmark.circle")
                }
                .disabled(!canSelect)
                .accessibilityLabel("多选")
                ShelfMoreMenu()
            }
        }
    }


    private var canSelect: Bool {
        !rootBooks.isEmpty
    }

    private var selectionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : .smooth(duration: 0.25)
    }

    private var headerTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top))
    }

    private var badgeTransition: AnyTransition {
        reduceMotion ? .opacity : .scale(scale: 0.6).combined(with: .opacity)
    }

    private func enterSelection() {
        withAnimation(selectionAnimation) {
            isSelecting = true
        }
    }

    @ViewBuilder
    private func shelfPage(_ section: ShelfSection, sourceBooks: [Book]) -> some View {
        let sectionBooks = sourceBooks.filter {
            !pendingDeletion.hiddenBookIDs.contains($0.id)
        }
        let sectionFolders = filter == .all ? allFolders.filter {
            $0.contentKind == section.contentKind
                && !pendingDeletion.hiddenFolderIDs.contains($0.id)
        } : []
        let items = sectionBooks.filter { book in
            guard filter.matches(book) else { return false }
            return filter == .all ? book.folderID == nil : true
        }
        // 系列卡片代表其中的全部书籍，命中书名和系列名时只计一次；
        // 无筛选时等于本分区可见书总数，有筛选时等于命中的平铺书数，均在 body 内一次算好。
        let totalCount = filter == .all ? sectionBooks.count : items.count
        if items.isEmpty && sectionFolders.isEmpty {
            if filter != .all {
                ContentUnavailableView {
                    Label("没有\(filter.rawValue)的\(section == .comics ? "漫画" : "书")",
                          systemImage: "books.vertical")
                } description: {
                    Text("试试清除阅读状态筛选。")
                } actions: {
                    Button("清除筛选") { filter = .all }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                emptyState(section)
            }
        } else {
            libraryScroll(items, folders: sectionFolders, all: sectionBooks, section: section, totalCount: totalCount)
        }
    }

    private func libraryScroll(
        _ items: [Book],
        folders: [BookFolder],
        all: [Book],
        section: ShelfSection,
        totalCount: Int
    ) -> some View {
        let grouped = Dictionary(grouping: all.filter { $0.folderID != nil }, by: \.folderID)
        let folderNames = Dictionary(
            allFolders.filter { $0.contentKind == section.contentKind }.map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
        let rotating = rotateFolderCover && shelf.section == section && !isSelecting && path.isEmpty && selectedBook == nil
        let lastRead = all.filter { $0.lastOpenedAt != nil }
            .max { ($0.lastOpenedAt ?? .distantPast) < ($1.lastOpenedAt ?? .distantPast) }
        return ScrollView {
            VStack(spacing: 0) {
                if !isSelecting {
                    ShelfStatusBar(resultCount: totalCount)
                        .transition(headerTransition)
                }
                if let lastRead, showLastRead, !isSelecting, filter == .all {
                    lastReadCard(lastRead)
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 4)
                        .transition(headerTransition)
                }
                LazyVGrid(columns: columns, spacing: shelfStyle == "列表" ? 14 : 16) {
                    ForEach(folders) { folder in
                        folderCell(folder, books: grouped[folder.id] ?? [], rotating: rotating)
                    }
                    ForEach(sort.ordered(items)) { book in
                        bookCell(book, folderNames: folderNames)
                    }
                }
                .padding()
            }
        }
        .scrollDisabled(false)
        .scrollDismissesKeyboard(.interactively)
        .shelfDynamicType()
    }

    private func lastReadCard(_ book: Book) -> some View {
        LastReadCard(book: book) {
            guard !shouldSuppressTapAfterSwipe else { return }
            selectedBook = book
        }
    }

    @ViewBuilder
    private func folderCell(_ folder: BookFolder, books: [Book], rotating: Bool) -> some View {
        let isList = shelfStyle == "列表"
        let previewShape = RoundedRectangle(cornerRadius: isList ? 12 : 10, style: .continuous)
        Button {
            tapFolder(folder)
        } label: {
            FolderCell(folder: folder, books: books, rotating: rotating)
        }
        .buttonStyle(NoFlashButtonStyle())
        .disabled(isSelecting)
        .contentShape(.interaction, previewShape)
        .contentShape(.contextMenuPreview, previewShape)
        .contextMenu {
            if !isSelecting {
                folderMenu(folder)
            }
        }
        .background {
            if !isList {
                previewShape
                    .fill(Color(.secondarySystemBackground))
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
            }
        }
        .opacity(isSelecting ? 0.45 : 1)
    }

    @ViewBuilder
    private func bookCell(_ book: Book, folderNames: [UUID: String]) -> some View {
        let isList = shelfStyle == "列表"
        let previewShape = RoundedRectangle(cornerRadius: isList ? 12 : 10, style: .continuous)
        let selected = isSelecting && selectedBookIDs.contains(book.id)
        Button {
            tapBook(book)
        } label: {
            ShelfBookCell(book: book, seriesName: filter == .all ? nil : seriesName(for: book, folderNames: folderNames))
                .overlay {
                    if !isList {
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
                }
                .overlay(alignment: .topTrailing) {
                    if isSelecting {
                        SelectionBadge(isSelected: selected)
                            .transition(badgeTransition)
                    }
                }
        }
        .buttonStyle(NoFlashButtonStyle())
        .opacity(isList && selected ? 0.65 : 1)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isList && selected)
        .contentShape(.interaction, previewShape)
        .contentShape(.contextMenuPreview, previewShape)
        .contextMenu {
            if !isSelecting {
                bookMenu(book)
            }
        }
        .background {
            if !isList {
                previewShape
                    .fill(Color(.secondarySystemBackground))
                    .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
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

    @ViewBuilder
    private func folderMenu(_ folder: BookFolder) -> some View {
        Button {
            scrapingFolder = folder
        } label: {
            Label(
                folder.hasScrapedMetadata ? "重新刮削系列信息…" : "Bangumi 刮削系列信息…",
                systemImage: "sparkles"
            )
        }
        Button {
            renameText = folder.name
            renamingFolder = folder
        } label: {
            Label("重命名\(shelf.section.folderLabel)…", systemImage: "pencil")
        }
        Button(role: .destructive) {
            pendingDeleteFolder = folder
        } label: {
            Label("删除\(shelf.section.folderLabel)…", systemImage: "trash")
        }
    }

    private func seriesName(for book: Book, folderNames: [UUID: String]) -> String? {
        guard let folderID = book.folderID else { return nil }
        return folderNames[folderID]
    }

    private func emptyState(_ section: ShelfSection) -> some View {
        ContentUnavailableView {
            Label("\(section.rawValue)是空的", systemImage: section == .books ? "books.vertical" : "photo.stack")
        } description: {
            Text(section == .books
                 ? "点右上角加号可一次导入多本 EPUB，或在其他 App 中选择「用行间打开」。"
                 : "点右上角加号批量导入 EPUB、PDF 或 MOBI，点多选按钮可批量移入\(section.folderLabel)。")
        } actions: {
            VStack(spacing: 10) {
                Button("导入\(section.rawValue)") {
                    shelf.picker = .init(section: section, asCopy: true)
                }
                .buttonStyle(.borderedProminent)
                Button {
                    shelf.webdavBrowser = WebDAVBrowserRequest(section: section)
                } label: {
                    Label("从 WebDAV 导入", systemImage: "server.rack")
                }
                .buttonStyle(.bordered)
                Button {
                    shelf.smbBrowser = SMBBrowserRequest(section: section)
                } label: {
                    Label("从 SMB 共享导入", systemImage: "externaldrive.connected.to.line.below")
                }
                .buttonStyle(.bordered)
                Menu {
                    ForEach(CloudProvider.allCases) { provider in
                        Button {
                            shelf.cloudBrowser = CloudBrowserRequest(section: section, provider: provider)
                        } label: {
                            Label(provider.displayName, systemImage: provider.symbolName)
                        }
                    }
                } label: {
                    Label("从网盘导入", systemImage: "icloud.and.arrow.down")
                }
                .buttonStyle(.bordered)
            }
        }
        .shelfDynamicType()
    }

    private var selectionBar: some View {
        let enabled = hasSelection
        return GlassToolbar {
            HStack(spacing: 12) {
                if let book = singleSelectedBook {
                    Button {
                        beginEditing(book)
                    } label: {
                        selectionLabel("编辑", systemImage: "pencil", color: .primary)
                    }
                    .buttonStyle(.plain)
                    .toolbarGlass(in: Capsule(), interactive: true)
                }
                if !selectedBookIDs.isEmpty {
                    Button {
                        beginMove(selectedBookIDs)
                    } label: {
                        selectionLabel("移动至…", systemImage: "arrow.turn.up.right", color: .primary)
                    }
                    .buttonStyle(.plain)
                    .toolbarGlass(in: Capsule(), interactive: true)
                }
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
        HStack(spacing: 6) {
            Image(systemName: systemImage)
            Text(title)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(color)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .contentShape(Capsule())
    }

    // MARK: - 选择

    private func tapBook(_ book: Book) {
        guard !shouldSuppressTapAfterSwipe else { return }
        if isSelecting {
            toggleBookSelection(book.id)
        } else {
            selectedBook = book
        }
    }

    private func tapFolder(_ folder: BookFolder) {
        guard !isSelecting, !shouldSuppressTapAfterSwipe else { return }
        path.append(FolderRoute(id: folder.id, name: folder.name, section: shelf.section))
    }

    private func toggleBookSelection(_ id: UUID) {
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
            selectedBookIDs = Set(rootBooks.map(\.id))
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
        let kind = shelf.section.contentKind
        Task { @MainActor in
            do {
                try await FolderChanges.waitAndCreate(name, kind: kind, moving: ids, in: container)
                if !ids.isEmpty { finishMove() }
            } catch { deletionError = error.localizedDescription }
        }
    }

    private func deleteSelection() {
        let bookIDs = selectedBookIDs
        let container = context.container
        deleteFeedback += 1
        exitSelection()
        pendingDeletion.schedule(message: "已删除 \(bookIDs.count) 本书", bookIDs: bookIDs) {
            try LibraryChanges.delete(books: bookIDs, in: container)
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

    private func deletePendingFolder() {
        guard let folder = pendingDeleteFolder else { return }
        pendingDeleteFolder = nil
        let container = context.container
        let id = folder.id
        let label = shelf.section.folderLabel
        deleteFeedback += 1
        pendingDeletion.schedule(message: "已删除\(label)「\(folder.name)」", folderIDs: [id]) {
            try LibraryChanges.delete(books: [], folders: [id], in: container)
        }
    }

    private func renameFolder() {
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let folder = renamingFolder else { return }
        let container = context.container
        Task { @MainActor in
            do {
                try await FolderChanges.waitAndRename(folder.id, to: name, in: container)
                renamingFolder = nil
            } catch { deletionError = error.localizedDescription }
        }
    }
}

struct SelectionBadge: View {
    let isSelected: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.28))
                .overlay {
                    Circle().strokeBorder(.white, lineWidth: 1.75)
                }
                .frame(width: 24, height: 24)
                .shadow(color: .black.opacity(0.2), radius: 2, y: 1)

            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 24))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.accentColor)
                .scaleEffect(isSelected ? 1 : 0.72)
                .opacity(isSelected ? 1 : 0)
        }
        .padding(6)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: isSelected)
    }
}

struct FolderCell: View {
    @Environment(AppConfigStore.self) private var config
    private var style: String {
        MainActor.assumeIsolated { config[AppConfigKeys.shelfStyle] }
    }
    private var width: CGFloat { AppAppearance.width(style) }
    let folder: BookFolder
    let books: [Book]
    let rotating: Bool

    var body: some View {
        if style == "列表" {
            HStack(spacing: 14) {
                FolderCover(books: books, rotating: rotating)
                    .frame(width: width, height: width * 1.45)
                    .shelfCoverStyle()
                    .accessibilityHidden(true)

                ShelfCardDetails(title: folder.name, subtitle: "\(books.count) 本")
            }
            .frame(maxWidth: .infinity)
        } else {
            Color.clear
                .frame(width: width, height: width * 1.45)
                .overlay {
                    FolderCover(books: books, rotating: rotating)
                        .clipped()
                }
                .overlay { ShelfCoverTitleOverlay(title: folder.name) }
                .overlay(alignment: .topLeading) { FolderCountBadge(count: books.count) }
                .compositingGroup()
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(folder.name)，共 \(books.count) 本")
        }
    }
}

/// 首页顶部「继续阅读」卡片：从封面提取主色调并适配浅色/深色模式生成高对比度渐变底色。
private struct LastReadCard: View {
    let book: Book
    let action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var loaded: (hash: String, bookID: UUID, color: UIColor)?
    @State private var revision = 0

    var body: some View {
        let hash = book.fileHash
        let bookID = book.id
        let key = "\(hash)-\(bookID.uuidString)-\(book.hasCover)-\(revision)"
        let accent = (book.hasCover ? CoverImages.cachedAccentColor(hash, bookID: bookID) : nil)
            ?? (book.hasCover && loaded?.hash == hash && loaded?.bookID == bookID ? loaded?.color : nil)

        let progress = min(1, max(0, book.totalProgression))
        let author = book.author.trimmingCharacters(in: .whitespacesAndNewlines)
        let status = book.readingStatus == .finished ? "已读完" : "已读 \(Int((progress * 100).rounded()))%"
        let subtitle = author.isEmpty ? status : "\(author) · \(status)"
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        return Button(action: action) {
            HStack(spacing: 12) {
                ShelfCover(book: book, width: 46, icon: book.contentKind == "comic" ? "photo" : "book.closed")
                    .frame(width: 46, height: 66)
                    .shelfCoverStyle()
                VStack(alignment: .leading, spacing: 4) {
                    Text(book.title)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(cardFill(for: accent), in: shape)
            .overlay(shape.strokeBorder(cardStroke(for: accent), lineWidth: 0.75))
            .contentShape(shape)
        }
        .buttonStyle(ShelfPressStyle())
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: accent)
        .accessibilityLabel("继续阅读《\(book.title)》")
        .accessibilityValue(subtitle)
        .task(id: key) {
            guard book.hasCover, let color = await CoverImages.accentColor(forHash: hash, bookID: bookID), !Task.isCancelled else { return }
            loaded = (hash, bookID, color)
        }
        .onReceive(NotificationCenter.default.publisher(for: CoverImages.didInvalidate)) { note in
            if let changed = note.object as? String, changed != hash { return }
            revision += 1
        }
    }

    private func cardFill(for accent: UIColor?) -> LinearGradient {
        guard let accent else {
            let fallback = Color(uiColor: .secondarySystemGroupedBackground)
            return LinearGradient(colors: [fallback, fallback], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        accent.getHue(&h, saturation: &s, brightness: &b, alpha: nil)

        if colorScheme == .dark {
            let sat = min(s, 0.80)
            let startB = min(0.36, max(0.24, 0.24 + Double(b) * 0.12))
            let endB = min(0.26, max(0.16, 0.16 + Double(b) * 0.10))
            let start = Color(hue: Double(h), saturation: Double(sat * 0.75), brightness: startB)
            let end = Color(hue: Double(h), saturation: Double(sat * 0.88), brightness: endB)
            return LinearGradient(colors: [start, end], startPoint: .topLeading, endPoint: .bottomTrailing)
        } else {
            let sat = min(s, 0.72)
            let startB = min(0.95, max(0.86, 0.86 + Double(b) * 0.09))
            let endB = min(0.89, max(0.78, 0.78 + Double(b) * 0.10))
            let start = Color(hue: Double(h), saturation: Double(sat * 0.52), brightness: startB)
            let end = Color(hue: Double(h), saturation: Double(sat * 0.70), brightness: endB)
            return LinearGradient(colors: [start, end], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private func cardStroke(for accent: UIColor?) -> Color {
        guard let accent else { return Color.primary.opacity(0.06) }
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        accent.getHue(&h, saturation: &s, brightness: &b, alpha: nil)
        if colorScheme == .dark {
            return Color(hue: Double(h), saturation: Double(min(s, 0.7) * 0.7), brightness: 0.55).opacity(0.30)
        } else {
            return Color(hue: Double(h), saturation: Double(min(s, 0.7) * 0.65), brightness: 0.70).opacity(0.30)
        }
    }
}
