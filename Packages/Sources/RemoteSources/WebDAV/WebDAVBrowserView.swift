import SwiftData
import SwiftUI
import InterLineCore

public struct WebDAVBrowserRequest: Identifiable, Equatable {
    public let id = UUID()
    public let section: ShelfSection

    public init(section: ShelfSection) {
        self.section = section
    }
}

/// 独立的「从 WebDAV 导入」浏览器：选择服务器 → 浏览目录 → 勾选可导入 EPUB/PDF/MOBI → 流式下载入库。
public struct WebDAVBrowserView: View {
    @EnvironmentObject private var webdav: WebDAVStore
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let section: ShelfSection
    /// 勾选完成后交给 App 壳层统一排队导入（避免远端模块反向依赖书架模型）。
    public let onImport: ([WebDAVDownloadItem], WebDAVStore, ShelfSection, ModelContext) -> Void
    @State private var selectedServerID: UUID?
    @State private var path: [WebDAVFolderRoute] = []
    @State private var selection: [WebDAVSelectionKey: WebDAVDownloadItem] = [:]
    @State private var showAddServer = false
    @State private var showSettings = false

    private struct WebDAVFolderRoute: Hashable {
        let serverID: UUID
        let path: String
        let title: String
    }

    private struct WebDAVSelectionKey: Hashable {
        let serverID: UUID
        let path: String
    }

    private var activeServer: WebDAVServer? {
        if let id = selectedServerID, let matched = webdav.server(for: id) {
            return matched
        }
        return webdav.servers.first
    }

    public var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                if webdav.servers.count > 1, let active = activeServer {
                    Picker("服务器", selection: Binding(
                        get: { active.id },
                        set: { newID in
                            selectedServerID = newID
                            path.removeAll()
                        }
                    )) {
                        ForEach(webdav.servers) { server in
                            Text(server.displayName).tag(server.id)
                        }
                    }
                    .pickerStyle(.segmented)
                    .appSensoryFeedback(.selection, trigger: selectedServerID)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
                }

