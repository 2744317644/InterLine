import SwiftUI

/// 删除的延迟提交：条目先从界面隐藏并给出撤销窗口，到期后才真正删除。
/// 到期提交期间若书架正忙（导入、备份等），会重试直到成功或超出次数。
@MainActor
final class PendingDeletion: ObservableObject {
    private struct Batch: Identifiable {
        let id = UUID()
        let bookIDs: Set<UUID>
        let folderIDs: Set<UUID>
        let commit: @MainActor () throws -> Void
    }

    @Published private(set) var hiddenBookIDs: Set<UUID> = []
    @Published private(set) var hiddenFolderIDs: Set<UUID> = []
    @Published private(set) var message: String?
    @Published var failure: String?

    private var pending: Batch?
    private var countdown: Task<Void, Never>?
    private var commitTask: Task<Void, Never>?

    func schedule(
        message: String,
        bookIDs: Set<UUID> = [],
        folderIDs: Set<UUID> = [],
        delay: Duration = .seconds(6),
        commit: @escaping @MainActor () throws -> Void
    ) {
        if let previous = pending { settle(previous) }
        guard !bookIDs.isEmpty || !folderIDs.isEmpty else { return }
        let batch = Batch(bookIDs: bookIDs, folderIDs: folderIDs, commit: commit)
        pending = batch
        hiddenBookIDs.formUnion(bookIDs)
        hiddenFolderIDs.formUnion(folderIDs)
        self.message = message
        countdown = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.pending?.id == batch.id else { return }
            self.pending = nil
            self.message = nil
            self.settle(batch)
        }
    }

    /// 撤销窗口内取消删除，条目立即回到界面。
    func undo() {
        guard let batch = pending else { return }
        pending = nil
        countdown?.cancel()
        countdown = nil
        message = nil
        hiddenBookIDs.subtract(batch.bookIDs)
        hiddenFolderIDs.subtract(batch.folderIDs)
    }

    /// 立即提交，不再提供撤销。
    func flush() {
        guard let batch = pending else { return }
        pending = nil
        countdown?.cancel()
        countdown = nil
        message = nil
        settle(batch)
    }

    private func settle(_ batch: Batch) {
        commitTask = Task { @MainActor [weak self] in
            var lastError: Error?
            for _ in 0 ..< 12 {
                if Task.isCancelled { return }
                do {
                    try batch.commit()
                    lastError = nil
                    break
                } catch {
                    lastError = error
                    try? await Task.sleep(for: .milliseconds(700))
                }
            }
            guard let self else { return }
            self.hiddenBookIDs.subtract(batch.bookIDs)
            self.hiddenFolderIDs.subtract(batch.folderIDs)
            if let lastError { self.failure = lastError.localizedDescription }
        }
    }
}

struct DeletionUndoToast: View {
    let message: String
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(message)
                .font(.subheadline)
                .lineLimit(2)
            Button("撤销", action: onUndo)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .adaptiveGlass(in: Capsule())
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}
