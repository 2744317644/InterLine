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

struct ShelfSortMenu: View {
    @AppStorage("shelf.sort") private var sort: ShelfSort = .title

    var body: some View {
        Menu {
            Picker("排序方式", selection: $sort) {
                ForEach(ShelfSort.allCases) { item in Text(item.rawValue).tag(item) }
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("排序方式")
        .accessibilityValue(sort.rawValue)
    }
}

struct ShelfHeader: View {
    @EnvironmentObject private var shelf: ShelfModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var query: String
    var onSelect: (() -> Void)? = nil
    @State private var searching = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 10) {
            GlassToolbar {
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
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onAppear { if !query.isEmpty { searching = true } }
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
                searching.toggle()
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
