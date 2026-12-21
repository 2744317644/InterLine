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

/// 书架的阅读状态筛选：按是否打开过、是否读完划分。
enum ShelfReadingFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case reading = "在读"
    case unread = "未读"
    case finished = "已读"

    var id: Self { self }

    func matches(_ book: Book) -> Bool {
        switch self {
        case .all: return true
        case .unread: return book.lastOpenedAt == nil
        case .reading: return book.lastOpenedAt != nil && book.finishedAt == nil
        case .finished: return book.finishedAt != nil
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
            if searching {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("搜索书名或作者", text: $query)
                        .textFieldStyle(.plain)
                        .focused($focused)
                        .submitLabel(.search)
                        .onAppear { focused = true }
                }
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .toolbarGlass(in: Capsule())
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .shelfDynamicType()
        .onAppear { if !query.isEmpty { searching = true } }
    }

    private var toolbarActions: some View {
        HStack(spacing: 8) {
            ShelfSortMenu()
                .toolbarGlass(in: Circle(), interactive: true)
            HStack(spacing: 0) {
                tab(.books)
                tab(.comics)
            }
            .padding(.horizontal, 4)
            .toolbarGlass(in: Capsule())
            Spacer(minLength: 0)
            actions.toolbarGlass(in: Capsule())
        }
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

    private var actions: some View {
        HStack(spacing: 0) {
            if let onSelect {
                Button(action: onSelect) {
                    Image(systemName: "checkmark.circle")
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("选择")
            }
            Button {
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                    searching.toggle()
                }
                if !searching { query = "" }
            } label: {
                Image(systemName: searching ? "xmark" : "magnifyingglass")
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel(searching ? "关闭搜索" : "搜索")
            ShelfImportButton()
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
