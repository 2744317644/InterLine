import Foundation
import SwiftData
import SwiftUI

struct ComicSpread: Equatable {
    let count: Int
    let double: Bool
    let coverAlone: Bool

    func pages(at index: Int) -> [Int] {
        guard count > 0 else { return [] }
        let page = min(max(index, 0), count - 1)
        guard double, !(coverAlone && page == 0) else { return [page] }
        let start = coverAlone ? 1 : 0
        let first = start + (page - start) / 2 * 2
        return first + 1 < count ? [first, first + 1] : [first]
    }

    func target(from index: Int, forward: Bool) -> Int {
        let current = pages(at: index)
        guard let first = current.first, let last = current.last else { return index }
        if forward { return last + 1 < count ? last + 1 : first }
        return pages(at: max(0, first - 1)).first ?? first
    }
}

@MainActor
final class ComicReaderViewModel: ObservableObject {
    let book: Book
    let source: ComicPageSource
    @Published private(set) var currentPageIndex: Int
    @Published private(set) var spread: ComicSpread
    @Published private(set) var atBottom = false
    @Published var saveFailed = false
    private let session = ReadingSession()
    private let context: ModelContext
    private var saveTask: Task<Void, Never>?
    private var active = false
    var pageCount: Int { source.pageCount }
    var lastVisible: Int { atBottom ? pageCount - 1 : spread.pages(at: currentPageIndex).last ?? currentPageIndex }
    var rangeLabel: String {
        let start = currentPageIndex + 1
        return lastVisible == currentPageIndex ? "\(start)" : "\(start)–\(lastVisible + 1)"
    }

    init(book: Book, source: ComicPageSource, context: ModelContext) {
        self.book = book
        self.source = source
        self.context = context
        spread = ComicSpread(count: source.pageCount, double: false, coverAlone: false)
        currentPageIndex = max(0, min(book.currentPageIndex, source.pageCount - 1))
    }

    func configure(_ layout: ComicSpread) {
        guard layout != spread || atBottom else { return }
        spread = layout
        atBottom = false
        currentPageIndex = layout.pages(at: currentPageIndex).first ?? 0
        scheduleSave()
    }

    func setBottom(_ reached: Bool) {
        guard reached != atBottom else { return }
        atBottom = reached
        scheduleSave()
    }

    func setPage(_ index: Int, animated: Bool = false) {
        guard let page = spread.pages(at: index).first, page != currentPageIndex else { return }
        withAnimation(animated ? .easeInOut(duration: 0.22) : nil) { currentPageIndex = page }
        scheduleSave()
    }

    /// 音量键与自动翻页共用：按当前对开布局前进/后退一屏，到末尾或开头返回 false。
    @discardableResult
    func turnPage(forward: Bool, animated: Bool = true) -> Bool {
        let pages = spread.pages(at: currentPageIndex)
        guard !pages.isEmpty else { return false }
        if forward {
            guard let last = pages.last, last + 1 < pageCount else { return false }
            setPage(last + 1, animated: animated)
            return true
        } else {
            guard let first = pages.first, first > 0 else { return false }
            let target = spread.pages(at: first - 1).first ?? first - 1
            setPage(target, animated: animated)
            return true
        }
    }

    func sceneChanged(active: Bool) {
        self.active = active
        if active {
            session.resume()
            if saveFailed { persist() }
        } else { flush() }
    }

    @discardableResult
    func flush() -> Bool {
        saveTask?.cancel()
        session.pause()
        persist()
        if saveFailed && active { session.resume() }
        return !saveFailed
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(800)) } catch { return }
            self?.persist()
        }
    }

    func persist() {
        let progress = pageCount > 1 ? Double(lastVisible) / Double(pageCount - 1) : 1
        do {
            try session.save(book: book, context: context, progress: progress, page: currentPageIndex, count: pageCount)
            saveFailed = false
        } catch { saveFailed = true }
    }
}
