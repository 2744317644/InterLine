import SwiftData
import SwiftUI
import UIKit
import InterLineCore
import EpubFeature

/// 设置 → 数据与存储 → 导出书本（含元数据）：将已刮削/编辑好的元数据写入 EPUB 副本并导出到「文件」。
struct BookExportSheet: View {
    private enum Scope: String, CaseIterable, Identifiable {
        case all = "全部"
        case folders = "按系列"
        case books = "自选"
        var id: String { rawValue }
    }

    private struct ExportedItem: Identifiable {
        let id = UUID()
        let url: URL
        let cleanupRoot: URL
    }

    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Book.title) private var allBooks: [Book]
    @Query(sort: \BookFolder.name) private var allFolders: [BookFolder]

    @State private var scope: Scope = .all
    @State private var selectedFolderIDs: Set<UUID> = []
    @State private var selectedBookIDs: Set<UUID> = []
    @State private var includeCover = true
    @State private var groupByFolder = true

    @State private var isExporting = false
    @State private var exportedCount = 0
    @State private var totalCount = 0
    @State private var currentBookTitle = ""
    @State private var exportedItem: ExportedItem?
    @State private var errorMessage: String?
    @State private var exportTask: Task<Void, Never>?
    /// 后台导出任务（detached）：取消外层任务不会传递给它，必须单独持有并取消。
    @State private var exportWorker: Task<URL, Error>?
    /// 导出代次：旧任务被取消后，它迟到的进度与收尾写入一律丢弃。
    @State private var exportGeneration = 0

    private var epubBooks: [Book] {
        allBooks.filter { $0.fileFormat.lowercased() == "epub" }
    }

    private var nonEpubCount: Int {
        allBooks.count - epubBooks.count
    }

    private var foldersWithEPUBs: [(folder: BookFolder, count: Int)] {
        allFolders.compactMap { folder in
            let count = epubBooks.filter { $0.folderID == folder.id }.count
            return count > 0 ? (folder, count) : nil
        }
    }

    private var folderNameByID: [UUID: String] {
        Dictionary(allFolders.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    private var targetBooks: [Book] {
        switch scope {
        case .all:
            return epubBooks
        case .folders:
            return epubBooks.filter { book in
                guard let id = book.folderID else { return false }
                return selectedFolderIDs.contains(id)
            }
        case .books:
            return epubBooks.filter { selectedBookIDs.contains($0.id) }
        }
    }

    private var progress: Double {
        guard totalCount > 0 else { return 0 }
        return min(max(Double(exportedCount) / Double(totalCount), 0), 1)
    }

    var body: some View {
        NavigationStack {
            Form {
                if isExporting {
                    exportingSection
                } else {
                    scopeSection
                    selectionListSection
                    optionsSection
                    actionSection
                }
            }
            .navigationTitle("导出带元数据的书本")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isExporting)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if isExporting {
                        Button("取消", role: .destructive) {
                            cancelExport()
                        }
                    } else {
                        Button("关闭") { dismiss() }
                    }
                }
            }
            .sheet(item: $exportedItem) { item in
                BookDocumentExporter(url: item.url)
                    .ignoresSafeArea()
                    .onDisappear {
                        try? FileManager.default.removeItem(at: item.cleanupRoot)
                    }
            }
            .alert("导出失败", isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .presentationDragIndicator(.visible)
        .onAppear {
            EPUBMetadataExporter.cleanupStaleExportDirectories()
        }
        .onDisappear {
            cancelExport()
        }
    }

    // MARK: - 表单分区

    private var scopeSection: some View {
        Section {
            Picker("导出范围", selection: $scope) {
                ForEach(Scope.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .appSensoryFeedback(.selection, trigger: scope)

            LabeledContent("可导出 EPUB", value: "\(epubBooks.count) 本")
            if nonEpubCount > 0 {
                LabeledContent("跳过 PDF / MOBI", value: "\(nonEpubCount) 本")
            }
        } header: {
            Text("导出范围")
        } footer: {
            Text("导出时会把书名、作者、系列、卷号、标签分类、出版社、出版日期、语言、ISBN 与简介写入 EPUB 副本，不会改动本机原文件或影响去重与阅读进度。")
        }
    }

    @ViewBuilder
    private var selectionListSection: some View {
        switch scope {
        case .all:
            EmptyView()
        case .folders:
            Section {
                if foldersWithEPUBs.isEmpty {
                    Text("当前没有包含 EPUB 书籍的系列文件夹。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(foldersWithEPUBs, id: \.folder.id) { entry in
                        let selected = selectedFolderIDs.contains(entry.folder.id)
                        Button {
                            toggle(entry.folder.id, in: &selectedFolderIDs)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                                Text(entry.folder.name)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Text("\(entry.count) 本")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("选择系列（已选 \(selectedFolderIDs.count)）")
                    Spacer()
                    if !foldersWithEPUBs.isEmpty {
                        Button(selectedFolderIDs.count == foldersWithEPUBs.count ? "清空" : "全选") {
                            if selectedFolderIDs.count == foldersWithEPUBs.count {
                                selectedFolderIDs.removeAll()
                            } else {
                                selectedFolderIDs = Set(foldersWithEPUBs.map(\.folder.id))
                            }
                        }
                        .font(.caption)
                    }
                }
            }
            .appSensoryFeedback(.selection, trigger: selectedFolderIDs.count)
        case .books:
            Section {
                if epubBooks.isEmpty {
                    Text("书库中还没有可导出的 EPUB 书籍。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(epubBooks) { book in
                        let selected = selectedBookIDs.contains(book.id)
                        Button {
                            toggle(book.id, in: &selectedBookIDs)
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(selected ? Color.accentColor : .secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(book.title)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    if !book.author.isEmpty {
                                        Text(book.author)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    Text("选择书籍（已选 \(selectedBookIDs.count)）")
                    Spacer()
                    if !epubBooks.isEmpty {
                        Button(selectedBookIDs.count == epubBooks.count ? "清空" : "全选") {
                            if selectedBookIDs.count == epubBooks.count {
                                selectedBookIDs.removeAll()
                            } else {
                                selectedBookIDs = Set(epubBooks.map(\.id))
                            }
                        }
                        .font(.caption)
                    }
                }
            }
            .appSensoryFeedback(.selection, trigger: selectedBookIDs.count)
        }
    }

    private var optionsSection: some View {
        Section("导出选项") {
            Toggle("同步写入当前封面", isOn: $includeCover)
            if targetBooks.count > 1 {
                Toggle("按系列文件夹分目录存放", isOn: $groupByFolder)
            }
        }
    }

    private var actionSection: some View {
        Section {
            Button {
                beginExport()
            } label: {
                HStack {
                    Spacer()
                    Label(
                        targetBooks.isEmpty ? "请选择要导出的书籍" : "导出 \(targetBooks.count) 本 EPUB…",
                        systemImage: "square.and.arrow.up"
                    )
                    .font(.body.weight(.semibold))
                    Spacer()
                }
                .padding(.vertical, 2)
            }
            .disabled(targetBooks.isEmpty)
        }
    }

    private var exportingSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("正在写入元数据并打包…")
                        .font(.headline)
                    Spacer()
                    Text("\(exportedCount) / \(max(totalCount, 1))")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                if !currentBookTitle.isEmpty {
                    Text(currentBookTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 8)
        }
    }

    // MARK: - 导出流程

    private func toggle(_ id: UUID, in set: inout Set<UUID>) {
        if set.contains(id) {
            set.remove(id)
        } else {
            set.insert(id)
        }
    }

    private func beginExport() {
        let books = targetBooks
        guard !books.isEmpty else { return }

        let folderNames = folderNameByID
        let shouldIncludeCover = includeCover
        let shouldGroup = groupByFolder
        let items: [EPUBMetadataExporter.ExportTaskItem] = books.map { book in
            let folderName = book.folderID.flatMap { folderNames[$0] }
            let sourceURL = BookStorage.fileURL(forHash: book.fileHash, fileFormat: book.fileFormat)
            let metadata = EPUBExportMetadata(
                book: book,
                folderName: folderName,
                includeCover: shouldIncludeCover
            )
            return EPUBMetadataExporter.ExportTaskItem(
                sourceURL: sourceURL,
                metadata: metadata,
                folderName: folderName
            )
        }

        isExporting = true
        exportedCount = 0
        totalCount = items.count
        currentBookTitle = ""
        errorMessage = nil

        cancelTasks()
        exportGeneration += 1
        let generation = exportGeneration

        let worker = Task.detached(priority: .userInitiated) {
            try EPUBMetadataExporter.exportBatch(
                items: items,
                groupByFolder: shouldGroup
            ) { done, total, title in
                Task { @MainActor in
                    // 旧代次的进度直接丢弃，避免取消后重新导出时数字在两次任务间跳变。
                    guard self.exportGeneration == generation else { return }
                    self.exportedCount = done
                    self.totalCount = total
                    self.currentBookTitle = title
                }
            }
        }
        exportWorker = worker

        exportTask = Task {
            do {
                let outputURL = try await worker.value
                guard !Task.isCancelled, exportGeneration == generation else {
                    try? FileManager.default.removeItem(at: outputURL.deletingLastPathComponent())
                    if exportGeneration == generation { isExporting = false }
                    return
                }
                isExporting = false
                exportedItem = ExportedItem(
                    url: outputURL,
                    cleanupRoot: outputURL.deletingLastPathComponent()
                )
            } catch is CancellationError {
                if exportGeneration == generation { isExporting = false }
            } catch {
                guard exportGeneration == generation else { return }
                isExporting = false
                errorMessage = error.localizedDescription
            }
        }
    }

    /// 取消外层任务与后台导出任务（`Task.detached` 不继承取消，必须单独取消）。
    private func cancelTasks() {
        exportTask?.cancel()
        exportTask = nil
        exportWorker?.cancel()
        exportWorker = nil
    }

    private func cancelExport() {
        exportGeneration += 1
        cancelTasks()
        isExporting = false
    }
}

private struct BookDocumentExporter: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}
