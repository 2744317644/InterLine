import Combine
import Foundation
import SwiftData
import InterLineCore

/// 批量刮削的纯匹配与合并逻辑（独立抽取以便单元测试）。
public enum BangumiVolumeMatcher {
    private static let specialVolumeMarkers = [
        "sss", "short", "短篇", "番外", "外传", "画集", "设定", "公式", "指南", "ex", "sp", "extra", "bonus"
    ]

    /// 将系列的「单行本」列表整理为 `卷号 -> 条目` 映射；
    /// 若 Bangumi 第 1 卷标题未显式标注 `(1)`，自动将最早 ID 且非番外/短篇的无编号单行本归为第 1 卷。
    public static func resolveVolumeMap(from volumes: [BangumiSubjectSummary]) -> [Int: BangumiSubjectSummary] {
        var map: [Int: BangumiSubjectSummary] = [:]
        for volume in volumes {
            if let number = volume.volumeNumber, map[number] == nil {
                map[number] = volume
            }
        }
        if map[1] == nil {
            let unnumbered = volumes
                .filter { $0.volumeNumber == nil && !isSpecialVolume($0) }
                .sorted { $0.id < $1.id }
            if let first = unnumbered.first {
                map[1] = first
            }
        }
        return map
    }

    /// 在已知系列的单行本列表中为本地一本书寻找最佳匹配：
    /// 1. 书名带明确卷号 → 精确匹配对应卷号；
    /// 2. 书名无卷号但含番外/短篇标识（如 `SSS`、`安可短篇集`）→ 匹配标题重合度最高的无编号单行本；
    /// 3. 书名无卷号且与系列名一致，同文件夹内没有其他显式第 1 卷 → 自动匹配第 1 卷。
    public static func matchBook(
        title: String,
        in volumes: [BangumiSubjectSummary],
        seriesTitle: String,
        siblingTitles: [String]
    ) -> BangumiSubjectSummary? {
        guard !volumes.isEmpty else { return nil }
        let volumeMap = resolveVolumeMap(from: volumes)

        if let targetVolume = BangumiQueryNormalizer.extractVolumeNumber(from: title) {
            return volumeMap[targetVolume]
        }

        // 无卷号时先尝试匹配特殊单行本（例如 "败犬女主太多了！ SSS" / "安可短篇集"）
        // 同时考虑文件夹名与同文件夹内书籍的公共基础名（例如文件夹已改名为「青之箱」，而书名仍叫「青春之箱 番外」）
        let normalizedTitle = canonicalText(title)
        let normalizedSeries = canonicalText(BangumiQueryNormalizer.normalizedQuery(from: seriesTitle))
        let siblingCommonBase = commonCanonicalBase(from: siblingTitles)
        let candidatePrefixes = [normalizedSeries, siblingCommonBase]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        let unnumberedVolumes = volumes.filter { $0.volumeNumber == nil }

        if !normalizedTitle.isEmpty {
            for prefix in candidatePrefixes {
                let distinctiveSuffix = normalizedTitle.replacingOccurrences(of: prefix, with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !distinctiveSuffix.isEmpty, distinctiveSuffix != normalizedTitle {
                    if let specialMatch = unnumberedVolumes.first(where: { item in
                        canonicalText(item.nameCN).contains(distinctiveSuffix)
                            || canonicalText(item.name).contains(distinctiveSuffix)
                    }) {
                        return specialMatch
                    }
                }
            }
        }

        // 若本地书名就是系列基础名（如《败犬女主太多了！》或《青春之箱》无 "01" 后缀），
        // 且同文件夹中没有其他书声明自己是第 1 卷，则归为第 1 卷（即使文件夹已重命名为 Bangumi 正式译名「青之箱」也能命中）
        let bookBase = canonicalText(BangumiQueryNormalizer.normalizedQuery(from: title))
        let anotherClaimsVol1 = siblingTitles.contains { sibling in
            sibling != title && BangumiQueryNormalizer.extractVolumeNumber(from: sibling) == 1
        }
        if !anotherClaimsVol1, !bookBase.isEmpty {
            let matchesKnownBase = candidatePrefixes.contains { prefix in
                bookBase == prefix || bookBase.contains(prefix) || prefix.contains(bookBase)
            }
            if matchesKnownBase {
                return volumeMap[1]
            }
        }

        return nil
    }

    private static func commonCanonicalBase(from titles: [String]) -> String? {
        var counts: [String: Int] = [:]
        for title in titles {
            let base = canonicalText(BangumiQueryNormalizer.normalizedQuery(from: title))
            guard !base.isEmpty else { continue }
            counts[base, default: 0] += 1
        }
        guard let top = counts.max(by: { $0.value < $1.value }), top.value >= 2 else {
            return nil
        }
        return top.key
    }

    /// 按分区类型（书库 vs 漫画）从候选列表中挑选最合适的系列主条目。
    public static func pickBestSeries(
        from candidates: [BangumiSubjectSummary],
        contentKind: String
    ) -> BangumiSubjectSummary? {
        guard !candidates.isEmpty else { return nil }
        let ranked = BangumiClient.rankSeriesFirst(candidates)
        let seriesOnly = ranked.filter { $0.isSeries || ($0.volumeCount ?? 0) > 0 }
        let pool = seriesOnly.isEmpty ? ranked : seriesOnly

        if let platformMatch = pool.first(where: { matchesContentKind($0.platform, contentKind: contentKind) }) {
            return platformMatch
        }
        return pool.first
    }

    /// 从独立搜索结果中为单本书挑选高置信度匹配（若书名带卷号则要求精确卷号一致，避免误写入第 1 卷）。
    public static func pickBestStandaloneMatch(
        for title: String,
        contentKind: String,
        candidates: [BangumiSubjectSummary]
    ) -> BangumiSubjectSummary? {
        guard !candidates.isEmpty else { return nil }
        let preferredPlatform = candidates.filter { matchesContentKind($0.platform, contentKind: contentKind) }
        let ordered = preferredPlatform + candidates.filter { !matchesContentKind($0.platform, contentKind: contentKind) }

        if let targetVolume = BangumiQueryNormalizer.extractVolumeNumber(from: title) {
            return ordered.first { !$0.isSeries && $0.volumeNumber == targetVolume }
        }
        return ordered.first
    }

    /// 合并单本书籍草稿：只补空字段、不覆盖本地书名与已有高清封面，并记录 Bangumi 条目 ID。
    public static func mergeBookDraft(
        existing: BookMetadataDraft,
        detail: BangumiSubjectDetail,
        fallbackSeriesName: String?,
        hasExistingCover: Bool,
        downloadedCover: Data?
    ) -> BookMetadataDraft {
        var next = existing
        if BookMetadataDraft.clean(next.summary) == nil, let summary = detail.summary {
            next.summary = summary
        }
        if next.trimmedAuthor.isEmpty, let author = detail.author {
            next.author = author
        }
        if BookMetadataDraft.clean(next.publisher) == nil, let publisher = detail.publisher {
            next.publisher = publisher
        }
        if BookMetadataDraft.clean(next.publishDate) == nil, let publishDate = detail.publishDate {
            next.publishDate = publishDate
        }
        if BookMetadataDraft.clean(next.isbn) == nil, let isbn = detail.isbn {
            next.isbn = isbn
        }
        if BookMetadataDraft.clean(next.series) == nil,
           let fallbackSeriesName,
           let cleanSeries = BookMetadataDraft.clean(fallbackSeriesName) {
            next.series = cleanSeries
        }
        if BookMetadataDraft.clean(next.seriesIndex) == nil {
            if let vol = detail.volumeIndexText {
                next.seriesIndex = vol
            } else if let localVol = BangumiQueryNormalizer.extractVolumeNumber(from: existing.title) {
                next.seriesIndex = String(localVol)
            }
        }
        if BookMetadataDraft.normalizedSubjects(next.subjects) == nil,
           let subjectsText = detail.subjectsText {
            next.subjects = subjectsText
        }
        if !hasExistingCover, let downloadedCover {
            next.coverData = downloadedCover
        }
        next.bangumiSubjectID = detail.id
        return next
    }

    /// 合并文件夹（系列）草稿：不覆盖本地文件夹名称，仅补齐缺失字段并记录系列主条目 ID。
    public static func mergeFolderDraft(
        existing: FolderMetadataDraft,
        detail: BangumiSubjectDetail
    ) -> FolderMetadataDraft {
        var next = existing
        if BookMetadataDraft.clean(next.summary) == nil, let summary = detail.summary {
            next.summary = summary
        }
        if BookMetadataDraft.clean(next.author) == nil, let author = detail.author {
            next.author = author
        }
        if BookMetadataDraft.clean(next.publisher) == nil, let publisher = detail.publisher {
            next.publisher = publisher
        }
        if BookMetadataDraft.clean(next.platform) == nil, let platform = detail.platform {
            next.platform = platform
        }
        if (next.bangumiScore ?? 0) <= 0, let score = detail.score, score > 0 {
            next.bangumiScore = score
        }
        next.bangumiSubjectID = detail.id
        return next
    }

    public static func matchesContentKind(_ platform: String, contentKind: String) -> Bool {
        let lower = platform.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty else { return false }
        let isComicPlatform = lower.contains("漫画") || lower.contains("comic")
        return contentKind == "comic" ? isComicPlatform : !isComicPlatform
    }

    private static func isSpecialVolume(_ item: BangumiSubjectSummary) -> Bool {
        let combined = "\(item.name) \(item.nameCN)".lowercased()
        return specialVolumeMarkers.contains { combined.contains($0) }
    }

    private static func canonicalText(_ raw: String) -> String {
        let half = raw.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? raw
        return half
            .lowercased()
            .replacingOccurrences(of: #"[\s!！?？·\-–—_：:，,。.\(\)\[\]【】]+"#, with: "", options: .regularExpression)
    }
}

/// 批量刮削任务控制器：统一驱动「系列文件夹内批量刮削」与「设置内整库一键刮削」，内置节流、系列缓存、429 退避与可随时取消。
@MainActor
public final class BangumiBatchScrapeController: ObservableObject {
    public enum Phase: Equatable {
        case idle
        case running
        case completed
        case cancelled
        case failed(String)
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var totalCount = 0
    @Published public private(set) var processedCount = 0
    @Published public private(set) var updatedBooksCount = 0
    @Published public private(set) var updatedFoldersCount = 0
    @Published public private(set) var skippedCount = 0
    @Published public private(set) var failedCount = 0
    @Published public private(set) var currentItemTitle = ""
    @Published public private(set) var unmatchedItems: [String] = []

    private var task: Task<Void, Never>?
    private var seriesVolumesCache: [Int: [BangumiSubjectSummary]] = [:]
    private var standaloneSearchCache: [String: [BangumiSubjectSummary]] = [:]

    public var isRunning: Bool { phase == .running }

    public var progress: Double {
        guard totalCount > 0 else { return 0 }
        return min(max(Double(processedCount) / Double(totalCount), 0), 1)
    }

    public func cancel() {
        task?.cancel()
        if phase == .running {
            phase = .cancelled
        }
    }

    /// 批量刮削单个系列文件夹：自动关联/补齐系列信息，并按卷号逐本刮削文件夹内单行本。
    public func startFolderBatch(
        folderID: UUID,
        skipScraped: Bool,
        preferredSeriesName: String? = nil,
        container: ModelContainer
    ) {
        resetCounters()
        phase = .running
        task = Task { [weak self] in
            guard let self else { return }
            await self.runFolderBatch(
                folderID: folderID,
                skipScraped: skipScraped,
                preferredSeriesName: preferredSeriesName,
                container: container
            )
        }
    }

    /// 批量刮削整库：跳过已刮削过的书籍（及可选的系列文件夹），优先复用文件夹已关联的系列单行本列表。
    public func startLibraryBatch(
        includeFolders: Bool,
        skipScraped: Bool = true,
        container: ModelContainer
    ) {
        resetCounters()
        phase = .running
        task = Task { [weak self] in
            guard let self else { return }
            await self.runLibraryBatch(includeFolders: includeFolders, skipScraped: skipScraped, container: container)
        }
    }

    private func resetCounters() {
        task?.cancel()
        seriesVolumesCache.removeAll()
        standaloneSearchCache.removeAll()
        totalCount = 0
        processedCount = 0
        updatedBooksCount = 0
        updatedFoldersCount = 0
        skippedCount = 0
        failedCount = 0
        currentItemTitle = ""
        unmatchedItems = []
    }

    // MARK: - 文件夹批量刮削

    private func runFolderBatch(
        folderID: UUID,
        skipScraped: Bool,
        preferredSeriesName: String?,
        container: ModelContainer
    ) async {
        do {
            let context = ModelContext(container)
            guard let folder = try context.fetch(FetchDescriptor<BookFolder>()).first(where: { $0.id == folderID }) else {
                phase = .failed("未找到该系列文件夹。")
                return
            }
            let folderBooks = try context.fetch(FetchDescriptor<Book>())
                .filter { $0.folderID == folderID && $0.contentKind == folder.contentKind }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

            let folderName = folder.name
            let folderKind = folder.contentKind
            let existingSubjectID = folder.bangumiSubjectID
            let folderNeedsMetadata = !folder.hasScrapedMetadata
            let existingFolderDraft = FolderMetadataDraft(folder: folder)

            totalCount = folderBooks.count + (folderNeedsMetadata ? 1 : 0)

            // 1) 定位系列主条目 ID（若文件夹尚未刮削，先自动检索并写入系列信息）
            var seriesID = existingSubjectID
            var inheritedPlatform = folder.trimmedPlatform ?? ""
            var canonicalSeriesName = preferredSeriesName.flatMap(BookMetadataDraft.clean) ?? folderName

            if seriesID == nil {
                currentItemTitle = "定位系列：\(folderName)"
                let searchResults = try await throttledSearch(keyword: folderName, preferSeries: true)
                guard !Task.isCancelled else { phase = .cancelled; return }
                if let matchedSeries = BangumiVolumeMatcher.pickBestSeries(from: searchResults, contentKind: folderKind) {
                    seriesID = matchedSeries.id
                    if inheritedPlatform.isEmpty { inheritedPlatform = matchedSeries.platform }
                    if !matchedSeries.displayTitle.isEmpty {
                        canonicalSeriesName = matchedSeries.displayTitle
                    }
                }
            }

            if folderNeedsMetadata {
                if let resolvedID = seriesID {
                    currentItemTitle = "刮削系列：\(folderName)"
                    if let detail = try? await throttledFetchDetail(id: resolvedID) {
                        guard !Task.isCancelled else { phase = .cancelled; return }
                        let merged = BangumiVolumeMatcher.mergeFolderDraft(existing: existingFolderDraft, detail: detail)
                        try? FolderChanges.updateMetadata(folderID, draft: merged, in: container)
                        if inheritedPlatform.isEmpty { inheritedPlatform = detail.platform ?? "" }
                        if !detail.displayTitle.isEmpty {
                            canonicalSeriesName = detail.displayTitle
                        }
                        updatedFoldersCount += 1
                    }
                }
                processedCount += 1
            }

            guard !Task.isCancelled else { phase = .cancelled; return }

            guard let resolvedSeriesID = seriesID else {
                for book in folderBooks {
                    unmatchedItems.append(book.title)
                    failedCount += 1
                    processedCount += 1
                }
                phase = .completed
                return
            }

            // 2) 拉取系列下所有单行本（直接基于已选中的 Bangumi 系列主条目 ID，不受本地译名差异影响）
            currentItemTitle = "拉取「\(canonicalSeriesName)」单行本列表…"
            let volumes = await cachedVolumes(for: resolvedSeriesID, inheritedPlatform: inheritedPlatform)
            guard !Task.isCancelled else { phase = .cancelled; return }

            let siblingTitles = folderBooks.map(\.title)
            for book in folderBooks {
                guard !Task.isCancelled else { phase = .cancelled; return }
                currentItemTitle = book.title

                if skipScraped && book.hasScrapedMetadata {
                    skippedCount += 1
                    processedCount += 1
                    continue
                }

                var matchedID = BangumiVolumeMatcher.matchBook(
                    title: book.title,
                    in: volumes,
                    seriesTitle: canonicalSeriesName,
                    siblingTitles: siblingTitles
                )?.id

                // 若某卷尚未在 Bangumi 系列关联列表中登记，回退用已选中的 Bangumi 系列名 + 卷号精准检索（而非易产生译名误差的本地书名）
                if matchedID == nil,
                   let targetVolume = BangumiQueryNormalizer.extractVolumeNumber(from: book.title) {
                    let seriesQuery = "\(canonicalSeriesName) \(targetVolume)"
                    let candidates = await cachedStandaloneSearch(query: seriesQuery)
                    guard !Task.isCancelled else { phase = .cancelled; return }
                    if let fallback = BangumiVolumeMatcher.pickBestStandaloneMatch(
                        for: seriesQuery,
                        contentKind: book.contentKind,
                        candidates: candidates
                    ) {
                        matchedID = fallback.id
                    }
                }

                guard let subjectID = matchedID else {
                    unmatchedItems.append(book.title)
                    failedCount += 1
                    processedCount += 1
                    continue
                }

                let ok = await scrapeAndSaveBook(
                    book: book,
                    subjectID: subjectID,
                    fallbackSeriesName: canonicalSeriesName,
                    container: container
                )
                guard !Task.isCancelled else { phase = .cancelled; return }
                if ok {
                    updatedBooksCount += 1
                } else {
                    unmatchedItems.append(book.title)
                    failedCount += 1
                }
                processedCount += 1
            }

            phase = Task.isCancelled ? .cancelled : .completed
        } catch {
            if Task.isCancelled {
                phase = .cancelled
            } else {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - 整库一键刮削

    private func runLibraryBatch(
        includeFolders: Bool,
        skipScraped: Bool,
        container: ModelContainer
    ) async {
        do {
            let context = ModelContext(container)
            let folders = try context.fetch(FetchDescriptor<BookFolder>())
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let books = try context.fetch(FetchDescriptor<Book>())
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

            let targetFolders = includeFolders ? folders : []
            totalCount = targetFolders.count + books.count

            let folderByID: [UUID: BookFolder] = Dictionary(uniqueKeysWithValues: folders.map { ($0.id, $0) })
            var resolvedSeriesByFolderID: [UUID: (subjectID: Int, name: String, platform: String)] = [:]
            for folder in folders {
                if let subjectID = folder.bangumiSubjectID {
                    resolvedSeriesByFolderID[folder.id] = (subjectID, folder.name, folder.trimmedPlatform ?? "")
                }
            }

            // Phase 1: 系列文件夹刮削（同时为该文件夹内的单行本建立系列缓存）
            for folder in targetFolders {
                guard !Task.isCancelled else { phase = .cancelled; return }
                currentItemTitle = "系列：\(folder.name)"

                if skipScraped && folder.hasScrapedMetadata {
                    skippedCount += 1
                    processedCount += 1
                    continue
                }

                let searchResults = (try? await throttledSearch(keyword: folder.name, preferSeries: true)) ?? []
                guard !Task.isCancelled else { phase = .cancelled; return }

                if let matchedSeries = BangumiVolumeMatcher.pickBestSeries(from: searchResults, contentKind: folder.contentKind),
                   let detail = try? await throttledFetchDetail(id: matchedSeries.id) {
                    guard !Task.isCancelled else { phase = .cancelled; return }
                    let merged = BangumiVolumeMatcher.mergeFolderDraft(
                        existing: FolderMetadataDraft(folder: folder),
                        detail: detail
                    )
                    if (try? FolderChanges.updateMetadata(folder.id, draft: merged, in: container)) != nil {
                        updatedFoldersCount += 1
                        resolvedSeriesByFolderID[folder.id] = (
                            detail.id,
                            folder.name,
                            detail.platform ?? matchedSeries.platform
                        )
                    } else {
                        failedCount += 1
                    }
                } else {
                    unmatchedItems.append("系列：\(folder.name)")
                    failedCount += 1
                }
                processedCount += 1
            }

            // 预计算每个文件夹内的书名列表，便于识别未标注 "01" 的第 1 卷
            var siblingTitlesByFolder: [UUID: [String]] = [:]
            for book in books {
                if let folderID = book.folderID {
                    siblingTitlesByFolder[folderID, default: []].append(book.title)
                }
            }

            // Phase 2: 逐本刮削未刮削书籍
            for book in books {
                guard !Task.isCancelled else { phase = .cancelled; return }
                currentItemTitle = book.title

                if skipScraped && book.hasScrapedMetadata {
                    skippedCount += 1
                    processedCount += 1
                    continue
                }

                var matchedSubjectID: Int?
                var fallbackSeriesName: String?

                // 优先走所属系列文件夹的单行本精确映射
                if let folderID = book.folderID {
                    let folderName = folderByID[folderID]?.name
                    fallbackSeriesName = folderName

                    if let seriesInfo = resolvedSeriesByFolderID[folderID] {
                        let volumes = await cachedVolumes(
                            for: seriesInfo.subjectID,
                            inheritedPlatform: seriesInfo.platform
                        )
                        guard !Task.isCancelled else { phase = .cancelled; return }
                        if let match = BangumiVolumeMatcher.matchBook(
                            title: book.title,
                            in: volumes,
                            seriesTitle: seriesInfo.name,
                            siblingTitles: siblingTitlesByFolder[folderID] ?? [book.title]
                        ) {
                            matchedSubjectID = match.id
                        }
                    }
                }

                // 若不在已关联系列中，或系列下未找到对应单行本，则回退到单书智能搜索
                if matchedSubjectID == nil {
                    let query = BangumiQueryNormalizer.initialSearchQuery(from: book.title)
                    if !query.isEmpty {
                        let candidates = await cachedStandaloneSearch(query: query)
                        guard !Task.isCancelled else { phase = .cancelled; return }
                        if let match = BangumiVolumeMatcher.pickBestStandaloneMatch(
                            for: book.title,
                            contentKind: book.contentKind,
                            candidates: candidates
                        ) {
                            matchedSubjectID = match.id
                        }
                    }
                }

                guard !Task.isCancelled else { phase = .cancelled; return }

                guard let subjectID = matchedSubjectID else {
                    unmatchedItems.append(book.title)
                    failedCount += 1
                    processedCount += 1
                    continue
                }

                let ok = await scrapeAndSaveBook(
                    book: book,
                    subjectID: subjectID,
                    fallbackSeriesName: fallbackSeriesName,
                    container: container
                )
                guard !Task.isCancelled else { phase = .cancelled; return }
                if ok {
                    updatedBooksCount += 1
                } else {
                    unmatchedItems.append(book.title)
                    failedCount += 1
                }
                processedCount += 1
            }

            phase = Task.isCancelled ? .cancelled : .completed
        } catch {
            if Task.isCancelled {
                phase = .cancelled
            } else {
                phase = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - 网络节流、缓存与落盘

    private func scrapeAndSaveBook(
        book: Book,
        subjectID: Int,
        fallbackSeriesName: String?,
        container: ModelContainer
    ) async -> Bool {
        guard let detail = try? await throttledFetchDetail(id: subjectID) else {
            return false
        }
        guard !Task.isCancelled else { return false }

        var coverData: Data?
        if !book.hasCover, let coverURL = detail.coverURL {
            coverData = try? await BangumiClient.shared.downloadCover(from: coverURL)
        }
        // 封面下载可能耗时数十秒：用户点停止或关闭界面后不得再落库覆盖草稿。
        guard !Task.isCancelled else { return false }

        let merged = BangumiVolumeMatcher.mergeBookDraft(
            existing: BookMetadataDraft(book: book),
            detail: detail,
            fallbackSeriesName: fallbackSeriesName,
            hasExistingCover: book.hasCover,
            downloadedCover: coverData
        )
        do {
            try BookMetadataChanges.save(bookID: book.id, draft: merged, in: container)
            return true
        } catch {
            return false
        }
    }

    private func cachedVolumes(for seriesID: Int, inheritedPlatform: String) async -> [BangumiSubjectSummary] {
        if let cached = seriesVolumesCache[seriesID] {
            return cached
        }
        await politePause()
        let relations = (try? await retryOnRateLimit {
            try await BangumiClient.shared.fetchRelatedSubjects(
                subjectID: seriesID,
                inheritedPlatform: inheritedPlatform
            )
        }) ?? BangumiSubjectRelations(volumes: [], parentSeriesID: nil)
        guard !Task.isCancelled else { return [] }
        seriesVolumesCache[seriesID] = relations.volumes
        return relations.volumes
    }

    private func cachedStandaloneSearch(query: String) async -> [BangumiSubjectSummary] {
        let key = query.lowercased()
        if let cached = standaloneSearchCache[key] {
            return cached
        }
        let results = (try? await throttledSearch(keyword: query, preferSeries: false)) ?? []
        guard !Task.isCancelled else { return [] }
        standaloneSearchCache[key] = results
        return results
    }

    private func throttledSearch(keyword: String, preferSeries: Bool) async throws -> [BangumiSubjectSummary] {
        try Task.checkCancellation()
        await politePause()
        try Task.checkCancellation()
        return try await retryOnRateLimit {
            try await BangumiClient.shared.searchBooks(keyword: keyword, preferSeries: preferSeries)
        }
    }

    private func throttledFetchDetail(id: Int) async throws -> BangumiSubjectDetail {
        try Task.checkCancellation()
        await politePause()
        try Task.checkCancellation()
        return try await retryOnRateLimit {
            try await BangumiClient.shared.fetchDetail(id: id)
        }
    }

    private func politePause() async {
        guard !Task.isCancelled else { return }
        try? await Task.sleep(nanoseconds: 320_000_000)
    }

    private func retryOnRateLimit<T>(_ operation: () async throws -> T) async throws -> T {
        do {
            return try await operation()
        } catch BangumiError.httpStatus(429) {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { throw CancellationError() }
            return try await operation()
        }
    }

    public init() {
    }
}
