import SwiftData
import SwiftUI
import InterLineCore
import RemoteSources

/// 文件夹（系列）Bangumi 刮削弹窗：优先搜索并置顶「系列主条目」，支持直接粘贴 Bangumi 链接/ID，勾选写入系列简介、作者、出版社、类型与评分。
struct BangumiFolderScraperSheet: View {
    private struct PendingFolderBatch {
        let folderID: UUID
        let folderName: String
        let seriesDisplayName: String
        let totalBooks: Int
        let unscrapedBooks: Int
    }

    let folderID: UUID
    let folderContentKind: String
    let initialQuery: String
    let currentDraft: FolderMetadataDraft
    let onApply: (FolderMetadataDraft) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var results: [BangumiSubjectSummary] = []
    @State private var totalCount = 0
    @State private var nextOffset = 0
    @State private var hasMore = false
    @State private var isLoadingMore = false
    @State private var activeSearchKeyword = ""
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var pendingBatch: PendingFolderBatch?

    init(
        folder: BookFolder,
        onApply: @escaping (FolderMetadataDraft) -> Void
    ) {
        self.folderID = folder.id
        self.folderContentKind = folder.contentKind
        self.initialQuery = folder.name
        self.currentDraft = FolderMetadataDraft(folder: folder)
        self.onApply = onApply
        _query = State(initialValue: BangumiQueryNormalizer.normalizedQuery(from: folder.name))
    }

    private func folderBookCounts() -> (total: Int, unscraped: Int) {
        let books = (try? context.fetch(FetchDescriptor<Book>()))?
            .filter { $0.folderID == folderID && $0.contentKind == folderContentKind } ?? []
        let unscraped = books.filter { !$0.hasScrapedMetadata }.count
        return (books.count, unscraped)
    }

