import UIKit
import XCTest
@testable import InterLine
@testable import InterLineCore
@testable import CurlEngine
@testable import ComicFeature
@testable import EpubFeature
@testable import RemoteSources

/// 通用交互基础设施测试：点击热区九宫格与比例条、全局 ProMotion 刷新率锁（对应 InterLine/UI/）。
@MainActor
final class UIToolkitTests: XCTestCase {
    // MARK: - 点击热区与自定义比例
    func testDefaultCustomLayoutMapsRowsAndColumns() {
        let layout = ReaderTapZoneLayout(preset: .custom)
        let size = CGSize(width: 300, height: 900)
        XCTAssertEqual(layout.action(at: CGPoint(x: 10, y: 10), in: size), .previousPage)
        XCTAssertEqual(layout.action(at: CGPoint(x: 150, y: 450), in: size), .toggleMenu)
        XCTAssertEqual(layout.action(at: CGPoint(x: 290, y: 890), in: size), .nextPage)
    }
    func testCustomGridUsesEditedCell() {
        var layout = ReaderTapZoneLayout(preset: .custom)
        layout.cells[8] = .none
        let action = layout.action(at: CGPoint(x: 299, y: 899), in: CGSize(width: 300, height: 900))
        XCTAssertEqual(action, .none)
    }
    func testStandardPresetKeepsScreenCenterMenu() {
        let layout = ReaderTapZoneLayout()
        XCTAssertEqual(layout.action(at: CGPoint(x: 10, y: 10), in: CGSize(width: 300, height: 900)), .toggleMenu)
    }
    func testNormalizationPadsShortGrid() {
        let normalized = ReaderTapZoneLayout.normalized([.none])
        XCTAssertEqual(normalized.count, 9)
        XCTAssertEqual(normalized[0], .none)
        XCTAssertEqual(Array(normalized[1...]), Array(ReaderTapZoneLayout.defaultCells[1...]))
    }
    func testCustomRowAndColumnSplitRatiosMapHitTargets() {
        var layout = ReaderTapZoneLayout(
            preset: .custom,
            cells: [
                .previousPage, .toggleMenu, .nextPage,
                .none, .toggleMenu, .nextPage,
                .previousPage, .none, .nextPage,
            ],
            rowSplits: [0.20, 0.70],
            columnSplits: [0.25, 0.75]
        )
        let size = CGSize(width: 400, height: 1000)
        // x = 90 (22.5% < 25%) -> col 0; y = 150 (15% < 20%) -> row 0 => .previousPage
        XCTAssertEqual(layout.action(at: CGPoint(x: 90, y: 150), in: size), .previousPage)
        // x = 90 (22.5% < 25%) -> col 0; y = 250 (25% in 20...70%) -> row 1 => .none
        XCTAssertEqual(layout.action(at: CGPoint(x: 90, y: 250), in: size), .none)
        // x = 110 (27.5% in 25...75%) -> col 1; y = 750 (75% >= 70%) -> row 2 => .none
        XCTAssertEqual(layout.action(at: CGPoint(x: 110, y: 750), in: size), .none)
        // x = 310 (77.5% >= 75%) -> col 2; y = 750 -> row 2 => .nextPage
        XCTAssertEqual(layout.action(at: CGPoint(x: 310, y: 750), in: size), .nextPage)
        XCTAssertFalse(layout.isDefaultCustom)

        layout.rowSplits = ReaderTapZoneLayout.defaultSplits
        layout.columnSplits = ReaderTapZoneLayout.defaultSplits
        layout.cells = ReaderTapZoneLayout.defaultCells
        XCTAssertTrue(layout.isDefaultCustom)
    }
    func testSplitNormalizationClampsOutOfRangeAndOverlap() {
        let clamped = ReaderTapZoneLayout.normalizedSplits([-0.2, 0.01])
        XCTAssertEqual(clamped[0], ReaderTapZoneLayout.minBandRatio, accuracy: 0.0001)
        XCTAssertEqual(clamped[1], ReaderTapZoneLayout.minBandRatio + ReaderTapZoneLayout.minMiddleRatio, accuracy: 0.0001)

        let invalid = ReaderTapZoneLayout.normalizedSplits([0.5])
        XCTAssertEqual(invalid, ReaderTapZoneLayout.defaultSplits)
    }
    func testCodableRoundTripAndLegacyDefaultsForSplits() throws {
        let original = ReaderTapZoneLayout(
            preset: .custom,
            rowSplits: [0.15, 0.80],
            columnSplits: [0.20, 0.85]
        )
        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(ReaderTapZoneLayout.self, from: data)
        XCTAssertEqual(decoded.rowSplits, [0.15, 0.80])
        XCTAssertEqual(decoded.columnSplits, [0.20, 0.85])

        let legacyJSON = #"{"preset":"custom","cells":["previousPage","toggleMenu","nextPage","previousPage","toggleMenu","nextPage","previousPage","toggleMenu","nextPage"]}"#
        let legacy = try JSONDecoder().decode(ReaderTapZoneLayout.self, from: Data(legacyJSON.utf8))
        XCTAssertEqual(legacy.rowSplits, ReaderTapZoneLayout.defaultSplits)
        XCTAssertEqual(legacy.columnSplits, ReaderTapZoneLayout.defaultSplits)
        XCTAssertTrue(legacy.isDefaultCustom)
    }
    func testLegacyAllNoneGridRestoresMenuEntry() throws {
        let json = #"{"preset":"custom","cells":["none","none","none","none","none","none","none","none","none"]}"#
        let layout = try JSONDecoder().decode(ReaderTapZoneLayout.self, from: Data(json.utf8))
        XCTAssertTrue(layout.cells.contains(.toggleMenu))
        let center = layout.action(at: CGPoint(x: 150, y: 450), in: CGSize(width: 300, height: 900))
        XCTAssertEqual(center, .toggleMenu)
    }
    func testNormalizationKeepsExistingMenuUntouched() {
        let cells: [ReaderTapAction] = [.nextPage, .none, .none, .none, .none, .none, .none, .none, .toggleMenu]
        XCTAssertEqual(ReaderTapZoneLayout.normalized(cells), cells)
    }
    func testComicGridCopiesAndMergesWithoutOverwritingReader() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let interaction = ReaderInteractionStore(defaults: defaults)
        interaction.layout.preset = .custom
        XCTAssertFalse(interaction.hasComicOverride)
        interaction.setComicOverride(true)
        XCTAssertEqual(interaction.comicLayout, interaction.layout)
        interaction.comicLayout.cells[0] = .nextPage
        let reloaded = ReaderInteractionStore(defaults: defaults)
        XCTAssertEqual(reloaded.layout.cells[0], .previousPage)
        XCTAssertEqual(reloaded.comicLayout.cells[0], .nextPage)
        reloaded.setComicOverride(false)
        XCTAssertEqual(reloaded.comicLayout, reloaded.layout)
        XCTAssertFalse(ReaderInteractionStore(defaults: defaults).hasComicOverride)
    }
    // MARK: - 按需租约式 ProMotion 高刷管理
    func testHighRefreshManagerGlobalToggleAndPowerState() {
        let suiteName = "com.interline.tests.highrefresh.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = HighRefreshManager(defaults: defaults)
        manager.cooldownDuration = 0
        manager.setForegroundForTesting(true)
        manager.setLowPowerModeForTesting(false)
        manager.setThermalStateForTesting(.nominal)

        // 静止阅读（无交互租约、无脉冲）时必须交还系统 LTPO 降频省电。
        XCTAssertTrue(manager.isEnabled)
        XCTAssertFalse(manager.hasActiveDemand)
        XCTAssertFalse(manager.shouldRunDisplayLink)

        // 申请交互租约后即刻拉起高刷。
        let lease = manager.acquire(reason: .comicScroll)
        XCTAssertEqual(manager.activeLeaseCount, 1)
        XCTAssertTrue(manager.shouldRunDisplayLink)

        manager.isEnabled = false
        XCTAssertEqual(defaults.object(forKey: HighRefreshManager.defaultsKey) as? Bool, false)
        XCTAssertFalse(manager.shouldRunDisplayLink)

        defaults.set(true, forKey: HighRefreshManager.defaultsKey)
        manager.reloadFromDefaults()
        XCTAssertTrue(manager.isEnabled)
        XCTAssertTrue(manager.shouldRunDisplayLink)

        manager.setLowPowerModeForTesting(true)
        XCTAssertFalse(manager.shouldRunDisplayLink)

        manager.setLowPowerModeForTesting(false)
        XCTAssertTrue(manager.shouldRunDisplayLink)

        // 机身过热（.serious / .critical）立即熔断高刷，回归 .fair / .nominal 自动恢复。
        manager.setThermalStateForTesting(.serious)
        XCTAssertFalse(manager.shouldRunDisplayLink)
        manager.setThermalStateForTesting(.critical)
        XCTAssertFalse(manager.shouldRunDisplayLink)
        manager.setThermalStateForTesting(.fair)
        XCTAssertTrue(manager.shouldRunDisplayLink)
        manager.setThermalStateForTesting(.nominal)

        manager.setForegroundForTesting(false)
        XCTAssertFalse(manager.shouldRunDisplayLink)

        manager.setForegroundForTesting(true)
        XCTAssertTrue(manager.shouldRunDisplayLink)

        // 释放租约后恢复静止低刷。
        lease.release()
        XCTAssertEqual(manager.activeLeaseCount, 0)
        XCTAssertFalse(manager.shouldRunDisplayLink)
    }

    func testHighRefreshManagerLeaseDeinitCooldownAndPulse() {
        let suiteName = "com.interline.tests.highrefresh.lease.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let manager = HighRefreshManager(defaults: defaults)
        manager.setForegroundForTesting(true)
        manager.setLowPowerModeForTesting(false)
        manager.setThermalStateForTesting(.nominal)

        // 1. 句柄 deinit 自动归还租约，且在 300ms 冷却期内平滑保持高刷防止频繁启停。
        manager.cooldownDuration = 0.30
        do {
            let scopedLease = manager.acquire(reason: .comicZoom)
            XCTAssertEqual(manager.activeLeaseCount, 1)
            XCTAssertTrue(manager.shouldRunDisplayLink)
            _ = scopedLease
        }
        XCTAssertEqual(manager.activeLeaseCount, 0, "租约句柄释放后应自动注销避免永久锁频")
        XCTAssertTrue(manager.shouldRunDisplayLink, "最后租约释放后的 300ms 冷却窗口内应平滑保持高刷")

        manager.expirePulseForTesting()
        XCTAssertFalse(manager.shouldRunDisplayLink, "冷却期结束后必须自动释放回 LTPO 省电")

        // 2. 短时脉冲接口：用于单次翻页过渡，到期自动释放。
        manager.pulse(reason: .pageTurnTransition, duration: 0.35)
        XCTAssertTrue(manager.hasActiveDemand)
        XCTAssertTrue(manager.shouldRunDisplayLink)
        manager.expirePulseForTesting()
        XCTAssertFalse(manager.hasActiveDemand)
        XCTAssertFalse(manager.shouldRunDisplayLink)
    }

    // MARK: - 翻页速度无级自适应节奏
    func testPageTurnPaceTrackerScalesSteplesslyWithTapCadence() {
        var tracker = PageTurnPaceTracker()
        // 首次点击或停顿超过 slowInterval 后均应恢复最舒展的 Apple Books 满时长。
        let first = tracker.recordTap(at: 10.0)
        XCTAssertEqual(first.factor, 1.0, accuracy: 0.001)
        XCTAssertEqual(first.curlDuration, 0.42, accuracy: 0.001)
        XCTAssertEqual(first.slideDuration, 0.36, accuracy: 0.001)

        // 中速连点（0.40s 间隔）：时长应优雅收紧且短于点击间隔，同时绝不压扁成闪切。
        let medium = tracker.recordTap(at: 10.40)
        XCTAssertGreaterThan(medium.curlDuration, 0.24)
        XCTAssertLessThan(medium.curlDuration, 0.42)
        XCTAssertLessThan(medium.curlDuration, 0.40, "卷页时长应短于实际点击间隔以防积压拖尾")
        XCTAssertGreaterThan(medium.slideDuration, 0.22)
        XCTAssertLessThan(medium.slideDuration, 0.36)

        // 继续加速连点（0.14s 间隔）：平滑趋近从容下限（卷页 0.24s / 滑动 0.22s），配合退场叠页保持优雅轨迹。
        let faster1 = tracker.recordTap(at: 10.54)
        let faster2 = tracker.recordTap(at: 10.68)
        XCTAssertLessThan(faster1.curlDuration, medium.curlDuration)
        XCTAssertLessThan(faster2.curlDuration, faster1.curlDuration)
        XCTAssertLessThan(faster2.slideDuration, medium.slideDuration)
        XCTAssertGreaterThanOrEqual(faster2.curlDuration, 0.24)
        XCTAssertGreaterThanOrEqual(faster2.slideDuration, 0.22)
        XCTAssertGreaterThanOrEqual(faster2.accelerateDuration, 0.14)
        XCTAssertLessThanOrEqual(faster2.accelerateDuration, 0.18)

        // 停顿超过 slowInterval 后再次点击：自动平滑复位到满时长。
        let resumed = tracker.recordTap(at: 11.70)
        XCTAssertEqual(resumed.factor, 1.0, accuracy: 0.001)
        XCTAssertEqual(resumed.curlDuration, 0.42, accuracy: 0.001)
    }

    // MARK: - 类型安全配置仓库（AppConfigStore）

    @MainActor
    func testAppConfigStoreTypedDefaultsPersistenceAndReset() {
        let suiteName = "com.interline.tests.configstore.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppConfigStore(defaults: defaults)

        // 未写入时严格返回默认值（包括 Bool=true / Double=-1.0 / String 等非零默认值）
        XCTAssertFalse(store.contains(AppConfigKeys.appHaptics))
        XCTAssertTrue(store[AppConfigKeys.appHaptics])
        XCTAssertEqual(store[AppConfigKeys.readingEdge], 0.3, accuracy: 0.0001)
        XCTAssertEqual(store[AppConfigKeys.readingBrightness], -1.0, accuracy: 0.0001)
        XCTAssertEqual(store[AppConfigKeys.comicFit], "完整显示")
        XCTAssertEqual(store[AppConfigKeys.dailyGoalMinutes], 0)

        // 写入覆盖后持久化到原始 UserDefaults 键并可跨实例读取
        store[AppConfigKeys.appHaptics] = false
        store[AppConfigKeys.readingEdge] = 0.25
        store[AppConfigKeys.comicFit] = "适宽"
        store[AppConfigKeys.dailyGoalMinutes] = 45
        XCTAssertTrue(store.contains(AppConfigKeys.appHaptics))
        XCTAssertEqual(defaults.object(forKey: "app.haptics") as? Bool, false)
        XCTAssertEqual(defaults.double(forKey: "reading.edge"), 0.25, accuracy: 0.0001)

        let reloaded = AppConfigStore(defaults: defaults)
        XCTAssertFalse(reloaded[AppConfigKeys.appHaptics])
        XCTAssertEqual(reloaded[AppConfigKeys.readingEdge], 0.25, accuracy: 0.0001)
        XCTAssertEqual(reloaded[AppConfigKeys.comicFit], "适宽")
        XCTAssertEqual(reloaded[AppConfigKeys.dailyGoalMinutes], 45)

        // 重置单键后恢复默认值
        reloaded.reset(AppConfigKeys.appHaptics)
        XCTAssertFalse(reloaded.contains(AppConfigKeys.appHaptics))
        XCTAssertTrue(reloaded[AppConfigKeys.appHaptics])
    }
}
