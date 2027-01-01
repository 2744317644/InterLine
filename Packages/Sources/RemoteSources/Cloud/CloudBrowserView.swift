import SwiftData
import SwiftUI
import InterLineCore

public struct CloudBrowserRequest: Identifiable, Equatable {
    public let id = UUID()
    public let section: ShelfSection
    public let provider: CloudProvider

    public init(section: ShelfSection, provider: CloudProvider) {
        self.section = section
        self.provider = provider
    }
}

/// 「从网盘导入」浏览器：选平台 → 浏览目录 → 勾选可导入文件 → 下载到本机并走现有导入管线。
public struct CloudBrowserView: View {
    @EnvironmentObject private var cloud: CloudDriveStore
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let section: ShelfSection
    /// 勾选完成后交给 App 壳层统一排队导入（避免远端模块反向依赖书架模型）。
    public let onImport: ([CloudDownloadItem], ShelfSection, ModelContext) -> Void
    @State private var provider: CloudProvider
    @State private var path: [CloudFolder] = []
    @State private var selection: [CloudSelectionKey: CloudDownloadItem] = [:]
    @State private var showAccount = false
    @State private var showAuth = false
    @State private var showSelectionSummary = false

    public init(
        section: ShelfSection,
        initialProvider: CloudProvider,
        onImport: @escaping ([CloudDownloadItem], ShelfSection, ModelContext) -> Void
    ) {
        self.section = section
        self.onImport = onImport
        _provider = State(initialValue: initialProvider)
    }

