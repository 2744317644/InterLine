import Combine
import SwiftUI
import UIKit

struct ReadingHUDContent {
    let title: String
    let pageLabel: String
    let percent: Double
    let remainingLabel: String
}

/// 沉浸阅读时叠加在正文上的轻量状态栏：左上角标题，底部电量、进度与时间。
struct ReadingHUD: View {
    let content: ReadingHUDContent
    var overArtwork = false
    @AppStorage("hud.showChapter") private var showChapter = true
    @AppStorage("hud.showProgress") private var showProgress = true
    @AppStorage("hud.showBattery") private var showBattery = true
    @AppStorage("hud.showTime") private var showTime = true
    @AppStorage("hud.batteryStyle") private var batteryStyle: HUDBatteryStyle = .percent
    @AppStorage("hud.progressStyle") private var progressStyle: HUDProgressStyle = .combined

    var body: some View {
        let title = content.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasStatus = showProgress || showBattery || showTime
        VStack(spacing: 0) {
            if showChapter, !title.isEmpty {
                if overArtwork {
                    HStack {
                        Text(title)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.white.opacity(0.95))
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.58), in: Capsule())
                            .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                } else {
                    Text(title)
                        .font(.footnote)
                        .foregroundStyle(.primary.opacity(0.6))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.top, 14)
                }
            }

            Spacer(minLength: 0)

            if hasStatus {
                ReaderHUDStatus(
                    progress: statusProgress,
                    showProgress: showProgress,
                    showBattery: showBattery,
                    showTime: showTime,
                    batteryStyle: batteryStyle,
                    overArtwork: overArtwork
                )
                .padding(.horizontal, 16)
                .padding(.bottom, overArtwork ? 8 : 12)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var statusProgress: String {
        let progression = min(1, max(0, content.percent))
        let percent = String(format: "%.2f", progression * 100)
        switch progressStyle {
        case .page:
            return content.pageLabel
        case .percent:
            return "\(percent)%"
        case .chapter:
            return content.remainingLabel.isEmpty ? "\(percent)%" : content.remainingLabel
        case .combined:
            if content.pageLabel.contains("%") { return "\(percent)%" }
            return "\(content.pageLabel) · \(percent)%"
        }
    }
}

/// 电子书 HUD：章节名与本章剩余页数来自当前 Locator。
struct ReaderHUD: View {
    @ObservedObject var viewModel: ReaderViewModel

    var body: some View {
        let chapter = viewModel.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return ReadingHUD(content: ReadingHUDContent(
            title: chapter.isEmpty ? viewModel.book.title : chapter,
            pageLabel: viewModel.progressLabel(),
            percent: viewModel.totalProgression,
            remainingLabel: viewModel.chapterRemainingLabel
        ))
    }
}

private struct ReaderHUDStatus: View {
    let progress: String
    let showProgress: Bool
    let showBattery: Bool
    let showTime: Bool
    let batteryStyle: HUDBatteryStyle
    let overArtwork: Bool
    @StateObject private var battery = BatteryMonitor()

    var body: some View {
        Group {
            if overArtwork {
                compactPill
            } else {
                fullWidthRow
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .task {
            while !Task.isCancelled {
                battery.refresh()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
    }

    @ViewBuilder
    private var compactPill: some View {
        let hasBattery = showBattery && battery.level >= 0
        if hasBattery || showProgress || showTime {
            HStack(spacing: 10) {
                if hasBattery {
                    HStack(spacing: 4) {
                        Image(systemName: Self.batterySymbol(for: battery.level))
                            .font(.system(size: 13))
                        if batteryStyle == .percent {
                            Text("\(Int((battery.level * 100).rounded()))%")
                                .monospacedDigit()
                        }
                    }
                }
                if showProgress {
                    Text(progress)
                        .monospacedDigit()
                }
                if showTime {
                    TimelineView(.everyMinute) { context in
                        Text(Self.timeFormatter.string(from: context.date))
                            .monospacedDigit()
                    }
                }
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.95))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(Color.black.opacity(0.58), in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5))
        }
    }

    private var fullWidthRow: some View {
        ZStack {
            if showProgress {
                Text(progress)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity)
            }

            HStack(spacing: 0) {
                if showBattery, battery.level >= 0 {
                    HStack(spacing: 6) {
                        Image(systemName: Self.batterySymbol(for: battery.level))
                            .font(.system(size: 15))
                        if batteryStyle == .percent {
                            Text("\(Int((battery.level * 100).rounded()))%")
                                .monospacedDigit()
                        }
                    }
                }
                Spacer(minLength: 0)
                if showTime {
                    TimelineView(.everyMinute) { context in
                        Text(Self.timeFormatter.string(from: context.date))
                            .monospacedDigit()
                    }
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.primary.opacity(0.6))
    }

    private static func batterySymbol(for level: Float) -> String {
        switch level {
        case 0.875...: return "battery.100"
        case 0.625..<0.875: return "battery.75"
        case 0.375..<0.625: return "battery.50"
        case 0.125..<0.375: return "battery.25"
        default: return "battery.0"
        }
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm"
        return formatter
    }()
}

/// 电池监测在通知之外定时校准，并在回到前台时刷新，避免界面显示过期电量。
private final class BatteryMonitor: ObservableObject {
    @Published private(set) var level: Float = -1
    private var cancellables: Set<AnyCancellable> = []

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        refresh()
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            UIDevice.batteryLevelDidChangeNotification,
            UIDevice.batteryStateDidChangeNotification,
            UIApplication.didBecomeActiveNotification
        ]
        for name in names {
            center.publisher(for: name)
                .receive(on: RunLoop.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &cancellables)
        }
        DispatchQueue.main.async { [weak self] in self?.refresh() }
    }

    func refresh() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.refresh() }
            return
        }
        let value = UIDevice.current.batteryLevel
        let clamped: Float = value >= 0 ? min(1, max(0, value)) : -1
        if abs(clamped - level) > 0.0001 { level = clamped }
    }
}
