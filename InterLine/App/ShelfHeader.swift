import SwiftUI
import InterLineCore

/// 系列详情页的排序菜单。
struct ShelfSortMenu: View {
    @Environment(AppConfigStore.self) private var config
    private var sort: ShelfSort {
        get { MainActor.assumeIsolated { config[AppConfigKeys.shelfSort] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.shelfSort] = newValue } }
    }

    var body: some View {
        Menu {
            Picker("排序方式", selection: config.binding(AppConfigKeys.shelfSort)) {
                ForEach(ShelfSort.allCases) { item in Text(item.rawValue).tag(item) }
            }
        } label: {
            Label("排序方式", systemImage: "line.3.horizontal.decrease")
        }
        .accessibilityLabel("排序方式")
        .accessibilityValue(sort.rawValue)
        .appSensoryFeedback(.selection, trigger: sort)
    }
}

/// 书架导航栏「更多」菜单：收纳排序、阅读状态筛选与布局。
struct ShelfMoreMenu: View {
    @Environment(AppConfigStore.self) private var config
    private var sort: ShelfSort {
        get { MainActor.assumeIsolated { config[AppConfigKeys.shelfSort] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.shelfSort] = newValue } }
    }
    private var filter: ShelfReadingFilter {
        get { MainActor.assumeIsolated { config[AppConfigKeys.shelfFilter] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.shelfFilter] = newValue } }
    }
    private var style: String {
        get { MainActor.assumeIsolated { config[AppConfigKeys.shelfStyle] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.shelfStyle] = newValue } }
    }

    var body: some View {
        Menu {
            Picker("排序方式", selection: config.binding(AppConfigKeys.shelfSort)) {
                ForEach(ShelfSort.allCases) { item in Text(item.rawValue).tag(item) }
            }
            Picker("阅读状态", selection: config.binding(AppConfigKeys.shelfFilter)) {
                ForEach(ShelfReadingFilter.allCases) { item in Text(item.rawValue).tag(item) }
            }
            Picker("布局", selection: config.binding(AppConfigKeys.shelfStyle)) {
                ForEach(["紧凑", "标准", "大图", "列表"], id: \.self) { Text($0) }
            }
        } label: {
            Label("更多", systemImage: "ellipsis")
        }
        .accessibilityLabel("更多")
        .accessibilityValue("\(sort.rawValue)，\(filter.rawValue)")
        .appSensoryFeedback(.selection, trigger: sort)
        .appSensoryFeedback(.selection, trigger: filter)
        .appSensoryFeedback(.selection, trigger: style)
    }
}

/// 书架顶部状态行：在菜单关闭后保留当前排序、结果数量与可一键清除的筛选标签。
struct ShelfStatusBar: View {
    let resultCount: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(AppConfigStore.self) private var config
    private var sort: ShelfSort {
        get { MainActor.assumeIsolated { config[AppConfigKeys.shelfSort] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.shelfSort] = newValue } }
    }
    private var filter: ShelfReadingFilter {
        get { MainActor.assumeIsolated { config[AppConfigKeys.shelfFilter] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.shelfFilter] = newValue } }
    }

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
