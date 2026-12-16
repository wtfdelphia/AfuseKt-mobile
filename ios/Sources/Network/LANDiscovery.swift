import Foundation

// MARK: - 局域网发现（定制点 4：mDNS 自动发现 + 手动 IP 兜底）

struct DiscoveredServer: Identifiable, Equatable {
    var id: String { "\(name)|\(host):\(port)" }
    var name: String
    var host: String
    var port: Int
}

/// Emby 局域网发现：NetService 封装（mDNS），找不到时由 ServerSetupView 的手动输入兜底。
final class LANDiscovery: NSObject, ObservableObject {
    @Published private(set) var servers: [DiscoveredServer] = []
    @Published private(set) var isSearching = false

    /// Emby 服务器广播的 mDNS 服务类型；若服务端未开启可退化为手动 IP。
    static let serviceType = "_embywebsockets._tcp"
    private static let domain = "local"
    private static let resolveTimeout: TimeInterval = 8

    private var browser: NSNetServiceBrowser?

    func start() {
        stop()
        servers = []
        isSearching = true
        let netServiceBrowser = NSNetServiceBrowser()
        netServiceBrowser.delegate = self
        netServiceBrowser.searchForServices(ofType: Self.serviceType, inDomain: Self.domain)
        browser = netServiceBrowser
    }

    func stop() {
        browser?.stop()
        browser?.delegate = nil
        browser = nil
        isSearching = false
    }

    private func publish(_ server: DiscoveredServer) {
        DispatchQueue.main.async {
            guard !self.servers.contains(server) else { return }
            self.servers.append(server)
            self.isSearching = false
        }
    }
}

extension LANDiscovery: NSNetServiceBrowserDelegate {
    func netServiceBrowser(_ netServiceBrowser: NSNetServiceBrowser,
                           didFind netService: NSNetService,
                           more: Bool) {
        netService.delegate = self
        netService.resolve(withTimeout: Self.resolveTimeout)
    }

    func netServiceBrowser(_ netServiceBrowser: NSNetServiceBrowser,
                           didRemove netService: NSNetService,
                           more: Bool) {
        let removed = DiscoveredServer(name: Self.cleanName(netService.name),
                                       host: netService.hostName ?? "",
                                       port: netService.port)
        DispatchQueue.main.async {
            self.servers.removeAll { $0.id == removed.id }
        }
    }

    func netServiceBrowserDidStopSearch(_ netServiceBrowser: NSNetServiceBrowser) {
        DispatchQueue.main.async { self.isSearching = false }
    }

    func netServiceBrowser(_ netServiceBrowser: NSNetServiceBrowser,
                           didNotSearch errorDict: [String: NSNumber]) {
        DispatchQueue.main.async { self.isSearching = false }
    }

    private static func cleanName(_ raw: String) -> String {
        raw.hasSuffix(".\(domain)") ? String(raw.dropLast(domain.count + 1)) : raw
    }
}

extension LANDiscovery: NSNetServiceDelegate {
    func netServiceDidResolveAddress(_ sender: NSNetService) {
        guard let hostName = sender.hostName, !hostName.isEmpty else { return }
        publish(DiscoveredServer(name: Self.cleanName(sender.name),
                                 host: hostName,
                                 port: sender.port))
    }

    func netService(_ sender: NSNetService, didNotResolve errorDict: [String: NSNumber]) {
        // 解析失败：该服务忽略，等用户手动输入兜底。
    }
}
