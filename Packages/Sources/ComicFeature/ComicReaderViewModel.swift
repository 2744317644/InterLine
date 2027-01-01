import Foundation
import Observation
import SwiftData
import SwiftUI
import InterLineCore

public struct ComicSpread: Equatable {
    public let count: Int
    public let double: Bool
    public let coverAlone: Bool

    public func pages(at index: Int) -> [Int] {
        guard count > 0 else { return [] }
        let page = min(max(index, 0), count - 1)
        guard double, !(coverAlone && page == 0) else { return [page] }
        let start = coverAlone ? 1 : 0
        let first = start + (page - start) / 2 * 2
        return first + 1 < count ? [first, first + 1] : [first]
    }

    public func progress(at index: Int) -> Double {
        guard let last = pages(at: index).last else { return 0 }
        return count > 1 ? Double(last) / Double(count - 1) : 1
    }

    public func target(from index: Int, forward: Bool) -> Int {
        let current = pages(at: index)
        guard let first = current.first, let last = current.last else { return index }
        if forward { return last + 1 < count ? last + 1 : first }
        return pages(at: max(0, first - 1)).first ?? first
    }

    public init(
        count: Int,
        double: Bool,
        coverAlone: Bool
    ) {
        self.count = count
        self.double = double
        self.coverAlone = coverAlone
    }
}

@MainActor
@Observable
public final class ComicReaderViewModel {
    public let book: Book
    public let source: ComicPageSource
    public private(set) var currentPageIndex: Int
    /// 条漫当前页内的偏移比例（0…1），由纵向宿主控制器上报；分页模式归零（CR-338）。
    public private(set) var currentPageOffsetFraction: Double
    public private(set) var spread: ComicSpread
    public private(set) var atBottom = false
    /// 记录最近一次切页是否要求翻页动画（点击翻页、音量键、自动翻页为 true；缩略图/书签跳转为 false）。
    @ObservationIgnored public private(set) var lastChangeAnimated = false
    public var saveFailed = false
    /// 已收藏的页码（升序），与电子书的 Locator 书签分开编码。
    public private(set) var bookmarks: [Int] = []
    public var bookmarkError: String?
    @ObservationIgnored private var canSaveBookmarks = true
    @ObservationIgnored private let session = ReadingSession()
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var active = false
    @ObservationIgnored private var focusedPage: Int?
    public var pageCount: Int { source.pageCount }
    public var lastVisible: Int { atBottom ? pageCount - 1 : spread.pages(at: currentPageIndex).last ?? currentPageIndex }
    public var visibleProgress: Double { spread.progress(at: lastVisible) }
    public var rangeLabel: String {
        let start = currentPageIndex + 1
        return lastVisible == currentPageIndex ? "\(start)" : "\(start)–\(lastVisible + 1)"
    }
    /// 剩余页数不含当前已显示的末页；末页为「已读完」。
    public var remainingPages: Int { max(pageCount - lastVisible - 1, 0) }
    public var remainingLabel: String {
        if pageCount == 0 { return "加载中…" }
        return remainingPages == 0 ? "已读完" : "还剩 \(remainingPages) 页"
    }

    public init(book: Book, source: ComicPageSource, context: ModelContext) {
        self.book = book
        self.source = source
        self.context = context
        spread = ComicSpread(count: source.pageCount, double: false, coverAlone: false)
        currentPageIndex = max(0, min(book.currentPageIndex, source.pageCount - 1))
        currentPageOffsetFraction = max(0, min(book.currentPageOffsetFraction ?? 0, 1))
        if let data = book.bookmarkData {
            do {
                bookmarks = try JSONDecoder().decode([Int].self, from: data)
                    .filter { $0 >= 0 && $0 < source.pageCount }
                    .sorted()
            } catch {
                // 原有数据无法解码时暂停写入，避免覆盖掉还能恢复的书签。
                canSaveBookmarks = false
                bookmarkError = "无法读取这本书的书签。"
            }
        }
    }

    deinit {
        saveTask?.cancel()
    }

