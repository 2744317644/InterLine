import SwiftData
import SwiftUI
import UIKit

/// 书夹详情页：展示书夹内书籍，支持长按 / 右上角按钮进入多选。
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

    var body: some View {
        Group {
            if books.isEmpty {
                emptyState
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, spacing: 20) {
                        ForEach(sort.ordered(books)) { book in
                            ShelfBookCell(book: book)
                                .overlay(alignment: .topTrailing) {
                                    if isSelecting {
                                        SelectionBadge(isSelected: selectedBookIDs.contains(book.id))
                                    }
                                }
                                .opacity(isSelecting && selectedBookIDs.contains(book.id) ? 0.72 : 1)
                                .contentShape(Rectangle())
                                .onTapGesture { tapBook(book) }
                                .onLongPressGesture(minimumDuration: 0.35) { longPressBook(book) }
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
        .sheet(isPresented: $isMoveSheetPresented) {
            MoveToFolderSheet(
                folders: otherFolders,
                showsRemoveOption: false,
                folderLabel: folderLabel,
                onMove: { folder in
                    guard let folder else { return }
                    do {
                        try FolderChanges.move(selectedBookIDs, into: folder.id, in: context.container)
                        exitSelection()
                    } catch { deletionError = error.localizedDescription }
                },
                onCreate: { name in
                    do {
                        try FolderChanges.create(name, kind: section.contentKind,
                                                 moving: selectedBookIDs, in: context.container)
                        exitSelection()
                    } catch { deletionError = error.localizedDescription }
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
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("\(folderLabel)是空的")
                .font(.headline)
            Text("在书架中长按书籍，选择「移入\(folderLabel)」即可加入。")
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
                        withAnimation(.snappy) { isSelecting = true }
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
        HStack(spacing: 12) {
            Button {
                removeFromFolder()
            } label: {
                Label("移出\(folderLabel)", systemImage: "tray.and.arrow.up")
                    .font(.footnote.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .disabled(selectedBookIDs.isEmpty)
            .adaptiveGlass(in: Capsule(), interactive: true)

            Button {
                isMoveSheetPresented = true
            } label: {
                Label("移入\(folderLabel)", systemImage: "folder")
                    .font(.footnote.weight(.medium))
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
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .disabled(selectedBookIDs.isEmpty)
            .adaptiveGlass(in: Capsule(), interactive: true)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    // MARK: - 选择

    private func tapBook(_ book: Book) {
        if isSelecting {
            toggleSelection(book.id)
        } else {
            selectedBook = book
        }
    }

    private func longPressBook(_ book: Book) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if !isSelecting {
            withAnimation(.snappy) { isSelecting = true }
        }
        selectedBookIDs.insert(book.id)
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
        withAnimation(.snappy) {
            isSelecting = false
            selectedBookIDs.removeAll()
        }
    }

    // MARK: - 数据操作

    private func removeFromFolder() {
        do {
            try FolderChanges.move(selectedBookIDs, into: nil, in: context.container)
            exitSelection()
        } catch { deletionError = error.localizedDescription }
    }

    private func deleteSelectedBooks() {
        do {
            try LibraryChanges.delete(books: selectedBookIDs, in: context.container)
            exitSelection()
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
