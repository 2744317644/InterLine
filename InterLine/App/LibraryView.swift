import SwiftData
import SwiftUI

struct LibraryView: View {
    @Binding var pendingImportURL: URL?

    @Environment(\.modelContext) private var context
    @Query(sort: \Book.addedAt, order: .reverse) private var books: [Book]

    @State private var isImportPickerPresented = false
    @State private var isImporting = false
    @State private var importError: String?
    @State private var selectedBook: Book?
    @State private var toast: String?

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 16)]

    var body: some View {
        NavigationStack {
            Group {
                if books.isEmpty {
                    emptyState
                } else {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 20) {
                            ForEach(books) { book in
                                Button {
                                    selectedBook = book
                                } label: {
                                    BookCell(book: book)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) {
                                        delete(book)
                                    } label: {
                                        Label("删除", systemImage: "trash")
                                    }
                                }
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("书架")
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        isImportPickerPresented = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .disabled(isImporting)
                }
            }
            .overlay {
                if isImporting {
                    ProgressView("导入中…")
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .overlay(alignment: .bottom) {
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
            .task(id: toast) {
                guard toast != nil else { return }
                try? await Task.sleep(for: .seconds(2))
                if !Task.isCancelled {
                    withAnimation { toast = nil }
                }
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
            ReaderScreen(book: book)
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

    private func delete(_ book: Book) {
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
        try? context.save()
    }
}

private struct BookCell: View {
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