                if let server = activeServer {
                    WebDAVFolderListView(
                        server: server,
                        directoryPath: server.normalizedRootPath,
                        title: server.displayName,
                        section: section,
                        onOpenFolder: { entry in
                            path.append(WebDAVFolderRoute(serverID: server.id, path: entry.path, title: entry.name))
                        },
                        isSelected: { entry in
                            selection[WebDAVSelectionKey(serverID: server.id, path: entry.path)] != nil
                        },
                        onToggleSelection: { entry in
                            toggle(entry, serverID: server.id)
                        }
                    )
                    .id("\(server.id.uuidString)|\(server.normalizedRootPath)")
                } else {
                    ContentUnavailableView {
                        Label("尚未配置 WebDAV 服务器", systemImage: "server.rack")
                    } description: {
                        Text("添加坚果云、NAS 或 OpenList / AList 服务器后，即可直接浏览目录并导入\(section.rawValue)。")
                    } actions: {
                        Button("添加 WebDAV 服务器") {
                            showAddServer = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("从 WebDAV 导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("WebDAV 设置")
                }
            }
            .navigationDestination(isPresented: $showSettings) {
                WebDAVSettingsView()
            }
            .navigationDestination(for: WebDAVFolderRoute.self) { route in
                if let server = webdav.server(for: route.serverID) {
                    WebDAVFolderListView(
                        server: server,
                        directoryPath: route.path,
                        title: route.title,
                        section: section,
                        onOpenFolder: { entry in
                            path.append(WebDAVFolderRoute(serverID: server.id, path: entry.path, title: entry.name))
                        },
                        isSelected: { entry in
                            selection[WebDAVSelectionKey(serverID: server.id, path: entry.path)] != nil
                        },
                        onToggleSelection: { entry in
                            toggle(entry, serverID: server.id)
                        }
                    )
                    .id("\(route.serverID.uuidString)|\(route.path)")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !selection.isEmpty {
                HStack(spacing: 12) {
                    Text("已选 \(selection.count) 项")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 0)
                    Button("清空") {
                        selection.removeAll()
                    }
                    .font(.subheadline)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)

                    Button {
                        importSelection()
                    } label: {
                        Text("导入（\(selection.count)）")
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
                .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.25), value: selection.isEmpty)
        .sheet(isPresented: $showAddServer) {
            WebDAVServerEditorSheet(server: nil)
        }
        .onAppear {
            if selectedServerID == nil {
                selectedServerID = webdav.syncConfig.serverID ?? webdav.servers.first?.id
            }
        }
        .onChange(of: webdav.servers) { _, updated in
            let validIDs = Set(updated.map(\.id))
            if let current = selectedServerID, !validIDs.contains(current) {
                selectedServerID = updated.first?.id
                path.removeAll()
            } else if selectedServerID == nil {
                selectedServerID = updated.first?.id
            }
            selection = selection.filter { validIDs.contains($0.key.serverID) }
        }
    }

    private func toggle(_ entry: WebDAVEntry, serverID: UUID) {
        let key = WebDAVSelectionKey(serverID: serverID, path: entry.path)
        if selection[key] != nil {
            selection.removeValue(forKey: key)
        } else {
            selection[key] = WebDAVDownloadItem(serverID: serverID, entry: entry)
        }
    }

    private func importSelection() {
        let items = selection.values.sorted { lhs, rhs in
            let order = lhs.entry.name.localizedStandardCompare(rhs.entry.name)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.entry.path < rhs.entry.path
        }
        guard !items.isEmpty else { return }
        selection.removeAll()
        onImport(items, webdav, section, context)
        dismiss()
    }

    public init(
        section: ShelfSection,
        onImport: @escaping ([WebDAVDownloadItem], WebDAVStore, ShelfSection, ModelContext) -> Void
    ) {
        self.section = section
        self.onImport = onImport
    }
}

private struct WebDAVFolderListView: View {
    @EnvironmentObject private var webdav: WebDAVStore

    let server: WebDAVServer
    let directoryPath: String
    let title: String
    let section: ShelfSection
    let onOpenFolder: (WebDAVEntry) -> Void
    let isSelected: (WebDAVEntry) -> Bool
    let onToggleSelection: (WebDAVEntry) -> Void

    @State private var entries: [WebDAVEntry] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var selectionTick = 0

    var body: some View {
        Group {
            if isLoading && entries.isEmpty {
                ProgressView("正在读取目录…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, entries.isEmpty {
                ContentUnavailableView {
                    Label("无法读取目录", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(errorMessage)
                } actions: {
                    Button("重试") {
                        Task { await load() }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if entries.isEmpty {
                ContentUnavailableView("此目录为空", systemImage: "folder")
            } else {
                List {
                    Section {
                        ForEach(entries) { entry in
                            if entry.isDirectory {
                                Button {
                                    onOpenFolder(entry)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: "folder.fill")
                                            .foregroundStyle(.tint)
                                            .frame(width: 24)
                                        Text(entry.name)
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
                                let supported = section.supportsCloudFile(named: entry.name)
                                let checked = isSelected(entry)
                                Button {
                                    guard supported else { return }
                                    selectionTick += 1
                                    onToggleSelection(entry)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                                            .foregroundStyle(checked ? Color.accentColor : Color.secondary.opacity(supported ? 0.6 : 0.25))
                                            .frame(width: 24)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.name)
                                                .foregroundStyle(supported ? .primary : .secondary)
                                                .lineLimit(2)
                                            HStack(spacing: 8) {
                                                if entry.size > 0 {
                                                    Text(ByteCountFormatter.string(fromByteCount: entry.size, countStyle: .file))
                                                }
                                                if let date = entry.modifiedAt {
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
                    } footer: {
                        Text(section.cloudImportFormatHint)
                    }
                }
                .listStyle(.insetGrouped)
                .refreshable {
                    await load()
                }
                .appSensoryFeedback(.selection, trigger: selectionTick)
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task {
            if entries.isEmpty {
                await load()
            }
        }
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            let client = try webdav.makeClient(for: server)
            entries = try await client.listDirectory(at: directoryPath)
        } catch {
            if case WebDAVError.cancelled = error { return }
            errorMessage = error.localizedDescription
        }
    }
}
