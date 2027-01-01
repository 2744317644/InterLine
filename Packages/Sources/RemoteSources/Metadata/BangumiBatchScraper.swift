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

    /// CR-346：自动匹配必须通过书名相似度门槛，避免首次搜索的无关首条被永久写成已刮削。
    public static func pickBestSeries(
        from candidates: [BangumiSubjectSummary],
        query: String,
        contentKind: String
    ) -> BangumiSubjectSummary? {
        guard !candidates.isEmpty else { return nil }
        let platformMatched = candidates.filter { matchesContentKind($0.platform, contentKind: contentKind) }
        let pool = platformMatched.isEmpty ? candidates : platformMatched
        let seriesOnly = pool.filter { $0.isSeries || ($0.volumeCount ?? 0) > 0 }
        let ranked = BangumiClient.rankSeriesFirst(seriesOnly.isEmpty ? pool : seriesOnly)
        var best: (item: BangumiSubjectSummary, score: Double)?
        for candidate in ranked {
            let score = titleSimilarity(query: query, candidate: candidate)
            guard score >= 0.6 else { continue }
            if best == nil || score > best!.score {
                best = (candidate, score)
            }
        }
        return best?.item
    }

    /// 从独立搜索结果中为单本书挑选高置信度匹配（书名相似度达标；若书名带卷号则要求精确卷号一致）。
    public static func pickBestStandaloneMatch(
        for title: String,
        contentKind: String,
        candidates: [BangumiSubjectSummary]
    ) -> BangumiSubjectSummary? {
        guard !candidates.isEmpty else { return nil }
        let preferredPlatform = candidates.filter { matchesContentKind($0.platform, contentKind: contentKind) }
        let ordered = preferredPlatform + candidates.filter { !matchesContentKind($0.platform, contentKind: contentKind) }

        let confident = ordered.filter { !$0.isSeries && titleSimilarity(query: title, candidate: $0) >= 0.6 }
        if let targetVolume = BangumiQueryNormalizer.extractVolumeNumber(from: title) {
            return confident.first { $0.volumeNumber == targetVolume }
        }
        return confident.first
    }

    /// CR-346：规范化书名相似度（0...1）。包含关系按长度比，其余用字符二元组 Dice 系数。
    public static func titleSimilarity(query: String, candidate: BangumiSubjectSummary) -> Double {
        let rawQuery = canonicalText(query)
        let normalizedQuery = canonicalText(BangumiQueryNormalizer.normalizedQuery(from: query))
        let queries = [rawQuery, normalizedQuery].filter { !$0.isEmpty }
        let names = [candidate.displayTitle, candidate.name, candidate.nameCN]
            .map(canonicalText)
            .filter { !$0.isEmpty }
        var best = 0.0
        for q in queries {
            for name in names {
                best = max(best, textSimilarity(q, name))
            }
        }
        return best
    }

    static func textSimilarity(_ a: String, _ b: String) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }
        let shorter = a.count <= b.count ? a : b
        let longer = a.count <= b.count ? b : a
        if longer.contains(shorter) {
            return Double(shorter.count) / Double(longer.count)
        }
        let left = bigrams(of: a)
        let right = bigrams(of: b)
        guard !left.isEmpty, !right.isEmpty else { return 0 }
        var remaining = right
        var overlap = 0
        for gram in left {
            if let index = remaining.firstIndex(of: gram) {
                remaining.remove(at: index)
                overlap += 1
            }
        }
        return 2.0 * Double(overlap) / Double(left.count + right.count)
    }

    private static func bigrams(of text: String) -> [String] {
        let chars = Array(text)
        guard chars.count >= 2 else { return chars.isEmpty ? [] : [text] }
        return (0..<(chars.count - 1)).map { String(chars[$0...$0 + 1]) }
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
    @Published public private(set) var networkFailureCount = 0
    @Published public private(set) var storageFailureCount = 0
    @Published public private(set) var notFoundCount = 0
    @Published public private(set) var currentItemTitle = ""
    @Published public private(set) var unmatchedItems: [String] = []
    @Published public private(set) var pendingManualItems: [String] = []

    private enum BookScrapeOutcome {
        case updated
        case notFound
        case networkFailed
        case storageFailed
    }

    private let client: any BangumiClientProtocol
    private var task: Task<Void, Never>?
    private var generation = UUID()
    private var seriesVolumesCache: [Int: [BangumiSubjectSummary]] = [:]
    private var standaloneSearchCache: [String: [BangumiSubjectSummary]] = [:]

    public init(client: any BangumiClientProtocol = BangumiClient.shared) {
        self.client = client
    }

    public var isRunning: Bool { phase == .running }

    public var pendingManualCount: Int { pendingManualItems.count }

    public var progress: Double {
        guard totalCount > 0 else { return 0 }
        return min(max(Double(processedCount) / Double(totalCount), 0), 1)
    }

    public func cancel() {
        guard phase == .running else { return }
        task?.cancel()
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
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            await self.runFolderBatch(
                folderID: folderID,
                skipScraped: skipScraped,
                preferredSeriesName: preferredSeriesName,
                container: container,
                generation: token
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
        let token = generation
        task = Task { [weak self] in
            guard let self else { return }
            await self.runLibraryBatch(includeFolders: includeFolders, skipScraped: skipScraped, container: container, generation: token)
        }
    }

    private func resetCounters() {
        generation = UUID()
        task?.cancel()
        task = nil
        seriesVolumesCache.removeAll()
        standaloneSearchCache.removeAll()
        totalCount = 0
        processedCount = 0
        updatedBooksCount = 0
        updatedFoldersCount = 0
        skippedCount = 0
        failedCount = 0
        networkFailureCount = 0
        storageFailureCount = 0
        notFoundCount = 0
        currentItemTitle = ""
        unmatchedItems = []
        pendingManualItems = []
    }

    /// 旧任务在重置/取消后不得再写入共享进度或落库。
    private func isStale(_ token: UUID) -> Bool {
        generation != token
    }

    private func stopIfNeeded(_ token: UUID) -> Bool {
        if generation != token {
            return true
        }
        if Task.isCancelled {
            task = nil
            phase = .cancelled
            return true
        }
        return false
    }

    private func finish(_ token: UUID, phase: Phase) {
        guard generation == token else { return }
        task = nil
        if Task.isCancelled {
            self.phase = .cancelled
        } else {
            self.phase = phase
        }
    }

    private func countFailure(_ error: Error) {
        if error is BangumiError || error is URLError {
            networkFailureCount += 1
        } else {
            storageFailureCount += 1
        }
        failedCount += 1
    }

    private func record(_ outcome: BookScrapeOutcome, title: String) {
        switch outcome {
        case .updated:
            updatedBooksCount += 1
        case .notFound:
            notFoundCount += 1
            failedCount += 1
            unmatchedItems.append(title)
            pendingManualItems.append(title)
        case .networkFailed:
            networkFailureCount += 1
            failedCount += 1
            unmatchedItems.append(title)
        case .storageFailed:
            storageFailureCount += 1
            failedCount += 1
            unmatchedItems.append(title)
        }
    }

    // MARK: - 文件夹批量刮削

    private func runFolderBatch(
        folderID: UUID,
        skipScraped: Bool,
        preferredSeriesName: String?,
        container: ModelContainer,
        generation token: UUID
    ) async {
        do {
            let context = ModelContext(container)
            guard let folder = try context.fetch(FetchDescriptor<BookFolder>()).first(where: { $0.id == folderID }) else {
                finish(token, phase: .failed("未找到该系列文件夹。"))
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
            let pendingBooks = folderBooks.filter { !(skipScraped && $0.hasScrapedMetadata) }
            totalCount = pendingBooks.count + (folderNeedsMetadata ? 1 : 0)
            if totalCount == 0 {
                finish(token, phase: .completed)
                return
            }

            // 1) 定位系列主条目 ID（若文件夹尚未刮削，先自动检索并写入系列信息）
            var seriesID = existingSubjectID
            var inheritedPlatform = folder.trimmedPlatform ?? ""
            var canonicalSeriesName = preferredSeriesName.flatMap(BookMetadataDraft.clean) ?? folderName

            if seriesID == nil {
                currentItemTitle = "定位系列：\(folderName)"
                let searchResults = try await throttledSearch(keyword: folderName, preferSeries: true)
                if stopIfNeeded(token) { return }
                if let matchedSeries = BangumiVolumeMatcher.pickBestSeries(from: searchResults, query: folderName, contentKind: folderKind) {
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
                    do {
                        let detail = try await throttledFetchDetail(id: resolvedID)
                        if stopIfNeeded(token) { return }
                        let merged = BangumiVolumeMatcher.mergeFolderDraft(existing: existingFolderDraft, detail: detail)
                        try await FolderChanges.waitAndUpdateMetadata(
                            folderID,
                            draft: merged,
                            in: container,
                            bangumiMatchConfirmed: false,
                            bangumiMatchSource: "auto"
                        )
                        if inheritedPlatform.isEmpty { inheritedPlatform = detail.platform ?? "" }
                        if !detail.displayTitle.isEmpty {
                            canonicalSeriesName = detail.displayTitle
                        }
                        updatedFoldersCount += 1
                    } catch is CancellationError {
                        _ = stopIfNeeded(token)
                        return
                    } catch {
                        if stopIfNeeded(token) { return }
                        countFailure(error)
                    }
                } else {
                    pendingManualItems.append("系列：\(folderName)")
                }
                processedCount += 1
            }

            if stopIfNeeded(token) { return }

            guard let resolvedSeriesID = seriesID else {
                for book in folderBooks {
                    if skipScraped && book.hasScrapedMetadata {
                        skippedCount += 1
                        processedCount += 1
                    } else {
                        pendingManualItems.append(book.title)
                        unmatchedItems.append(book.title)
                        processedCount += 1
                    }
                }
                finish(token, phase: .completed)
                return
            }

            // 2) 拉取系列下所有单行本（直接基于已选中的 Bangumi 系列主条目 ID，不受本地译名差异影响）
            currentItemTitle = "拉取「\(canonicalSeriesName)」单行本列表…"
            guard let volumes = await cachedVolumes(for: resolvedSeriesID, inheritedPlatform: inheritedPlatform, generation: token) else {
                if stopIfNeeded(token) { return }
                finish(token, phase: .failed("无法获取系列单行本列表，请稍后重试。"))
                return
            }
            if stopIfNeeded(token) { return }

            let siblingTitles = folderBooks.map(\.title)
            for book in folderBooks {
                if stopIfNeeded(token) { return }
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
                    guard let candidates = await cachedStandaloneSearch(query: seriesQuery, generation: token) else {
                        if stopIfNeeded(token) { return }
                        failedCount += 1
                        processedCount += 1
                        continue
                    }
                    if stopIfNeeded(token) { return }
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
                    pendingManualItems.append(book.title)
                    failedCount += 1
                    processedCount += 1
                    continue
                }

                let outcome = await scrapeAndSaveBook(
                    book: book,
                    subjectID: subjectID,
                    fallbackSeriesName: canonicalSeriesName,
                    container: container,
                    generation: token
                )
                if stopIfNeeded(token) { return }
                record(outcome, title: book.title)
                processedCount += 1
            }

            finish(token, phase: .completed)
        } catch is CancellationError {
            _ = stopIfNeeded(token)
        } catch {
            if stopIfNeeded(token) { return }
            finish(token, phase: .failed(error.localizedDescription))
        }
    }

    // MARK: - 整库一键刮削

    private func runLibraryBatch(
        includeFolders: Bool,
        skipScraped: Bool,
        container: ModelContainer,
        generation token: UUID
    ) async {
        do {
            let context = ModelContext(container)
            let folders = try context.fetch(FetchDescriptor<BookFolder>())
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let books = try context.fetch(FetchDescriptor<Book>())
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

            let targetFolders = (includeFolders ? folders : []).filter { !(skipScraped && $0.hasScrapedMetadata) }
            let targetBooks = books.filter { !(skipScraped && $0.hasScrapedMetadata) }
            let skippedTotal = (books.count - targetBooks.count) + ((includeFolders ? folders.count : 0) - targetFolders.count)
            skippedCount += skippedTotal
            processedCount += skippedTotal
            totalCount = targetFolders.count + books.count

            let folderByID: [UUID: BookFolder] = Dictionary(
                folders.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            var resolvedSeriesByFolderID: [UUID: (subjectID: Int, name: String, platform: String)] = [:]
            for folder in folders {
                if let subjectID = folder.bangumiSubjectID, folder.isBangumiConfirmed {
                    resolvedSeriesByFolderID[folder.id] = (subjectID, folder.name, folder.trimmedPlatform ?? "")
                }
            }

            // Phase 1: 系列文件夹刮削（同时为该文件夹内的单行本建立系列缓存）
            for folder in targetFolders {
                if stopIfNeeded(token) { return }
                currentItemTitle = "系列：\(folder.name)"
                do {
                    let searchResults = try await throttledSearch(keyword: folder.name, preferSeries: true)
                    if stopIfNeeded(token) { return }
                    guard let matchedSeries = BangumiVolumeMatcher.pickBestSeries(from: searchResults, query: folder.name, contentKind: folder.contentKind) else {
                        pendingManualItems.append("系列：\(folder.name)")
                        failedCount += 1
                        processedCount += 1
                        continue
                    }
                    let detail = try await throttledFetchDetail(id: matchedSeries.id)
                    if stopIfNeeded(token) { return }
                    let merged = BangumiVolumeMatcher.mergeFolderDraft(
                        existing: FolderMetadataDraft(folder: folder),
                        detail: detail
                    )
                    try await FolderChanges.waitAndUpdateMetadata(
                        folder.id,
                        draft: merged,
                        in: container,
                        bangumiMatchConfirmed: false,
                        bangumiMatchSource: "auto"
                    )
                    updatedFoldersCount += 1
                    resolvedSeriesByFolderID[folder.id] = (
                        detail.id,
                        folder.name,
                        detail.platform ?? matchedSeries.platform
                    )
                } catch is CancellationError {
                    _ = stopIfNeeded(token)
                    return
                } catch {
                    if stopIfNeeded(token) { return }
                    countFailure(error)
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
            for book in targetBooks {
                if stopIfNeeded(token) { return }
                currentItemTitle = book.title

                var matchedSubjectID: Int?
                var fallbackSeriesName: String?

                // 优先走所属系列文件夹的单行本精确映射
                if let folderID = book.folderID {
                    fallbackSeriesName = folderByID[folderID]?.name

                    if let seriesInfo = resolvedSeriesByFolderID[folderID] {
                        if let volumes = await cachedVolumes(for: seriesInfo.subjectID, inheritedPlatform: seriesInfo.platform, generation: token) {
                            if stopIfNeeded(token) { return }
                            if let match = BangumiVolumeMatcher.matchBook(
                                title: book.title,
                                in: volumes,
                                seriesTitle: seriesInfo.name,
                                siblingTitles: siblingTitlesByFolder[folderID] ?? [book.title]
                            ) {
                                matchedSubjectID = match.id
                            }
                        } else if stopIfNeeded(token) {
                            return
                        }
                    }
                }

                // 若不在已关联系列中，或系列下未找到对应单行本，则回退到单书智能搜索
                if matchedSubjectID == nil {
                    let query = BangumiQueryNormalizer.initialSearchQuery(from: book.title)
                    if !query.isEmpty {
                        if let candidates = await cachedStandaloneSearch(query: query, generation: token) {
                            if stopIfNeeded(token) { return }
                            if let match = BangumiVolumeMatcher.pickBestStandaloneMatch(
                                for: book.title,
                                contentKind: book.contentKind,
                                candidates: candidates
                            ) {
                                matchedSubjectID = match.id
                            }
                        } else {
                            if stopIfNeeded(token) { return }
                            failedCount += 1
                            processedCount += 1
                            continue
                        }
                    }
                }

                if stopIfNeeded(token) { return }

                guard let subjectID = matchedSubjectID else {
                    unmatchedItems.append(book.title)
                    pendingManualItems.append(book.title)
                    failedCount += 1
                    processedCount += 1
                    continue
                }

                let outcome = await scrapeAndSaveBook(
                    book: book,
                    subjectID: subjectID,
                    fallbackSeriesName: fallbackSeriesName,
                    container: container,
                    generation: token
                )
                if stopIfNeeded(token) { return }
                record(outcome, title: book.title)
                processedCount += 1
            }

            finish(token, phase: .completed)
        } catch is CancellationError {
            _ = stopIfNeeded(token)
        } catch {
            if stopIfNeeded(token) { return }
            finish(token, phase: .failed(error.localizedDescription))
        }
    }

    // MARK: - 网络节流、缓存与落盘

    private func scrapeAndSaveBook(
        book: Book,
        subjectID: Int,
        fallbackSeriesName: String?,
        container: ModelContainer,
        generation token: UUID
    ) async -> BookScrapeOutcome {
        let detail: BangumiSubjectDetail
        do {
            detail = try await throttledFetchDetail(id: subjectID)
        } catch is CancellationError {
            return .networkFailed
        } catch BangumiError.httpStatus(404) {
            return .notFound
        } catch {
            return .networkFailed
        }
        if stopIfNeeded(token) { return .networkFailed }

        var coverData: Data?
        if !book.hasCover, let coverURL = detail.coverURL {
            do {
                coverData = try await client.downloadCover(from: coverURL)
            } catch is CancellationError {
                return .networkFailed
            } catch {
                coverData = nil
            }
        }
        // 封面下载可能耗时数十秒：用户点停止或关闭界面后不得再落库覆盖草稿。
        if stopIfNeeded(token) { return .networkFailed }

        // 落库前重新读取最新书籍，避免用任务开始时的旧快照覆盖用户在等待期间的手工编辑。
        let freshBook: Book
        do {
            let context = ModelContext(container)
            guard let fetched = try context.fetch(FetchDescriptor<Book>()).first(where: { $0.id == book.id }) else {
                return .storageFailed
            }
            freshBook = fetched
        } catch {
            return .storageFailed
        }
        if stopIfNeeded(token) { return .networkFailed }

        let merged = BangumiVolumeMatcher.mergeBookDraft(
            existing: BookMetadataDraft(book: freshBook),
            detail: detail,
            fallbackSeriesName: fallbackSeriesName,
            hasExistingCover: freshBook.hasCover,
            downloadedCover: coverData
        )
        do {
            try await BookMetadataChanges.waitAndSave(
                bookID: freshBook.id,
                draft: merged,
                in: container,
                bangumiMatchConfirmed: false,
                bangumiMatchSource: "auto"
            )
            return .updated
        } catch {
            return .storageFailed
        }
    }

    /// 仅成功时写缓存；失败返回 nil 交由调用方区分网络失败与未匹配。
    private func cachedVolumes(
        for seriesID: Int,
        inheritedPlatform: String,
        generation token: UUID
    ) async -> [BangumiSubjectSummary]? {
        if let cached = seriesVolumesCache[seriesID] {
            return cached
        }
        do {
            let relations = try await client.fetchRelatedSubjects(
                subjectID: seriesID,
                inheritedPlatform: inheritedPlatform
            )
            if stopIfNeeded(token) { return nil }
            seriesVolumesCache[seriesID] = relations.volumes
            return relations.volumes
        } catch is CancellationError {
            _ = stopIfNeeded(token)
            return nil
        } catch {
            if stopIfNeeded(token) { return nil }
            networkFailureCount += 1
            return nil
        }
    }

    private func cachedStandaloneSearch(query: String, generation token: UUID) async -> [BangumiSubjectSummary]? {
        let key = query.lowercased()
        if let cached = standaloneSearchCache[key] {
            return cached
        }
        do {
            let results = try await throttledSearch(keyword: query, preferSeries: false)
            if stopIfNeeded(token) { return nil }
            standaloneSearchCache[key] = results
            return results
        } catch is CancellationError {
            _ = stopIfNeeded(token)
            return nil
        } catch {
            if stopIfNeeded(token) { return nil }
            networkFailureCount += 1
            return nil
        }
    }

    private func throttledSearch(keyword: String, preferSeries: Bool) async throws -> [BangumiSubjectSummary] {
        try Task.checkCancellation()
        return try await client.searchBooks(keyword: keyword, preferSeries: preferSeries, limit: 25)
    }

    private func throttledFetchDetail(id: Int) async throws -> BangumiSubjectDetail {
        try Task.checkCancellation()
        return try await client.fetchDetail(id: id)
    }
}
