import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import InterLineCore
import ComicFeature
import EpubFeature

struct StorageSettings: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var shelf: ShelfModel
    @EnvironmentObject private var reader: ReaderSettingsStore
    @EnvironmentObject private var comics: ComicSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @EnvironmentObject private var highRefresh: HighRefreshManager
    @Environment(AppConfigStore.self) private var config
    @Query private var allBooks: [Book]
    @Query private var allFolders: [BookFolder]
    @State private var breakdown: StorageBreakdown?
    @State private var exporting: BackupFolder?
    @State private var restoring = false
    @State private var clearCache = false
    @State private var isBatchScraping = false
    @State private var isExportingBooks = false
    @State private var message: String?
    @State private var working: String?

    private struct BackupFolder: Identifiable {
        let id: URL
    }

    private var scrapedBooksCount: Int {
        allBooks.filter(\.hasScrapedMetadata).count
    }

    private var unscrapedBooksCount: Int {
        allBooks.count - scrapedBooksCount
    }

    private var scrapedFoldersCount: Int {
        allFolders.filter(\.hasScrapedMetadata).count
    }

    private var unscrapedFoldersCount: Int {
        allFolders.count - scrapedFoldersCount
    }

    private var epubBooksCount: Int {
        allBooks.filter { $0.fileFormat.lowercased() == "epub" }.count
    }

    var body: some View {
        Form {
            Section("本机存储") {
                if let breakdown {
                    StorageUsageCard(breakdown: breakdown)
                        .padding(.vertical, 6)
                    storageRow(title: "原书", bytes: breakdown.books, color: .blue, breakdown: breakdown)
                    storageRow(title: "漫画页缓存", bytes: breakdown.comicCache, color: .orange, breakdown: breakdown)
                    storageRow(title: "封面", bytes: breakdown.covers, color: .green, breakdown: breakdown)
                    if breakdown.fonts > 0 {
                        storageRow(title: "导入字体", bytes: breakdown.fonts, color: .purple, breakdown: breakdown)
                    }
                } else {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("正在计算存储占用…")
                            .foregroundStyle(.secondary)
                    }
                }
                Button("清理漫画页缓存", role: .destructive) { clearCache = true }
                    .disabled((breakdown?.comicCache ?? 0) == 0)
            }

            Section {
                LabeledContent("已刮削书籍", value: "\(scrapedBooksCount) / \(allBooks.count) 本")
                if !allFolders.isEmpty {
                    LabeledContent("已刮削系列", value: "\(scrapedFoldersCount) / \(allFolders.count) 个")
                }
                Button {
                    isBatchScraping = true
                } label: {
                    Label("一键刮削未刮削书籍…", systemImage: "sparkles")
                }
                .disabled(allBooks.isEmpty && allFolders.isEmpty)
                Button {
                    isExportingBooks = true
                } label: {
                    Label("导出带元数据的书本…", systemImage: "square.and.arrow.up")
                }
                .disabled(epubBooksCount == 0)
            } header: {
                Text("元数据刮削与导出")
            } footer: {
                Text("支持通过 Bangumi 批量补齐简介、作者、标签与出版信息（已刮削条目自动跳过），并可将写入好元数据的 EPUB 副本导出至「文件」。")
            }

            Section {
                Button("导出书架备份") {
                    perform("正在打包书架…") {
                        let backup = try await LibraryBackup.snapshot(container: context.container)
                        let folder = try await backup.export()
                        exporting = BackupFolder(id: folder)
                    }
                }
                Button("从备份文件夹恢复") { restoring = true }
            } header: {
                Text("备份与恢复")
            } footer: {
                Text("备份为未加密的文件夹，包含原书、封面、系列、书签、进度、单书排版、阅读记录、全局阅读设置与导入字体。请妥善保管。恢复时选择整个文件夹，已存在的书籍和进度会保留。")
            }
        }
        .disabled(working != nil || shelf.progress != nil)
        .navigationTitle("数据与存储")
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(working != nil)
        .task(id: refreshGeneration) { await refresh() }
        .onAppear { refreshGeneration &+= 1 }
        .onReceive(NotificationCenter.default.publisher(for: LibraryChanges.didChange)) { _ in
            // 书库变更/清理后重新统计（task(id:) 会自动取消上一次尚未完成的测量）。
            refreshGeneration &+= 1
        }
        .overlay {
            if let working {
                ProgressView(working).padding(24)
                    .adaptiveGlass(in: RoundedRectangle(cornerRadius: 22))
            }
        }
        .sheet(isPresented: $isBatchScraping) {
            BangumiBatchScrapeSheet(
                mode: .library(
                    totalBooks: allBooks.count,
                    unscrapedBooks: unscrapedBooksCount,
                    totalFolders: allFolders.count,
                    unscrapedFolders: unscrapedFoldersCount
                )
            )
        }
        .sheet(isPresented: $isExportingBooks) {
            BookExportSheet()
        }
        .sheet(item: $exporting) { folder in
            BackupExporter(directory: folder.id)
                .ignoresSafeArea()
                .onDisappear { try? FileManager.default.removeItem(at: folder.id) }
        }
        .fileImporter(isPresented: $restoring, allowedContentTypes: [.folder]) { result in
            perform("正在校验并恢复备份…") {
                let url = try result.get()
                message = try await LibraryBackup.restore(
                    from: url,
                    container: context.container,
                    reloadDefaults: AppDependencies.makeReloadDefaults(
                        settings: reader,
                        comics: comics,
                        interaction: interaction,
                        highRefresh: highRefresh,
                        config: config
                    )
                )
            }
        }
        .confirmationDialog("清理后将在下次阅读时重新生成，不删除书籍或进度。", isPresented: $clearCache, titleVisibility: .visible) {
            Button("清理缓存", role: .destructive) {
                perform("正在清理…") {
                    try LibraryChanges.begin()
                    defer { LibraryChanges.end() }
                    let active = ImageDirectoryComicPageSource.activeComicCacheDirectories
                    await Task.detached {
                        let root = BookStorage.comicPagesRoot
                        let fm = FileManager.default
                        guard let names = try? fm.contentsOfDirectory(atPath: root.path) else { return }
                        for name in names where !active.contains(name) {
                            try? fm.removeItem(at: root.appendingPathComponent(name))
                        }
                    }.value
                    message = "漫画页缓存已清理（正在阅读的缓存已保留）。"
                }
            }
        }
        .alert("数据与存储", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(message ?? "") }
    }

    private func storageRow(title: String, bytes: Int64, color: Color, breakdown: StorageBreakdown) -> some View {
        HStack(spacing: 10) {
            Circle()
                .fill(color)
                .frame(width: 9, height: 9)
                .accessibilityHidden(true)
            Text(title)
            Spacer()
            Text(breakdown.formatted(bytes))
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    private func perform(_ title: String, operation: @escaping @MainActor () async throws -> Void) {
        guard shelf.progress == nil, !shelf.maintenance else { return }
        shelf.maintenance = true
        working = title
        Task { @MainActor in
            defer { working = nil; shelf.maintenance = false }
            do { try await operation() }
            catch { message = error.localizedDescription }
            await refresh()
        }
    }

    private func refresh() async {
        breakdown = await StorageBreakdown.measure()
    }

    @State private var refreshGeneration = 0
}

/// 仿 iOS「iPhone 储存空间」彩色分段占用条与图例。
private struct StorageUsageCard: View {
    let breakdown: StorageBreakdown

    private struct Segment: Identifiable {
        let id: String
        let label: String
        let bytes: Int64
        let color: Color
    }

    private var segments: [Segment] {
        [
            Segment(id: "books", label: "原书", bytes: breakdown.books, color: .blue),
            Segment(id: "comicCache", label: "漫画缓存", bytes: breakdown.comicCache, color: .orange),
            Segment(id: "covers", label: "封面", bytes: breakdown.covers, color: .green),
            Segment(id: "fonts", label: "字体", bytes: breakdown.fonts, color: .purple)
        ].filter { $0.bytes > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("已用空间")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Text(breakdown.formatted(breakdown.total))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            GeometryReader { geo in
                let total = max(Double(breakdown.total), 1)
                let width = max(geo.size.width, 1)
                let spacing: CGFloat = segments.count > 1 ? 2 : 0
                let usableWidth = max(1, width - spacing * CGFloat(max(segments.count - 1, 0)))

                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color.primary.opacity(0.08))

                    if !segments.isEmpty {
                        HStack(spacing: spacing) {
                            ForEach(segments) { seg in
                                let proportion = Double(seg.bytes) / total
                                Rectangle()
                                    .fill(seg.color.gradient)
                                    .frame(width: max(4, usableWidth * CGFloat(proportion)))
                            }
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                }
            }
            .frame(height: 16)
            .accessibilityHidden(true)

            if !segments.isEmpty {
                HStack(spacing: 12) {
                    ForEach(segments) { seg in
                        HStack(spacing: 4) {
                            Circle()
                                .fill(seg.color)
                                .frame(width: 7, height: 7)
                            Text(seg.label)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }
}

private struct BackupExporter: UIViewControllerRepresentable {
    let directory: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [directory], asCopy: true)
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}
