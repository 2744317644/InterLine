import InterLineCore
import SwiftUI

/// 统一远端目录导航路由（WebDAV / SMB 及未来 SMB/OPDS 共享）。
public struct RemoteFolderRoute: Hashable, Sendable {
    public let sourceID: String
    public let path: String
    public let title: String

    public init(sourceID: String, path: String, title: String) {
        self.sourceID = sourceID
        self.path = path
        self.title = title
    }
}

/// 统一远端勾选键（按 `sourceID` 与 `path` 隔离多服务器/多账号）。
public struct RemoteSelectionKey: Hashable, Sendable {
    public let sourceID: String
    public let path: String

    public init(sourceID: String, path: String) {
        self.sourceID = sourceID
        self.path = path
    }
}

/// 统一远端文件浏览器底部 Liquid Glass 勾选栏。
public struct RemoteSelectionBar: View {
    public let count: Int
    public let onClear: () -> Void
    public let onImport: () -> Void

    public init(count: Int, onClear: @escaping () -> Void, onImport: @escaping () -> Void) {
        self.count = count
        self.onClear = onClear
        self.onImport = onImport
    }

    public var body: some View {
        HStack(spacing: 12) {
            Text("已选 \(count) 项")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
            Button("清空", action: onClear)
                .font(.subheadline)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)

            Button(action: onImport) {
                Text("导入（\(count)）")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            .buttonStyle(.borderedProminent)
            .clipShape(Capsule())
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
    }
}

/// 基于统一 `RemoteBookSource` 协议的远端目录浏览器列表视图（供 WebDAV 与 SMB 共用）：
/// 自动支持下拉刷新、分页加载更多、目录推入、格式过滤、文件大小与修改日期展示及触觉反馈。
public struct RemoteFolderBrowserContent: View {
    public let source: any RemoteBookSource
    public let directoryPath: String
    public let title: String
    public let section: ShelfSection
    public let folderSymbol: String
    public let onOpenFolder: (RemoteFileItem) -> Void
    public let isSelected: (RemoteFileItem) -> Bool
    public let onToggleSelection: (RemoteFileItem) -> Void

    @State private var items: [RemoteFileItem] = []
    @State private var nextCursor: String?
    @State private var isLoading = false
    @State private var isLoadingMore = false
    @State private var errorMessage: String?
    @State private var selectionTick = 0

    public init(
        source: any RemoteBookSource,
        directoryPath: String,
        title: String,
        section: ShelfSection,
        folderSymbol: String = "folder.fill",
        onOpenFolder: @escaping (RemoteFileItem) -> Void,
        isSelected: @escaping (RemoteFileItem) -> Bool,
        onToggleSelection: @escaping (RemoteFileItem) -> Void
    ) {
        self.source = source
        self.directoryPath = directoryPath
        self.title = title
        self.section = section
        self.folderSymbol = folderSymbol
        self.onOpenFolder = onOpenFolder
        self.isSelected = isSelected
        self.onToggleSelection = onToggleSelection
    }

    public var body: some View {
        Group {
            if isLoading && items.isEmpty {
                ProgressView("正在读取目录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, items.isEmpty {
                ContentUnavailableView {
                    Label("无法读取目录", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") {
                        Task { await load(reset: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if items.isEmpty {
                ContentUnavailableView("此目录为空", systemImage: "folder")
            } else {
                List {
                    Section {
                        ForEach(items) { item in
                            if item.isDirectory {
                                Button {
                                    onOpenFolder(item)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: folderSymbol)
                                            .foregroundStyle(.tint)
                                            .frame(width: 24)
                                        Text(item.name)
                                            .foregroundStyle(.primary)
                                            .lineLimit(2)
                                        Spacer(minLength: 0)
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            } else {
                                let supported = section.supportsCloudFile(named: item.name)
                                let checked = isSelected(item)
                                Button {
                                    guard supported else { return }
                                    selectionTick += 1
                                    onToggleSelection(item)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(checked ? Color.accentColor : Color.secondary.opacity(supported ? 0.6 : 0.25))
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.name)
                                                .foregroundStyle(supported ? .primary : .secondary)
                                                .lineLimit(2)
                                            HStack(spacing: 8) {
                                                if item.size > 0 {
                                                    Text(ByteCountFormatter.string(fromByteCount: item.size, countStyle: .file))
                                                }
                                                if let date = item.modifiedAt {
                                                    Text(date, format: .dateTime.year().month().day())
                                                }
                                            }
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!supported)
                            }
                        }

                        if nextCursor != nil {
                            Button {
                                Task { await load(reset: false) }
                            } label: {
                                HStack {
                                    Spacer()
                                    if isLoadingMore {
                                        ProgressView()
                                    } else {
                                        Text("加载更多")
                                            .font(.subheadline)
                                    }
                                    Spacer()
                                }
                            }
                            .disabled(isLoadingMore)
                        }
                    } footer: {
                        Text(section.cloudImportFormatHint)
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable {
                    await load(reset: true)
                }
                .appSensoryFeedback(.selection, trigger: selectionTick)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if items.isEmpty {
                await load(reset: true)
            }
        }
    }

    private func load(reset: Bool) async {
        if reset {
            isLoading = true
            errorMessage = nil
        } else {
            guard !isLoadingMore else { return }
            isLoadingMore = true
        }
        defer {
            isLoading = false
            isLoadingMore = false
        }
        do {
            let page = try await source.listItems(at: directoryPath, cursor: reset ? nil : nextCursor)
            if reset {
                items = page.items
            } else {
                let existingIDs = Set(items.map(\.id))
                items.append(contentsOf: page.items.filter { !existingIDs.contains($0.id) })
            }
            nextCursor = page.nextCursor
        } catch {
            if error is CancellationError { return }
            if case WebDAVError.cancelled = error { return }
            if case SMBError.cancelled = error { return }
            errorMessage = error.localizedDescription
        }
    }
}
