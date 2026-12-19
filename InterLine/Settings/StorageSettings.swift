import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct StorageSettings: View {
    @Environment(\.modelContext) private var context
    @EnvironmentObject private var shelf: ShelfModel
    @State private var sizes: [String] = []
    @State private var exporting: BackupFolder?
    @State private var restoring = false
    @State private var clearCache = false
    @State private var message: String?
    @State private var working: String?

    private struct BackupFolder: Identifiable {
        let id: URL
    }

    var body: some View {
        Form {
            Section("本机存储") {
                if sizes.count == 3 {
                    LabeledContent("原书", value: sizes[0])
                    LabeledContent("封面", value: sizes[1])
                    LabeledContent("漫画页缓存", value: sizes[2])
                } else {
                    ProgressView("正在计算…")
                }
                Button("清理漫画页缓存", role: .destructive) { clearCache = true }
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
                Text("备份为未加密的文件夹，包含原书、封面、书夹、书签、进度、单书排版和阅读记录。请妥善保管。恢复时选择整个文件夹，已存在的书籍和进度会保留。")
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
                message = try await LibraryBackup.restore(from: url, container: context.container)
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
        sizes = await Task.detached(priority: .utility) {
            [BookStorage.booksDirectory, BookStorage.coversDirectory, BookStorage.comicPagesRoot].map { directory in
                let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.fileSizeKey])
                var bytes: Int64 = 0
                while let file = files?.nextObject() as? URL {
                    bytes += Int64((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
                }
                return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
            }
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
