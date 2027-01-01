import XCTest
@testable import ComicFeature
import InterLineCore

/// CR-504：ComicCurlCoordinator 无 Metal pager 时的排队/清理/时长映射状态机。
@MainActor
final class ComicCurlCoordinatorTests: XCTestCase {
    func testMetalTurnDurationMapsPaceByStyle() {
        let coordinator = ComicCurlCoordinator()
        let pace = PageTurnPaceTracker.pace(forFactor: 0.4)
        XCTAssertEqual(coordinator.metalTurnDuration(for: pace, style: .curl), pace.curlDuration, accuracy: 0.0001)
        XCTAssertEqual(coordinator.metalTurnDuration(for: pace, style: .slide), pace.slideDuration, accuracy: 0.0001)
        // 仅 sliding 使用 slideDuration，其余（含 none）按 curlDuration 计算
        XCTAssertEqual(coordinator.metalTurnDuration(for: pace, style: .none), pace.curlDuration, accuracy: 0.0001)
    }

    func testClearPendingAndResetPagerClearsQueueAndTargetAndPace() {
        let coordinator = ComicCurlCoordinator()
        XCTAssertFalse(coordinator.isActive)
        coordinator.queuedTurn = .init(
            target: 4, animated: true, notifySwiftUI: false,
            pace: PageTurnPaceTracker.pace(forFactor: 0.0)
        )
        coordinator.activeCurlTarget = 2
        _ = coordinator.paceTracker.recordTap(at: 100)
        _ = coordinator.paceTracker.recordTap(at: 100.12)

        coordinator.clearPendingAndResetPager()
        XCTAssertNil(coordinator.queuedTurn)
        XCTAssertNil(coordinator.activeCurlTarget)
        XCTAssertNil(coordinator.paceTracker.smoothedInterval)
        XCTAssertNil(coordinator.paceTracker.lastTapTime)
    }

    func testQueuedTurnKeepsOnlyLatestTarget() {
        let coordinator = ComicCurlCoordinator()
        let pace = PageTurnPaceTracker.relaxedPace
        coordinator.queuedTurn = .init(target: 1, animated: true, notifySwiftUI: true, pace: pace)
        coordinator.queuedTurn = .init(target: 3, animated: false, notifySwiftUI: true, pace: pace)
        XCTAssertEqual(coordinator.queuedTurn?.target, 3)
        XCTAssertEqual(coordinator.queuedTurn?.animated, false)
    }

    func testCancelSnapshotTaskIsIdempotentWithoutPager() {
        let coordinator = ComicCurlCoordinator()
        let pace = PageTurnPaceTracker.relaxedPace
        coordinator.queuedTurn = .init(target: 2, animated: true, notifySwiftUI: true, pace: pace)
        coordinator.cancelSnapshotTask()
        coordinator.cancelSnapshotTask()
        XCTAssertFalse(coordinator.isActive)
        XCTAssertEqual(coordinator.queuedTurn?.target, 2)
    }
}
