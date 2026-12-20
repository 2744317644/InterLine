import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum ShelfSection: String, Identifiable {
    case books = "书库"
    case comics = "漫画"

    var id: Self { self }
    var contentKind: String { self == .books ? "book" : "comic" }
    var folderLabel: String { "系列" }
    var contentTypes: [UTType] { self == .books ? [.epub, .data] : [.epub, .pdf, .mobiComic, .data] }
}

/// 文档选择器和外部打开共用一个队列。每个文件入队时固定目标，切换视图不会改投。
@MainActor
final class ShelfModel: ObservableObject {
    @Published var section: ShelfSection = .books
    @Published var picker: EpubDocumentPicker.Request?
    struct ImportProgress {
        let completed: Int
        let total: Int
        let filename: String
        var stage: String
    }

    @Published private(set) var progress: ImportProgress?
    @Published var maintenance = false
    @Published var toast: String?
    @Published var failureReport: String?

    private var queue: [(url: URL, section: ShelfSection)] = []
    private var importTask: Task<Void, Never>?

    func enqueue(_ urls: [URL], in section: ShelfSection, context: ModelContext) {
        guard !urls.isEmpty else { return }
        let start = queue.isEmpty
        queue.append(contentsOf: urls.map { ($0, section) })
        guard start else { return }

        toast = nil
        progress = ImportProgress(completed: 0, total: queue.count, filename: urls[0].lastPathComponent, stage: "准备导入")
        importTask = Task {
            while maintenance && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            var imported = 0
            var repaired = 0
            var duplicates = 0
            var failures: [String] = []
            var index = 0
            while index < queue.count {
                if Task.isCancelled { break }
                let item = queue[index]
                progress = ImportProgress(completed: index, total: queue.count,
                                          filename: item.url.lastPathComponent, stage: "读取文件")
                do {
                    let local = try await BookStorage.stageImport(item.url)
                    defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
                    progress?.stage = "解析并入库"
                    let writer = ModelContext(context.container)
                    writer.autosaveEnabled = false
                    let outcome: BookImportOutcome
                    switch item.section {
                    case .books:
                        outcome = try await BookImporter(context: writer).importBook(from: local)
                    case .comics:
                        outcome = try await ComicImporter(context: writer).importComic(from: local)
                    }
                    switch outcome {
                    case .imported: imported += 1
                    case .repaired: repaired += 1
                    case .alreadyInLibrary: duplicates += 1
                    }
                } catch {
                    if Task.isCancelled { break }
                    failures.append("\(item.url.lastPathComponent)\n\(error.localizedDescription)")
                }
                index += 1
            }
            queue.removeAll()
            importTask = nil
            progress = nil

            guard !Task.isCancelled else {
                toast = "已取消导入，剩余文件未处理"
                return
            }

            var summary = "已导入 \(imported) 本"
            if repaired > 0 { summary += "，修复 \(repaired) 本" }
            if duplicates > 0 { summary += "，跳过 \(duplicates) 本重复书籍" }
            if failures.isEmpty {
                toast = summary
            } else {
                let details = failures.prefix(5).joined(separator: "\n\n")
                let more = failures.count > 5 ? "\n\n另有 \(failures.count - 5) 个文件未导入" : ""
                failureReport = "\(summary)，\(failures.count) 本失败\n\n\(details)\(more)"
            }
        }
    }

    /// 停止处理队列中剩余的文件；已经入库的书籍保留。
    func cancelImport() {
        importTask?.cancel()
    }
}

struct ShelfView: View {
    @EnvironmentObject private var shelf: ShelfModel
    @Environment(\.modelContext) private var context

    var body: some View {
        LibraryView()
            .background {
                EpubDocumentPicker(request: $shelf.picker) { urls, section in
                    shelf.enqueue(urls, in: section, context: context)
                }
                .frame(width: 0, height: 0)
            }
            .safeAreaInset(edge: .bottom) {
                if let toast = shelf.toast {
                    Text(toast)
                        .font(.subheadline)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .adaptiveGlass(in: Capsule())
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                        .task(id: toast) {
                            try? await Task.sleep(for: .seconds(2))
                            if !Task.isCancelled { withAnimation { shelf.toast = nil } }
                        }
                }
            }
            .alert("部分文件未能导入", isPresented: Binding(
                get: { shelf.failureReport != nil },
                set: { if !$0 { shelf.failureReport = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(shelf.failureReport ?? "")
            }
    }
}

struct ShelfImportButton: View {
    @EnvironmentObject private var shelf: ShelfModel

    var body: some View {
        Button {
            shelf.picker = .init(section: shelf.section, asCopy: true)
        } label: {
            Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .contextMenu {
            Button("原位导入（适合本机大文件）", systemImage: "doc.on.doc") {
                shelf.picker = .init(section: shelf.section, asCopy: false)
            }
        }
        .disabled(shelf.progress != nil || shelf.maintenance)
        .accessibilityLabel("导入到\(shelf.section.rawValue)")
    }
}
