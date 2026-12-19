import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 漫画页签：独立导入（.epub/.pdf/.mobi）与浏览，与书架数据互不相通。
struct ComicLibraryView: View {
    @Binding var pendingImportURL: URL?

    @Environment(\.modelContext) private var context
    @Query(sort: \Book.addedAt, order: .reverse) private var allBooks: [Book]

    @State private var isImportPickerPresented = false
    @State private var isImporting = false
    @State private var importError: String?
    @State private var selectedBook: Book?
    @State private var pendingDeleteBook: Book?
    @State private var toast: String?

    private let columns = [GridItem(.adaptive(minimum: 110), spacing: 16)]

    private var comics: [Book] { allBooks.filter { $0.contentKind == "comic" } }

    var body: some View {
        NavigationStack {
            Group {
                if comics.isEmpty {
                    emptyState
                } else {
                    grid
                }
            }
            .navigationTitle("漫画")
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
            .alert("删除漫画？", isPresented: Binding(
                get: { pendingDeleteBook != nil },
                set: { if !$0 { pendingDeleteBook = nil } }
            )) {
                Button("删除", role: .destructive) {
                    if let book = pendingDeleteBook {
                        delete(book)
                    }
                    pendingDeleteBook = nil
                }
                Button("取消", role: .cancel) {
                    pendingDeleteBook = nil
                }
            } message: {
                Text(pendingDeleteBook.map { "将删除《\($0.title)》及其阅读记录，此操作不可撤销。" } ?? "")
            }
        }
        .sheet(isPresented: $isImportPickerPresented) {
            EpubDocumentPicker(
                contentTypes: [.epub, .pdf, .mobiComic],
                onPick: { url in
                    isImportPickerPresented = false
                    importComic(from: url)
                },
                onCancel: { isImportPickerPresented = false }
            )
            .ignoresSafeArea()
        }
        // “用其他应用打开”入口（仅处理分发到漫画页签的 URL）。
        .onChange(of: pendingImportURL, initial: true) { _, url in
            if let url {
                importComic(from: url)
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
            ComicReaderScreen(book: book)
        }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(comics) { book in
                    ComicCell(book: book)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedBook = book
                        }
                        .onLongPressGesture(minimumDuration: 0.35) {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            pendingDeleteBook = book
                        }
                }
            }
            .padding()
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "photo.stack")
                .font(.system(size: 48))
                .foregroundStyle(.secondary)
            Text("漫画是空的")
                .font(.headline)
            Text("点右上角 + 导入 EPUB、PDF 或 MOBI 漫画，\n或用其他应用打开 PDF / MOBI。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    @MainActor
    private func importComic(from url: URL) {
        guard !isImporting else { return }
        isImporting = true
        Task {
            defer { isImporting = false }
            do {
                let outcome = try await ComicImporter(context: context).importComic(from: url)
                if case .alreadyInLibrary = outcome {
                    withAnimation { toast = "本漫画已导入" }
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

private struct ComicCell: View {
    let book: Book

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack(alignment: .topLeading) {
                cover
                    .frame(width: 110, height: 160)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .shadow(radius: 2, y: 1)
                Text(book.fileFormat.uppercased())
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 3))
                    .padding(5)
            }

            Text(book.title)
                .font(.caption)
                .fontWeight(.medium)
                .lineLimit(2)
            if book.pageCount > 0 {
                Text("\(book.pageCount) 页")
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
                    Image(systemName: "photo")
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
