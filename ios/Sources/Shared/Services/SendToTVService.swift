import Foundation
import Network

// MARK: - 发送到 TV（batch1 G4，iOS ↔ tvOS 定制核心的另一半）

/// 发送载荷：iPhone → TV 的一条条目（≤20 条 FIFO，SendToTVService.queueLimit）。
struct SendPayload: Codable, Identifiable, Equatable {
    var itemID: String
    var name: String
    /// 海报直链（tvOS 端 AsyncImage 展示；拿不到为 nil → 占位图）。
    var artworkURL: String?
    var sentAt: Date

    var id: String { itemID }
}

/// 载荷容器（HTTP 端点 JSON：{items:[…]}）。
struct SendPayloadList: Codable {
    var items: [SendPayload]
}

/// 通道常量与编解码。
///
/// 通道形态（App Group 不跨设备，故走 LAN）：
/// - iOS 侧 SendToTVHost：NWListener 广播 `_afusekt-send._tcp`
///   （TXT 记录带 pending 数）+ HTTP GET /payload.json 返回条目 JSON；
/// - tvOS 侧 SendToTVReceiver：NWBrowser 发现后拉取；
/// - 兜底：LAN 不通（listener 未就绪）→ 写 Emby 播放列表「来自 iPhone」。
///
/// Network.framework 双端可用（NWListener/NWBrowser/NWConnection 均 iOS 12+ /
/// tvOS 12+）；host 放 Shared 因 DetailView（Shared）双端都要能调 send。
enum SendToTVService {
    /// mDNS 服务类型（LANDiscovery 的 _embyxmrpc 同款命名习惯）。
    static let bonjourType = "_afusekt-send._tcp"
    /// 队列上限（PLAN：≤20 条 FIFO）。
    static let queueLimit = 20
    /// 兜底播放列表名（strings.xml: tmdb_send_to_tv_* 语义）。
    static let fallbackPlaylistName = "来自 iPhone"

    static func encode(_ list: SendPayloadList) -> Data? {
        try? JSONEncoder().encode(list)
    }

    static func decode(_ data: Data) -> SendPayloadList? {
        try? JSONDecoder().decode(SendPayloadList.self, from: data)
    }
}

// MARK: - 发送端（iOS 主用；NWListener 双端可编译）

/// 发送端：广播服务 + 待发送队列（FIFO ≤20）。
/// - start() 懒启动；send() 在 listener 未就绪时返回 false → 调用方走
///   播放列表「来自 iPhone」兜底（strings.xml: tmdb_send_to_tv_failed
///   「发送失败。请确认手机和 TV 在同一局域网…」语义）；
/// - 每个连接只回一份 {items:[…]} JSON 后关闭（tvOS 端一次拉全量）。
@MainActor
final class SendToTVHost: ObservableObject {
    static let shared = SendToTVHost()

    /// listener 是否就绪（false → 调用方走兜底）。
    @Published private(set) var isListening = false
    @Published private(set) var pendingCount = 0

    private var listener: NWListener?
    private var queue: [SendPayload] = []

    func start() {
        guard listener == nil else { return }
        do {
            let newListener = try NWListener(using: .tcp)
            newListener.service = NWListener.Service(type: SendToTVService.bonjourType,
                                                     name: "Afusekt Send")
            newListener.newConnectionHandler = { [weak self] connection in
                Task { @MainActor [weak self] in
                    self?.handle(connection)
                }
            }
            newListener.stateUpdateHandler = { [weak self] state in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.isListening = (state == .ready)
                    if state == .ready {
                        self.updateTXTRecord()
                    }
                }
            }
            self.listener = newListener
            newListener.start(queue: .main)
        } catch {
            self.listener = nil
            self.isListening = false
        }
    }

    /// 入队（FIFO ≤20 条）；返回是否成功（false → 调用方走兜底）。
    func send(_ payload: SendPayload) -> Bool {
        start()
        guard listener != nil else { return false }
        queue.append(payload)
        if queue.count > SendToTVService.queueLimit {
            queue.removeFirst(queue.count - SendToTVService.queueLimit)
        }
        pendingCount = queue.count
        updateTXTRecord()
        return true
    }

    /// TXT 记录带 pending 数（tvOS/系统侧可见）。
    private func updateTXTRecord() {
        listener?.service?.txtRecord = ["pending": "\(queue.count)"]
    }

    // MARK: 连接处理

    private func handle(_ connection: NWConnection) {
        connection.stateUpdateHandler = { state in
            guard case .ready = state else { return }
            // 请求行不解析：任意 GET 都回全量载荷（简单可靠）。
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { _, _, _, _ in
                self.respond(connection)
            }
        }
        connection.start(queue: .main)
    }

    private func respond(_ connection: NWConnection) {
        let body = SendToTVService.encode(SendPayloadList(items: queue)) ?? Data("[]".utf8)
        let header = "HTTP/1.1 200 OK\r\n"
            + "Content-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\n"
            + "Connection: close\r\n\r\n"
        var response = Data(header.utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }
}
