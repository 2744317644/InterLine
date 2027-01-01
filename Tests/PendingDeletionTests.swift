import Foundation
import XCTest
@testable import InterLineCore

/// CR-504：删除延迟窗口的隐藏/撤销、连续批次交错 flush、书库锁等待与失败汇总。
@MainActor
final class PendingDeletionTests: XCTestCase {
    private func waitUntil(timeout: TimeInterval = 2, _ condition: @MainActor () -> Bool) async {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while !condition() && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    func testUndoRestoresHiddenItemsWithoutCommitting() async {
        let deletion = PendingDeletion()
        let id = UUID()
        var committed = false
        deletion.schedule(message: "已删除", bookIDs: [id], delay: .seconds(5)) { committed = true }
        XCTAssertTrue(deletion.hiddenBookIDs.contains(id))
        XCTAssertEqual(deletion.message, "已删除")
        XCTAssertEqual(deletion.remainingSeconds, 5)
        deletion.undo()
        XCTAssertTrue(deletion.hiddenBookIDs.isEmpty)
        XCTAssertNil(deletion.message)
        XCTAssertEqual(deletion.remainingSeconds, 0)
        try? await Task.sleep(for: .milliseconds(120))
        XCTAssertFalse(committed, "撤销后到期任务不得再提交")
    }

    func testFlushCommitsAndClearsHiddenState() async {
        let deletion = PendingDeletion()
        let bookIDs: Set<UUID> = [UUID(), UUID()]
        let folderID = UUID()
        var commitCount = 0
        deletion.schedule(message: "已删除", bookIDs: bookIDs, folderIDs: [folderID], delay: .seconds(5)) {
            commitCount += 1
        }
        deletion.flush()
        await waitUntil {
            commitCount == 1 && deletion.hiddenBookIDs.isEmpty
                && deletion.hiddenFolderIDs.isEmpty && deletion.message == nil
        }
        XCTAssertTrue(deletion.hiddenBookIDs.isEmpty)
        XCTAssertTrue(deletion.hiddenFolderIDs.isEmpty)
        XCTAssertNil(deletion.message)
        XCTAssertEqual(commitCount, 1)
    }

    func testBusyCommitWaitsForHeldLibraryLockInsteadOfGivingUp() async throws {
        let deletion = PendingDeletion()
        let id = UUID()
        var locked = true
        var committed = false
        try LibraryChanges.begin()
        defer { LibraryChanges.end() }
        deletion.schedule(message: "已删除", bookIDs: [id], delay: .milliseconds(20)) {
            if locked { throw LibraryChanges.LibraryError.busy }
            committed = true
        }
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(committed)
        XCTAssertTrue(deletion.hiddenBookIDs.contains(id), "书库忙时继续隐藏，等待锁释放而不是让书复活")
        locked = false
        LibraryChanges.end()
        await waitUntil { committed && deletion.hiddenBookIDs.isEmpty }
        XCTAssertTrue(committed)
        XCTAssertNil(deletion.failure)
    }

    func testSecondScheduleFlushesFirstBatchAndTracksBoth() async {
        let deletion = PendingDeletion()
        let first = UUID(), second = UUID()
        var firstCommitted = false
        deletion.schedule(message: "删除 A", bookIDs: [first], delay: .seconds(5)) {
            firstCommitted = true
        }
        deletion.schedule(message: "删除 B", bookIDs: [second], delay: .seconds(5)) {}
        XCTAssertEqual(deletion.message, "删除 B")
        XCTAssertTrue(deletion.hiddenBookIDs.contains(first) && deletion.hiddenBookIDs.contains(second))
        await waitUntil { firstCommitted }
        XCTAssertTrue(firstCommitted)
        XCTAssertTrue(deletion.hiddenBookIDs.contains(second), "第一批提交完成后只清理第一批隐藏项")
        deletion.undo()
        XCTAssertTrue(deletion.hiddenBookIDs.isEmpty)
    }
}
