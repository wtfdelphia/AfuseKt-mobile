import Foundation
import Network

// MARK: - 接收端（tvOS，batch1 G4）

/// 接收端：NWBrowser 发现 `_afusekt-send._tcp` → HTTP GET /payload.json 拉全量载荷。
/// - TVHomeView 顶部「来自手机」横排数据源（接收即显示，点按进详情）；
/// - 断线/换端点：browseResultsChangedHandler 重新拉取（幂等覆盖）。
@MainActor
final class SendToTVReceiver: ObservableObject {
    static let shared = SendToTVReceiver()

    /// 是否已发现手机发送端。
    @Published private(set) var isConnecting = false
    /// 手机发来的条目（新在前由发送端队列顺序决定；此处保持原序）。
    @Published private(set) var received: [SendPayload] = []

    private var browser: NWBrowser?
    private var lastEndpoint: NWEndpoint?

    func start() {
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        let newBrowser = NWBrowser(for: .bonjour(type: SendToTVService.bonjourType, domain: nil),
                                   using: parameters)
        newBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConnecting = (state == .ready)
            }
        }
        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            guard let self else { return }
            guard let endpoint = results.first?.endpoint, endpoint != self.lastEndpoint else { return }
            self.fetchPayload(from: endpoint)
        }
        self.browser = newBrowser
        newBrowser.start(queue: .main)
    }

    /// 拉取载荷：endpoint.hostPort → http://host:port/payload.json。
    private func fetchPayload(from endpoint: NWEndpoint) {
        lastEndpoint = endpoint
        guard case .hostPort(let host, let port) = endpoint else { return }
        guard var components = URLComponents() else { return }
        components.scheme = "http"
        components.host = String(describing: host)
        components.port = Int(port.rawValue)
        components.path = "/payload.json"
        guard let url = components.url else { return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data, let list = SendToTVService.decode(data) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.received = list.items
                // G10：控制载荷（栏目 / 字体 / 线路）幂等应用。
                if let control = list.control {
                    self.applyControl(control)
                }
            }
        }.resume()
    }

    private func applyControl(_ control: TVControlPayload) {
        switch control.kind {
        case .sections:
            if let keys = control.visibleSections {
                TVSectionStore.shared.apply(keys)
            }
        case .font:
            if let name = control.fontName,
               let fontURL = control.fontURL,
               let url = URL(string: fontURL) {
                TVFontStore.shared.install(name: name, url: url)
            }
        case .lines:
            TVLineSync.apply(lines: control.lines ?? [])
        case .customSections:
            // G15：自定义栏目（含 iOS 预取条目）幂等覆盖；空数组 = 清空隐藏。
            CustomSectionStore.shared.applyRemote(control.customSections ?? [])
        }
    }
}
