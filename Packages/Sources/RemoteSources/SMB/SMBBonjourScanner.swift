import Combine
import Foundation
import Network

/// 基于 Bonjour `_smb._tcp` 的局域网 SMB 设备自动发现扫描器：
/// 在「添加 SMB 服务器」页面自动探测附近开启共享的 NAS / Mac / Windows，一键填入主机名。
@MainActor
public final class SMBBonjourScanner: ObservableObject {
    public struct DiscoveredHost: Identifiable, Equatable, Sendable {
        public let id: String
        public let name: String
        public let host: String
        public let port: Int

        public init(id: String, name: String, host: String, port: Int = 445) {
            self.id = id
            self.name = name
            self.host = host
            self.port = port
        }
    }

    @Published public private(set) var hosts: [DiscoveredHost] = []
    @Published public private(set) var isScanning = false
    @Published public private(set) var statusMessage: String?

    private var browser: NWBrowser?

    public init() {}

    deinit {
        browser?.cancel()
    }

    public func start() {
        stop()
        let descriptor = NWBrowser.Descriptor.bonjour(type: "_smb._tcp", domain: nil)
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let newBrowser = NWBrowser(for: descriptor, using: params)
        newBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isScanning = true
                    self.statusMessage = nil
                case .waiting(let error):
                    self.isScanning = false
                    self.statusMessage = "等待本地网络权限或连接：\(error.localizedDescription)"
                case .failed(let error):
                    self.isScanning = false
                    self.statusMessage = "局域网扫描失败：\(error.localizedDescription)"
                case .cancelled:
                    self.isScanning = false
                default:
                    break
                }
            }
        }
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let parsed: [DiscoveredHost] = results.compactMap { result in
                guard case .service(let name, _, let domain, _) = result.endpoint else { return nil }
                let cleanDomain = domain.trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let host: String
                if cleanDomain.isEmpty || cleanDomain.lowercased() == "local" {
                    host = "\(name).local"
                } else {
                    host = "\(name).\(cleanDomain)"
                }
                return DiscoveredHost(id: "\(name)|\(host)", name: name, host: host, port: 445)
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            Task { @MainActor [weak self] in
                self?.hosts = parsed
            }
        }
        browser = newBrowser
        isScanning = true
        newBrowser.start(queue: .main)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        isScanning = false
    }
}
