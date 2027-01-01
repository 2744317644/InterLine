import SwiftData
import SwiftUI
import InterLineCore

/// 统计页：6 张统计卡片 + 按天记录阅读书籍的月历。
struct StatsView: View {
    @Query(sort: \Book.addedAt, order: .reverse) private var books: [Book]
    @Environment(\.modelContext) private var modelContext

    @State private var displayedMonth: Date = StatsView.monthStart(for: .now)
    @State private var selectedDay: ReadingDay?
    @State private var chartDay: Date?
    @State private var aggregates = StatsAggregates()
    @State private var refreshTick = 0
    @State private var selectedBook: Book?
    /// 日明细里点书后暂存的目标：等日明细 sheet 关闭完成再交给开书呈现器。
    @State private var pendingOpenBook: Book?
    @Environment(AppConfigStore.self) private var config
    private var dailyGoalMinutes: Int {
        MainActor.assumeIsolated { config[AppConfigKeys.dailyGoalMinutes] }
    }
    @State private var isGoalSheetPresented = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        books.filter { $0.readingStatus == .reading }.count
    }

    private var finishedBookCount: Int {
        books.filter { $0.readingStatus == .finished }.count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Text("全部时间").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                    statGrid(aggregates)
                    if dailyGoalMinutes > 0 {
                        dailyGoalCard
                    }
                    if aggregates.activeDayCount == 0 {
                        ContentUnavailableView("还没有阅读记录", systemImage: "book.closed",
                                               description: Text("开始阅读后，这里会记录每天读过的书籍与时长。"))
                            .padding(.top, 24)
                    } else {
                        motivationCard
                        MonthStatsSection(
                            displayedMonth: $displayedMonth,
                            chartDay: $chartDay,
                            selectedDay: $selectedDay,
                            books: books,
                            calendar: calendar
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 24)
            }
            .background(statsBackground.ignoresSafeArea())
            .navigationTitle("统计")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        isGoalSheetPresented = true
                    } label: {
                        Label("每日目标", systemImage: dailyGoalMinutes > 0 ? "target" : "plus.circle")
                    }
                    .accessibilityLabel("设置每日阅读目标")
                }
            }
            .sheet(isPresented: $isGoalSheetPresented) {
                DailyGoalEditorSheet(minutes: config.binding(AppConfigKeys.dailyGoalMinutes))
            }
            .sheet(item: $selectedDay, onDismiss: {
                // 同一视图链上同时只能呈现一个模态：日明细还开着时写 selectedBook，
                // 开书会被推迟到 sheet 关闭之后，用户点书看起来毫无反应。
                guard let book = pendingOpenBook else { return }
                pendingOpenBook = nil
                selectedBook = book
            }) { day in
                ReadingDayDetailView(date: day.date, records: day.records, books: books) { book in
                    pendingOpenBook = book
                    selectedDay = nil
                }
            }
            .bookOpenPresenter(selectedBook: $selectedBook)
        }
        .task(id: refreshTick) {
            await reloadAggregates()
        }
        .onAppear {
            refreshTick &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: LibraryChanges.didChange)) { _ in
            refreshTick &+= 1
        }
        .onReceive(NotificationCenter.default.publisher(for: ReadingActivityNotifications.didChange)) { _ in
            refreshTick &+= 1
        }
    }

    /// CR-415：全部时间指标在后台上下文一次读全表、算成纯值快照后回到主线程发布。
    @MainActor
    private func reloadAggregates() async {
        let container = modelContext.container
        let calendar = self.calendar
        let now = Date.now
        let snapshot = await Task.detached(priority: .utility) {
            let context = ModelContext(container)
            let points: [ReadingActivityPoint]
            if let fetched = try? context.fetch(FetchDescriptor<ReadingRecord>()) {
                points = fetched.map { ReadingActivityPoint(day: $0.day, duration: $0.duration) }
            } else {
                points = []
            }
            return ReadingActivityAggregator.aggregate(points: points, now: now, calendar: calendar)
        }.value
        guard !Task.isCancelled else { return }
        aggregates = snapshot
    }

    private var dailyGoalCard: some View {
        let todayDuration = aggregates.todayDuration
        let targetSeconds = Double(max(1, dailyGoalMinutes)) * 60
        let progress = min(1, todayDuration / targetSeconds)
        let todayMinutes = Int((todayDuration / 60).rounded(.down))
        let reached = todayDuration >= targetSeconds
        let percent = Int((progress * 100).rounded())
        return Button {
            isGoalSheetPresented = true
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Label("今日目标", systemImage: reached ? "checkmark.circle.fill" : "target")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(reached ? .green : Color.accentColor)
                    Spacer()
                    Text(reached ? "已达成 · \(todayMinutes)/\(dailyGoalMinutes) 分钟" : "\(todayMinutes) / \(dailyGoalMinutes) 分钟 · \(percent)%")
                        .font(.caption.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                ProgressView(value: progress, total: 1)
                    .progressViewStyle(.linear)
                    .tint(reached ? .green : Color.accentColor)
            }
            .padding(16)
            .contentCard(cornerRadius: 22)
        }
        .buttonStyle(NoFlashButtonStyle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("今日阅读目标：已读 \(todayMinutes) 分钟，目标 \(dailyGoalMinutes) 分钟，完成 \(percent)%")
        .accessibilityHint("点按修改每日阅读目标")
    }


    // MARK: - 统计卡片

    private func statGrid(_ aggregates: StatsAggregates) -> some View {
        LazyVGrid(columns: statColumns, spacing: 12) {
            StatCard(icon: "books.vertical.fill", title: "书籍数量", value: "\(books.count)", tint: .blue)
            StatCard(icon: "book.fill", title: "在读书籍", value: "\(readingBookCount)", tint: .orange)
            StatCard(icon: "checkmark.seal.fill", title: "已读书籍", value: "\(finishedBookCount)", tint: .green)
            StatCard(icon: "calendar", title: "阅读天数", value: "\(aggregates.activeDayCount)", tint: .purple)
            StatCard(icon: "clock.fill", title: "累计时间", value: ReadingTimeFormat.string(from: aggregates.totalDuration), tint: .pink)
            StatCard(icon: "chart.line.uptrend.xyaxis", title: "阅读日均", value: ReadingTimeFormat.string(from: aggregates.average), tint: .teal)
        }
    }

    // MARK: - 激励指标

    private var streakHint: String {
        if aggregates.streak == 0 { return "今天读一点就能开始" }
        return aggregates.readToday ? "今天已读，继续保持" : "今天还没读，读一点就能延续"
    }

    private var weekComparison: String {
        let current = aggregates.currentWeekDuration
        let previous = aggregates.previousWeekDuration
        guard previous > 0 else {
            return current > 0 ? "上周没有记录" : "本周还没有记录"
        }
        let delta = (current - previous) / previous
        if abs(delta) < 0.01 { return "与上周持平" }
        let percent = Int((abs(delta) * 100).rounded())
        return delta > 0 ? "较上周多 \(percent)%" : "较上周少 \(percent)%"
    }

    private var motivationCard: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 16))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 16))
        let hint = streakHint
        let comparison = weekComparison
        let weekValue = ReadingTimeFormat.string(from: aggregates.currentWeekDuration)
        return layout {
            motivationBlock(icon: "flame.fill", title: "连续阅读", value: "\(aggregates.streak) 天", hint: hint)
            motivationBlock(icon: "calendar.badge.clock", title: "本周",
                            value: weekValue, hint: comparison)
        }
        .padding(16)
        .contentCard(cornerRadius: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("连续阅读 \(aggregates.streak) 天，\(hint)。本周 \(weekValue)，\(comparison)")
    }

    private func motivationBlock(icon: String, title: String, value: String, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.title, design: .rounded, weight: .bold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private static func monthStart(for date: Date) -> Date {
        let cal = Calendar.current
        return cal.date(from: cal.dateComponents([.year, .month], from: date)) ?? date
    }
}


