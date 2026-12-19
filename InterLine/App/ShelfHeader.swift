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
        VStack(spacing: 6) {
            HStack(spacing: 0) {
                ShelfSortMenu()
                tab(.books)
                tab(.comics)
                Spacer(minLength: 0)
                if let onSelect {
                    Button(action: onSelect) {
                        Image(systemName: "checkmark.circle").frame(width: 44, height: 44)
                    }.accessibilityLabel("选择")
                }
                Button {
                    searching.toggle()
                    if !searching { query = "" }
                } label: {
                    Image(systemName: searching ? "xmark" : "magnifyingglass")
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(searching ? "关闭搜索" : "搜索")
                ShelfImportButton().frame(width: 44, height: 44)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .font(.title3)
            .padding(.horizontal, 12)
            if searching {
                TextField("搜索书名或作者", text: $query)
                    .textFieldStyle(.roundedBorder)
                    .focused($focused)
                    .submitLabel(.search)
                    .padding(.horizontal, 20)
                    .onAppear { focused = true }
            }
        }
        .padding(.vertical, 6)
        .background(.background)
        .onAppear { if !query.isEmpty { searching = true } }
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
                .font(active ? .title3.weight(.semibold) : .headline.weight(.regular))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(minWidth: 56, minHeight: 44)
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