    var body: some View {
        Group {
            if let pendingBatch {
                BangumiBatchScrapeSheet(
                    mode: .folder(
                        folderID: pendingBatch.folderID,
                        folderName: pendingBatch.folderName,
                        totalBooks: pendingBatch.totalBooks,
                        unscrapedBooks: pendingBatch.unscrapedBooks,
                        folderHasMetadata: true
                    ),
                    autoStart: true,
                    skipScrapedInitially: pendingBatch.unscrapedBooks > 0,
                    seriesDisplayName: pendingBatch.seriesDisplayName
                )
            } else {
                NavigationStack {
                    content
                        .navigationTitle("刮削系列信息")
                        .navigationBarTitleDisplayMode(.inline)
                        .searchable(
                            text: $query,
                            placement: .navigationBarDrawer(displayMode: .always),
                            prompt: "系列名称或 Bangumi 链接/ID"
                        )
                        .onSubmit(of: .search) {
                            runSearch(query)
                        }
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("取消") { dismiss() }
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button("搜索") { runSearch(query) }
                                    .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
                            }
                        }
                        .navigationDestination(for: BangumiSubjectSummary.self) { subject in
                            let counts = folderBookCounts()
                            BangumiFolderApplyView(
                                subject: subject,
                                currentDraft: currentDraft,
                                folderBookCount: counts.total,
                                unscrapedBookCount: counts.unscraped
                            ) { updatedDraft, alsoScrapeBooks, seriesDisplayName in
                                onApply(updatedDraft)
                                if alsoScrapeBooks && counts.total > 0 {
                                    pendingBatch = PendingFolderBatch(
                                        folderID: folderID,
                                        folderName: updatedDraft.trimmedName.isEmpty ? initialQuery : updatedDraft.trimmedName,
                                        seriesDisplayName: seriesDisplayName,
                                        totalBooks: counts.total,
                                        unscrapedBooks: counts.unscraped
                                    )
                                } else {
                                    dismiss()
                                }
                            }
                        }
                }
                .presentationDragIndicator(.visible)
                .onAppear {
                    guard !hasSearched else { return }
                    runSearch(query)
                }
                .onDisappear {
                    // 推入详情页同样会触发 onDisappear：取消请求后必须复位加载态，
                    // 否则返回列表时「加载更多」与搜索按钮会永久禁用、一直转圈。
                    searchTask?.cancel()
                    searchTask = nil
                    isSearching = false
                    isLoadingMore = false
                }
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isSearching && results.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在从 Bangumi 检索系列…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, results.isEmpty {
            ContentUnavailableView {
                Label("搜索失败", systemImage: "wifi.exclamationmark")
            } description: {
                Text(errorMessage)
            } actions: {
                Button("重试") { runSearch(query) }
                    .buttonStyle(.borderedProminent)
            }
        } else if hasSearched && results.isEmpty {
            ContentUnavailableView(
                "未找到匹配系列",
                systemImage: "magnifyingglass",
                description: Text("可尝试缩短系列名、改用原版日文书名，或直接粘贴 Bangumi 系列条目链接。")
            )
        } else {
            List {
                Section {
                    ForEach(results) { item in
                        NavigationLink(value: item) {
                            BangumiResultRow(item: item, matchedVolume: nil)
                        }
                    }
                    if hasMore {
                        Button {
                            loadMore()
                        } label: {
                            HStack(spacing: 8) {
                                Spacer()
                                if isLoadingMore {
                                    ProgressView()
                                    Text("正在加载更多…")
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("加载更多结果")
                                        .fontWeight(.medium)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 4)
                        }
                        .disabled(isLoadingMore || isSearching)
                    }
                } header: {
                    Text(totalCount > results.count
                         ? "匹配结果（已显示 \(results.count) / 共 \(totalCount)）"
                         : "匹配结果（\(results.count)）")
                } footer: {
                    Text("已优先置顶 Bangumi「系列」主条目；关联后可一键批量刮削本文件夹内的各卷单行本。")
                }
            }
            .listStyle(.insetGrouped)
            .overlay(alignment: .top) {
                if isSearching {
                    ProgressView()
                        .padding(10)
                        .adaptiveGlass(in: Circle())
                        .padding(.top, 8)
                }
            }
        }
    }

    private func runSearch(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask?.cancel()
        isSearching = true
        isLoadingMore = false
        errorMessage = nil
        activeSearchKeyword = trimmed

        searchTask = Task {
            do {
                let page = try await BangumiClient.shared.searchBooksPage(
                    keyword: trimmed,
                    preferSeries: true,
                    offset: 0
                )
                guard !Task.isCancelled else { return }
                results = page.items
                totalCount = page.total
                nextOffset = page.nextOffset
                hasMore = page.hasMore
                hasSearched = true
                isSearching = false
            } catch {
                guard !Task.isCancelled else { return }
                errorMessage = error.localizedDescription
                hasSearched = true
                isSearching = false
            }
        }
    }

    private func loadMore() {
        guard hasMore, !isLoadingMore, !isSearching, !activeSearchKeyword.isEmpty else { return }
        let keyword = activeSearchKeyword
        let offset = nextOffset
        isLoadingMore = true

        searchTask = Task {
            do {
                let page = try await BangumiClient.shared.searchBooksPage(
                    keyword: keyword,
                    preferSeries: true,
                    offset: offset
                )
                guard !Task.isCancelled else { return }
                let existingIDs = Set(results.map(\.id))
                let appended = page.items.filter { !existingIDs.contains($0.id) }
                results.append(contentsOf: appended)
                totalCount = max(page.total, results.count)
                nextOffset = page.nextOffset
                hasMore = page.hasMore && !page.items.isEmpty
                isLoadingMore = false
            } catch {
                guard !Task.isCancelled else { return }
                isLoadingMore = false
            }
        }
    }
}

private struct BangumiFolderApplyView: View {
    let subject: BangumiSubjectSummary
    let currentDraft: FolderMetadataDraft
    let folderBookCount: Int
    let unscrapedBookCount: Int
    let onConfirm: (FolderMetadataDraft, Bool, String) -> Void

    @State private var detail: BangumiSubjectDetail?
    @State private var isLoading = true
    @State private var errorMessage: String?
    @State private var isApplying = false

    @State private var applySummary = true
    @State private var applyAuthor = false
    @State private var applyPublisher = false
    @State private var applyPlatformAndScore = true
    @State private var applyName = false
    @State private var alsoScrapeBooks = false

