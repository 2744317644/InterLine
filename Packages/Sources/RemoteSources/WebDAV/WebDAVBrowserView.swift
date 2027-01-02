import InterLineCore
import SwiftData
import SwiftUI

public struct WebDAVBrowserRequest: Identifiable, Equatable {
    public let id = UUID()
    public let section: ShelfSection

    public init(section: ShelfSection) {
        self.section = section
    }
}

/// 独立的「从 WebDAV 导入」浏览器：底层复用统一 `RemoteFolderBrowserContent` 与 `RemoteSelectionBar`。
public struct WebDAVBrowserView: View {
    @EnvironmentObject private var webdav: WebDAVStore
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public let section: ShelfSection
    /// 勾选完成后交给 App 壳层统一排队导入（避免远端模块反向依赖书架模型）。
    public let onImport: ([RemoteFileItem], any RemoteBookSource, ShelfSection, ModelContext) -> Void
    @State private var selectedServerID: UUID?
    @State private var path: [RemoteFolderRoute] = []
    @State private var selection: [RemoteSelectionKey: (source: any RemoteBookSource, item: RemoteFileItem)] = [:]
    @State private var showAddServer = false
    @State private var showSettings = false

    private var activeServer: WebDAVServer? {
        if let id = selectedServerID, let matched = webdav.server(for: id) {
            return matched
        }
        return webdav.servers.first
    }

    public init(
        section: ShelfSection,
        onImport: @escaping ([RemoteFileItem], any RemoteBookSource, ShelfSection, ModelContext) -> Void
    ) {
        self.section = section
        self.onImport = onImport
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

                if let server = activeServer, let source = try? webdav.makeRemoteSource(for: server) {
                    RemoteFolderBrowserContent(
                        source: source,
                        directoryPath: server.normalizedRootPath,
                        title: server.displayName,
                        section: section,
                        onOpenFolder: { item in
                            path.append(RemoteFolderRoute(sourceID: source.sourceID, path: item.path, title: item.name))
                        },
                        isSelected: { item in
                            selection[RemoteSelectionKey(sourceID: source.sourceID, path: item.path)] != nil
                        },
                        onToggleSelection: { item in
                            toggle(item, source: source)
                        }
                    )
                    .id("\(source.sourceID)|\(server.normalizedRootPath)")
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
            .navigationDestination(for: RemoteFolderRoute.self) { route in
                if let server = webdav.servers.first(where: { "webdav.\($0.id.uuidString)" == route.sourceID }),
                   let source = try? webdav.makeRemoteSource(for: server) {
                    RemoteFolderBrowserContent(
                        source: source,
                        directoryPath: route.path,
                        title: route.title,
                        section: section,
                        onOpenFolder: { item in
                            path.append(RemoteFolderRoute(sourceID: source.sourceID, path: item.path, title: item.name))
                        },
                        isSelected: { item in
                            selection[RemoteSelectionKey(sourceID: source.sourceID, path: item.path)] != nil
                        },
                        onToggleSelection: { item in
                            toggle(item, source: source)
                        }
                    )
                    .id("\(route.sourceID)|\(route.path)")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !selection.isEmpty {
                RemoteSelectionBar(
                    count: selection.count,
                    onClear: { selection.removeAll() },
                    onImport: { importSelection() }
                )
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
            let validSourceIDs = Set(updated.map { "webdav.\($0.id.uuidString)" })
            let validIDs = Set(updated.map(\.id))
            if let current = selectedServerID, !validIDs.contains(current) {
                selectedServerID = updated.first?.id
                path.removeAll()
            } else if selectedServerID == nil {
                selectedServerID = updated.first?.id
            }
            selection = selection.filter { validSourceIDs.contains($0.key.sourceID) }
        }
    }

    private func toggle(_ item: RemoteFileItem, source: any RemoteBookSource) {
        let key = RemoteSelectionKey(sourceID: source.sourceID, path: item.path)
        if selection[key] != nil {
            selection.removeValue(forKey: key)
        } else {
            selection[key] = (source, item)
        }
    }

    private func importSelection() {
        let grouped = Dictionary(grouping: selection.values, by: { $0.source.sourceID })
        for (_, entries) in grouped {
            guard let source = entries.first?.source else { continue }
            let sorted = entries.map(\.item).sorted { lhs, rhs in
                let order = lhs.name.localizedStandardCompare(rhs.name)
                if order != .orderedSame { return order == .orderedAscending }
                return lhs.path < rhs.path
            }
            onImport(sorted, source, section, context)
        }
        selection.removeAll()
        dismiss()
    }
}
