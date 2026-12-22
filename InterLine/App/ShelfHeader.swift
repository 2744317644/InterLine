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
            Image(systemName: filtering ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(showsFilter ? "排序与筛选" : "排序方式")
        .accessibilityValue(filtering ? "\(sort.rawValue)，\(filter.rawValue)" : sort.rawValue)
    }
}

struct ShelfHeader: View {
    @EnvironmentObject private var shelf: ShelfModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var query: String
    var onSelect: (() -> Void)? = nil
    var isSelecting: Bool = false
    var selectionCount: Int = 0
    var allSelected: Bool = false
    var onToggleSelectAll: (() -> Void)? = nil
    var onDoneSelecting: (() -> Void)? = nil
    var resultCount: Int = 0
    @AppStorage("shelf.sort") private var sort: ShelfSort = .title
    @AppStorage("shelf.filter") private var filter: ShelfReadingFilter = .all
    @AppStorage("shelf.style") private var style = "标准"
    @State private var searching = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            GlassToolbar {
                if isSelecting {
                    selectionActions
                } else {
                    toolbarActions
                }
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .font(.title3.weight(.medium))
            if searching && !isSelecting {
                searchField
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if !isSelecting {
                statusRow
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .shelfDynamicType()
        .onAppear { if !query.isEmpty { searching = true } }
    }

    private var toolbarActions: some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                tab(.books)
                tab(.comics)
            }
            .padding(.horizontal, 4)
            .toolbarGlass(in: Capsule())
            Spacer(minLength: 0)
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    searching = true
                }
                focused = true
            } label: {
                Image(systemName: "magnifyingglass")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("搜索")
            .toolbarGlass(in: Circle(), interactive: true)
            HStack(spacing: 0) {
                ShelfImportButton()
                moreMenu
            }
            .toolbarGlass(in: Capsule(), interactive: true)
        }
    }

    private var moreMenu: some View {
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
            Image(systemName: "ellipsis")
                .frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .accessibilityLabel("更多")
        .accessibilityValue("\(sort.rawValue)，\(filter.rawValue)")
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("搜索书名、作者或系列", text: $query)
                .textFieldStyle(.plain)
                .focused($focused)
                .submitLabel(.search)
                .onAppear { focused = true }
            if !query.isEmpty {
                Button {
                    query = ""
                    focused = true
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("清空搜索")
            }
            Button("取消") {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    searching = false
                }
                query = ""
                focused = false
            }
            .font(.subheadline.weight(.medium))
            .frame(minHeight: 44)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .frame(minHeight: 44)
        .toolbarGlass(in: Capsule())
    }

    /// 筛选与排序状态在菜单关闭后仍可见；点状态标签可移除筛选。
    private var statusRow: some View {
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
    }

    private var selectionActions: some View {
        HStack(spacing: 8) {
            if let onToggleSelectAll {
                Button(allSelected ? "取消全选" : "全选", action: onToggleSelectAll)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .toolbarGlass(in: Capsule(), interactive: true)
            }
            Spacer(minLength: 0)
            Text("已选择 \(selectionCount) 项")
                .font(.headline)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(minHeight: 44)
                .accessibilityLabel("已选择 \(selectionCount) 项")
            Spacer(minLength: 0)
            if let onDoneSelecting {
                Button("完成", action: onDoneSelecting)
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                    .toolbarGlass(in: Capsule(), interactive: true)
            }
        }
    }

    private func tab(_ section: ShelfSection) -> some View {
        let active = section == shelf.section
        return Button {
            guard !active else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.28)) {
                shelf.section = section
            }
        } label: {
            Text(section.rawValue)
                .font(.headline.weight(active ? .semibold : .regular))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(minWidth: 44, idealWidth: 56, maxWidth: 56, minHeight: 44)
                .background {
                    if active {
                        Capsule().fill(.primary.opacity(0.09)).padding(.vertical, 4)
                    }
                }
                .contentShape(Rectangle())
        }
        .accessibilityAddTraits(active ? .isSelected : [])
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
