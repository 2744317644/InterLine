import SwiftData
import SwiftUI
import UIKit

struct FolderRoute: Hashable {
    let id: UUID
    let name: String
    let section: ShelfSection
}

struct LibraryView: View {
    @Environment(\.modelContext) private var context
    @Query private var allBooks: [Book]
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
    @State private var renameText = ""

    @State private var isSelecting = false
    @State private var selectedBookIDs: Set<UUID> = []
    @State private var selectedFolderIDs: Set<UUID> = []
    @State private var isMoveSheetPresented = false
    @State private var isDeleteConfirmPresented = false
    @State private var deleteFeedback = 0

    @AppStorage("shelf.style") private var shelfStyle = "标准"
    @AppStorage("shelf.lastReadCard") private var showLastRead = true
    private var columns: [GridItem] { AppAppearance.columns(shelfStyle) }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("shelf.sort") private var sort: ShelfSort = .title
    @AppStorage("shelf.filter") private var filter: ShelfReadingFilter = .all

    private var sectionAnimation: Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : .smooth(duration: 0.24)
    }

    private var sectionTransition: AnyTransition {
        reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.985))
    }

    private var bookItems: [Book] {
        allBooks.filter {
            $0.contentKind == shelf.section.contentKind && !pendingDeletion.hiddenBookIDs.contains($0.id)
        }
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
    /// 系列卡片代表其中的全部书籍，命中书名和系列名时只计一次。
    private var resultCount: Int {
        let ids = Set(visibleFolders.map(\.id))
        let standalone = Set(rootBooks.map(\.id))
        return bookItems.filter { book in
            standalone.contains(book.id) || book.folderID.map(ids.contains) == true
        }.count
    }
    private var selectionCount: Int { selectedBookIDs.count + selectedFolderIDs.count }
    private var hasSelection: Bool { selectionCount > 0 }
    private var singleSelectedBook: Book? {
        guard selectedBookIDs.count == 1, selectedFolderIDs.isEmpty, let id = selectedBookIDs.first else { return nil }
        return bookItems.first { $0.id == id }
    }
    private var allSelected: Bool {
        !(rootBooks.isEmpty && visibleFolders.isEmpty)
            && selectedBookIDs.count == rootBooks.count
            && selectedFolderIDs.count == visibleFolders.count
    }
    private var deleteMessage: String {
        if !selectedFolderIDs.isEmpty {
            return "将删除选中的 \(selectedBookIDs.count) 本书与 \(selectedFolderIDs.count) 个\(shelf.section.folderLabel)。\(shelf.section.folderLabel)中未选中的书籍会保留并移回\(shelf.section.rawValue)。删除后 6 秒内可撤销；连续删除或切出应用会立即生效。"
        }
        return "将删除所选 \(selectedBookIDs.count) 本书及其阅读记录。删除后 6 秒内可撤销；连续删除或切出应用会立即生效。"
    }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack {
                if shelf.section == .books {
                    shelfPage(.books)
                        .transition(sectionTransition)
                } else {
                    shelfPage(.comics)
                        .transition(sectionTransition)
                }
            }
            .animation(sectionAnimation, value: shelf.section)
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
        .sensoryFeedback(.selection, trigger: shelf.section)
        .sensoryFeedback(.selection, trigger: selectionCount)
        .sensoryFeedback(.impact(weight: .medium), trigger: deleteFeedback)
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
        .fullScreenCover(item: $selectedBook) { book in
            readerDestination(for: book)
        }
        .sheet(item: $editingBook) { book in
            BookMetadataEditor(book: book)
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

    /// 按格式分流：EPUB 进入文字阅读器，其它格式（PDF / MOBI 等漫画）进入漫画阅读器。
    @ViewBuilder
    private func readerDestination(for book: Book) -> some View {
        if book.contentKind == "book" && book.fileFormat.lowercased() == "epub" {
            ReaderScreen(book: book)
        } else {
            ComicReaderScreen(book: book)
        }
    }

    private var canSelect: Bool {
        (!rootBooks.isEmpty || !visibleFolders.isEmpty)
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
    private func shelfPage(_ section: ShelfSection) -> some View {
        let sectionBooks = allBooks.filter {
            $0.contentKind == section.contentKind && !pendingDeletion.hiddenBookIDs.contains($0.id)
        }
        let sectionFolders = filter == .all ? allFolders.filter {
            $0.contentKind == section.contentKind
                && !pendingDeletion.hiddenFolderIDs.contains($0.id)
        } : []
        let items = sectionBooks.filter { book in
            guard filter.matches(book) else { return false }
            return filter == .all ? book.folderID == nil : true
        }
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
            libraryScroll(items, folders: sectionFolders, all: sectionBooks, section: section)
        }
    }

    private func libraryScroll(_ items: [Book], folders: [BookFolder], all: [Book], section: ShelfSection) -> some View {
        let grouped = Dictionary(grouping: all.filter { $0.folderID != nil }, by: \.folderID)
        let rotating = shelf.section == section && !isSelecting && path.isEmpty && selectedBook == nil
        let lastRead = all.filter { $0.lastOpenedAt != nil }
            .max { ($0.lastOpenedAt ?? .distantPast) < ($1.lastOpenedAt ?? .distantPast) }
        return ScrollView {
            VStack(spacing: 0) {
                if !isSelecting {
                    ShelfStatusBar(resultCount: resultCount)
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
                        bookCell(book)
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
            selectedBook = book
        }
    }

    @ViewBuilder
    private func folderCell(_ folder: BookFolder, books: [Book], rotating: Bool) -> some View {
        let isList = shelfStyle == "列表"
        let previewShape = RoundedRectangle(cornerRadius: isList ? 12 : 10, style: .continuous)
        let selected = isSelecting && selectedFolderIDs.contains(folder.id)
        Button {
            tapFolder(folder)
        } label: {
            FolderCell(folder: folder, books: books, rotating: rotating)
                .overlay {
                    if !isList {
                        previewShape
                            .fill(Color.black.opacity(selected ? 0.24 : 0))
                            .overlay {
                                previewShape.strokeBorder(Color.accentColor, lineWidth: selected ? 2.5 : 0)
                            }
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
        .contentShape(.interaction, previewShape)
        .contentShape(.contextMenuPreview, previewShape)
        .contextMenu {
            if !isSelecting {
                folderMenu(folder)
            }
        }
        .shadow(color: isList ? .clear : .black.opacity(0.12), radius: 4, y: 2)
    }

    @ViewBuilder
    private func bookCell(_ book: Book) -> some View {
        let isList = shelfStyle == "列表"
        let previewShape = RoundedRectangle(cornerRadius: isList ? 12 : 10, style: .continuous)
        let selected = isSelecting && selectedBookIDs.contains(book.id)
        Button {
            tapBook(book)
        } label: {
            ShelfBookCell(book: book, seriesName: filter == .all ? nil : seriesName(for: book))
                .overlay {
                    if !isList {
                        previewShape
                            .fill(Color.black.opacity(selected ? 0.24 : 0))
                            .overlay {
                                previewShape.strokeBorder(Color.accentColor, lineWidth: selected ? 2.5 : 0)
                            }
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
        .contentShape(.interaction, previewShape)
        .contentShape(.contextMenuPreview, previewShape)
        .contextMenu {
            if !isSelecting {
                bookMenu(book)
            }
        }
        .shadow(color: isList ? .clear : .black.opacity(0.12), radius: 4, y: 2)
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

    private func seriesName(for book: Book) -> String? {
        guard let folderID = book.folderID else { return nil }
        return allFolders.first { $0.id == folderID }?.name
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
        if isSelecting {
            toggleBookSelection(book.id)
        } else {
            selectedBook = book
        }
    }

    private func tapFolder(_ folder: BookFolder) {
        if isSelecting {
            toggleFolderSelection(folder.id)
        } else {
            path.append(FolderRoute(id: folder.id, name: folder.name, section: shelf.section))
        }
    }

    private func toggleBookSelection(_ id: UUID) {
        withAnimation(.easeInOut(duration: 0.16)) {
            if selectedBookIDs.contains(id) {
                selectedBookIDs.remove(id)
            } else {
                selectedBookIDs.insert(id)
            }
        }
    }

    private func toggleFolderSelection(_ id: UUID) {
        withAnimation(.easeInOut(duration: 0.16)) {
            if selectedFolderIDs.contains(id) {
                selectedFolderIDs.remove(id)
            } else {
                selectedFolderIDs.insert(id)
            }
        }
    }

    private func toggleSelectAll() {
        withAnimation(.easeInOut(duration: 0.18)) {
            if allSelected {
                selectedBookIDs.removeAll()
                selectedFolderIDs.removeAll()
            } else {
                selectedBookIDs = Set(rootBooks.map(\.id))
                selectedFolderIDs = Set(visibleFolders.map(\.id))
            }
        }
    }

    private func exitSelection() {
        guard isSelecting else { return }
        withAnimation(selectionAnimation) {
            isSelecting = false
            selectedBookIDs.removeAll()
            selectedFolderIDs.removeAll()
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
        do {
            try FolderChanges.move(ids, into: folder.id, in: context.container)
            finishMove()
        } catch { deletionError = error.localizedDescription }
    }

    private func createFolder(named name: String, moving ids: Set<UUID>) {
        do {
            try FolderChanges.create(name, kind: shelf.section.contentKind,
                                     moving: ids, in: context.container)
            if !ids.isEmpty { finishMove() }
        } catch { deletionError = error.localizedDescription }
    }

    private func deleteSelection() {
        let bookIDs = selectedBookIDs
        let folderIDs = selectedFolderIDs
        let container = context.container
        let message = deletionMessage(books: bookIDs.count, folders: folderIDs.count)
        deleteFeedback += 1
        exitSelection()
        pendingDeletion.schedule(message: message, bookIDs: bookIDs, folderIDs: folderIDs) {
            try LibraryChanges.delete(books: bookIDs, folders: folderIDs, in: container)
        }
    }

    private func deletionMessage(books: Int, folders: Int) -> String {
        var parts: [String] = []
        if books > 0 { parts.append("\(books) 本书") }
        if folders > 0 { parts.append("\(folders) 个\(shelf.section.folderLabel)") }
        return "已删除 " + parts.joined(separator: "、")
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
        do {
            try FolderChanges.rename(folder.id, to: name, in: context.container)
            renamingFolder = nil
        } catch { deletionError = error.localizedDescription }
    }
}

struct SelectionBadge: View {
    let isSelected: Bool

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 24))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.35))
            .contentTransition(.symbolEffect(.replace))
            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            .padding(6)
    }
}

struct FolderCell: View {
    @AppStorage("shelf.style") private var style = "标准"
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

                ShelfCardDetails(title: folder.name, subtitle: "\(books.count) 本", isList: true)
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
    @State private var loaded: (key: String, color: UIColor)?
    @State private var revision = 0

    var body: some View {
        let hash = book.fileHash
        let key = "\(hash)-\(book.hasCover)-\(revision)"
        let accent = (loaded?.key == key ? loaded?.color : nil)
            ?? (book.hasCover ? CoverImages.cachedAccentColor(hash) : nil)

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
        .animation(.easeInOut(duration: 0.25), value: accent)
        .accessibilityLabel("继续阅读《\(book.title)》")
        .accessibilityValue(subtitle)
        .task(id: key) {
            guard book.hasCover, let color = await CoverImages.accentColor(forHash: hash), !Task.isCancelled else { return }
            loaded = (key, color)
        }
        .onReceive(NotificationCenter.default.publisher(for: CoverImages.didInvalidate)) { _ in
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
            let sat = min(s, 0.72)
            let start = Color(hue: Double(h), saturation: Double(sat * 0.70), brightness: 0.29)
            let end = Color(hue: Double(h), saturation: Double(sat * 0.85), brightness: 0.20)
            return LinearGradient(colors: [start, end], startPoint: .topLeading, endPoint: .bottomTrailing)
        } else {
            let sat = min(s, 0.58)
            let start = Color(hue: Double(h), saturation: Double(sat * 0.42), brightness: 0.96)
            let end = Color(hue: Double(h), saturation: Double(sat * 0.62), brightness: 0.90)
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
            return Color(hue: Double(h), saturation: Double(min(s, 0.6) * 0.7), brightness: 0.55).opacity(0.28)
        } else {
            return Color(hue: Double(h), saturation: Double(min(s, 0.6) * 0.65), brightness: 0.72).opacity(0.28)
        }
    }
}