/// 按月查询的统计区块：只拉取当前显示月份的记录，切月时重建谓词（CR-415）。
private struct MonthStatsSection: View {
    @Binding var displayedMonth: Date
    @Binding var chartDay: Date?
    @Binding var selectedDay: ReadingDay?
    let books: [Book]
    let calendar: Calendar

    @Query private var records: [ReadingRecord]
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let weekdaySymbols = ["一", "二", "三", "四", "五", "六", "日"]
    private let dayColumns = Array(
        repeating: GridItem(.flexible(), spacing: 4),
        count: 7
    )

    init(
        displayedMonth: Binding<Date>,
        chartDay: Binding<Date?>,
        selectedDay: Binding<ReadingDay?>,
        books: [Book],
        calendar: Calendar
    ) {
        self._displayedMonth = displayedMonth
        self._chartDay = chartDay
        self._selectedDay = selectedDay
        self.books = books
        self.calendar = calendar
        let month = displayedMonth.wrappedValue
        let interval = calendar.dateInterval(of: .month, for: month)
        let start = interval?.start ?? month
        let end = interval?.end ?? month.addingTimeInterval(32 * 86_400)
        self._records = Query(
            filter: #Predicate<ReadingRecord> { $0.day >= start && $0.day < end },
            sort: \ReadingRecord.day,
            order: .reverse
        )
    }

