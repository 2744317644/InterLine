import SwiftData
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import InterLineCore
import ComicFeature
import EpubFeature
import RemoteSources

/// 同一次导入任务内复用的网盘客户端缓存，避免每个文件都重新创建客户端。
private final class CloudClientCache {
    private var clients: [CloudProvider: CloudDriveClient] = [:]

    subscript(provider: CloudProvider) -> CloudDriveClient? {
        get { clients[provider] }
        set { clients[provider] = newValue }
    }
}

/// 文档选择器、外部打开和网盘下载共用一个队列。每个文件入队时固定目标，切换视图不会改投。
@MainActor
final class ShelfModel: ObservableObject {
    static let lastSectionKey = AppConfigKeys.shelfLastSection.rawKey

    @Published var section: ShelfSection {
        didSet {
            guard section != oldValue else { return }
            defaults.set(section.contentKind, forKey: Self.lastSectionKey)
        }
    }
    @Published var picker: EpubDocumentPicker.Request?
    @Published var cloudBrowser: CloudBrowserRequest?
    @Published var webdavBrowser: WebDAVBrowserRequest?
    @Published var smbBrowser: SMBBrowserRequest?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.string(forKey: Self.lastSectionKey)
        self.section = saved == ShelfSection.comics.contentKind ? .comics : .books
    }
    struct ImportProgress: Equatable {
        let completed: Int
        let total: Int
        let section: ShelfSection
        let filename: String
        /// 当前文件的细分进度（0...1），避免进度条长时间停在 0% 或阶跃跳动。
        var itemFraction: Double = 0
        /// 仅在网盘下载阶段展示额外状态文案，本地导入保持稳定标题不闪烁。
        var detail: String? = nil
        /// 网盘下载实时速率（如「3.8 MB/s」），本地导入和解析入库阶段为 nil。
        var speedText: String? = nil

        var currentIndex: Int {
            min(total, completed + 1)
        }

        var fraction: Double {
            guard total > 0 else { return 0 }
            let clampedItem = min(1, max(0, itemFraction))
            return min(1, max(0, (Double(completed) + clampedItem) / Double(total)))
        }

        var percent: Int {
            Int((fraction * 100).rounded())
        }

        var subtitle: String {
            let noun = section == .comics ? "漫画" : "书籍"
            if let detail, !detail.isEmpty {
                return "\(detail)（\(currentIndex)/\(total)）"
            }
            return "正在导入\(noun)（\(currentIndex)/\(total)）"
        }
    }

    struct ImportSummary: Identifiable, Equatable {
        let id = UUID()
        let imported: Int
        let repaired: Int
        let duplicates: Int
        let failed: Int
        let cancelled: Int

        var title: String {
            cancelled > 0 ? "导入已取消" : "导入完成"
        }

        var message: String {
            var parts = ["成功 \(imported) 本"]
            if repaired > 0 { parts.append("修复 \(repaired) 本") }
            if duplicates > 0 { parts.append("跳过重复 \(duplicates) 本") }
            parts.append("失败 \(failed) 本")
            if cancelled > 0 { parts.append("未处理 \(cancelled) 本") }
            return parts.joined(separator: "，")
        }
    }

    @Published private(set) var progress: ImportProgress?
    @Published var importSummary: ImportSummary?
    @Published var maintenance = false
    @Published var toast: String?
    struct ImportFailure: Identifiable {
        let id = UUID()
        let name: String
        let reason: String
        let item: QueuedItem
        let needsReselection: Bool
        /// 技术明细（错误域、偏移、条目数等），没有可展示的明细时为 nil。
        var detail: String? = nil
    }

    struct ImportReport: Identifiable {
        let id = UUID()
        let summary: String
        let failures: [ImportFailure]

        /// 供「拷贝诊断信息」使用的纯文本。
        var diagnosticsText: String {
            failures.map { failure in
                var lines = ["文件：\(failure.name)", "原因：\(failure.reason)"]
                if let detail = failure.detail, !detail.isEmpty {
                    lines.append("明细：\(detail)")
                }
                return lines.joined(separator: "\n")
            }.joined(separator: "\n\n")
        }

        var retryItems: [QueuedItem] {
            failures.filter { !$0.needsReselection }.map(\.item)
        }
    }

    @Published var report: ImportReport?
    @Published var isReportPresented = false

    struct QueuedItem {
        enum Source {
            case local(URL)
            case cloud(CloudDownloadItem)
            case remote(item: RemoteFileItem, source: any RemoteBookSource)
        }
        let source: Source
        let section: ShelfSection
        /// CR-401：外部 URL 的回调第一时刻已开始的后台暂存任务；队列消费时再等待其沙盒结果。
        var staged: StagedImport? = nil
    }

    private var queue: [QueuedItem] = []
    private var importTask: Task<Void, Never>?
    private var downloadSpeedTracker = DownloadSpeedTracker()

    func enqueue(_ urls: [URL], in section: ShelfSection, context: ModelContext) {
        guard !urls.isEmpty else { return }
        // 回调第一时刻同步开启安全作用域并立即在后台复制到沙盒，队列只消费暂存后的沙盒 URL。
        let items = urls.map { QueuedItem(source: .local($0), section: section, staged: BookStorage.beginStaging($0)) }
        start(items, context: context)
    }

    func enqueueCloud(_ downloads: [CloudDownloadItem], in section: ShelfSection, context: ModelContext) {
        guard !downloads.isEmpty else { return }
        start(downloads.map { QueuedItem(source: .cloud($0), section: section) }, context: context)
    }

    func enqueueRemote(
        _ items: [RemoteFileItem],
        source: any RemoteBookSource,
        in section: ShelfSection,
        context: ModelContext
    ) {
        guard !items.isEmpty else { return }
        start(items.map { QueuedItem(source: .remote(item: $0, source: source), section: section) }, context: context)
    }

    func presentReport() {
        importSummary = nil
        if report != nil {
            isReportPresented = true
        }
    }

    func dismissSummary() {
        importSummary = nil
    }

    func replaceFailure(_ failure: ImportFailure, with url: URL, context: ModelContext) {
        guard let result = report, progress == nil,
              result.failures.contains(where: { $0.id == failure.id }) else { return }
        isReportPresented = false
        report = nil
        let replacement = QueuedItem(
            source: .local(url),
            section: failure.item.section,
            staged: BookStorage.beginStaging(url)
        )
        start([replacement], context: context, unresolved: result.failures.filter { $0.id != failure.id })
    }

    func retryFailures(context: ModelContext) {
        guard let result = report, !result.retryItems.isEmpty, progress == nil else { return }
        let unavailable = result.failures.filter(\.needsReselection)
        isReportPresented = false
        report = nil
        start(result.retryItems, context: context, unresolved: unavailable)
    }

    private func displayName(of item: QueuedItem) -> String {
        switch item.source {
        case .local(let url): return url.lastPathComponent
        case .cloud(let download): return download.entry.name
        case .remote(let item, _): return item.name
        }
    }

    private func start(_ items: [QueuedItem], context: ModelContext, unresolved: [ImportFailure] = []) {
        queue.append(contentsOf: items)
        // 以 importTask 判断是否已有活动消费者：收尾 sleep 窗口里 queue 可能暂时为空，
        // 新任务会被追加进队列等待下一批，旧消费者不能因此把新任务误判为“无消费者”而丢弃。
        guard importTask == nil else { return }

        toast = nil
        importSummary = nil
        isReportPresented = false
        progress = ImportProgress(
            completed: 0,
            total: queue.count,
            section: items[0].section,
            filename: displayName(of: items[0])
        )
        importTask = Task {
            while maintenance && !Task.isCancelled { try? await Task.sleep(for: .milliseconds(100)) }
            var imported = 0
            var repaired = 0
            var duplicates = 0
            var failures = unresolved
            var batch: [QueuedItem] = []
            var index = 0
            let clients = CloudClientCache()
            while true {
                if Task.isCancelled { break }
                if index >= batch.count {
                    // 原子交换当前批次：取出后立即清空 queue，后续新入队任务进入下一批。
                    batch = queue
                    queue.removeAll()
                    guard !batch.isEmpty else { break }
                    index = 0
                }
                let item = batch[index]
                let name = displayName(of: item)
                progress = ImportProgress(
                    completed: index,
                    total: batch.count,
                    section: item.section,
                    filename: name,
                    itemFraction: 0.1
                )
                var cleanup: URL?
                var readingLocalSource = false
                defer { if let cleanup { try? FileManager.default.removeItem(at: cleanup) } }
                do {
                    let local: URL
                    switch item.source {
                    case .local(let url):
                        readingLocalSource = true
                        if let staged = item.staged {
                            local = try await staged.resolve()
                        } else {
                            local = try await BookStorage.stageImport(url)
                        }
                        readingLocalSource = false
                        cleanup = local.deletingLastPathComponent()
                    case .cloud(let download):
                        local = try await downloadCloudFile(
                            download,
                            section: item.section,
                            name: name,
                            clients: clients
                        )
                        cleanup = local.deletingLastPathComponent()
                    case .remote(let remoteItem, let remoteSource):
                        local = try await downloadRemoteFile(
                            remoteItem,
                            source: remoteSource,
                            section: item.section,
                            name: name
                        )
                        cleanup = local.deletingLastPathComponent()
                    }
                    try Task.checkCancellation()
                    progress?.detail = nil
                    progress?.speedText = nil
                    progress?.itemFraction = max(progress?.itemFraction ?? 0, 0.45)
                    let writer = ModelContext(context.container)
                    writer.autosaveEnabled = false
                    let outcome: BookImportOutcome
                    switch item.section {
                    case .books:
                        outcome = try await BookImporter(context: writer).importBook(from: local)
                    case .comics:
                        outcome = try await ComicImporter(context: writer).importComic(from: local)
                    }
                    switch outcome {
                    case .imported: imported += 1
                    case .repaired: repaired += 1
                    case .alreadyInLibrary: duplicates += 1
                    }
                } catch {
                    if Task.isCancelled { break }
                    let code = (error as NSError).code
                    let unavailable = readingLocalSource && (error as NSError).domain == NSCocoaErrorDomain &&
                        [NSFileReadNoPermissionError, NSFileReadNoSuchFileError, NSFileNoSuchFileError].contains(code)
                    failures.append(ImportFailure(
                        name: name,
                        reason: ImportDiagnostics.reason(for: error),
                        item: item,
                        needsReselection: unavailable,
                        detail: ImportDiagnostics.detail(for: error)
                    ))
                }
                index += 1
                progress = ImportProgress(
                    completed: index,
                    total: batch.count,
                    section: item.section,
                    filename: name,
                    itemFraction: 0
                )
                if index >= batch.count, !Task.isCancelled {
                    // 让进度条平滑到达 100% 再收起弹窗并展示导入总结；
                    // 收尾窗口内若有新任务入队（例如 .onOpenURL 追加），继续处理下一批。
                    try? await Task.sleep(for: .milliseconds(180))
                }
            }
            let cancelledCount = Task.isCancelled
                ? max(0, batch.count - index) + queue.count
                : 0
            if Task.isCancelled {
                // CR-401：取消尚未消费项的暂存复制并清理临时目录。
                if index <= batch.count {
                    for item in batch[index...] { item.staged?.cancel() }
                }
                for item in queue { item.staged?.cancel() }
            }
            queue.removeAll()
            importTask = nil
            progress = nil

            var summary = "已导入 \(imported) 本"
            if repaired > 0 { summary += "，修复 \(repaired) 本" }
            if duplicates > 0 { summary += "，跳过 \(duplicates) 本重复书籍" }
            if cancelledCount > 0 {
                summary = "已取消，\(summary)，\(cancelledCount) 个未处理"
            }
            if failures.isEmpty {
                report = nil
            } else {
                report = ImportReport(summary: "\(summary)，\(failures.count) 本失败", failures: failures)
            }
            importSummary = ImportSummary(
                imported: imported,
                repaired: repaired,
                duplicates: duplicates,
                failed: failures.count,
                cancelled: cancelledCount
            )
        }
    }

    /// 下载到临时目录后返回本地文件 URL；调用方负责清理所在临时目录。
    private func downloadCloudFile(
        _ download: CloudDownloadItem,
        section: ShelfSection,
        name: String,
        clients: CloudClientCache
    ) async throws -> URL {
        guard section.supportsCloudFile(named: download.entry.name) else {
            throw CloudDriveError.unsupportedFormat("「\(download.entry.name)」不能导入到\(section.rawValue)。\(section.cloudImportFormatHint)。")
        }
        let client: CloudDriveClient
        if let existing = clients[download.provider] {
            client = existing
        } else {
            guard let made = CloudClientFactory.make(
                provider: download.provider,
                credentialStore: CloudCredentialStore()
            ) else {
                throw CloudDriveError.notConfigured
            }
            clients[download.provider] = made
            client = made
        }
        progress?.detail = "正在下载"
        progress?.speedText = nil
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterLineCloud-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(CloudFileNaming.safeFilename(download.entry.name))
        downloadSpeedTracker = DownloadSpeedTracker()
        do {
            // 带大小校验、直链过期刷新、Range 续传与磁盘满提示的统一下载入口。
            try await CloudDownloadService.download(client, entry: download.entry, to: destination) { [weak self] written, total in
                let timestamp = CFAbsoluteTimeGetCurrent()
                let fraction: Double? = (total ?? 0) > 0
                    ? min(0.85, Double(written) / Double(total!) * 0.85)
                    : nil
                Task { @MainActor [weak self] in
                    guard let self, self.progress?.filename == name else { return }
                    self.progress?.detail = "正在下载"
                    if let fraction {
                        self.progress?.itemFraction = fraction
                    }
                    if let rate = self.downloadSpeedTracker.sample(totalBytes: written, at: timestamp) {
                        self.progress?.speedText = DownloadSpeedTracker.format(rate)
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return destination
    }

    /// 通过统一 `RemoteBookSource`（WebDAV / SMB）流式下载到临时目录后返回本地文件 URL；调用方负责清理临时目录。
    private func downloadRemoteFile(
        _ item: RemoteFileItem,
        source: any RemoteBookSource,
        section: ShelfSection,
        name: String
    ) async throws -> URL {
        guard section.supportsCloudFile(named: item.name) else {
            throw CloudDriveError.unsupportedFormat("「\(item.name)」不能导入到\(section.rawValue)。\(section.cloudImportFormatHint)。")
        }
        let detailText = "正在从 \(source.displayName) 下载"
        progress?.detail = detailText
        progress?.speedText = nil
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("InterLineRemote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let destination = directory.appendingPathComponent(CloudFileNaming.safeFilename(item.name))
        downloadSpeedTracker = DownloadSpeedTracker()
        let expectedHint = item.size > 0 ? item.size : nil
        do {
            try await source.download(item: item, to: destination) { [weak self] written, total in
                let timestamp = CFAbsoluteTimeGetCurrent()
                let resolvedTotal = total ?? expectedHint
                let fraction: Double? = (resolvedTotal ?? 0) > 0
                    ? min(0.85, Double(written) / Double(resolvedTotal!) * 0.85)
                    : nil
                Task { @MainActor [weak self] in
                    guard let self, self.progress?.filename == name else { return }
                    self.progress?.detail = detailText
                    if let fraction {
                        self.progress?.itemFraction = fraction
                    }
                    if let rate = self.downloadSpeedTracker.sample(totalBytes: written, at: timestamp) {
                        self.progress?.speedText = DownloadSpeedTracker.format(rate)
                    }
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
        return destination
    }

    /// 停止处理队列中剩余的文件；已经入库的书籍保留。
    func cancelImport() {
        importTask?.cancel()
    }
}

struct ShelfView: View {
    @EnvironmentObject private var shelf: ShelfModel
    @EnvironmentObject private var pendingDeletion: PendingDeletion
    @Environment(\.modelContext) private var context

    var body: some View {
        LibraryView()
            .background {
                EpubDocumentPicker(request: $shelf.picker) { urls, section in
                    shelf.enqueue(urls, in: section, context: context)
                }
                .frame(width: 0, height: 0)
            }
            .sheet(item: $shelf.cloudBrowser) { request in
                CloudBrowserView(section: request.section, initialProvider: request.provider) { items, section, context in
                    shelf.enqueueCloud(items, in: section, context: context)
                }
            }
            .sheet(item: $shelf.webdavBrowser) { request in
                WebDAVBrowserView(section: request.section) { items, source, section, context in
                    shelf.enqueueRemote(items, source: source, in: section, context: context)
                }
            }
            .sheet(item: $shelf.smbBrowser) { request in
                SMBBrowserView(section: request.section) { items, source, section, context in
                    shelf.enqueueRemote(items, source: source, in: section, context: context)
                }
            }
            .overlay(alignment: .bottom) {
                if shelf.toast != nil || pendingDeletion.message != nil {
                    VStack(spacing: 8) {
                        if let toast = shelf.toast {
                            Text(toast)
                                .font(.subheadline)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 10)
                                .adaptiveGlass(in: Capsule())
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                                .task(id: toast) {
                                    try? await Task.sleep(for: .seconds(2))
                                    if !Task.isCancelled { withAnimation { shelf.toast = nil } }
                                }
                        }
                        if let message = pendingDeletion.message {
                            DeletionUndoToast(message: message, seconds: pendingDeletion.remainingSeconds) {
                                withAnimation { pendingDeletion.undo() }
                            }
                        }
                    }
                    .padding(.bottom, 12)
                }
            }
            .sheet(isPresented: $shelf.isReportPresented) {
                if let report = shelf.report {
                    ImportReportView(report: report)
                }
            }
            .alert("删除未能完成", isPresented: Binding(
                get: { pendingDeletion.failure != nil },
                set: { if !$0 { pendingDeletion.failure = nil } }
            )) {
                Button("好", role: .cancel) {}
            } message: {
                Text(pendingDeletion.failure ?? "")
            }
    }
}

struct ShelfImportButton: View {
    @EnvironmentObject private var shelf: ShelfModel

    var body: some View {
        Menu {
            Button("从文件导入（保存到本机）", systemImage: "folder") {
                shelf.picker = .init(section: shelf.section, asCopy: true)
            }
            Button("从 WebDAV 导入", systemImage: "server.rack") {
                shelf.webdavBrowser = WebDAVBrowserRequest(section: shelf.section)
            }
            Button("从 SMB 共享导入", systemImage: "externaldrive.connected.to.line.below") {
                shelf.smbBrowser = SMBBrowserRequest(section: shelf.section)
            }
            Section("从网盘导入") {
                ForEach(CloudProvider.allCases) { provider in
                    Button {
                        shelf.cloudBrowser = CloudBrowserRequest(section: shelf.section, provider: provider)
                    } label: {
                        Label(provider.displayName, systemImage: provider.symbolName)
                    }
                }
            }
        } label: {
            Label("导入到\(shelf.section.rawValue)", systemImage: "plus")
        }
        .disabled(shelf.progress != nil || shelf.maintenance)
        .accessibilityLabel("导入到\(shelf.section.rawValue)")
    }
}

/// 失败项保留原始来源与目标分区。重新授权只替换用户点选的那一项。
private struct ImportReportView: View {
    let report: ShelfModel.ImportReport
    @EnvironmentObject private var shelf: ShelfModel
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var picking = false
    @State private var replacing: ShelfModel.ImportFailure?
    @State private var pickerError: String?
    @State private var copiedDiagnostics = false

    private func copyDiagnostics() {
        UIPasteboard.general.string = report.diagnosticsText
        copiedDiagnostics = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            copiedDiagnostics = false
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text(report.summary)
                    Button("仅重试失败项") { shelf.retryFailures(context: context) }
                        .disabled(report.retryItems.isEmpty || shelf.progress != nil)
                    Button {
                        copyDiagnostics()
                    } label: {
                        Label(copiedDiagnostics ? "已拷贝诊断信息" : "拷贝诊断信息", systemImage: "doc.on.doc")
                    }
                } footer: {
                    if report.failures.contains(where: \.needsReselection) {
                        Text("原文件已移动或无权访问。请重新选择这些文件，其余失败项可以直接重试。")
                    }
                }
                Section("失败明细") {
                    ForEach(report.failures) { failure in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(failure.name).font(.headline)
                            Text(failure.reason).font(.subheadline).foregroundStyle(.secondary)
                            if let detail = failure.detail, !detail.isEmpty {
                                Text(detail)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.tertiary)
                                    .textSelection(.enabled)
                            }
                            if case .local = failure.item.source {
                                Button("重新选择文件") {
                                    replacing = failure
                                    picking = true
                                }
                                .buttonStyle(.borderless)
                            } else if case .cloud(let source) = failure.item.source {
                                Text(source.provider.displayName).font(.caption)
                            } else if case .remote(_, let source) = failure.item.source {
                                Text(source.displayName).font(.caption)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("导入结果")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .fileImporter(isPresented: $picking, allowedContentTypes: replacing?.item.section.contentTypes ?? [.data]) { result in
                guard let failure = replacing else { return }
                do {
                    let url = try result.get()
                    shelf.replaceFailure(failure, with: url, context: context)
                } catch { pickerError = error.localizedDescription }
            }
            .alert("无法读取文件", isPresented: Binding(
                get: { pickerError != nil }, set: { if !$0 { pickerError = nil } }
            )) { Button("好", role: .cancel) {} } message: { Text(pickerError ?? "") }
        }
    }
}
