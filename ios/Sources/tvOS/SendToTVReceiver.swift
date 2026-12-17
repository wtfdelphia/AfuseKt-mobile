import Foundation
import Network

// MARK: - 接收端（tvOS，batch1 G4）

/// 接收端：NWBrowser 发现 `_afusekt-send._tcp` → HTTP GET /payload.json 拉全量载荷。
/// - TVHomeView 顶部「来自手机」横排数据源（接收即显示，点按进详情）；
/// - 触发链：bonjourWithTXTRecord 订阅 TXT——手机每次 send/sendControl 都递增
///   rev 写入 TXT → .changed(.metadataChanged) → 重解析重拉（幂等覆盖）。
@MainActor
final class SendToTVReceiver: ObservableObject {
    static let shared = SendToTVReceiver()

    /// 是否已发现手机发送端。
    @Published private(set) var isConnecting = false
    /// 手机发来的条目（新在前由发送端队列顺序决定；此处保持原序）。
    @Published private(set) var received: [SendPayload] = []

    private var browser: NWBrowser?
    /// G10 修复：browse 发现的 endpoint 是 .service（name/type/domain），
    /// 不是 .hostPort——先建 NWConnection 等 ready，再从 currentPath.remoteEndpoint
    /// 解析 host/port 后拉取；解析完成即取消连接（否则手机端 listener 会一直
    /// 挂着一个没发请求的空闲连接）。
    /// 按 endpoint 存放：两台手机同时开着 App 时各自独立解析，互不 cancel。
    private var resolvers: [NWEndpoint: NWConnection] = [:]

    func start() {
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        // bonjourWithTXTRecord：结果带 TXT 元数据，TXT 变化以 .changed(.metadataChanged)
        // 上报——手机第二次发送（rev 变化）靠这条链触发重拉（.bonjour 描述符不带 TXT）。
        let newBrowser = NWBrowser(for: .bonjourWithTXTRecord(type: SendToTVService.bonjourType, domain: nil),
                                   using: parameters)
        newBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isConnecting = (state == .ready)
            }
        }
        newBrowser.browseResultsChangedHandler = { [weak self] _, changes in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for change in changes {
                    switch change {
                    case .added(let result):
                        self.resolveAndFetch(result)
                    case .changed(_, let new, let flags):
                        // TXT（rev/pending）变化或新接口可用 → 重解析重拉；
                        // .identical / 单纯 interfaceRemoved 不构成重拉理由。
                        if flags.contains(.metadataChanged) || flags.contains(.interfaceAdded) {
                            self.resolveAndFetch(new)
                        }
                    case .removed(let result):
                        self.resolvers[result.endpoint]?.cancel()
                        self.resolvers[result.endpoint] = nil
                    case .identical:
                        break  // 结果重播且内容未变——无需重拉
                    @unknown default:
                        break  // SDK 未来新增 case 保守忽略（无 default 在 Swift 6 下即错；.identical 之祸同源）
                    }
                }
            }
        }
        self.browser = newBrowser
        newBrowser.start(queue: .main)
    }

    /// .service endpoint → NWConnection ready → currentPath.remoteEndpoint 解析 host/port → 拉载荷。
    private func resolveAndFetch(_ result: NWBrowser.Result) {
        let endpoint = result.endpoint
        resolvers[endpoint]?.cancel()
        let connection = NWConnection(to: endpoint, using: .tcp)
        resolvers[endpoint] = connection
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 字典键用 connection.endpoint（构造时传入，同一 endpoint），
                // 避免在闭包里额外捕获 NWEndpoint。
                guard self.resolvers[connection.endpoint] === connection else { return }
                switch state {
                case .ready:
                    // connection.endpoint 是构造时的 .service；ready 后解析出的
                    // host/port 在 currentPath.remoteEndpoint（NWEndpoint?）。
                    guard case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint else { return }
                    // 解析目的已达成——取消连接，释放手机端 listener 的空闲挂接。
                    connection.cancel()
                    self.fetchPayload(host: host, port: port)
                case .failed, .cancelled:
                    if self.resolvers[connection.endpoint] === connection { self.resolvers[connection.endpoint] = nil }
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
    }

    /// 拉取载荷：endpoint.hostPort → http://host:port/payload.json。
    private func fetchPayload(host: NWEndpoint.Host, port: NWEndpoint.Port) {
        // IPv6（含 %en0 scope）须加 [] 并把 % 转义为 %25，否则 URL 非法；
        // IPv4 原样。手工拼 URL 字符串（URLComponents.host 对括号/转义不稳）。
        let hostText = String(describing: host)
        let escaped = hostText.replacingOccurrences(of: "%", with: "%25")
        let hostPart = hostText.contains(":") ? "[\(escaped)]" : hostText
        guard let url = URL(string: "http://\(hostPart):\(port.rawValue)/payload.json") else { return }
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
            // G10 安全（临时）：任意 URL 下载 + 载荷文件名未过滤 ../——
            // 配对签名通道上线前停用。
            // TODO(G10-pairing)：6 位配对码 → 共享密钥 → 每载荷 HMAC 签名
            // 后恢复 TVFontStore.shared.install(name:url:)（文件名先过滤 ../）。
            break
        case .lines:
            // G10 安全（临时）：覆盖 TV 服务器线路，同网任何广播同名
            // Bonjour 服务的设备都能劫持，且不核对 serverID——停用。
            // TODO(G10-pairing)：签名通道上线后恢复 TVLineSync.apply，
            // 且仅 serverID 一致时应用。
            break
        case .customSections:
            // G15：自定义栏目（含 iOS 预取条目）幂等覆盖；空数组 = 清空隐藏。
            // TODO(G10-pairing)：与字体/线路一并纳入载荷签名（风险低：最多
            // TV 多出几个栏目，不泄露内容）。
            CustomSectionStore.shared.applyRemote(control.customSections ?? [])
        }
    }
}
