import Foundation
import Observation
import UIKit
import XCTest
@testable import InterLine
@testable import InterLineCore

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

    @MainActor
    func testAppConfigStorePerKeyObservationDoesNotBroadcastToUnrelatedKeys() {
        let suiteName = "com.interline.tests.configstore.isolation.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppConfigStore(defaults: defaults)

        // 1. 修改/重置无关高频键（亮度、排序）不应触发 appTheme 观察者失效。
        let unrelatedThemeExp = expectation(description: "unrelated writes do not invalidate appTheme")
        unrelatedThemeExp.isInverted = true
        withObservationTracking {
            _ = store[AppConfigKeys.appTheme]
        } onChange: {
            unrelatedThemeExp.fulfill()
        }
        store[AppConfigKeys.readingBrightness] = 0.68
        store[AppConfigKeys.shelfSort] = .recent
        store.reset(AppConfigKeys.readingBrightness)
        wait(for: [unrelatedThemeExp], timeout: 0.05)

        // 2. 真正修改 appTheme 时必须精确触发其观察者。
        let themeChangedExp = expectation(description: "appTheme write invalidates appTheme")
        withObservationTracking {
            _ = store[AppConfigKeys.appTheme]
        } onChange: {
            themeChangedExp.fulfill()
        }
        store[AppConfigKeys.appTheme] = "dark"
        wait(for: [themeChangedExp], timeout: 0.2)

        // 3. 丢弃草稿时仅通知草稿内被改动过的键（appTint），不惊动未改动键（comicFit）。
        store.beginDraft()
        store[AppConfigKeys.appTint] = "蓝"
        let fitUntouchedExp = expectation(description: "discardDraft does not invalidate untouched comicFit")
        fitUntouchedExp.isInverted = true
        let tintRevertedExp = expectation(description: "discardDraft invalidates dirty appTint")
        withObservationTracking {
            _ = store[AppConfigKeys.comicFit]
        } onChange: {
            fitUntouchedExp.fulfill()
        }
        withObservationTracking {
            _ = store[AppConfigKeys.appTint]
        } onChange: {
            tintRevertedExp.fulfill()
        }
        store.discardDraft()
        wait(for: [fitUntouchedExp, tintRevertedExp], timeout: 0.1)
        XCTAssertEqual(store[AppConfigKeys.appTint], "默认")
    }

    // MARK: - 配置键与整库备份快照的键名一致性

    /// `AppConfigKeys` 的 rawKey 必须互不重复，避免复制粘贴造成键名漂移。
    func testAppConfigKeysRawKeysAreUnique() {
        let keys = AppConfigKeys.allRawKeys
        XCTAssertEqual(keys.count, 32)
        XCTAssertEqual(Set(keys).count, keys.count, "AppConfigKeys 出现重复 rawKey")
        XCTAssertEqual(keys, [
            "app.theme",
            "app.tint",
            "app.haptics",
            "display.highRefreshLock",
            "shelf.style",
            "shelf.lastReadCard",
            "shelf.rotateFolderCover",
            "shelf.showFormatBadge",
            "shelf.showProgressBadge",
            "library.detailOnOpen",
            "reading.edge",
            "reading.volumeKeys",
            "reading.awake",
            "reading.lockPortrait",
            "reading.brightness",
            "hud.showProgress",
            "hud.showBattery",
            "hud.showTime",
            "comic.autoDouble",
            "comic.doubleTapZoom",
            "comic.zoom",
            "comic.fit",
            "hud.batteryStyle",
            "hud.progressStyle",
            "reader.statusBarMode",
            "shelf.sort",
            "shelf.filter",
            "shelf.lastSection",
            "stats.dailyGoalMinutes",
            "reader.settings.v2",
            "comic.settings.v1",
            "reading.curl.log.enabled",
        ])
    }

    /// 每个进入整库备份的标量偏好键，都必须能经 `AppConfigStore` 写入后被 `PreferencesSnapshot` 读到，
    /// 防止「视图用一套键名、备份用另一套键名」导致恢复后设置丢失。
    @MainActor
    func testBackupSnapshotCapturesEveryRegisteredScalarKey() {
        let suiteName = "com.interline.tests.configkeys.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppConfigStore(defaults: defaults)
        store[AppConfigKeys.appTheme] = "dark"
        store[AppConfigKeys.appTint] = "蓝"
        store[AppConfigKeys.appHaptics] = false
        // 高刷默认 true，写入非默认值 false 确保真实落盘并被快照捕获（写相等默认值会被短路不落盘）。
        store[AppConfigKeys.highRefreshLock] = false
        store[AppConfigKeys.shelfStyle] = "列表"
        store[AppConfigKeys.shelfLastReadCard] = false
        store[AppConfigKeys.shelfRotateFolderCover] = false
        store[AppConfigKeys.shelfShowFormatBadge] = false
        store[AppConfigKeys.shelfShowProgressBadge] = true
        store[AppConfigKeys.readingEdge] = 0.25
        store[AppConfigKeys.readingVolumeKeys] = true
        store[AppConfigKeys.readingAwake] = true
        store[AppConfigKeys.readingLockPortrait] = true
        store[AppConfigKeys.hudShowProgress] = false
        store[AppConfigKeys.hudShowBattery] = false
        store[AppConfigKeys.hudShowTime] = false
        store[AppConfigKeys.hudBatteryStyle] = .icon
        store[AppConfigKeys.hudProgressStyle] = .page
        store[AppConfigKeys.readerStatusBarMode] = .hidden
        store[AppConfigKeys.comicAutoDouble] = true
        store[AppConfigKeys.comicDoubleTapZoom] = true
        store[AppConfigKeys.comicZoom] = 3.0
        store[AppConfigKeys.comicFit] = "适宽"
        store[AppConfigKeys.dailyGoalMinutes] = 45
        store[AppConfigKeys.readerSettingsV2] = Data([1, 2, 3])
        store[AppConfigKeys.comicSettingsV1] = Data([4, 5, 6])

        let snapshot = LibraryBackup.PreferencesSnapshot.capture(from: defaults)
        // CR-507：遍历注册全集减去显式不备份集合，任何一个键漏进快照都会在此暴露。
        let excluded = AppConfigKeys.excludedFromBackupRawKeys
        XCTAssertEqual(excluded, [
            "reading.brightness", "library.detailOnOpen", "shelf.sort", "shelf.filter",
            "shelf.lastSection", "reading.curl.log.enabled",
        ])
        for rawKey in AppConfigKeys.allRawKeys {
            if excluded.contains(rawKey) {
                XCTAssertFalse(snapshot.containsValue(forRawKey: rawKey), "不备份键不应出现在快照中: \(rawKey)")
            } else {
                XCTAssertTrue(snapshot.containsValue(forRawKey: rawKey), "备份键未进入 PreferencesSnapshot: \(rawKey)")
            }
        }
        XCTAssertEqual(snapshot.appTheme, "dark")
        XCTAssertEqual(snapshot.appTint, "蓝")
        XCTAssertEqual(snapshot.appHaptics, false)
        XCTAssertEqual(snapshot.displayHighRefreshLock, false)
        XCTAssertEqual(snapshot.shelfStyle, "列表")
        XCTAssertEqual(snapshot.shelfLastReadCard, false)
        XCTAssertEqual(snapshot.shelfRotateFolderCover, false)
        XCTAssertEqual(snapshot.shelfShowFormatBadge, false)
        XCTAssertEqual(snapshot.shelfShowProgressBadge, true)
        XCTAssertEqual(snapshot.readingEdge, 0.25)
        XCTAssertEqual(snapshot.readingVolumeKeys, true)
        XCTAssertEqual(snapshot.readingAwake, true)
        XCTAssertEqual(snapshot.readingLockPortrait, true)
        // reading.brightness / library.detailOnOpen / shelf.sort / shelf.filter 属设备本地或视图状态，本就不进整库备份。
        XCTAssertEqual(snapshot.hudShowProgress, false)
        XCTAssertEqual(snapshot.hudShowBattery, false)
        XCTAssertEqual(snapshot.hudShowTime, false)
        XCTAssertEqual(snapshot.hudBatteryStyle, "icon")
        XCTAssertEqual(snapshot.hudProgressStyle, "page")
        XCTAssertEqual(snapshot.statusBarMode, "hidden")
        XCTAssertEqual(snapshot.comicAutoDouble, true)
        XCTAssertEqual(snapshot.comicDoubleTapZoom, true)
        XCTAssertEqual(snapshot.comicZoom, 3.0)
        XCTAssertEqual(snapshot.comicFit, "适宽")
        XCTAssertEqual(snapshot.dailyGoalMinutes, 45)
    }

    // MARK: - 可观察配置仓库（@Observable / Binding / 外部写回刷新）

    @MainActor
    func testAppConfigStoreBindingWritesThroughAndReloadSeesExternalChanges() {
        let suiteName = "com.interline.tests.configbinding.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = AppConfigStore(defaults: defaults)

        // Binding 写入经过 AppConfigStore 并落盘到原始键
        let haptics = store.binding(AppConfigKeys.appHaptics)
        XCTAssertTrue(haptics.wrappedValue)
        haptics.wrappedValue = false
        XCTAssertFalse(store[AppConfigKeys.appHaptics])
        XCTAssertEqual(defaults.object(forKey: "app.haptics") as? Bool, false)

        // 字符串原始值枚举经 Binding 往返
        let statusBar = store.binding(AppConfigKeys.readerStatusBarMode)
        XCTAssertEqual(statusBar.wrappedValue, .immersive)
        statusBar.wrappedValue = .hidden
        XCTAssertEqual(store[AppConfigKeys.readerStatusBarMode], .hidden)
        XCTAssertEqual(defaults.string(forKey: "reader.statusBarMode"), "hidden")

        // 外部直接改写 UserDefaults（整库恢复 / WebDAV 同步路径）后 reloadFromDefaults 能读到新值
        defaults.set("dark", forKey: "app.theme")
        store.reloadFromDefaults()
        XCTAssertEqual(store[AppConfigKeys.appTheme], "dark")

        // reset 后回到默认值
        store.reset(AppConfigKeys.readerStatusBarMode)
        XCTAssertEqual(store[AppConfigKeys.readerStatusBarMode], .immersive)
        XCTAssertNil(defaults.string(forKey: "reader.statusBarMode"))
    }

    func testHighRefreshLockDefaultMatchesManagerDefault() throws {
        let suiteName = "com.interline.tests.highrefresh.default.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(AppConfigKeys.highRefreshLock.rawKey, "display.highRefreshLock")
        XCTAssertEqual(AppConfigKeys.highRefreshLock.rawKey, HighRefreshManager.defaultsKey)
        XCTAssertTrue(AppConfigKeys.highRefreshLock.defaultValue)

        let manager = HighRefreshManager(defaults: defaults)
        XCTAssertTrue(manager.isEnabled, "键未写入时 HighRefreshManager 默认开启高刷")

        defaults.set(false, forKey: AppConfigKeys.highRefreshLock.rawKey)
        manager.reloadFromDefaults()
        XCTAssertFalse(manager.isEnabled)

        defaults.removeObject(forKey: AppConfigKeys.highRefreshLock.rawKey)
        manager.reloadFromDefaults()
        XCTAssertTrue(manager.isEnabled, "移除键后 reloadFromDefaults 应回退到默认 true")
    }

    func testAppConfigStoreSkipsRedundantWriteAndRedundantReset() async throws {
        let suiteName = "com.interline.tests.configstore.skip.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = AppConfigStore(defaults: defaults)
        XCTAssertTrue(store[AppConfigKeys.appHaptics])
        XCTAssertNil(defaults.object(forKey: "app.haptics"))

        // 1. 写入与当前默认值相等的值：不触发观测失效，也不落盘 UserDefaults。
        let sameWriteExp = expectation(description: "same value write should not invalidate")
        sameWriteExp.isInverted = true
        withObservationTracking {
            _ = store[AppConfigKeys.appHaptics]
        } onChange: {
            sameWriteExp.fulfill()
        }
        store[AppConfigKeys.appHaptics] = true
        await fulfillment(of: [sameWriteExp], timeout: 0.2)
        XCTAssertNil(defaults.object(forKey: "app.haptics"), "相等写入不应向 UserDefaults 落盘")

        // 2. 写入不同值：触发观测失效并落盘（每次观测前重新订阅 withObservationTracking）。
        let changedExp = expectation(description: "changed value invalidates")
        withObservationTracking {
            _ = store[AppConfigKeys.appHaptics]
        } onChange: {
            changedExp.fulfill()
        }
        store[AppConfigKeys.appHaptics] = false
        await fulfillment(of: [changedExp], timeout: 1.0)
        XCTAssertFalse(store[AppConfigKeys.appHaptics])
        XCTAssertEqual(defaults.object(forKey: "app.haptics") as? Bool, false)

        // 已落盘 false 后再次写 false 同样短路。
        let samePersistedExp = expectation(description: "same persisted value write should not invalidate")
        samePersistedExp.isInverted = true
        withObservationTracking {
            _ = store[AppConfigKeys.appHaptics]
        } onChange: {
            samePersistedExp.fulfill()
        }
        store[AppConfigKeys.appHaptics] = false
        await fulfillment(of: [samePersistedExp], timeout: 0.2)
        XCTAssertEqual(defaults.object(forKey: "app.haptics") as? Bool, false)

        // 3. reset 未写入 defaults 的键：直接返回，不触发观测失效。
        XCTAssertFalse(store.contains(AppConfigKeys.shelfStyle))
        let resetAbsentExp = expectation(description: "reset absent key should not invalidate")
        resetAbsentExp.isInverted = true
        withObservationTracking {
            _ = store[AppConfigKeys.shelfStyle]
        } onChange: {
            resetAbsentExp.fulfill()
        }
        store.reset(AppConfigKeys.shelfStyle)
        await fulfillment(of: [resetAbsentExp], timeout: 0.2)

        // 4. reset 已存在键：移除键并触发观测失效。
        let resetPresentExp = expectation(description: "reset present key invalidates")
        withObservationTracking {
            _ = store[AppConfigKeys.appHaptics]
        } onChange: {
            resetPresentExp.fulfill()
        }
        store.reset(AppConfigKeys.appHaptics)
        await fulfillment(of: [resetPresentExp], timeout: 1.0)
        XCTAssertNil(defaults.object(forKey: "app.haptics"))
        XCTAssertTrue(store[AppConfigKeys.appHaptics])
    }

    func testReadiumVersionPinnedConsistentlyBetweenPackageAndXcodeGen() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let projectYMLURL = repoRoot.appendingPathComponent("project.yml")
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: projectYMLURL.path),
            "仓库根目录未找到 project.yml：\(projectYMLURL.path)"
        )

        let packageSwiftURL = repoRoot.appendingPathComponent("Packages/Package.swift")
        let packageText = try String(contentsOf: packageSwiftURL, encoding: .utf8)
        let projectText = try String(contentsOf: projectYMLURL, encoding: .utf8)

        let packageRegex = try NSRegularExpression(pattern: #"swift-toolkit", exact: "([0-9]+\.[0-9]+\.[0-9]+)""#)
        let projectRegex = try NSRegularExpression(pattern: #"swift-toolkit[\s\S]{0,200}?exactVersion:\s*["']?([0-9]+\.[0-9]+\.[0-9]+)"#)

        let packageNSRange = NSRange(packageText.startIndex..., in: packageText)
        let projectNSRange = NSRange(projectText.startIndex..., in: projectText)
        let packageMatch = try XCTUnwrap(
            packageRegex.firstMatch(in: packageText, range: packageNSRange),
            "Package.swift 未匹配到 swift-toolkit exact 版本"
        )
        let projectMatch = try XCTUnwrap(
            projectRegex.firstMatch(in: projectText, range: projectNSRange),
            "project.yml 未匹配到 swift-toolkit exactVersion"
        )

        let packageVersion = (packageText as NSString).substring(with: packageMatch.range(at: 1))
        let projectVersion = (projectText as NSString).substring(with: projectMatch.range(at: 1))
        XCTAssertFalse(packageVersion.isEmpty)
        XCTAssertFalse(projectVersion.isEmpty)
        XCTAssertEqual(packageVersion, projectVersion)
    }
}
