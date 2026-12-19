import Foundation
import SwiftData
import SwiftUI

@MainActor
final class ComicReaderViewModel: ObservableObject {
    let book: Book
    let source: ComicPageSource
    @Published var currentPageIndex: Int

    private let context: ModelContext
    private var saveTask: Task<Void, Never>?
    private let saveDebounce: Duration = .milliseconds(800)

    var pageCount: Int { source.pageCount }

    init(book: Book, source: ComicPageSource, context: ModelContext) {
        self.book = book
        self.source = source
        self.context = context
        let count = source.pageCount
        if count > 0 {
            currentPageIndex = min(max(book.currentPageIndex, 0), count - 1)
        } else {
            currentPageIndex = 0
        }
        book.pageCount = count
        book.lastOpenedAt = .now
        try? context.save()
    }

    func setPage(_ index: Int, animated: Bool = false) {
        guard pageCount > 0 else { return }
        let clamped = min(max(index, 0), pageCount - 1)
        guard clamped != currentPageIndex else { return }
        if animated {
            withAnimation(.easeInOut(duration: 0.22)) {
                currentPageIndex = clamped
            }
        } else {
            currentPageIndex = clamped
        }
        scheduleSave(clamped)
    }

    /// 退出阅读页 / 进后台时立即落盘。
    func flush() {
        saveTask?.cancel()
        saveTask = nil
        persist(currentPageIndex)
    }

    private func scheduleSave(_ index: Int) {
        saveTask?.cancel()
        let delay = saveDebounce
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.persist(index)
        }
    }

    private func persist(_ index: Int) {
        book.currentPageIndex = index
        book.pageCount = pageCount
        let progression: Double
        if pageCount > 1 {
            progression = Double(index) / Double(pageCount - 1)
        } else {
            progression = pageCount > 0 ? 1 : 0
        }
        book.totalProgression = min(max(progression, 0), 1)
        if book.totalProgression >= 0.99 {
            if book.finishedAt == nil { book.finishedAt = .now }
        } else if book.totalProgression < 0.95 {
            book.finishedAt = nil
        }
        book.lastOpenedAt = .now
        try? context.save()
    }
}
