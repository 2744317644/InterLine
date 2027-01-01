import SwiftData
import SwiftUI
import InterLineCore
import RemoteSources

/// Bangumi 元数据刮削弹窗：若书籍所属文件夹已关联 Bangumi 系列，自动直连该系列单行本列表并置顶匹配卷号（规避译名差异）；也支持手动搜索或直接粘贴 Bangumi 链接/ID。
struct BangumiScraperSheet: View {
    let initialQuery: String
    let currentDraft: BookMetadataDraft
    let hasExistingCover: Bool
    let parentFolderID: UUID?
    let onApply: (BookMetadataDraft) -> Void

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var query: String
    @State private var results: [BangumiSubjectSummary] = []
    @State private var totalCount = 0
    @State private var nextOffset = 0
    @State private var hasMore = false
    @State private var isLoadingMore = false
    @State private var activeSearchKeyword = ""
    @State private var linkedSeriesName: String?
    @State private var isShowingLinkedSeries = false
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?
    @State private var isApplyBusy = false

    init(
        initialQuery: String,
        currentDraft: BookMetadataDraft,
        hasExistingCover: Bool,
        parentFolderID: UUID? = nil,
        onApply: @escaping (BookMetadataDraft) -> Void
    ) {
        self.initialQuery = initialQuery
        self.currentDraft = currentDraft
        self.hasExistingCover = hasExistingCover
        self.parentFolderID = parentFolderID
        self.onApply = onApply
        _query = State(initialValue: BangumiQueryNormalizer.initialSearchQuery(from: initialQuery))
    }

    private var activeVolumeHint: Int? {
        BangumiQueryNormalizer.extractVolumeNumber(from: query)
            ?? BangumiQueryNormalizer.extractVolumeNumber(from: initialQuery)
    }

