import Charts
import SwiftUI
import UIKit
import InterLineCore
import CurlEngine
import ComicFeature
import EpubFeature
import RemoteSources

struct ReadingChartPoint: Identifiable {
    let day: Date
    let minutes: Double
    var id: Date { day }
}

/// 统计页图表数据：按月逐日时长与累计时长（分钟）。
struct ReadingChartData {
    let calendar: Calendar
    let daily: [ReadingChartPoint]
    let cumulative: [ReadingChartPoint]
    /// 有阅读记录那几天的日均分钟数。
    let average: Double

    init(records: [ReadingRecord], month: Date, calendar: Calendar) {
        self.calendar = calendar
        var totals: [Date: Double] = [:]
        for record in records where record.duration > 0 {
            totals[calendar.startOfDay(for: record.day), default: 0] += record.duration / 60
        }
        var days: [Date] = []
        if let interval = calendar.dateInterval(of: .month, for: month) {
            let today = calendar.startOfDay(for: .now)
            var cursor = interval.start
            while cursor < interval.end {
                if cursor > today { break }
                days.append(cursor)
                guard let next = calendar.date(byAdding: .day, value: 1, to: cursor) else { break }
                cursor = next
            }
        }
        var running = 0.0
        daily = days.map { ReadingChartPoint(day: $0, minutes: totals[$0] ?? 0) }
        cumulative = days.map { day in
            running += totals[day] ?? 0
            return ReadingChartPoint(day: day, minutes: running)
        }
        let active = daily.filter { $0.minutes > 0 }
        average = active.isEmpty ? 0 : active.reduce(0) { $0 + $1.minutes } / Double(active.count)
    }
}

/// 每日阅读时长柱状图，带日均虚线。
struct DailyDurationChartCard: View {
    let data: ReadingChartData
    @Binding var selectedDay: Date?

    private var subtitle: String {
        let average = ReadingTimeFormat.string(from: data.average * 60)
        guard let selectedDay, let point = data.daily.first(where: { data.calendar.isDate($0.day, inSameDayAs: selectedDay) }) else {
            return "阅读日均 \(average)"
        }
        return "\(point.day.formatted(.dateTime.month().day())) · \(ReadingTimeFormat.string(from: point.minutes * 60)) · 阅读日均 \(average)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("每日时长").font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Chart {
                ForEach(data.daily) { point in
                    BarMark(
                        x: .value("日期", point.day, unit: .day),
                        y: .value("分钟", point.minutes)
                    )
                    .cornerRadius(4)
                    .foregroundStyle(Color.accentColor.gradient)
                }
                if let selectedDay {
                    RuleMark(x: .value("日期", selectedDay, unit: .day))
                        .foregroundStyle(.secondary.opacity(0.45))
                }
                if data.average > 0 {
                    RuleMark(y: .value("阅读日均", data.average))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .foregroundStyle(.secondary)
                        .annotation(position: .top, alignment: .trailing) {
                            Text("阅读日均")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                }
            }
            .frame(height: 160)
            .chartXSelection(value: $selectedDay)
        }
        .padding(16)
        .contentCard(cornerRadius: 24)
    }
}

/// 累计阅读时长折线面积图，点按或拖动查看当天累计值。
struct CumulativeDurationChartCard: View {
    let data: ReadingChartData
    @Binding var selectedDay: Date?

    private var selectedPoint: ReadingChartPoint? {
        guard let selectedDay else { return nil }
        return data.cumulative.first { data.calendar.isDate($0.day, inSameDayAs: selectedDay) }
    }

    private var totalMinutes: Double { data.cumulative.last?.minutes ?? 0 }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("累计时长").font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Chart {
                ForEach(data.cumulative) { point in
                    AreaMark(
                        x: .value("日期", point.day, unit: .day),
                        y: .value("累计分钟", point.minutes)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(
                        LinearGradient(colors: [Color.accentColor.opacity(0.32), Color.accentColor.opacity(0.02)],
                                       startPoint: .top, endPoint: .bottom)
                    )
                    LineMark(
                        x: .value("日期", point.day, unit: .day),
                        y: .value("累计分钟", point.minutes)
                    )
                    .interpolationMethod(.monotone)
                    .foregroundStyle(Color.accentColor)
                }
                if let point = selectedPoint {
                    RuleMark(x: .value("日期", point.day, unit: .day))
                        .foregroundStyle(.secondary.opacity(0.35))
                    PointMark(
                        x: .value("日期", point.day, unit: .day),
                        y: .value("累计分钟", point.minutes)
                    )
                    .symbolSize(36)
                    .foregroundStyle(Color.accentColor)
                    .annotation(
                        position: .top,
                        spacing: 6,
                        overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                    ) {
                        Text(ReadingTimeFormat.string(from: point.minutes * 60))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.primary)
                            .monospacedDigit()
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color(uiColor: .tertiarySystemGroupedBackground), in: Capsule())
                            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                    }
                }
            }
            .frame(height: 160)
            .chartXSelection(value: $selectedDay)
        }
        .padding(16)
        .contentCard(cornerRadius: 24)
    }

    private var subtitle: String {
        guard let point = selectedPoint else {
            return "所选月累计 \(ReadingTimeFormat.string(from: totalMinutes * 60))"
        }
        return "\(point.day.formatted(.dateTime.month().day())) 累计 \(ReadingTimeFormat.string(from: point.minutes * 60))"
    }
}
