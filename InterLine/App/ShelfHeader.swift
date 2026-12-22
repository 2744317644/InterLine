import SwiftUI

enum ShelfSort: String, CaseIterable, Identifiable {
    case title = "书名"
    case author = "作者"
    case added = "导入时间"
    case recent = "最近阅读"

    var id: Self { self }

    func ordered(_ books: [Book]) -> [Book] {
        books.sorted { lhs, rhs in
            switch self {
            case .author:
                let a = lhs.author.trimmingCharacters(in: .whitespacesAndNewlines)
                let b = rhs.author.trimmingCharacters(in: .whitespacesAndNewlines)
                if a.isEmpty != b.isEmpty { return !a.isEmpty }
                let result = a.localizedStandardCompare(b)
                if result != .orderedSame { return result == .orderedAscending }
            case .added:
                if lhs.addedAt != rhs.addedAt { return lhs.addedAt > rhs.addedAt }
            case .recent:
                let a = lhs.lastOpenedAt ?? .distantPast
                let b = rhs.lastOpenedAt ?? .distantPast
                if a != b { return a > b }
            case .title:
                break
            }
            let titleOrder = lhs.title.localizedStandardCompare(rhs.title)
            if titleOrder != .orderedSame { return titleOrder == .orderedAscending }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}

/// 书架的阅读状态筛选，口径与角标、继续阅读卡片和统计一致。
enum ShelfReadingFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case reading = "在读"
    case unread = "未读"
    case finished = "已读"

    var id: Self { self }

    func matches(_ book: Book) -> Bool {
        switch self {
        case .all: return true
        case .unread: return book.readingStatus == .unread
        case .reading: return book.readingStatus == .reading
        case .finished: return book.readingStatus == .finished
        }
    }
}

struct ShelfSortMenu: View {
    /// 系列详情页只有排序，没有状态筛选（筛选只作用于书架根目录）。
    var showsFilter = true
    @AppStorage("shelf.sort") private var sort: ShelfSort = .title
    @AppStorage("shelf.filter") private var filter: ShelfReadingFilter = .all

    private var filtering: Bool { showsFilter && filter != .all }

    var body: some View {
        Menu {
            Picker("排序方式", selection: $sort) {
                ForEach(ShelfSort.allCases) { item in Text(item.rawValue).tag(item) }
            }
            if showsFilter {
                Picker("阅读状态", selection: $filter) {
                    ForEach(ShelfReadingFilter.allCases) { item in Text(item.rawValue).tag(item) }
                }
            }
        } label: {
            Label(
                showsFilter ? "排序与筛选" : "排序方式",
                systemImage: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease"
            )
        }
        .accessibilityLabel(showsFilter ? "排序与筛选" : "排序方式")
        .accessibilityValue(filtering ? "\(sort.rawValue)，\(filter.rawValue)" : sort.rawValue)
    }
}

/// 书架导航栏「更多」菜单：收纳排序、阅读状态筛选、布局与多选入口。
struct ShelfMoreMenu: View {
    var onSelect: (() -> Void)? = nil
    @AppStorage("shelf.sort") private var sort: ShelfSort = .title
    @AppStorage("shelf.filter") private var filter: ShelfReadingFilter = .all
    @AppStorage("shelf.style") private var style = "标准"

    var body: some View {
        Menu {
            Picker("排序方式", selection: $sort) {
                ForEach(ShelfSort.allCases) { item in Text(item.rawValue).tag(item) }
            }
            Picker("阅读状态", selection: $filter) {
                ForEach(ShelfReadingFilter.allCases) { item in Text(item.rawValue).tag(item) }
            }
            Picker("布局", selection: $style) {
                ForEach(["紧凑", "标准", "大图", "列表"], id: \.self) { Text($0) }
            }
            if let onSelect {
                Divider()
                Button(action: onSelect) {
                    Label("多选", systemImage: "checkmark.circle")
                }
            }
        } label: {
            Label("更多", systemImage: "ellipsis")
        }
        .accessibilityLabel("更多")
        .accessibilityValue("\(sort.rawValue)，\(filter.rawValue)")
    }
}

/// 书架顶部状态行：在菜单关闭后保留当前排序、结果数量与可一键清除的筛选标签。
struct ShelfStatusBar: View {
    let resultCount: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("shelf.sort") private var sort: ShelfSort = .title
    @AppStorage("shelf.filter") private var filter: ShelfReadingFilter = .all

    var body: some View {
        HStack(spacing: 8) {
            if filter != .all {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        filter = .all
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(filter.rawValue)
                        Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 10)
                    .frame(minHeight: 28)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("清除筛选：\(filter.rawValue)")
            }
            Text("按\(sort.rawValue)排序")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 0)
            Text("共 \(resultCount) 本")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, filter == .all ? 6 : 0)
    }
}

extension Book {
    func matchesShelfSearch(_ query: String) -> Bool {
        query.isEmpty || title.localizedStandardContains(query) || author.localizedStandardContains(query)
    }
}

extension BookFolder {
    func matchesShelfSearch(_ query: String) -> Bool {
        query.isEmpty || name.localizedStandardContains(query)
    }
}