    public var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                Picker("网盘", selection: $provider) {
                    ForEach(CloudProvider.allCases) { item in
                        Text(item.displayName).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .appSensoryFeedback(.selection, trigger: provider)
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 4)
                content
            }
            .navigationTitle("从网盘导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showAccount = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("网盘设置")
                }
            }
            .navigationDestination(isPresented: $showAccount) {
                CloudProviderAccountView(provider: provider)
            }
            .navigationDestination(for: CloudFolder.self) { folder in
                CloudFolderListView(
                    provider: provider,
                    folder: folder,
                    title: folder.name,
                    section: section,
                    selection: $selection
                )
                .id("\(provider.rawValue)|\(folder.id)|\(cloud.selectionScope(for: provider))")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !selection.isEmpty {
                CloudSelectionBar(
                    count: selection.count,
                    onShowSummary: { showSelectionSummary = true },
                    onClear: { selection.removeAll() },
                    onImport: { importSelection() }
                )
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: selection.isEmpty)
        .sheet(isPresented: $showAuth) {
            CloudAuthSheet(provider: provider)
        }
        .sheet(isPresented: $showSelectionSummary) {
            CloudSelectionSummaryView(selection: $selection)
        }
        .onChange(of: provider) { _, _ in
            path.removeAll()
        }
        .onChange(of: cloud.sessions) { _, newValue in
            path.removeAll()
            pruneSelection()
        }
        .onChange(of: cloud.credentials) { _, _ in
            path.removeAll()
            pruneSelection()
        }
    }

    @ViewBuilder
    private var content: some View {
        if !cloud.isConfigured(provider) {
            CloudSetupView(provider: provider, section: section) {
                showAuth = true
            }
        } else if !cloud.isSignedIn(provider) {
            ContentUnavailableView {
                Label("尚未登录\(provider.displayName)", systemImage: provider.symbolName)
            } description: {
                Text(cloud.usesBuiltInApp(provider)
                     ? "点击「登录并授权」后按提示扫码或输入用户码，即可浏览\(provider.displayName)中的书籍并导入到本机「\(section.rawValue)」。"
                     : "使用你在开放平台创建的应用凭证登录并授权后，即可浏览\(provider.displayName)中的书籍并导入到本机「\(section.rawValue)」。")
            } actions: {
                Button("登录并授权") {
                    showAuth = true
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            let root = cloud.rootFolder(for: provider)
            CloudFolderListView(
                provider: provider,
                folder: root,
                title: root.name == provider.displayName ? provider.displayName : "\(provider.displayName) · \(root.name)",
                section: section,
                selection: $selection
            )
            // 平台或起始目录变化时重建列表：否则会保留上一个平台/目录的 @State 条目，
            // 刷新完成前旧条目仍可点击，且会以新 provider 去请求旧 entryID。
            .id("\(provider.rawValue)|\(root.id)|\(cloud.selectionScope(for: provider))")
        }
    }

    /// 账号/存储盘/起始目录作用域变化后丢弃不属于当前作用域的勾选，避免跨账号或跨存储盘误导入。
    private func pruneSelection() {
        selection = selection.filter { key, _ in
            cloud.isSignedIn(key.provider) && key.scope == cloud.selectionScope(for: key.provider)
        }
    }

    private func importSelection() {
        let items = selection.values.sorted { lhs, rhs in
            if lhs.provider != rhs.provider { return lhs.provider.rawValue < rhs.provider.rawValue }
            let order = lhs.entry.name.localizedStandardCompare(rhs.entry.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.entry.id < rhs.entry.id
        }
        guard !items.isEmpty else { return }
        selection.removeAll()
        onImport(items, section, context)
        dismiss()
    }
}

/// 已选文件操作条（已选 N 项 / 清空 / 导入），由浏览器导航栈统一持有，
/// 整个导入流程共用同一个实例，不会随页面切换重复出现。
private struct CloudSelectionBar: View {
    let count: Int
    let onShowSummary: () -> Void
    let onClear: () -> Void
    let onImport: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GlassToolbar {
            HStack(spacing: 10) {
                Button {
                    onShowSummary()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                        Text("已选 \(count) 项")
                            .lineLimit(1)
                            .contentTransition(.numericText())
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: count)
                    }
                    .font(.subheadline.weight(.medium))
                    .padding(.horizontal, 14)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .toolbarGlass(in: Capsule(), interactive: true)

                Spacer(minLength: 0)

                Button("清空") {
                    onClear()
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
                .buttonStyle(.plain)
                .toolbarGlass(in: Capsule(), interactive: true)

                Button {
                    onImport()
                } label: {
                    Text("导入")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 20)
                        .frame(minHeight: 44)
                        .background(Color.accentColor, in: Capsule())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }
}

/// 网盘目录列表，支持分页加载更多、下拉刷新与勾选文件。
public struct CloudFolderListView: View {
    @EnvironmentObject private var cloud: CloudDriveStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    public let provider: CloudProvider
    public let folder: CloudFolder
    public let title: String
    public let section: ShelfSection
    @Binding public var selection: [CloudSelectionKey: CloudDownloadItem]

    @State private var entries: [CloudEntry] = []
    @State private var nextMarker: String?
    /// 初始即为加载态：否则首次进入会先渲染一帧「此文件夹为空」再切到加载提示。
    @State private var isLoading = true
    @State private var isLoadingMore = false
    @State private var loadError: String?
    @State private var loadMoreError: String?
    @State private var reloadToken = 0

    private var refreshKey: String {
        let session = cloud.sessions[provider]
        let credentials = cloud.configuredCredentials(for: provider)
        return [
            provider.rawValue,
            folder.id,
            session?.accessToken ?? "",
            session?.driveId ?? "",
            credentials?.clientId ?? "",
            credentials?.rootPath ?? "",
            String(reloadToken)
        ].joined(separator: "|")
    }

    public var body: some View {
        Group {
            if isLoading && entries.isEmpty {
                ProgressView("正在读取目录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let loadError, entries.isEmpty {
                ContentUnavailableView {
                    Label("无法读取目录", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("重试") { reloadToken += 1 }
                        .buttonStyle(.borderedProminent)
                }
            } else if entries.isEmpty {
                ContentUnavailableView {
                    Label("此文件夹为空", systemImage: "folder")
                } description: {
                    Text("\(section.cloudImportFormatHint)。")
                }
            } else {
                List {
                    Section {
                        ForEach(entries) { entry in
                            row(for: entry)
                                .listRowInsets(EdgeInsets(top: 4, leading: 24, bottom: 4, trailing: 24))
                                .listRowBackground(rowCard)
                                .listRowSeparator(.hidden)
                        }
                    } footer: {
                        footer
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .refreshable { await load() }
            }
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: refreshKey) { await load() }
    }

    /// 与书架、统计一致的卡片式行底，替代系统分组列表。
    private var rowCard: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .fill(Color.primary.opacity(0.045))
            .padding(.horizontal, 12)
            .padding(.vertical, 3)
    }

    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let loadMoreError {
                HStack(spacing: 8) {
                    Text(loadMoreError)
                        .foregroundStyle(.red)
                    Button("重试") {
                        Task { await loadMore() }
                    }
                }
            } else if isLoadingMore {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在加载更多…")
                }
            } else if nextMarker != nil {
                Color.clear
                    .frame(height: 1)
                    .task { await loadMore() }
            } else {
                Text("\(section.cloudImportFormatHint)。选择文件后点底部「导入」，书会下载到本机并加入「\(section.rawValue)」。")
                if provider == .baidu {
                    Text("百度网盘应用默认只能访问 /apps/应用名称 目录；如提示无权限，请点右上角齿轮把起始目录设为该目录。")
                }
            }
        }
    }

    @ViewBuilder
    private func row(for entry: CloudEntry) -> some View {
        if entry.isDirectory {
            NavigationLink(value: entry.childFolder(from: folder)) {
                HStack(spacing: 12) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(provider.accentColor)
                        .font(.system(size: 20))
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.name)
                            .lineLimit(2)
                        if let date = entry.modifiedAt {
                            Text(date.formatted(date: .abbreviated, time: .omitted))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } else {
            fileRow(entry)
        }
    }

    @ViewBuilder
    private func fileRow(_ entry: CloudEntry) -> some View {
        let supported = section.supportsCloudFile(named: entry.name)
        let key = CloudSelectionKey(provider: provider, entryID: entry.id, scope: scope)
        let selected = selection[key] != nil
        Button {
            toggle(entry)
        } label: {
            HStack(spacing: 12) {
                Image(systemName: fileSymbol(for: entry.name))
                    .foregroundStyle(supported ? provider.accentColor : Color.secondary)
                    .font(.system(size: 20))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.name)
                        .lineLimit(2)
                        .foregroundStyle(supported ? Color.primary : Color.secondary)
                    HStack(spacing: 6) {
                        Text(subtitle(for: entry))
                        if !supported {
                            Text("不支持")
                                .font(.caption2)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.secondary.opacity(0.15), in: Capsule())
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if supported {
                    ZStack {
                        Circle()
                            .strokeBorder(Color.secondary.opacity(0.45), lineWidth: 1.5)
                            .frame(width: 22, height: 22)
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 22))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.accentColor)
                            .scaleEffect(selected ? 1 : 0.72)
                            .opacity(selected ? 1 : 0)
                    }
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: selected)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(NoFlashButtonStyle())
        .disabled(!supported)
        .accessibilityLabel("\(entry.name)，\(supported ? subtitle(for: entry) : "不支持的格式")")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func fileSymbol(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "epub": return "book.closed.fill"
        case "pdf": return "doc.richtext.fill"
        case "mobi": return "book.fill"
        default: return "doc.fill"
        }
    }

    private func subtitle(for entry: CloudEntry) -> String {
        var parts: [String] = []
        if entry.size > 0 {
            parts.append(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
        }
        if let date = entry.modifiedAt {
            parts.append(date.formatted(date: .abbreviated, time: .omitted))
        }
        return parts.joined(separator: " · ")
    }

    private func toggle(_ entry: CloudEntry) {
        let key = CloudSelectionKey(provider: provider, entryID: entry.id, scope: scope)
        if selection[key] != nil {
            selection.removeValue(forKey: key)
        } else {
            selection[key] = CloudDownloadItem(provider: provider, entry: entry)
        }
    }

    private var scope: String {
        cloud.selectionScope(for: provider)
    }

    private func sortEntries() {
        entries.sort { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            let order = lhs.name.localizedStandardCompare(rhs.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.id < rhs.id
        }
    }

    private static func mapError(_ error: Error) -> CloudDriveError {
        if let cloudError = error as? CloudDriveError { return cloudError }
        if error is CancellationError { return .cancelled }
        return .network(error.localizedDescription)
    }

    @MainActor
    private func load() async {
        isLoading = true
        loadError = nil
        loadMoreError = nil
        defer { isLoading = false }
        do {
            guard let client = cloud.makeClient(for: provider) else { throw CloudDriveError.notConfigured }
            let page = try await client.list(folder: folder, marker: nil)
            entries = page.entries
            nextMarker = page.nextMarker
            sortEntries()
        } catch {
            if Task.isCancelled { return }
            let mapped = Self.mapError(error)
            if mapped == .cancelled { return }
            entries = []
            nextMarker = nil
            if mapped.requiresReauthorization {
                cloud.reload()
            }
            loadError = mapped.localizedDescription
        }
    }

    @MainActor
    private func loadMore() async {
        guard !isLoadingMore, !isLoading, loadError == nil, let marker = nextMarker else { return }
        isLoadingMore = true
        loadMoreError = nil
        defer { isLoadingMore = false }
        do {
            guard let client = cloud.makeClient(for: provider) else { throw CloudDriveError.notConfigured }
            let page = try await client.list(folder: folder, marker: marker)
            let existingIDs = Set(entries.map(\.id))
            let fresh = page.entries.filter { !existingIDs.contains($0.id) }
            entries.append(contentsOf: fresh)
            if fresh.isEmpty || page.nextMarker == marker {
                nextMarker = nil
            } else {
                nextMarker = page.nextMarker
            }
            sortEntries()
        } catch {
            if Task.isCancelled { return }
            let mapped = Self.mapError(error)
            if mapped == .cancelled { return }
            if mapped.requiresReauthorization {
                cloud.reload()
            }
            loadMoreError = mapped.localizedDescription
        }
    }

    public init(
        provider: CloudProvider,
        folder: CloudFolder,
        title: String,
        section: ShelfSection,
        selection: Binding<[CloudSelectionKey: CloudDownloadItem]>
    ) {
        self.provider = provider
        self.folder = folder
        self.title = title
        self.section = section
        self._selection = selection
    }
}

public struct CloudSelectionSize {
    public var known: Int64 = 0
    public var unknown = 0

    public init(sizes: [Int64]) {
        for size in sizes {
            if size > 0 { known += min(size, Int64.max - known) }
            else { unknown += 1 }
        }
    }

    public var label: String {
        let formatted = ByteCountFormatter.string(fromByteCount: known, countStyle: .file)
        return unknown == 0 ? "合计 \(formatted)" : "已知 \(formatted) · \(unknown) 项大小未知"
    }
}

/// 已选文件清单（可移除、清空）。
public struct CloudSelectionSummaryView: View {
    @Environment(\.dismiss) private var dismiss
    @Binding public var selection: [CloudSelectionKey: CloudDownloadItem]

    private var items: [(key: CloudSelectionKey, item: CloudDownloadItem)] {
        selection.map { (key: $0.key, item: $0.value) }.sorted { lhs, rhs in
            let left = lhs.item
            let right = rhs.item
            if left.provider != right.provider { return left.provider.rawValue < right.provider.rawValue }
            let order = left.entry.name.localizedStandardCompare(right.entry.name)
            if order != .orderedSame { return order == .orderedAscending }
            if left.entry.id != right.entry.id { return left.entry.id < right.entry.id }
            return lhs.key.entryID < rhs.key.entryID
        }
    }

    public var body: some View {
        NavigationStack {
            Group {
                if items.isEmpty {
                    ContentUnavailableView("尚未选择文件", systemImage: "checkmark.circle")
                } else {
                    List {
                        Text(CloudSelectionSize(sizes: items.map { $0.item.entry.size }).label)
                            .font(.subheadline).foregroundStyle(.secondary)
                        ForEach(items, id: \.key) { pair in
                            let item = pair.item
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(item.entry.name)
                                        .lineLimit(2)
                                    Text("\(item.provider.displayName) · \(item.entry.size > 0 ? ByteCountFormatter.string(fromByteCount: item.entry.size, countStyle: .file) : "大小未知")")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                                Button {
                                    selection.removeValue(forKey: pair.key)
                                } label: {
                                    Image(systemName: "minus.circle").frame(width: 44, height: 44)
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("取消选择 \(item.entry.name)")
                            }
                        }
                    }
                }
            }
            .navigationTitle("已选 \(selection.count) 项")
            .navigationBarTitleDisplayMode(.inline)
            .glassNavigationContainer()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .cancellationAction) {
                    if !items.isEmpty {
                        Button("清空", role: .destructive) {
                            selection.removeAll()
                            dismiss()
                        }
                    }
                }
            }
        }
        .adaptiveSheetDetents()
        .presentationDragIndicator(.visible)
    }

    public init(
        selection: Binding<[CloudSelectionKey: CloudDownloadItem]>
    ) {
        self._selection = selection
    }
}
