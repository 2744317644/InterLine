import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum ShelfSection: String, Identifiable {
    case books = "书库"
    case comics = "漫画"

    var id: Self { self }
    var other: Self { self == .books ? .comics : .books }
    var contentTypes: [UTType] { self == .books ? [.epub] : [.epub, .pdf, .mobiComic] }
}

/// 文档选择器和外部打开共用一个队列。每个文件入队时固定目标，切换视图不会改投。
@MainActor
final class ShelfModel: ObservableObject {
    @Published var section: ShelfSection = .books
    @Published var picker: ShelfSection?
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

    func enqueue(_ urls: [URL], in section: ShelfSection, context: ModelContext) {
        guard !urls.isEmpty else { return }
        let start = queue.isEmpty
        queue.append(contentsOf: urls.map { ($0, section) })
        guard start else { return }

        toast = nil
        progress = ImportProgress(completed: 0, total: queue.count, filename: urls[0].lastPathComponent, stage: "准备导入")
        Task {
            while maintenance { try? await Task.sleep(for: .milliseconds(100)) }
            var imported = 0
            var duplicates = 0
            var failures: [String] = []
            var index = 0
            while index < queue.count {
                let item = queue[index]
                progress = ImportProgress(completed: index, total: queue.count,
                                          filename: item.url.lastPathComponent, stage: "读取文件")
                do {
                    let local = try await BookStorage.stageImport(item.url)
                    defer { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) }
                    progress?.stage = "解析并入库"
                    let outcome: BookImportOutcome
                    switch item.section {
                    case .books:
                        outcome = try await BookImporter(context: context).importBook(from: local)
                    case .comics:
                        outcome = try await ComicImporter(context: context).importComic(from: local)
                    }
                    switch outcome {
                    case .imported: imported += 1
                    case .alreadyInLibrary: duplicates += 1
                    }
                } catch {
                    failures.append("\(item.url.lastPathComponent)\n\(error.localizedDescription)")
                }
                index += 1
            }
            queue.removeAll()
            progress = nil

            var summary = "已导入 \(imported) 本"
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
}

struct ShelfView: View {
    @EnvironmentObject private var shelf: ShelfModel
    @Environment(\.modelContext) private var context
    @State private var picked: (urls: [URL], section: ShelfSection)?

    var body: some View {
        ZStack {
            switch shelf.section {
            case .books: LibraryView()
            case .comics: ComicLibraryView()
            }
        }
        .sheet(item: $shelf.picker, onDismiss: importSelection) { section in
            EpubDocumentPicker(
                contentTypes: section.contentTypes,
                onPick: { urls in
                    picked = (urls, section)
                    shelf.picker = nil
                },
                onCancel: { shelf.picker = nil }
            )
            .ignoresSafeArea()
        }
        .overlay(alignment: .bottom) {
            if let toast = shelf.toast {
                Text(toast)
                    .font(.subheadline)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .adaptiveGlass(in: Capsule())
                    .padding(.bottom, 32)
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

    private func importSelection() {
        guard let picked else { return }
        self.picked = nil
        shelf.enqueue(picked.urls, in: picked.section, context: context)
    }
}

struct ShelfSwitchButton: View {
    @EnvironmentObject private var shelf: ShelfModel

    var body: some View {
        let target = shelf.section.other
        Button {
            shelf.section = target
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.left.arrow.right")
                Text(target.rawValue)
            }
            .font(.subheadline.weight(.medium))
        }
        .accessibilityLabel("切换到\(target.rawValue)")
    }
}

struct ShelfImportButton: View {
    @EnvironmentObject private var shelf: ShelfModel

    var body: some View {
        Button {
            shelf.picker = shelf.section
        } label: {
            Image(systemName: "plus")
        }
        .disabled(shelf.progress != nil || shelf.maintenance)
        .accessibilityLabel("导入到\(shelf.section.rawValue)")
    }
}
