import SwiftUI
import UIKit

/// 删除的延迟提交：条目先从界面隐藏并给出撤销窗口，到期后才真正删除。
/// 到期提交期间若书架正忙（导入、备份等），会重试直到成功或超出次数。
@MainActor
public final class PendingDeletion: ObservableObject {
    private struct Batch: Identifiable {
        let id = UUID()
        let bookIDs: Set<UUID>
        let folderIDs: Set<UUID>
        let commit: @MainActor () throws -> Void
    }

    @Published public private(set) var hiddenBookIDs: Set<UUID> = []
    @Published public private(set) var hiddenFolderIDs: Set<UUID> = []
    @Published public private(set) var message: String?
    @Published public private(set) var remainingSeconds = 0
    @Published public var failure: String?

    /// 删除与撤销时的过渡动画；系统开启「减弱动态效果」时不做动画。
    private var deletionAnimation: Animation? {
        UIAccessibility.isReduceMotionEnabled ? nil : .easeInOut(duration: 0.28)
    }

    private var pending: Batch?
    private var countdown: Task<Void, Never>?
    private var commitTask: Task<Void, Never>?

    public func schedule(
        message: String,
        bookIDs: Set<UUID> = [],
        folderIDs: Set<UUID> = [],
        delay: Duration = .seconds(6),
        commit: @escaping @MainActor () throws -> Void
    ) {
        guard !bookIDs.isEmpty || !folderIDs.isEmpty else { return }
        flush()
        let batch = Batch(bookIDs: bookIDs, folderIDs: folderIDs, commit: commit)
        pending = batch
        withAnimation(deletionAnimation) {
            hiddenBookIDs.formUnion(bookIDs)
            hiddenFolderIDs.formUnion(folderIDs)
            self.message = message
        }
        let deadline = ContinuousClock.now.advanced(by: delay)
        remainingSeconds = max(1, Int(delay.components.seconds))
        countdown = Task { @MainActor [weak self] in
            while !Task.isCancelled, self?.pending?.id == batch.id {
                let remaining = ContinuousClock.now.duration(to: deadline)
                guard remaining > .zero else { break }
                let parts = remaining.components
                self?.remainingSeconds = Int(parts.seconds) + (parts.attoseconds > 0 ? 1 : 0)
                try? await Task.sleep(for: min(.seconds(1), remaining))
            }
            guard let self, !Task.isCancelled, self.pending?.id == batch.id else { return }
            self.pending = nil
            // 到期与撤销、出现时用同一条过渡，避免倒数到 0 时提示瞬消。
            withAnimation(deletionAnimation) {
                self.message = nil
                self.remainingSeconds = 0
            }
            self.settle(batch)
        }
    }

    /// 撤销窗口内取消删除，条目立即回到界面。
    public func undo() {
        guard let batch = pending else { return }
        pending = nil
        countdown?.cancel()
        countdown = nil
        withAnimation(deletionAnimation) {
            message = nil
            remainingSeconds = 0
            hiddenBookIDs.subtract(batch.bookIDs)
            hiddenFolderIDs.subtract(batch.folderIDs)
        }
    }

    /// 立即提交，不再提供撤销。
    public func flush() {
        guard let batch = pending else { return }
        pending = nil
        countdown?.cancel()
        countdown = nil
        withAnimation(deletionAnimation) {
            message = nil
            remainingSeconds = 0
        }
        settle(batch)
    }

    private func settle(_ batch: Batch) {
        commitTask = Task { @MainActor [weak self] in
            var lastError: Error?
            var attempts = 0
            while !Task.isCancelled {
                do {
                    try batch.commit()
                    lastError = nil
                    break
                } catch LibraryChanges.LibraryError.busy {
                    // CR-402：书库正在写入时挂起等待（不耗尽重试让书复活），醒来后再尝试提交。
                    await LibraryChanges.waitUntilIdle()
                } catch {
                    lastError = error
                    attempts += 1
                    if attempts >= 12 { break }
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
            guard let self else { return }
            self.hiddenBookIDs.subtract(batch.bookIDs)
            self.hiddenFolderIDs.subtract(batch.folderIDs)
            if let lastError { self.failure = lastError.localizedDescription }
        }
    }

    public init() {}
}

public struct DeletionUndoToast: View {
    public let message: String
    public var seconds: Int = 0
    public let onUndo: () -> Void

    public var body: some View {
        HStack(spacing: 12) {
            Text(message)
                .font(.subheadline)
                .lineLimit(2)
            Button(action: onUndo) {
                Text(seconds > 0 ? "撤销 \(seconds)s" : "撤销")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .adaptiveGlass(in: Capsule())
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    public init(
        message: String,
        seconds: Int = 0,
        onUndo: @escaping () -> Void
    ) {
        self.message = message
        self.seconds = seconds
        self.onUndo = onUndo
    }
}