    private var hasAnySelection: Bool {
        guard let detail else { return false }
        return alsoScrapeBooks
            || (applySummary && detail.summary != nil)
            || (applyAuthor && detail.author != nil)
            || (applyPublisher && detail.publisher != nil)
            || (applyPlatformAndScore && (detail.platform != nil || (detail.score ?? 0) > 0))
            || (applyName && !detail.displayTitle.isEmpty)
    }

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在拉取系列详情…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, detail == nil {
                ContentUnavailableView {
                    Label("加载详情失败", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") { Task { await loadDetail() } }
                        .buttonStyle(.borderedProminent)
                }
            } else if let detail {
                Form {
                    Section {
                        HStack(alignment: .top, spacing: 14) {
                            AsyncImage(url: detail.coverURL ?? subject.imageURL) { phase in
                                switch phase {
                                case .success(let image):
                                    image.resizable().scaledToFill()
                                default:
                                    Color(.secondarySystemFill)
                                }
                            }
                            .frame(width: 72, height: 102)
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                            VStack(alignment: .leading, spacing: 5) {
                                Text(detail.displayTitle)
                                    .font(.headline)
                                if !detail.originalTitle.isEmpty, detail.originalTitle != detail.displayTitle {
                                    Text(detail.originalTitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                HStack(spacing: 6) {
                                    if let platform = detail.platform {
                                        Text(platform)
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                                            .foregroundStyle(Color.accentColor)
                                    }
                                    if detail.isSeries {
                                        Text(detail.volumeCount.map { "系列 · \($0)卷" } ?? "系列")
                                            .font(.caption2.weight(.medium))
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Color.indigo.opacity(0.14), in: Capsule())
                                            .foregroundStyle(.indigo)
                                    }
                                    if let score = detail.score, score > 0 {
                                        Label(String(format: "%.1f", score), systemImage: "star.fill")
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.orange)
                                    }
                                }
                                if let author = detail.author {
                                    Text(author)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }

                    Section {
                        if let summary = detail.summary {
                            fieldToggle("系列简介", preview: summary, lineLimit: 4, isOn: $applySummary)
                        }
                        if let author = detail.author {
                            fieldToggle("作者", preview: author, isOn: $applyAuthor)
                        }
                        if let publisher = detail.publisher {
                            fieldToggle("出版社", preview: publisher, isOn: $applyPublisher)
                        }
                        if detail.platform != nil || (detail.score ?? 0) > 0 {
                            let metaPreview = [
                                detail.platform,
                                (detail.score ?? 0) > 0 ? String(format: "Bangumi %.1f 分", detail.score ?? 0) : nil
                            ].compactMap { $0 }.joined(separator: " · ")
                            fieldToggle("类型与评分", preview: metaPreview, isOn: $applyPlatformAndScore)
                        }
                        if !detail.displayTitle.isEmpty {
                            fieldToggle("系列名称", preview: detail.displayTitle, isOn: $applyName)
                        }
                    } header: {
                        Text("勾选要写入系列的字段")
                    } footer: {
                        Text("默认不覆盖已有文件夹名称，同时自动关联该系列主条目 ID。")
                    }

                    if folderBookCount > 0 {
                        Section {
                            Toggle(isOn: $alsoScrapeBooks) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("同步按此系列匹配文件夹内单行本")
                                        .font(.subheadline.weight(.medium))
                                    Text(unscrapedBookCount > 0
                                         ? "应用后立即按「\(detail.displayTitle)」的 Bangumi 单行本列表按卷号匹配 \(unscrapedBookCount) 本未刮削书籍，不受本地译名差异影响。"
                                         : "文件夹内 \(folderBookCount) 本书均已刮削；开启后将按「\(detail.displayTitle)」重新匹配补齐。")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        } header: {
                            Text("联动匹配书籍")
                        }
                    }
                }
            }
        }
        .navigationTitle("确认系列信息")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(alsoScrapeBooks ? "应用并匹配" : "应用") { applySelection() }
                    .fontWeight(.semibold)
                    .disabled(!hasAnySelection || isLoading || isApplying)
            }
        }
        .task(id: subject.id) {
            await loadDetail()
        }
    }