    public func configure(_ layout: ComicSpread) {
        guard layout != spread || atBottom else { return }
        let target = atBottom ? lastVisible : (focusedPage ?? currentPageIndex)
        focusedPage = target
        spread = layout
        atBottom = false
        lastChangeAnimated = false
        currentPageIndex = layout.pages(at: target).first ?? 0
        currentPageOffsetFraction = 0
        scheduleSave()
    }

    /// 条漫滚动时记录页内偏移比例（用于长图重进后还原位置，CR-338）。
    public func setOffsetFraction(_ fraction: Double) {
        let clamped = max(0, min(fraction, 1))
        guard abs(clamped - currentPageOffsetFraction) > 0.0005 else { return }
        currentPageOffsetFraction = clamped
        scheduleSave()
    }

    public func setBottom(_ reached: Bool) {
        guard reached != atBottom else { return }
        atBottom = reached
        scheduleSave()
    }

    public func setPage(_ index: Int, animated: Bool = false) {
        guard let page = spread.pages(at: index).first else { return }
        focusedPage = min(pageCount - 1, max(0, index))
        if atBottom, (spread.pages(at: page).last ?? page) < pageCount - 1 {
            atBottom = false
        }
        guard page != currentPageIndex else { return }
        lastChangeAnimated = animated
        currentPageIndex = page
        scheduleSave()
    }

    /// 音量键与自动翻页共用：按当前对开布局前进/后退一屏，到末尾或开头返回 false。
    @discardableResult
    public func turnPage(forward: Bool, animated: Bool = true) -> Bool {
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

    // MARK: - 书签

    /// 当前屏（单页或对开）内已有的书签。
    public var visibleBookmark: Int? {
        let pages = spread.pages(at: currentPageIndex)
        return bookmarks.first { pages.contains($0) }
    }

    public func toggleBookmark() {
        var updated = bookmarks
        if let mark = visibleBookmark {
            updated.removeAll { $0 == mark }
        } else {
            updated.append(currentPageIndex)
            updated.sort()
        }
        saveBookmarks(updated)
    }

    public func toggleBookmark(at page: Int) {
        guard page >= 0, page < pageCount else { return }
        var updated = bookmarks
        if updated.contains(page) {
            updated.removeAll { $0 == page }
        } else {
            updated.append(page)
            updated.sort()
        }
        saveBookmarks(updated)
    }

    public func deleteBookmark(_ page: Int) {
        saveBookmarks(bookmarks.filter { $0 != page })
    }

    private func saveBookmarks(_ updated: [Int]) {
        guard canSaveBookmarks else {
            bookmarkError = "原有书签无法完整读取，暂时无法修改。"
            return
        }
        let previous = book.bookmarkData
        let previousTombstones = book.bookmarkTombstones
        do {
            let encoded = try JSONEncoder().encode(updated)
            book.bookmarkData = encoded
            book.bookmarkTombstones = BookmarkSync.recordEdits(
                kind: "comic",
                previous: previous,
                updated: encoded,
                existingTombstones: previousTombstones
            )
            try context.save()
            bookmarks = updated
        } catch {
            book.bookmarkData = previous
            book.bookmarkTombstones = previousTombstones
            bookmarkError = "无法保存书签，请稍后重试。"
        }
    }

    public func sceneChanged(active: Bool) {
        self.active = active
        if active {
            session.resume()
            if saveFailed { persist() }
        } else { flush() }
    }

    @discardableResult
    public func flush() -> Bool {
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

    public func persist() {
        let progress = visibleProgress
        let effectivePage = atBottom ? max(pageCount - 1, 0) : currentPageIndex
        let effectiveFraction: Double? = atBottom ? 1.0 : (spread.double ? nil : currentPageOffsetFraction)
        do {
            if active { session.checkpoint() }
            try session.save(
                book: book, context: context, progress: progress,
                page: effectivePage, count: pageCount,
                pageOffsetFraction: effectiveFraction
            )
            saveFailed = false
        } catch { saveFailed = true }
    }
}
