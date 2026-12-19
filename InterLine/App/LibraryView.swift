import SwiftData
import SwiftUI
import UIKit

struct FolderRoute: Hashable {
    let id: UUID
    let name: String
}

struct LibraryView: View {
    @Binding var pendingImportURL: URL?

    @Environment(\.modelContext) private var context
    @Query(sort: \Book.addedAt, order: .reverse) private var books: [Book]
    @Query(sort: \BookFolder.createdAt) private var folders: [BookFolder]

    @State private var path: [FolderRoute] = []
    @State private var isImportPickerPresented = false
    @State private var isImporting = false
    @State private var importError: String?
    @State private var selectedBook: Book?
    @State private var toast: String?

    @State private var isSelecting = false
    @State private var selectedBookIDs: Set<UUID> = []
    @State private var selectedFolderIDs: Set<UUID> = []
    @State private var isMoveSheetPresented = false
    @State private var isDeleteConfirmPresented = false

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 16)]

    private var bookItems: [Book] { books.filter { $0.contentKind == "book" } }
    private var rootBooks: [Book] { bookItems.filter { $0.folderID == nil } }
    private var selectedBooks: [Book] { bookItems.filter { selectedBookIDs.contains($0.id) } }
    private var selectionCount: Int { selectedBookIDs.count + selectedFolderIDs.count }
    private var hasSelection: Bool { selectionCount > 0 }
    private var allSelected: Bool {
        !(rootBooks.isEmpty && folders.isEmpty)
            && selectedBookIDs.count == rootBooks.count
            && selectedFolderIDs.count == folders.count
    }
    private var deleteMessage: String {
        if !selectedFolderIDs.isEmpty {
            return "将删除选中的书籍与书夹。书夹内的书籍会保留并移回书架。此操作不可撤销。"
        }
        return "将删除所选 \(selectedBookIDs.count) 本书及其阅读记录，此操作不可撤销。"
    }

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if rootBooks.isEmpty && folders.isEmpty {
                    emptyState
                } else {
                    libraryScroll
                }
            }
            .navigationTitle(isSelecting ? "已选择 \(selectionCount) 项" : "书架")
            .toolbar { toolbarContent }
            .overlay { importingOverlay }
            .overlay(alignment: .bottom) { toastOverlay }
            .task(id: toast) {
                guard toast != nil else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled {
                    withAnimation { toast = nil }
                }
            }
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    selectionBar
                }
            }
            .alert("删除所选项目？", isPresented: $isDeleteConfirmPresented) {
                Button("删除", role: .destructive) { deleteSelection() }
                Button("取消", role: .cancel) {}
            } message: {
                Text(deleteMessage)
            }
            .navigationDestination(for: FolderRoute.self) { route in
                FolderBooksView(folderID: route.id, folderName: route.name)
            }
        }
        .sheet(isPresented: $isImportPickerPresented) {
            EpubDocumentPicker(
                onPick: { url in
                    isImportPickerPresented = false
                    importBook(from: url)
                },
                onCancel: { isImportPickerPresented = false }
            )
            .ignoresSafeArea()
        }
        .sheet(isPresented: $isMoveSheetPresented) {
            MoveToFolderSheet(
                folders: folders,
                showsRemoveOption: false,
                onMove: { folder in
                    guard let folder else {
                        exitSelection()
                        return
                    }
                    moveSelectedBooks(to: folder)
                },
                onCreate: { name in
                    createFolder(named: name, moveSelectedBooks: true)
                }
            )
        }
        // “用其他应用打开”入口。
        .onChange(of: pendingImportURL, initial: true) { _, url in
            if let url {
                importBook(from: url)
                pendingImportURL = nil
            }
        }
        .alert("导入失败", isPresented: Binding(
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(importError ?? "")
        }
        .fullScreenCover(item: $selectedBook) { book in
            readerDestination(for: book)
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

    private var libraryScroll: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(folders) { folder in
                    FolderCell(folder: folder, bookCount: countBooks(in: folder))
                        .overlay(alignment: .topTrailing) {
                            if isSelecting {
                                SelectionBadge(isSelected: selectedFolderIDs.contains(folder.id))
                            }
                        }
                        .opacity(isSelecting && selectedFolderIDs.contains(folder.id) ? 0.72 : 1)
                        .contentShape(Rectangle())
                        .onTapGesture { tapFolder(folder) }
                        .onLongPressGesture(minimumDuration: 0.35) { longPressFolder(folder) }
                }
                ForEach(rootBooks) { book in
                    BookCell(book: book)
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

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "books.vertical")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("书架是空的")
                .font(.headline)
            Text("点右上角 + 从「文件」导入 EPUB，\n或在其他 App 中选择「用行间打开」。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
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
                if !(rootBooks.isEmpty && folders.isEmpty) {
                    Button {
                        withAnimation(.snappy) { isSelecting = true }
                    } label: {
                        Image(systemName: "checkmark.circle")
                    }
                    .accessibilityLabel("选择")
                }
                Button {
                    isImportPickerPresented = true
                } label: {
                    Image(systemName: "plus")
                }
                .disabled(isImporting)
            }
        }
    }

    @ViewBuilder
    private var importingOverlay: some View {
        if isImporting {
            ProgressView("导入中…")
                .padding(24)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    @ViewBuilder
    private var toastOverlay: some View {
        if let toast {
            Text(toast)
                .font(.subheadline)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .padding(.bottom, 40)
                .transition(.opacity)
        }
    }

    private var selectionBar: some View {
        HStack(spacing: 12) {
            if !selectedBookIDs.isEmpty {
                Button {
                    isMoveSheetPresented = true
                } label: {
                    Label("移入书夹", systemImage: "folder.badge.plus")
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.plain)
                .adaptiveGlass(in: Capsule(), interactive: true)
            }
            Button(role: .destructive) {
                isDeleteConfirmPresented = true
            } label: {
                Label("删除", systemImage: "trash")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(hasSelection ? Color.red : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            }
            .buttonStyle(.plain)
            .disabled(!hasSelection)
            .adaptiveGlass(in: Capsule(), interactive: true)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 10)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private func countBooks(in folder: BookFolder) -> Int {
        bookItems.filter { $0.folderID == folder.id }.count
    }

    // MARK: - 选择

    private func tapBook(_ book: Book) {
        if isSelecting {
            toggleBookSelection(book.id)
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

    private func tapFolder(_ folder: BookFolder) {
        if isSelecting {
            toggleFolderSelection(folder.id)
        } else {
            path.append(FolderRoute(id: folder.id, name: folder.name))
        }
    }

    private func longPressFolder(_ folder: BookFolder) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if !isSelecting {
            withAnimation(.snappy) { isSelecting = true }
        }
        selectedFolderIDs.insert(folder.id)
    }

    private func toggleBookSelection(_ id: UUID) {
        if selectedBookIDs.contains(id) {
            selectedBookIDs.remove(id)
        } else {
            selectedBookIDs.insert(id)
        }
    }

    private func toggleFolderSelection(_ id: UUID) {
        if selectedFolderIDs.contains(id) {
            selectedFolderIDs.remove(id)
        } else {
            selectedFolderIDs.insert(id)
        }
    }

    private func toggleSelectAll() {
        if allSelected {
            selectedBookIDs.removeAll()
            selectedFolderIDs.removeAll()
        } else {
            selectedBookIDs = Set(rootBooks.map(\.id))
            selectedFolderIDs = Set(folders.map(\.id))
        }
    }

    private func exitSelection() {
        withAnimation(.snappy) {
            isSelecting = false
            selectedBookIDs.removeAll()
            selectedFolderIDs.removeAll()
        }
    }

    // MARK: - 数据操作

    @MainActor
    private func importBook(from url: URL) {
        guard !isImporting else { return }
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let outcome = try await BookImporter(context: context).importBook(from: url)
                if case .alreadyInLibrary = outcome {
                    withAnimation { toast = "本书已在书架中" }
                }
            } catch {
                importError = error.localizedDescription
            }
        }
    }

    private func moveSelectedBooks(to folder: BookFolder) {
        for book in selectedBooks {
            book.folderID = folder.id
        }
        try? context.save()
        exitSelection()
    }

    private func createFolder(named name: String, moveSelectedBooks shouldMove: Bool) {
        let folder = BookFolder(name: name)
        context.insert(folder)
        if shouldMove {
            for book in selectedBooks {
                book.folderID = folder.id
            }
        }
        try? context.save()
        if shouldMove {
            exitSelection()
        }
    }

    private func deleteSelection() {
        for book in selectedBooks {
            removeBook(book)
        }
        for folder in folders where selectedFolderIDs.contains(folder.id) {
            for book in bookItems where book.folderID == folder.id {
                book.folderID = nil
            }
            context.delete(folder)
        }
        try? context.save()
        exitSelection()
    }

    private func removeBook(_ book: Book) {
        BookStorage.deleteFiles(forHash: book.fileHash)
        let bookID = book.id
        let descriptor = FetchDescriptor<ReadingRecord>(
            predicate: #Predicate<ReadingRecord> { $0.bookID == bookID }
        )
        if let records = try? context.fetch(descriptor) {
            for record in records {
                context.delete(record)
            }
        }
        context.delete(book)
    }
}

struct SelectionBadge: View {
    let isSelected: Bool

    var body: some View {
        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 24))
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.35))
            .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
            .padding(6)
    }
}