    private func fieldToggle(_ title: String, preview: String, lineLimit: Int = 2, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                Text(preview)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(lineLimit)
            }
        }
    }

    private func loadDetail() async {
        isLoading = true
        errorMessage = nil
        do {
            let fetched = try await BangumiClient.shared.fetchDetail(id: subject.id)
            detail = fetched
            applySummary = fetched.summary != nil
            // CR-406：默认不覆盖本地已有的作者/出版社，只在本地为空时勾选。
            applyAuthor = fetched.author != nil && currentDraft.author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            applyPublisher = fetched.publisher != nil && currentDraft.publisher.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            applyPlatformAndScore = fetched.platform != nil || (fetched.score ?? 0) > 0
            applyName = currentDraft.trimmedName.isEmpty && !fetched.displayTitle.isEmpty
            alsoScrapeBooks = unscrapedBookCount > 0
            isLoading = false
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func applySelection() {
        guard let detail, !isApplying else { return }
        isApplying = true
        defer { isApplying = false }
        var next = currentDraft
        if applySummary, let summary = detail.summary { next.summary = summary }
        if applyAuthor, let author = detail.author { next.author = author }
        if applyPublisher, let publisher = detail.publisher { next.publisher = publisher }
        if applyPlatformAndScore {
            if let platform = detail.platform { next.platform = platform }
            if let score = detail.score, score > 0 { next.bangumiScore = score }
        }
        if applyName, !detail.displayTitle.isEmpty { next.name = detail.displayTitle }
        next.bangumiSubjectID = detail.id
        let seriesName = detail.displayTitle.isEmpty ? subject.displayTitle : detail.displayTitle
        onConfirm(next, alsoScrapeBooks, seriesName)
    }
}

/// 批量刮削弹窗：统一服务「系列文件夹内批量刮削全部单行本」与「设置内整库一键刮削未刮削书籍」。
struct BangumiBatchScrapeSheet: View {
    enum Mode {
        case folder(
            folderID: UUID,
            folderName: String,
            totalBooks: Int,
            unscrapedBooks: Int,
            folderHasMetadata: Bool
        )
        case library(
            totalBooks: Int,
            unscrapedBooks: Int,
            totalFolders: Int,
            unscrapedFolders: Int
        )

        var navigationTitle: String {
            switch self {
            case .folder: return "批量刮削单行本"
            case .library: return "整库批量刮削"
            }
        }
    }

    let mode: Mode
    let autoStart: Bool
    let seriesDisplayName: String?

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @StateObject private var controller = BangumiBatchScrapeController()
    @State private var skipScraped: Bool
    @State private var includeFolders = true

    init(
        mode: Mode,
        autoStart: Bool = false,
        skipScrapedInitially: Bool = true,
        seriesDisplayName: String? = nil
    ) {
        self.mode = mode
        self.autoStart = autoStart
        self.seriesDisplayName = seriesDisplayName
        _skipScraped = State(initialValue: skipScrapedInitially)
    }

    private var pendingCount: Int {
        switch mode {
        case .folder(_, _, let totalBooks, let unscrapedBooks, let folderHasMetadata):
            let bookTargets = skipScraped ? unscrapedBooks : totalBooks
            let folderTarget = folderHasMetadata ? 0 : 1
            return bookTargets + folderTarget
        case .library(let totalBooks, let unscrapedBooks, let totalFolders, let unscrapedFolders):
            let bookTargets = skipScraped ? unscrapedBooks : totalBooks
            let folderTargets = includeFolders ? (skipScraped ? unscrapedFolders : totalFolders) : 0
            return bookTargets + folderTargets
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                switch controller.phase {
                case .idle:
                    idleContent
                case .running:
                    runningContent
                case .completed, .cancelled:
                    summaryContent
                case .failed(let message):
                    Section {
                        ContentUnavailableView {
                            Label("刮削失败", systemImage: "exclamationmark.triangle")
                        } description: {
                            Text(message)
                        } actions: {
                            Button("重试") { startScraping() }
                                .buttonStyle(.borderedProminent)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
            .navigationTitle(mode.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(controller.isRunning)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if controller.isRunning {
                        Button("停止", role: .destructive) {
                            controller.cancel()
                        }
                    } else {
                        Button("关闭") { dismiss() }
                    }
                }
            }
        }
        .presentationDragIndicator(.visible)
        .onAppear {
            if autoStart && controller.phase == .idle {
                startScraping()
            }
        }
        .onDisappear {
            if controller.isRunning {
                controller.cancel()
            }
        }
    }

    @ViewBuilder
    private var idleContent: some View {
        Section {
            switch mode {
            case .folder(_, let folderName, let totalBooks, let unscrapedBooks, let folderHasMetadata):
                LabeledContent("目标系列", value: folderName)
                LabeledContent("书籍总数", value: "\(totalBooks) 本")
                LabeledContent("待刮削书籍", value: "\(unscrapedBooks) 本")
                LabeledContent("系列信息", value: folderHasMetadata ? "已刮削" : "将自动补齐")
            case .library(let totalBooks, let unscrapedBooks, let totalFolders, let unscrapedFolders):
                LabeledContent("书库书籍总数", value: "\(totalBooks) 本")
                LabeledContent("未刮削书籍", value: "\(unscrapedBooks) 本")
                if totalFolders > 0 {
                    LabeledContent("未刮削系列文件夹", value: "\(unscrapedFolders) / \(totalFolders) 个")
                }
            }
        } header: {
            Text("刮削范围")
        }

        Section {
            Toggle("跳过已刮削过的书籍", isOn: $skipScraped)
            if case .library(_, _, let totalFolders, _) = mode, totalFolders > 0 {
                Toggle("同时刮削系列文件夹信息", isOn: $includeFolders)
            }
        } header: {
            Text("选项")
        } footer: {
            Text("通过 Bangumi 公开接口自动匹配系列与各卷单行本，仅补充空白简介、作者、出版社、出版日期与 ISBN，不会覆盖本地书名和已有封面。")
        }

        Section {
            Button {
                startScraping()
            } label: {
                HStack {
                    Spacer()
                    Label(
                        pendingCount > 0 ? "开始刮削（待处理 \(pendingCount) 项）" : "全部内容均已刮削",
                        systemImage: "sparkles"
                    )
                    .font(.body.weight(.semibold))
                    Spacer()
                }
                .padding(.vertical, 2)
            }
            .disabled(pendingCount == 0)
        }
    }

    @ViewBuilder
    private var runningContent: some View {
        Section {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("正在从 Bangumi 刮削…")
                        .font(.headline)
                    Spacer()
                    Text("\(controller.processedCount) / \(max(controller.totalCount, 1))")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }

                ProgressView(value: controller.progress)
                    .progressViewStyle(.linear)

                if !controller.currentItemTitle.isEmpty {
                    Text(controller.currentItemTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, 6)
        }

        Section("实时统计") {
            if controller.updatedFoldersCount > 0 {
                LabeledContent("已更新系列", value: "\(controller.updatedFoldersCount) 个")
            }
            LabeledContent("已更新书籍", value: "\(controller.updatedBooksCount) 本")
            LabeledContent("已跳过", value: "\(controller.skippedCount) 项")
            if controller.pendingManualCount > 0 {
                LabeledContent("待人工确认", value: "\(controller.pendingManualCount) 项")
            }
            if controller.networkFailureCount > 0 {
                LabeledContent("网络/限流失败", value: "\(controller.networkFailureCount) 项")
            }
            if controller.storageFailureCount > 0 {
                LabeledContent("保存失败", value: "\(controller.storageFailureCount) 项")
            }
        }
    }

    @ViewBuilder
    private var summaryContent: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: controller.phase == .cancelled ? "pause.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(controller.phase == .cancelled ? .orange : .green)
                Text(controller.phase == .cancelled ? "批量刮削已停止" : "批量刮削完成")
                    .font(.headline)
                Text(summarySubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }

        Section("结果明细") {
            if controller.updatedFoldersCount > 0 {
                LabeledContent("成功更新系列", value: "\(controller.updatedFoldersCount) 个")
            }
            LabeledContent("成功更新书籍", value: "\(controller.updatedBooksCount) 本")
            LabeledContent("已跳过（已刮削）", value: "\(controller.skippedCount) 项")
            if controller.pendingManualCount > 0 {
                LabeledContent("待人工确认", value: "\(controller.pendingManualCount) 项")
            }
            if controller.notFoundCount > 0 {
                LabeledContent("未找到精确匹配", value: "\(controller.notFoundCount) 项")
            }
            if controller.networkFailureCount > 0 {
                LabeledContent("网络/限流失败", value: "\(controller.networkFailureCount) 项")
            }
            if controller.storageFailureCount > 0 {
                LabeledContent("保存失败", value: "\(controller.storageFailureCount) 项")
            }
        }

        if !controller.unmatchedItems.isEmpty {
            Section {
                DisclosureGroup("查看未匹配项（\(controller.unmatchedItems.count)）") {
                    ForEach(controller.unmatchedItems, id: \.self) { title in
                        Text(title)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("未自动匹配的书籍可在书籍详情页点击「Bangumi 刮削」，手动输入关键词或粘贴 Bangumi 链接精准匹配。")
            }
        }

        Section {
            Button("完成") { dismiss() }
                .frame(maxWidth: .infinity)
                .fontWeight(.semibold)
        }
    }

    private var summarySubtitle: String {
        if controller.updatedBooksCount == 0 && controller.updatedFoldersCount == 0 {
            return controller.skippedCount > 0
                ? "所有目标内容都已刮削过，未做重复修改。"
                : "未找到可写入的匹配条目，可尝试手动搜索或粘贴链接。"
        }
        var parts: [String] = []
        if controller.updatedFoldersCount > 0 {
            parts.append("更新 \(controller.updatedFoldersCount) 个系列")
        }
        if controller.updatedBooksCount > 0 {
            parts.append("更新 \(controller.updatedBooksCount) 本书")
        }
        if controller.skippedCount > 0 {
            parts.append("跳过 \(controller.skippedCount) 项")
        }
        return parts.joined(separator: "，") + "。"
    }

    private func startScraping() {
        switch mode {
        case .folder(let folderID, _, _, _, _):
            controller.startFolderBatch(
                folderID: folderID,
                skipScraped: skipScraped,
                preferredSeriesName: seriesDisplayName,
                container: context.container
            )
        case .library:
            controller.startLibraryBatch(
                includeFolders: includeFolders,
                skipScraped: skipScraped,
                container: context.container
            )
        }
    }
}
