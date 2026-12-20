import SwiftData
import SwiftUI
import UIKit

/// 书夹详情页：展示书夹内书籍，支持长按弹出菜单或右上角按钮进入多选。
struct FolderBooksView: View {
    let folderID: UUID
    let folderName: String
    var section: ShelfSection = .books
    private var folderLabel: String { section.folderLabel }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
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

    @AppStorage("shelf.style") private var shelfStyle = "标准"
    private var columns: [GridItem] { AppAppearance.columns(shelfStyle) }

    @AppStorage("shelf.sort") private var sort: ShelfSort = .title
    private var books: [Book] { allBooks.filter { $0.folderID == folderID && $0.contentKind == section.contentKind } }
    private var currentFolder: BookFolder? { folders.first { $0.id == folderID } }
    private var displayName: String { currentFolder?.name ?? folderName }
    private var otherFolders: [BookFolder] { folders.filter { $0.id != folderID && $0.contentKind == section.contentKind } }
    private var allSelected: Bool { !books.isEmpty && selectedBookIDs.count == books.count }
    private var singleSelectedBook: Book? {
        guard selectedBookIDs.count == 1, let id = selectedBookIDs.first else { return nil }
        return books.first { $0.id == id }
    }

    var body: some View {
        Group {
            if books.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(sort.ordered(books)) { book in
                            bookCell(book)
                        }
                    }
                    .padding()
                }
            }
        }
        .navigationTitle(isSelecting ? "已选择 \(selectedBookIDs.count) 项" : displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .bottom) {
            if isSelecting {
                selectionBar
            }
        }
        .alert("删除所选书籍？", isPresented: $isDeleteConfirmPresented) {
            Button("删除", role: .destructive) { deleteSelectedBooks() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除所选 \(selectedBookIDs.count) 本书及其阅读记录，此操作不可撤销。")
        }
        .alert("删除书籍？", isPresented: Binding(
            get: { pendingDeleteBook != nil },
            set: { if !$0 { pendingDeleteBook = nil } }
        )) {
            Button("删除", role: .destructive) { deletePendingBook() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除《\(pendingDeleteBook?.title ?? "")》及其阅读记录，此操作不可撤销。")
        }
        .alert("删除\(folderLabel)？", isPresented: $isDeleteFolderConfirmPresented) {
            Button("删除\(folderLabel)", role: .destructive) { deleteFolder() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("\(folderLabel)「\(displayName)」中的书籍会保留并移回书架。")
        }
        .alert("重命名\(folderLabel)", isPresented: $isRenamePresented) {
            TextField("\(folderLabel)名称", text: $renameText)
            Button("保存") { renameFolder() }
            Button("取消", role: .cancel) {}
        }
        .sheet(isPresented: $isMoveSheetPresented, onDismiss: { movingBookIDs.removeAll() }) {
            MoveToFolderSheet(
                folders: otherFolders,
                showsRemoveOption: false,
                folderLabel: folderLabel,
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
            if section == .comics { ComicReaderScreen(book: book) }
            else { ReaderScreen(book: book) }
        }
        .sheet(item: $editingBook) { book in
            BookMetadataEditor(book: book)
        }
    }

    @ViewBuilder
    private func bookCell(_ book: Book) -> some View {
        let cell = ShelfBookCell(book: book)
            .overlay(alignment: .topTrailing) {
                if isSelecting {
                    SelectionBadge(isSelected: selectedBookIDs.contains(book.id))
                }
            }
            .opacity(isSelecting && selectedBookIDs.contains(book.id) ? 0.72 : 1)
            .contentShape(Rectangle())
            .onTapGesture { tapBook(book) }
        if isSelecting {
            cell
        } else {
            cell.contextMenu { bookMenu(book) }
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
            removeBookFromFolder(book)
        } label: {
            Label("移出\(folderLabel)", systemImage: "tray.and.arrow.up")
        }
        Button {
            beginMove([book.id])
        } label: {
            Label("移入\(folderLabel)…", systemImage: "folder")
        }
        Divider()
        Button(role: .destructive) {
            pendingDeleteBook = book
        } label: {
            Label("删除…", systemImage: "trash")
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("\(folderLabel)是空的")
                .font(.headline)
            Text("在书架中长按书籍选择「移入\(folderLabel)…」，或多选后移入即可加入。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if isSelecting {
            ToolbarItem(placement: .topBarLeading) {
                Button(allSelected ? "取消全选" : "全选") { toggleSelectAll() }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { exitSelection() }
            }
        } else {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShelfSortMenu()
                if !books.isEmpty {
                    Button {
                        isSelecting = true
                    } label: {
                        Image(systemName: "checkmark.circle")
                    }
                    .accessibilityLabel("选择")
                }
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
                    Image(systemName: "ellipsis.circle")
                }
            }
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 8) {
            if let book = singleSelectedBook {
                Button {
                    beginEditing(book)
                } label: {
                    Label("编辑", systemImage: "pencil")
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
                .adaptiveGlass(in: Capsule(), interactive: true)
            }
            Button {
                removeFromFolder()
            } label: {
                Label("移出\(folderLabel)", systemImage: "tray.and.arrow.up")
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .disabled(selectedBookIDs.isEmpty)
            .adaptiveGlass(in: Capsule(), interactive: true)

            Button {
                beginMove(selectedBookIDs)
            } label: {
                Label("移入\(folderLabel)", systemImage: "folder")
                    .font(.footnote.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .disabled(selectedBookIDs.isEmpty)
            .adaptiveGlass(in: Capsule(), interactive: true)

            Button(role: .destructive) {
                isDeleteConfirmPresented = true
            } label: {
                Label("删除", systemImage: "trash")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(selectedBookIDs.isEmpty ? Color.secondary : Color.red)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .disabled(selectedBookIDs.isEmpty)
            .adaptiveGlass(in: Capsule(), interactive: true)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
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

    private func removeFromFolder() {
        do {
            try FolderChanges.move(selectedBookIDs, into: nil, in: context.container)
            exitSelection()
        } catch { deletionError = error.localizedDescription }
    }

    private func removeBookFromFolder(_ book: Book) {
        do {
            try FolderChanges.move([book.id], into: nil, in: context.container)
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
        do {
            try LibraryChanges.delete(books: selectedBookIDs, in: context.container)
            exitSelection()
        } catch { deletionError = error.localizedDescription }
    }

    private func deletePendingBook() {
        guard let book = pendingDeleteBook else { return }
        pendingDeleteBook = nil
        do {
            try LibraryChanges.delete(books: [book.id], in: context.container)
        } catch { deletionError = error.localizedDescription }
    }

    private func deleteFolder() {
        do {
            try LibraryChanges.delete(books: [], folders: [folderID], in: context.container)
            dismiss()
        } catch { deletionError = error.localizedDescription }
    }

    private func renameFolder() {
        let name = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let folder = currentFolder else { return }
        do { try FolderChanges.rename(folder.id, to: name, in: context.container) }
        catch { deletionError = error.localizedDescription }
    }
}