    // 图表结束拖动时系统会写回 nil，保留最后一次选中日期供另一张图对照。
    private var chartSelection: Binding<Date?> {
        Binding(get: { chartDay }, set: { date in
            if let date, calendar.isDate(date, equalTo: displayedMonth, toGranularity: .month) {
                chartDay = calendar.startOfDay(for: date)
            }
        })
    }

    var body: some View {
        let summary = ReadingSummary(records: records, month: displayedMonth, calendar: calendar)
        let charts = ReadingChartData(records: records, month: displayedMonth, calendar: calendar)
        VStack(spacing: 16) {
            calendarCard(summary)
            if summary.days.isEmpty {
                Text("\(monthTitle)没有阅读记录").foregroundStyle(.secondary)
            } else {
                HStack {
                    Text("\(monthTitle) · 阅读时长").font(.headline)
                    Spacer()
                    if chartDay != nil {
                        Button("清除选择") { chartDay = nil }.font(.subheadline)
                    }
                }
                DailyDurationChartCard(data: charts, selectedDay: chartSelection)
                CumulativeDurationChartCard(data: charts, selectedDay: chartSelection)
            }
        }
    }

    // MARK: - 月历

    private func calendarCard(_ summary: ReadingSummary) -> some View {
        VStack(spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(monthTitle)
                        .font(.headline)
                    Text("阅读 \(ReadingTimeFormat.string(from: summary.monthTotal)) · \(summary.days.count) 天")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 4) {
                    monthButton(systemName: "chevron.left", delta: -1, disabled: false)
                    monthButton(systemName: "chevron.right", delta: 1, disabled: isDisplayingCurrentMonth)
                }
                .appSensoryFeedback(.selection, trigger: monthTitle)
            }

