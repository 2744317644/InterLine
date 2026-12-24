import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct StorageSettings: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var shelf: ShelfModel
    @EnvironmentObject private var reader: ReaderSettingsStore
    @EnvironmentObject private var comics: ComicSettingsStore
    @EnvironmentObject private var interaction: ReaderInteractionStore
    @EnvironmentObject private var highRefresh: HighRefreshManager
    @State private var breakdown: StorageBreakdown?
    @State private var exporting: BackupFolder?
    @State private var restoring = false
    @State private var clearCache = false
    @State private var message: String?
    @State private var working: String?

    private struct BackupFolder: Identifiable {
        let id: URL
    }

    private struct StorageBreakdown {
        let books: Int64
        let covers: Int64
        let comicCache: Int64
        let fonts: Int64

        var total: Int64 { books + covers + comicCache + fonts }

        func formatted(_ bytes: Int64) -> String {
            ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        }
    }

    var body: some View {
        Form {
            Section("本机存储") {
                if let breakdown {
                    LabeledContent("原书", value: breakdown.formatted(breakdown.books))
                    LabeledContent("封面", value: breakdown.formatted(breakdown.covers))
                    LabeledContent("漫画页缓存", value: breakdown.formatted(breakdown.comicCache))
                    if breakdown.fonts > 0 {
                        LabeledContent("导入字体", value: breakdown.formatted(breakdown.fonts))
                    }
                    LabeledContent("合计") {
                        Text(breakdown.formatted(breakdown.total))
                            .fontWeight(.medium)
                            .foregroundStyle(.primary)
                    }
                } else {
                    ProgressView("正在计算…")
                }
                Button("清理漫画页缓存", role: .destructive) { clearCache = true }
                    .disabled((breakdown?.comicCache ?? 0) == 0)
            }
            Section {
                Button("导出书架备份") {
                    perform("正在打包书架…") {
                        let backup = try LibraryBackup(context: context)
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
        .navigationBarBackButtonHidden(working != nil)
        .task { await refresh() }
        .overlay {
            if let working {
                ProgressView(working).padding(24)
                    .adaptiveGlass(in: RoundedRectangle(cornerRadius: 22))
            }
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
                    readerStore: reader,
                    comicStore: comics,
                    interactionStore: interaction,
                    highRefreshManager: highRefresh
                )
            }
        }
        .confirmationDialog("清理后将在下次阅读时重新生成，不删除书籍或进度。", isPresented: $clearCache, titleVisibility: .visible) {
            Button("清理缓存", role: .destructive) {
                perform("正在清理…") {
                    try LibraryChanges.begin()
                    defer { LibraryChanges.end() }
                    try await Task.detached {
                        let root = BookStorage.comicPagesRoot
                        if FileManager.default.fileExists(atPath: root.path) {
                            try FileManager.default.removeItem(at: root)
                        }
                    }.value
                    message = "漫画页缓存已清理。"
                }
            }
        }
        .alert("数据与存储", isPresented: Binding(
            get: { message != nil }, set: { if !$0 { message = nil } }
        )) { Button("好", role: .cancel) {} } message: { Text(message ?? "") }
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
        let fontsDir = ImportedFont.directory
        breakdown = await Task.detached(priority: .utility) {
            func bytes(in directory: URL) -> Int64 {
                let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey])
                var total: Int64 = 0
                while let file = files?.nextObject() as? URL {
                    total += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
                return total
            }
            return StorageBreakdown(
                books: bytes(in: BookStorage.booksDirectory),
                covers: bytes(in: BookStorage.coversDirectory),
                comicCache: bytes(in: BookStorage.comicPagesRoot),
                fonts: bytes(in: fontsDir)
            )
        }.value
    }
}

private struct BackupExporter: UIViewControllerRepresentable {
    let directory: URL
    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forExporting: [directory], asCopy: true)
    }
    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}
}
