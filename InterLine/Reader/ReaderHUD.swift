import Combine
import SwiftUI
import UIKit

/// 沉浸阅读时叠加在正文上的轻量状态栏：左上角当前章节，底部电量、页码进度与时间。
struct ReaderHUD: View {
    @ObservedObject var viewModel: ReaderViewModel

    var body: some View {
        let chapter = viewModel.chapterTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        VStack(spacing: 0) {
            Text(chapter.isEmpty ? viewModel.book.title : chapter)
                .font(.footnote)
                .foregroundStyle(.primary.opacity(0.6))
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 14)

            Spacer(minLength: 0)

            ReaderHUDStatus(progress: statusProgress)
                .padding(.horizontal, 16)
                .padding(.bottom, 12)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var statusProgress: String {
        let progression = min(1, max(0, viewModel.totalProgression))
        let percent = String(format: "%.2f", progression * 100)
        return "\(viewModel.progressLabel()) - \(percent)%"
    }
}

private struct ReaderHUDStatus: View {
    let progress: String
    @StateObject private var battery = BatteryMonitor()

    var body: some View {
        ZStack {
            Text(progress)
                .monospacedDigit()
                .frame(maxWidth: .infinity)

            HStack(spacing: 0) {
                if battery.level >= 0 {
                    HStack(spacing: 6) {
                        Image(systemName: Self.batterySymbol(for: battery.level))
                            .font(.system(size: 15))
                        Text("\(Int((battery.level * 100).rounded()))%")
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 0)
                TimelineView(.everyMinute) { context in
                    Text(Self.timeFormatter.string(from: context.date))
                        .monospacedDigit()
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(.primary.opacity(0.6))
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .task {
            while !Task.isCancelled {
                battery.refresh()
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
            }
        }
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