    private func resolveLinkedFolder() -> BookFolder? {
        guard let parentFolderID else { return nil }
        return (try? context.fetch(FetchDescriptor<BookFolder>()))?
            .first { $0.id == parentFolderID && $0.bangumiSubjectID != nil }
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Bangumi 刮削")
                .navigationBarTitleDisplayMode(.inline)
                .searchable(
                    text: $query,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: "书名、卷号或 Bangumi 链接/ID"
                )
                .onSubmit(of: .search) {
                    runSearch(query)
                }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { dismiss() }
                            .disabled(isApplyBusy)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("搜索") { runSearch(query) }
                            .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSearching)
                    }
                }
                .navigationDestination(for: BangumiSubjectSummary.self) { subject in
                    BangumiApplyView(
                        subject: subject,
                        preferredVolume: activeVolumeHint,
                        isApplying: $isApplyBusy,
                        currentDraft: currentDraft,
                        hasExistingCover: hasExistingCover
                    ) { updatedDraft in
                        onApply(updatedDraft)
                        dismiss()
                    }
                }
        }
        .presentationDragIndicator(.visible)
        .onAppear {
            guard !hasSearched else { return }
            if let folder = resolveLinkedFolder(), let seriesID = folder.bangumiSubjectID {
                loadLinkedSeriesVolumes(
                    seriesID: seriesID,
                    folderName: folder.name,
                    platform: folder.trimmedPlatform ?? ""
                )
            } else {
                runSearch(query)
            }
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

    @ViewBuilder
    private var content: some View {
        if isSearching && results.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text(linkedSeriesName != nil ? "正在加载所属系列单行本…" : "正在从 Bangumi 检索…")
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
                "未找到匹配条目",
                systemImage: "magnifyingglass",
                description: Text("可尝试输入「书名 + 卷号」、改用原版日文书名，或直接粘贴 Bangumi 条目链接。")
            )
        } else {
            List {
                Section {
                    ForEach(results) { item in
                        NavigationLink(value: item) {
                            BangumiResultRow(item: item, matchedVolume: activeVolumeHint)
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
                    if isShowingLinkedSeries, let linkedSeriesName {
                        Text("所属系列「\(linkedSeriesName)」单行本（共 \(results.count) 卷）")
                    } else {
                        Text(totalCount > results.count
                             ? "匹配结果（已显示 \(results.count) / 共 \(totalCount)）"
                             : "匹配结果（\(results.count)）")
                    }
                } footer: {
                    if isShowingLinkedSeries {
                        Text("已直接读取文件夹关联的 Bangumi 系列单行本并置顶匹配卷号，不受本地译名差异影响；如需检索其他条目可在上方搜索。")
                    } else {
                        Text("支持按「书名 + 卷号」自动展开系列单行本，或直接粘贴 bgm.tv / chii.in 条目链接精准定位。")
                    }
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

    private func loadLinkedSeriesVolumes(seriesID: Int, folderName: String, platform: String) {
        searchTask?.cancel()
        isSearching = true
        isLoadingMore = false
        errorMessage = nil
        linkedSeriesName = folderName
        isShowingLinkedSeries = true
        let volumeHint = activeVolumeHint

        searchTask = Task {
            do {
                let volumes = try await BangumiClient.shared.fetchSeriesVolumes(
                    seriesID: seriesID,
                    inheritedPlatform: platform,
                    preferredVolume: volumeHint
                )
                guard !Task.isCancelled else { return }
                if !volumes.isEmpty {
                    results = volumes
                    totalCount = volumes.count
                    nextOffset = volumes.count
                    hasMore = false
                    hasSearched = true
                    isSearching = false
                } else {
                    isShowingLinkedSeries = false
                    runSearch(query)
                }
            } catch {
                guard !Task.isCancelled else { return }
                isShowingLinkedSeries = false
                runSearch(query)
            }
        }
    }

    private func runSearch(_ keyword: String) {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        searchTask?.cancel()
        isSearching = true
        isLoadingMore = false
        isShowingLinkedSeries = false
        errorMessage = nil
        activeSearchKeyword = trimmed

        searchTask = Task {
            do {
                let page = try await BangumiClient.shared.searchBooksPage(keyword: trimmed, offset: 0)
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
                let page = try await BangumiClient.shared.searchBooksPage(keyword: keyword, offset: offset)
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

struct BangumiResultRow: View {
    let item: BangumiSubjectSummary
    let matchedVolume: Int?

    private var isExactVolumeMatch: Bool {
        guard let matchedVolume, !item.isSeries, let vol = item.volumeNumber else { return false }
        return vol == matchedVolume
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            AsyncImage(url: item.imageURL) { phase in
                switch phase {
                case .success(let image):
                    image
                        .resizable()
                        .scaledToFill()
                case .failure:
                    coverPlaceholder
                default:
                    coverPlaceholder
                }
            }
            .frame(width: 50, height: 70)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            )

            VStack(alignment: .leading, spacing: 4) {
                Text(item.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                if let secondary = item.secondaryTitle {
                    Text(secondary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    if !item.platform.isEmpty {
                        tagBadge(item.platform, tint: .accentColor)
                    }
                    if item.isSeries {
                        let label = item.volumeCount.map { "系列 · \($0)卷" } ?? "系列"
                        tagBadge(label, tint: .indigo)
                    } else if isExactVolumeMatch, let vol = item.volumeNumber {
                        tagBadge("匹配第 \(vol) 卷", tint: .green)
                    } else if let relation = item.relationLabel, !relation.isEmpty {
                        tagBadge(relation, tint: .secondary)
                    }
                    if let score = item.score, score > 0 {
                        Label(String(format: "%.1f", score), systemImage: "star.fill")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                    if !item.date.isEmpty {
                        Text(item.date)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }

                if !item.summary.isEmpty {
                    Text(item.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .padding(.top, 1)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private func tagBadge(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
            .foregroundStyle(tint)
    }

    private var coverPlaceholder: some View {
        ZStack {
            Color(.secondarySystemFill)
            Image(systemName: "book.closed")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// 选中条目后的字段确认页：拉取完整详情，若为系列主条目或同系列存在其他单行本，提供一键切换入口。
private struct BangumiApplyView: View {
    let subject: BangumiSubjectSummary
    let preferredVolume: Int?
    @Binding var isApplying: Bool
    let currentDraft: BookMetadataDraft
    let hasExistingCover: Bool
    let onConfirm: (BookMetadataDraft) -> Void

    @State private var detail: BangumiSubjectDetail?
    @State private var relatedVolumes: [BangumiSubjectSummary] = []
    @State private var isLoading = true
    @State private var applyTask: Task<Void, Never>?
    @State private var errorMessage: String?

    @State private var applySummary = true
    @State private var applyAuthor = false
    @State private var applyPublisher = false
    @State private var applyPublishDate = false
    @State private var applyISBN = false
    @State private var applySeriesIndex = false
    @State private var applySubjects = false
    @State private var applyTitle = false
    @State private var applyCover = false

    private var hasAnySelection: Bool {
        guard let detail else { return false }
        return (applySummary && detail.summary != nil)
            || (applyAuthor && detail.author != nil)
            || (applyPublisher && detail.publisher != nil)
            || (applyPublishDate && detail.publishDate != nil)
            || (applyISBN && detail.isbn != nil)
            || (applySeriesIndex && detail.volumeIndexText != nil)
            || (applySubjects && detail.subjectsText != nil)
            || (applyTitle && !detail.displayTitle.isEmpty)
            || (applyCover && detail.coverURL != nil)
    }

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在拉取条目详情…")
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

                    if !relatedVolumes.isEmpty {
                        Section {
                            NavigationLink {
                                BangumiVolumePickerView(
                                    seriesTitle: detail.displayTitle,
                                    volumes: relatedVolumes,
                                    preferredVolume: preferredVolume
                                )
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(detail.isSeries ? "选择该系列的单行本" : "切换同系列其他单行本")
                                            .font(.subheadline.weight(.medium))
                                        Text(
                                            detail.isSeries
                                                ? "当前为系列主条目，共 \(relatedVolumes.count) 卷单行本可选"
                                                : "同系列还有 \(relatedVolumes.count) 卷单行本可选"
                                        )
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: "books.vertical")
                                        .foregroundStyle(Color.accentColor)
                                }
                            }
                        }
                    }

                    Section {
                        if let summary = detail.summary {
                            fieldToggle("简介", preview: summary, lineLimit: 4, isOn: $applySummary)
                        }
                        if let author = detail.author {
                            fieldToggle("作者", preview: author, isOn: $applyAuthor)
                        }
                        if let publisher = detail.publisher {
                            fieldToggle("出版社", preview: publisher, isOn: $applyPublisher)
                        }
                        if let publishDate = detail.publishDate {
                            fieldToggle("出版日期", preview: publishDate, isOn: $applyPublishDate)
                        }
                        if let isbn = detail.isbn {
                            fieldToggle("ISBN", preview: isbn, isOn: $applyISBN)
                        }
                        if let vol = detail.volumeIndexText {
                            fieldToggle("系列卷号", preview: "第 \(vol) 卷", isOn: $applySeriesIndex)
                        }
                        if let subjectsText = detail.subjectsText {
                            fieldToggle("标签分类", preview: subjectsText, isOn: $applySubjects)
                        }
                        if !detail.displayTitle.isEmpty {
                            fieldToggle("书名", preview: detail.displayTitle, isOn: $applyTitle)
                        }
                        if detail.coverURL != nil {
                            Toggle(isOn: $applyCover) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("封面图片")
                                    Text(hasExistingCover ? "将替换当前本地封面" : "当前缺少封面，建议开启")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    } header: {
                        Text("勾选要写入的字段")
                    } footer: {
                        Text("默认优先勾选简介与本地尚未填写的字段，避免误覆盖已有书名或本地高清封面。")
                    }
                }
            }
        }
        .navigationTitle("确认刮削内容")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if isApplying {
                    ProgressView()
                } else {
                    Button("应用") { applySelection() }
                        .fontWeight(.semibold)
                        .disabled(!hasAnySelection || isLoading)
                }
            }
        }
        .alert("应用失败", isPresented: Binding(
            get: { errorMessage != nil && detail != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .task(id: subject.id) {
            await loadDetail()
        }
        .interactiveDismissDisabled(isApplying)
        .onDisappear {
            applyTask?.cancel()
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
            // 智能默认勾选：简介默认勾选，本地空白字段自动勾选，已有书名与封面默认不覆盖。
            applySummary = fetched.summary != nil
            applyAuthor = fetched.author != nil && currentDraft.trimmedAuthor.isEmpty
            applyPublisher = fetched.publisher != nil && BookMetadataDraft.clean(currentDraft.publisher) == nil
            applyPublishDate = fetched.publishDate != nil && BookMetadataDraft.clean(currentDraft.publishDate) == nil
            applyISBN = fetched.isbn != nil && BookMetadataDraft.clean(currentDraft.isbn) == nil
            applySeriesIndex = fetched.volumeIndexText != nil && BookMetadataDraft.clean(currentDraft.seriesIndex) == nil
            applySubjects = fetched.subjectsText != nil && BookMetadataDraft.normalizedSubjects(currentDraft.subjects) == nil
            applyTitle = currentDraft.trimmedTitle.isEmpty && !fetched.displayTitle.isEmpty
            applyCover = !hasExistingCover && fetched.coverURL != nil
            isLoading = false

            let inheritedPlatform = fetched.platform ?? subject.platform
            let volumes = await BangumiClient.shared.fetchAvailableVolumes(
                for: subject.id,
                inheritedPlatform: inheritedPlatform
            )
            guard !Task.isCancelled else { return }
            relatedVolumes = volumes
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func applySelection() {
        guard let detail, !isApplying else { return }
        isApplying = true
        errorMessage = nil
        applyTask = Task { @MainActor in
            defer {
                isApplying = false
                applyTask = nil
            }
            var next = currentDraft
            if applySummary, let summary = detail.summary { next.summary = summary }
            if applyAuthor, let author = detail.author { next.author = author }
            if applyPublisher, let publisher = detail.publisher { next.publisher = publisher }
            if applyPublishDate, let publishDate = detail.publishDate { next.publishDate = publishDate }
            if applyISBN, let isbn = detail.isbn { next.isbn = isbn }
            if applySeriesIndex, let vol = detail.volumeIndexText { next.seriesIndex = vol }
            if applySubjects, let subjectsText = detail.subjectsText { next.subjects = subjectsText }
            if applyTitle, !detail.displayTitle.isEmpty { next.title = detail.displayTitle }
            next.bangumiSubjectID = detail.id

            if applyCover, let coverURL = detail.coverURL {
                do {
                    next.coverData = try await BangumiClient.shared.downloadCover(from: coverURL)
                } catch {
                    if !Task.isCancelled {
                        errorMessage = error.localizedDescription
                    }
                    return
                }
            }
            // 视图已关闭或任务被取消时丢弃结果，避免迟到写库/覆盖编辑器草稿。
            guard !Task.isCancelled else { return }
            onConfirm(next)
        }
    }
}

/// 同系列单行本选择列表：按卷号升序展示，点击任意单行本通过上层 NavigationStack 跳转到详情确认页。
private struct BangumiVolumePickerView: View {
    let seriesTitle: String
    let volumes: [BangumiSubjectSummary]
    let preferredVolume: Int?

    var body: some View {
        List {
            Section {
                ForEach(volumes) { volume in
                    NavigationLink(value: volume) {
                        BangumiResultRow(item: volume, matchedVolume: preferredVolume)
                    }
                }
            } header: {
                Text("\(seriesTitle) · 共 \(volumes.count) 卷")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("选择单行本")
        .navigationBarTitleDisplayMode(.inline)
    }
}
