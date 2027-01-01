import Combine
import SwiftUI
import UIKit

public struct ReadingHUDContent {
    public let pageLabel: String
    public let percent: Double
    public let remainingLabel: String

    public init(
        pageLabel: String,
        percent: Double,
        remainingLabel: String
    ) {
        self.pageLabel = pageLabel
        self.percent = percent
        self.remainingLabel = remainingLabel
    }
}

/// 沉浸阅读时叠加在正文底部的轻量状态栏：电量、进度与时间。
public struct ReadingHUD: View {
    public let content: ReadingHUDContent
    public var overArtwork = false
    @Environment(AppConfigStore.self) private var config
    private var showProgress: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.hudShowProgress] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.hudShowProgress] = newValue } }
    }
    private var showBattery: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.hudShowBattery] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.hudShowBattery] = newValue } }
    }
    private var showTime: Bool {
        get { MainActor.assumeIsolated { config[AppConfigKeys.hudShowTime] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.hudShowTime] = newValue } }
    }
    private var batteryStyle: HUDBatteryStyle {
        get { MainActor.assumeIsolated { config[AppConfigKeys.hudBatteryStyle] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.hudBatteryStyle] = newValue } }
    }
    private var progressStyle: HUDProgressStyle {
        get { MainActor.assumeIsolated { config[AppConfigKeys.hudProgressStyle] } }
        nonmutating set { MainActor.assumeIsolated { config[AppConfigKeys.hudProgressStyle] = newValue } }
    }

    public var body: some View {
        let hasStatus = showProgress || showBattery || showTime
        Group {
            if overArtwork {
                GeometryReader { proxy in
                    let safeBottom = proxy.safeAreaInsets.bottom
                    let downwardShift = safeBottom > 0 ? max(0, safeBottom - 16) : 0
                    VStack(spacing: 0) {
                        Spacer(minLength: 0)
                        if hasStatus {
                            statusView
                                .padding(.horizontal, 16)
                                .padding(.bottom, safeBottom > 0 ? 2 : 6)
                                .offset(y: downwardShift)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                VStack(spacing: 0) {
                    Spacer(minLength: 0)
                    if hasStatus {
                        statusView
                            .padding(.horizontal, 16)
                            .padding(.bottom, 12)
                    }
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var statusView: some View {
        ReaderHUDStatus(
            progress: statusProgress,
            showProgress: showProgress,
            showBattery: showBattery,
            showTime: showTime,
            batteryStyle: batteryStyle,
            overArtwork: overArtwork
        )
    }

    private var statusProgress: String {
        let progression = min(1, max(0, content.percent))
        let percent = overArtwork
            ? "\(Int((progression * 100).rounded()))"
            : String(format: "%.2f", progression * 100)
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

    public init(
        content: ReadingHUDContent,
        overArtwork: Bool = false
    ) {
        self.content = content
        self.overArtwork = overArtwork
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
            HStack(spacing: 8) {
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
                if hasBattery {
                    HStack(spacing: 3) {
                        Image(systemName: Self.batterySymbol(for: battery.level))
                            .font(.system(size: 11))
                        if batteryStyle == .percent {
                            Text("\(Int((battery.level * 100).rounded()))%")
                                .monospacedDigit()
                        }
                    }
                }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 3)
            .toolbarGlass(in: Capsule())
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