struct FolderCell: View {
    let folder: BookFolder
    let bookCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .bottomTrailing) {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(0.12))
                Image(systemName: "folder.fill")
                    .font(.system(size: 44))
                    .foregroundStyle(Color.accentColor)
                Text("\(bookCount) 本")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(.thinMaterial, in: Capsule())
                    .padding(6)
            }
            .frame(width: 110, height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .shadow(radius: 2, y: 1)

            Text(folder.name)
                .font(.caption)
                .fontWeight(.medium)
                .lineLimit(2)
            Text("\(bookCount) 本书")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .frame(width: 110)
    }
}

struct BookCell: View {
    let book: Book

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            cover
                .frame(width: 110, height: 160)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .shadow(radius: 2, y: 1)

            Text(book.title)
                .font(.caption)
                .fontWeight(.medium)
                .lineLimit(2)
            if !book.author.isEmpty {
                Text(book.author)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if book.totalProgression > 0 {
                ProgressView(value: book.totalProgression)
                    .progressViewStyle(.linear)
            }
        }
        .frame(width: 110)
    }

    @ViewBuilder private var cover: some View {
        if book.hasCover, let image = BookStorage.coverImage(forHash: book.fileHash) {
            Image(uiImage: image)
                .resizable()
                .aspectRatio(contentMode: .fill)
        } else {
            ZStack {
                Rectangle().fill(Color(.secondarySystemBackground))
                VStack(spacing: 8) {
                    Image(systemName: "book.closed")
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text(book.title)
                        .font(.caption2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 6)
                        .lineLimit(4)
                }
            }
        }
    }
}
