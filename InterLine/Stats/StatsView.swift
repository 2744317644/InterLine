import SwiftData
import SwiftUI

/// 统计页：6 张统计卡片 + 按天记录阅读书籍的月历。
struct StatsView: View {
    @Query(sort: \Book.addedAt, order: .reverse) private var books: [Book]
    @Query(sort: \ReadingRecord.day, order: .reverse) private var records: [ReadingRecord]

    @State private var displayedMonth: Date = StatsView.monthStart(for: .now)

    private var calendar: Calendar {
        var c = Calendar.current
        c.firstWeekday = 2
        return c
    }

    private let statColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]
    private let weekdaySymbols = ["一", "二", "三", "四", "五", "六", "日"]
    private let dayColumns = Array(
        repeating: GridItem(.flexible(), spacing: 4),
        count: 7
    )

    private var readingBookCount: Int {
        books.filter { $0.finishedAt == nil && $0.totalProgression > 0.005 }.count
    }

    private var finishedBookCount: Int {
        books.filter { $0.finishedAt != nil }.count
    }

    var body: some View {
        let summary = ReadingSummary(records: records, month: displayedMonth, calendar: calendar)
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    statGrid(summary)
                    if summary.activeDayCount == 0 {
                        ContentUnavailableView("还没有阅读记录", systemImage: "book.closed",
                                               description: Text("开始阅读后，这里会记录每天读过的书籍与时长。"))
                            .padding(.top, 24)
                    } else {
                        calendarCard(summary)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 96)
            }
            .background(statsBackground.ignoresSafeArea())
            .navigationTitle("统计")
        }
    }

    // MARK: - 统计卡片

    private func statGrid(_ summary: ReadingSummary) -> some View {
        LazyVGrid(columns: statColumns, spacing: 12) {
            StatCard(icon: "books.vertical.fill", title: "书籍数量", value: "\(books.count)", tint: .blue)
            StatCard(icon: "book.fill", title: "在读书籍", value: "\(readingBookCount)", tint: .orange)
            StatCard(icon: "checkmark.seal.fill", title: "已读书籍", value: "\(finishedBookCount)", tint: .green)
            StatCard(icon: "calendar", title: "阅读天数", value: "\(summary.activeDayCount)", tint: .purple)
            StatCard(icon: "clock.fill", title: "累计时间", value: ReadingTimeFormat.string(from: summary.total), tint: .pink)
            StatCard(icon: "chart.line.uptrend.xyaxis", title: "日均时间", value: ReadingTimeFormat.string(from: summary.average), tint: .teal)
        }
    }

    // MARK: - 月历

    private func calendarCard(_ summary: ReadingSummary) -> some View {
        VStack(spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(monthTitle)
                        .font(.headline)
                    Text("本月阅读 \(ReadingTimeFormat.string(from: summary.monthTotal)) · \(summary.days.count) 天")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 8) {
                    monthButton(systemName: "chevron.left", delta: -1, disabled: false)
                    monthButton(systemName: "chevron.right", delta: 1, disabled: isDisplayingCurrentMonth)
                }
            }

            HStack(spacing: 0) {
                ForEach(weekdaySymbols, id: \.self) { symbol in
                    Text(symbol)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
            }

            LazyVGrid(columns: dayColumns, spacing: 6) {
                ForEach(cells) { cell in
                    if let date = cell.date {
                        dayCell(date, entries: summary.days[date] ?? [])
                    } else {
                        Color.clear.frame(height: 66)
                    }
                }
            }
        }
        .padding(16)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private func monthButton(systemName: String, delta: Int, disabled: Bool) -> some View {
        Button {
            shiftMonth(delta)
        } label: {
            Image(systemName: systemName)
                .font(.subheadline.weight(.semibold))
                .frame(width: 44, height: 44)
                .adaptiveGlass(in: Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
    }

    private func dayCell(_ date: Date, entries: [ReadingRecord]) -> some View {
        let isToday = calendar.isDateInToday(date)
        let isFuture = date > calendar.startOfDay(for: .now)
        return VStack(alignment: .leading, spacing: 3) {
            Text("\(calendar.component(.day, from: date))")
                .font(.caption.weight(isToday ? .bold : .regular))
                .foregroundStyle(dayNumberColor(isToday: isToday, isFuture: isFuture))
                .frame(width: 22, height: 22)
                .background {
                    if isToday {
                        Circle()
                            .fill(Color.accentColor)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
                    }
                }
                .frame(maxWidth: .infinity, alignment: .center)

            ForEach(Array(entries.prefix(2))) { record in
                bookChip(record)
            }
            if entries.count > 2 {
                Text("+\(entries.count - 2)")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.leading, 2)
            }
        }
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 66, alignment: .top)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isToday ? Color.accentColor.opacity(0.08) : Color.clear)
        )
    }

    private func bookChip(_ record: ReadingRecord) -> some View {
        Text(record.bookTitle)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 3)
            .padding(.vertical, 1.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(bookColor(for: record.bookID).opacity(0.9))
            )
    }

    private func bookColor(for id: UUID) -> Color {
        let palette: [Color] = [.blue, .orange, .purple, .pink, .teal, .indigo, .red, .green]
        let hash = id.uuidString.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        return palette[hash % palette.count]
    }

    private func dayNumberColor(isToday: Bool, isFuture: Bool) -> Color {
        if isToday { return .white }
        if isFuture { return Color.secondary.opacity(0.5) }
        return .primary
    }

    private var statsBackground: some View {
        ZStack {
            Color(.systemGroupedBackground)
            LinearGradient(
                colors: [Color.accentColor.opacity(0.14), .clear],
                startPoint: .topLeading,
                endPoint: .center
            )
        }
    }

    // MARK: - 日历计算

    private var monthTitle: String {
        let comps = calendar.dateComponents([.year, .month], from: displayedMonth)
        return "\(comps.year ?? 0)年\(comps.month ?? 0)月"
    }

    private var isDisplayingCurrentMonth: Bool {
        calendar.isDate(displayedMonth, equalTo: .now, toGranularity: .month)
    }

    private var cells: [CalendarCell] {
        guard let range = calendar.range(of: .day, in: .month, for: displayedMonth) else {
            return []
        }
        let firstWeekday = calendar.component(.weekday, from: displayedMonth)
        let leading = (firstWeekday - calendar.firstWeekday + 7) % 7
        var result: [CalendarCell] = (0 ..< leading).map {
            CalendarCell(id: "lead-\($0)", date: nil)
        }
        for day in range {
            let date = calendar.date(byAdding: .day, value: day - 1, to: displayedMonth) ?? displayedMonth
            result.append(CalendarCell(id: "day-\(day)", date: date))
        }
        return result
    }

    private func shiftMonth(_ delta: Int) {
        guard let next = calendar.date(byAdding: .month, value: delta, to: displayedMonth) else { return }
        withAnimation(.snappy) {
            displayedMonth = next
        }
    }

    private static func monthStart(for date: Date) -> Date {
        let cal = Calendar.current
        return cal.date(from: cal.dateComponents([.year, .month], from: date)) ?? date
    }
}

struct ReadingSummary {
    private(set) var total = 0.0
    private(set) var average = 0.0
    private(set) var monthTotal = 0.0
    private(set) var activeDayCount = 0
    private(set) var days: [Date: [ReadingRecord]] = [:]

    init(records: [ReadingRecord], month: Date, calendar: Calendar) {
        let interval = calendar.dateInterval(of: .month, for: month)
        var active = Set<Date>()
        for record in records where record.duration > 0 {
            let day = calendar.startOfDay(for: record.day)
            active.insert(day)
            total += record.duration
            if let interval, day >= interval.start && day < interval.end {
                monthTotal += record.duration
                days[day, default: []].append(record)
            }
        }
        activeDayCount = active.count
        average = active.isEmpty ? 0 : total / Double(active.count)
        for day in days.keys { days[day]?.sort { $0.duration > $1.duration } }
    }
}

private struct CalendarCell: Identifiable {
    let id: String
    let date: Date?
}

private struct StatCard: View {
    let icon: String
    let title: String
    let value: String
    var tint: Color = .accentColor

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            Text(value)
                .font(.system(size: 26, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}