            if dynamicTypeSize.isAccessibilitySize {
                dayList(summary)
            } else {
                Text("日期下方为阅读分钟数，颜色越深表示阅读越久")
                    .font(.caption2).foregroundStyle(.secondary)
                LazyVGrid(columns: dayColumns) {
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
                            dayCellButton(date, entries: summary.days[date] ?? [])
                        } else {
                            Color.clear.frame(height: 54)
                        }
                    }
                }
            }
        }
        .padding(16)
        .contentCard(cornerRadius: 24)
    }

    /// 辅助功能字号下月历格子放不下书名，改成按日列表。
    @ViewBuilder
    private func dayList(_ summary: ReadingSummary) -> some View {
        let days = summary.days.keys.sorted()
        if days.isEmpty {
            Text("本月没有阅读记录")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 8)
        } else {
            VStack(spacing: 8) {
                ForEach(days, id: \.self) { day in
                    dayRow(day, entries: summary.days[day] ?? [])
                }
            }
        }
    }

    private func dayRow(_ date: Date, entries: [ReadingRecord]) -> some View {
        let total = entries.reduce(0) { $0 + $1.duration }
        return Button {
            selectedDay = ReadingDay(date: date, records: entries)
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(date.formatted(.dateTime.month().day().weekday(.wide)))
                        .font(.subheadline.weight(.medium))
                    Text("\(Set(entries.map(\.bookID)).count) 本")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Text(ReadingTimeFormat.string(from: total))
                    .font(.subheadline.monospacedDigit())
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(date.formatted(date: .long, time: .omitted))，阅读 \(ReadingTimeFormat.string(from: total))")
        .accessibilityHint("查看当天阅读的书籍")
    }

    private func monthButton(systemName: String, delta: Int, disabled: Bool) -> some View {
        Button {
            shiftMonth(delta)
        } label: {
            Image(systemName: systemName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(width: 34, height: 34)
                .background(Color.primary.opacity(0.07), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Circle())
        }
        .buttonStyle(NoFlashButtonStyle())
        .disabled(disabled)
        .accessibilityLabel(delta < 0 ? "上个月" : "下个月")
        .opacity(disabled ? 0.35 : 1)
    }

    @ViewBuilder
    private func dayCellButton(_ date: Date, entries: [ReadingRecord]) -> some View {
        if entries.isEmpty {
            dayCell(date, entries: entries)
        } else {
            let total = entries.reduce(0) { $0 + $1.duration }
            Button {
                selectedDay = ReadingDay(date: date, records: entries)
            } label: {
                dayCell(date, entries: entries)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(date.formatted(date: .long, time: .omitted))，阅读 \(ReadingTimeFormat.string(from: total))")
            .accessibilityHint("查看当天阅读的书籍")
        }
    }

    private func dayCell(_ date: Date, entries: [ReadingRecord]) -> some View {
        let isToday = calendar.isDateInToday(date)
        let isFuture = date > calendar.startOfDay(for: .now)
        let seconds = entries.reduce(0.0) { $0 + $1.duration }
        let intensity = seconds > 0 ? 0.10 + min(1, seconds / 5400) * 0.36 : 0
        return VStack(spacing: 3) {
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

            if seconds > 0 {
                Text(seconds < 60 ? "<1" : "\(Int(seconds / 60))")
                    .font(.caption2.weight(.semibold)).monospacedDigit()
                    .lineLimit(1).minimumScaleFactor(0.65)
            }
        }
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, minHeight: 54, alignment: .top)
        .background(Color.accentColor.opacity(intensity), in: RoundedRectangle(cornerRadius: 10))
        .contentShape(Rectangle())
    }

    private func dayNumberColor(isToday: Bool, isFuture: Bool) -> Color {
        if isToday { return .white }
        if isFuture { return Color.secondary.opacity(0.5) }
        return .primary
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
        withAnimation(reduceMotion ? nil : .snappy) {
            chartDay = nil
            displayedMonth = next
        }
    }
}

/// 单条阅读记录的精简值类型，供跨线程聚合（CR-415）。
struct ReadingActivityPoint: Sendable {
    let day: Date
    let duration: Double
}

/// 统计页全部时间指标的纯值快照（CR-415）。
struct StatsAggregates: Equatable, Sendable {
    var totalDuration: Double = 0
    var activeDayCount: Int = 0
    var average: Double = 0
    var todayDuration: Double = 0
    var streak: Int = 0
    var readToday: Bool = false
    var currentWeekDuration: Double = 0
    var previousWeekDuration: Double = 0
}

enum ReadingActivityAggregator {
    static func aggregate(points: [ReadingActivityPoint], now: Date, calendar: Calendar) -> StatsAggregates {
        var result = StatsAggregates()
        let today = calendar.startOfDay(for: now)
        let weekStart = calendar.dateInterval(of: .weekOfYear, for: today)?.start
        let previousWeekStart = weekStart.flatMap { calendar.date(byAdding: .weekOfYear, value: -1, to: $0) }
        var activeDays = Set<Date>()
        for point in points where point.duration > 0 {
            let day = calendar.startOfDay(for: point.day)
            activeDays.insert(day)
            result.totalDuration += point.duration
            if day == today { result.todayDuration += point.duration }
            if let weekStart, let previousWeekStart {
                if day >= weekStart {
                    result.currentWeekDuration += point.duration
                } else if day >= previousWeekStart {
                    result.previousWeekDuration += point.duration
                }
            }
        }
        result.activeDayCount = activeDays.count
        result.average = activeDays.isEmpty ? 0 : result.totalDuration / Double(activeDays.count)
        result.readToday = activeDays.contains(today)
        var cursor = result.readToday ? today : (calendar.date(byAdding: .day, value: -1, to: today) ?? today)
        var count = 0
        while activeDays.contains(cursor) {
            count += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor) else { break }
            cursor = previous
        }
        result.streak = count
        return result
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

private struct ReadingDay: Identifiable {
    let date: Date
    let records: [ReadingRecord]
    var id: Date { date }
}

/// 某一天的阅读明细：每本书的时长，点按可直接回到阅读器。
private struct ReadingDayDetailView: View {
    let date: Date
    let records: [ReadingRecord]
    let books: [Book]
    let onOpen: (Book) -> Void

    @Environment(\.dismiss) private var dismiss

    private var total: Double { records.reduce(0) { $0 + $1.duration } }

    /// CR-414：同一自然日可能因跨时区存在多条同书记录，按 bookID 聚合成一行。
    private var aggregated: [ReadingDayBook] {
        var order: [UUID] = []
        var byID: [UUID: ReadingDayBook] = [:]
        for record in records {
            if var existing = byID[record.bookID] {
                existing.duration += record.duration
                if existing.author.isEmpty { existing.author = record.bookAuthor }
                byID[record.bookID] = existing
            } else {
                order.append(record.bookID)
                byID[record.bookID] = ReadingDayBook(
                    bookID: record.bookID,
                    title: record.bookTitle,
                    author: record.bookAuthor,
                    duration: record.duration
                )
            }
        }
        return order.compactMap { byID[$0] }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(aggregated) { entry in
                        row(entry)
                    }
                } header: {
                    Text("共 \(ReadingTimeFormat.string(from: total)) · \(aggregated.count) 本")
                }
            }
            .navigationTitle(date.formatted(date: .abbreviated, time: .omitted))
            .navigationBarTitleDisplayMode(.inline)
            .glassNavigationContainer()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .adaptiveSheetDetents()
        .presentationDragIndicator(.visible)
    }

    @ViewBuilder
    private func row(_ record: ReadingDayBook) -> some View {
        let book = books.first { $0.id == record.bookID }
        Button {
            if let book { onOpen(book) }
        } label: {
            HStack(spacing: 12) {
                if let book {
                    ShelfCover(book: book, width: 34, icon: book.contentKind == "comic" ? "photo" : "book.closed")
                        .frame(width: 34, height: 49)
                        .shelfCoverStyle()
                } else {
                    Image(systemName: "book.closed")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(width: 34, height: 49)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(record.title)
                        .lineLimit(2)
                    if !record.author.isEmpty {
                        Text(record.author)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Text(ReadingTimeFormat.string(from: record.duration))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if book != nil {
                    Image(systemName: "chevron.right")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(book == nil)
        .accessibilityHint(book == nil ? "该书已不在书架" : "继续阅读")
    }
}

private struct ReadingDayBook: Identifiable {
    let bookID: UUID
    let title: String
    var author: String
    var duration: Double
    var id: UUID { bookID }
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
                .font(.system(.title, design: .rounded, weight: .bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .contentCard(cornerRadius: 22)
    }
}

private struct DailyGoalEditorSheet: View {
    @Binding var minutes: Int
    @Environment(\.dismiss) private var dismiss

    private let presets = [15, 30, 45, 60, 90]

    private var enabledBinding: Binding<Bool> {
        Binding(
            get: { minutes > 0 },
            set: { enabled in
                minutes = enabled ? max(minutes, 30) : 0
            }
        )
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("开启每日阅读目标", isOn: enabledBinding)
                    if minutes > 0 {
                        Stepper(value: $minutes, in: 5...240, step: 5) {
                            LabeledContent("每日目标", value: "\(minutes) 分钟")
                        }
                    }
                } footer: {
                    Text("也可以在「设置 → 阅读目标」中随时调整或关闭。")
                }
                if minutes > 0 {
                    Section("常用目标") {
                        HStack(spacing: 8) {
                            ForEach(presets, id: \.self) { preset in
                                let selected = minutes == preset
                                Button("\(preset) 分") {
                                    minutes = preset
                                }
                                .font(.subheadline.weight(selected ? .semibold : .regular))
                                .foregroundStyle(selected ? .white : .primary)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                                .background(
                                    selected ? Color.accentColor : Color.primary.opacity(0.08),
                                    in: Capsule()
                                )
                                .buttonStyle(NoFlashButtonStyle())
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            .appSensoryFeedback(.selection, trigger: minutes) { old, new in
                old > 0 && new > 0
            }
            .navigationTitle("每日阅读目标")
            .navigationBarTitleDisplayMode(.inline)
            .glassNavigationContainer()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
        .presentationDragIndicator(.visible)
    }
}
