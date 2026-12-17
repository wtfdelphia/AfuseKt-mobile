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
    /// G10（4c-0）：HMAC-SHA256 签名（hex；对本字段置 nil 后的 JSON 字节计算）。
    /// nil = 未签名（未配对）；配对通道两端验签（SendToTVReceiver.respond）。
    var sig: String? = nil

    var id: String { itemID }
}

/// 载荷容器（HTTP 端点 JSON：{items:[…]}）。
struct SendPayloadList: Codable {
    var items: [SendPayload]
    /// G10：最近一次控制载荷（栏目 / 字体 / 线路）——TV 端拉取后幂等应用；
    /// 无控制载荷时缺省（旧 JSON 解码兼容）。
    var control: TVControlPayload? = nil
}

// MARK: - G10 TV 控制通道（栏目 / 字体 / 线路）

/// 控制载荷种类。
enum TVControlKind: String, Codable {
    /// TV 首页栏目显隐（visibleSections）。
    case sections
    /// 字幕字体下发（fontName + fontURL，TV 端下载存 App Group）。
    case font
    /// 线路同步（Pro；serverName + lines，TV 端替换当前服务器线路）。
    case lines
    /// 自定义栏目下发（batch4b G15；customSections——iOS 预取条目随载荷下发，
    /// tvOS 直接渲染不再取数；可选字段新旧互通）。
    case customSections
}

/// TV 控制载荷：经 G4 通道（4c-0 反转后 TV listener + 手机 POST）下发，
/// 与条目队列共用同一 HTTP 端点（SendPayloadList.control）；
/// 与 SendPayload 同带 HMAC sig 字段（G10 配对签名）。
struct TVControlPayload: Codable {
    var kind: TVControlKind
    /// sections：可见栏目 key 列表（顺序即展示顺序）。
    var visibleSections: [String]?
    /// font：字体名称 + 下载地址。
    var fontName: String?
    var fontURL: String?
    /// lines：发送端当前服务器名与线路列表。
    var serverName: String?
    var lines: [ServerLine]?
    /// lines：发送端服务器 ID（= EmbyServerConfig.id；TV 端仅同 ID 才应用，
    /// 防同网同名服务劫持——G10 恢复 TVLineSync 的核对项）。
    var serverID: String?
    /// customSections：自定义栏目 + 预取条目（batch4b G15；nil / 空数组 →
    /// tvOS 分节隐藏——新旧 payload 互通由 Codable 可选字段保证）。
    var customSections: [CustomSectionDTO]? = nil
    /// G10（4c-0）：HMAC-SHA256 签名（hex；语义同 SendPayload.sig）。
    var sig: String? = nil
}

// MARK: G10 载荷签名（4c-0；HMAC 键 = PairingStore.keyHex）

extension SendPayload {
    /// 原位签名：sig 先置 nil 编码 → HMAC-SHA256 → 回写 sig。
    /// 无密钥（keyHex nil）→ sig 保持 nil（未签名载荷；TV 无钥时才接受）。
    mutating func sign(withKeyHex keyHex: String?) {
        sig = nil
        guard let keyHex, let data = try? JSONEncoder().encode(self) else { return }
        sig = PairingStore.hmacHex(data, keyHex: keyHex)
    }

    /// 校验收到的签名：sig 置 nil 的副本重编码重算比对。
    func isSignatureValid(withKeyHex keyHex: String) -> Bool {
        guard let sig, !sig.isEmpty else { return false }
        var copy = self
        copy.sig = nil
        guard let data = try? JSONEncoder().encode(copy) else { return false }
        return PairingStore.hmacHex(data, keyHex: keyHex) == sig
    }
}

extension TVControlPayload {
    /// 原位签名（语义同 SendPayload.sign）。
    mutating func sign(withKeyHex keyHex: String?) {
        sig = nil
        guard let keyHex, let data = try? JSONEncoder().encode(self) else { return }
        sig = PairingStore.hmacHex(data, keyHex: keyHex)
    }

    /// 校验收到的签名（语义同 SendPayload.isSignatureValid）。
    func isSignatureValid(withKeyHex keyHex: String) -> Bool {
        guard let sig, !sig.isEmpty else { return false }
        var copy = self
        copy.sig = nil
        guard let data = try? JSONEncoder().encode(copy) else { return false }
        return PairingStore.hmacHex(data, keyHex: keyHex) == sig
    }
}

// MARK: - G10 TV 栏目配置

/// TV 首页栏目配置：key ↔ 显隐。App Group 持久化（同设备 iPhone→TV 直读）
/// + G4 通道下发（跨设备）。strings.xml: tmdb_send_to_tv_success
/// 「已发送 %1$d 个自定义栏目到 TV」语义。
final class TVSectionStore: ObservableObject {
    static let shared = TVSectionStore()

    /// 栏目注册项（顺序 = 展示顺序）。
    struct Section: Identifiable {
        var key: String
        var title: String
        var systemImage: String
        var id: String { key }
    }

    /// 可配置栏目：来自手机 / 本地库 / 媒体库。
    static let registry: [Section] = [
        Section(key: "phone", title: "来自手机", systemImage: "iphone"),
        Section(key: "local", title: "本地库", systemImage: "folder"),
        Section(key: "library", title: "媒体库", systemImage: "film.stack"),
    ]

    private let defaults: UserDefaults
    private static let storageKey = "afusekt.tv.sections"

    /// 可见栏目 key（默认全显；顺序 = registry 顺序）。
    @Published private(set) var visibleKeys: [String]

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        if let data = store.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            self.visibleKeys = decoded
        } else {
            self.visibleKeys = Self.registry.map { $0.key }
        }
    }

    func isVisible(_ key: String) -> Bool {
        visibleKeys.contains(key)
    }

    func setVisible(_ key: String, _ visible: Bool) {
        var keys = visibleKeys
        if visible {
            if !keys.contains(key),
               let index = Self.registry.firstIndex(where: { $0.key == key }) {
                keys.insert(key, at: min(index, keys.count))
            }
        } else {
            keys.removeAll { $0 == key }
        }
        visibleKeys = keys
        persist()
    }

    /// 应用通道下发的栏目列表（跨设备；非法 key 过滤）。
    func apply(_ keys: [String]) {
        let allowed = Set(Self.registry.map { $0.key })
        visibleKeys = keys.filter { allowed.contains($0) }
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(visibleKeys) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

// MARK: - G10 TV 字幕字体存储

/// TV 端字幕字体存储：收到字体 URL → 下载存 App Group 容器 fonts/，
/// JSON 清单持久化。「字幕字体列表可用」的接入点：PlayerView 字幕设置
/// 处按 fileURL(for:) 取字体（当前仅存储 + 列表展示，接入点注释）。
final class TVFontStore: ObservableObject {
    static let shared = TVFontStore()

    struct FontRef: Codable, Identifiable, Equatable {
        var name: String
        var fileName: String
        var id: String { fileName }
    }

    private let defaults: UserDefaults
    private static let storageKey = "afusekt.tv.fonts"

    @Published private(set) var fonts: [FontRef] = []
    @Published private(set) var installingName: String?
    @Published private(set) var lastErrorMessage: String?

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        if let data = store.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([FontRef].self, from: data) {
            self.fonts = decoded
        }
    }

    /// 下载并保存字体（App Group 容器 fonts/；无容器时退临时目录）。
    func install(name: String, url: URL) {
        installingName = name
        lastErrorMessage = nil
        URLSession.shared.dataTask(with: url) { [weak self] data, _, error in
            guard let self else { return }
            Task { @MainActor in
                self.installingName = nil
                guard let data, error == nil else {
                    self.lastErrorMessage = "字体下载失败：\((error ?? EmbyError.transport("空响应")).localizedDescription)"
                    return
                }
                let container = FileManager.default
                    .containerURL(forSecurityApplicationGroupIdentifier: EmbyLANWriteBridge.appGroupID)
                    ?? FileManager.default.temporaryDirectory
                let directory = container.appendingPathComponent("fonts", isDirectory: true)
                try? FileManager.default.createDirectory(at: directory,
                                                         withIntermediateDirectories: true)
                let safeName = name.replacingOccurrences(of: "/", with: "_")
                let fileExtension = url.pathExtension.isEmpty ? "ttf" : url.pathExtension
                let fileName = "\(safeName).\(fileExtension)"
                do {
                    try data.write(to: directory.appendingPathComponent(fileName))
                } catch {
                    self.lastErrorMessage = "字体保存失败：\(error.localizedDescription)"
                    return
                }
                var updated = self.fonts.filter { $0.fileName != fileName }
                updated.append(FontRef(name: name, fileName: fileName))
                self.fonts = updated
                if let encoded = try? JSONEncoder().encode(updated) {
                    self.defaults.set(encoded, forKey: Self.storageKey)
                }
            }
        }.resume()
    }

    /// 字体文件 URL（无则 nil）。
    func fileURL(for ref: FontRef) -> URL? {
        let container = FileManager.default
            .containerURL(forSecurityApplicationGroupIdentifier: EmbyLANWriteBridge.appGroupID)
            ?? FileManager.default.temporaryDirectory
        let url = container.appendingPathComponent("fonts").appendingPathComponent(ref.fileName)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }
}

// MARK: - G10 线路同步（TV 端应用）

/// 线路同步应用（TV 端；G10 恢复）：用发送端线路替换 TV 当前服务器配置的
/// 线路，局域网优先线路存在时同步设为当前线路；无服务器配置或 serverID
/// 与 TV 当前服务器不一致时忽略（防同网同名 Bonjour 服务劫持）。
enum TVLineSync {
    @MainActor
    static func apply(lines: [ServerLine], serverID: String) {
        guard !lines.isEmpty,
              var config = EmbyLANWriteBridge.shared.loadServerConfig(),
              config.id.uuidString == serverID else { return }
        config.lines = lines
        config.currentLineID = lines.first(where: { $0.lanPriority })?.id
        EmbyLANWriteBridge.shared.saveServerConfig(config)
    }
}

/// 通道常量与编解码。
///
/// 通道形态（App Group 不跨设备，故走 LAN；4c-0 架构反转）：
/// - tvOS 侧 SendToTVReceiver：NWListener 广播 `_afusekt-tv._tcp`
///   （TXT 记录带 `pair=` 6 位配对码）+ HTTP POST /payload.json 收全量载荷；
/// - iOS 侧 SendToTVHost：NWBrowser 发现 TV 后主动 POST（items + control，
///   逐载荷 HMAC sig）——手机切后台不再影响 TV 收数（旧形态手机 listener
///   挂起 → TV 拉不到，是反转的动因）；
/// - 兜底：TV 未发现（端点未解析）→ 写 Emby 播放列表「来自 iPhone」。
///
/// Network.framework 双端可用（NWListener/NWBrowser/NWConnection 均 iOS 12+ /
/// tvOS 12+）；host 放 Shared 因 DetailView（Shared）双端都要能调 send。
enum SendToTVService {
    /// mDNS 服务类型（LANDiscovery 的 _embyxmrpc 同款命名习惯；
    /// 4c-0 反转后 TV 广播、手机浏览——project.yml NSBonjourServices 同步）。
    static let tvBonjourType = "_afusekt-tv._tcp"
    /// mDNS 服务名（TV 广播）。
    static let tvBonjourName = "Afusekt TV"
    /// 队列上限（PLAN：≤20 条 FIFO）。
    static let queueLimit = 20
    /// 兜底播放列表名（strings.xml: tmdb_send_to_tv_* 语义）。
    static let fallbackPlaylistName = "来自 iPhone"

    /// 解析出的 host/port → 载荷端点 URL。
    /// IPv6（含 %en0 scope）须加 [] 并把 % 转义为 %25，否则 URL 非法；
    /// IPv4 原样。手工拼 URL 字符串（URLComponents.host 对括号/转义不稳）。
    static func payloadURL(host: NWEndpoint.Host, port: NWEndpoint.Port) -> URL? {
        let hostText = String(describing: host)
        let escaped = hostText.replacingOccurrences(of: "%", with: "%25")
        let hostPart = hostText.contains(":") ? "[\(escaped)]" : hostText
        return URL(string: "http://\(hostPart):\(port.rawValue)/payload.json")
    }

    static func encode(_ list: SendPayloadList) -> Data? {
        try? JSONEncoder().encode(list)
    }

    static func decode(_ data: Data) -> SendPayloadList? {
        try? JSONDecoder().decode(SendPayloadList.self, from: data)
    }
}

// MARK: - 发送端（iOS 主用；NWBrowser/NWConnection 双端可编译）

/// 发送端（4c-0 架构反转）：手机不再开 listener 供 TV 拉取——
/// NWBrowser 发现 TV 的 `_afusekt-tv._tcp` 广播（TXT `pair=` 配对码，
/// 发现即自动采用）→ 主动 POST 全量载荷（条目 + 控制载荷，逐载荷 HMAC sig）。
/// - send()/sendControl() 懒启动 + 入队 + flush；TV 未发现时返回 false
///   → 调用方走兜底写 Emby 播放列表「来自 iPhone」
///   （strings.xml: tmdb_send_to_tv_failed 语义）；
/// - Y1：按 endpoint 存在途 POST 任务——新发送先 cancel 旧任务
///   （两次快速发送，旧响应后到不覆盖新载荷）；
/// - Y2：多手机同时在线 → TV 端 `received` 为 last-write-wins（见 flush 注）。
@MainActor
final class SendToTVHost: ObservableObject {
    static let shared = SendToTVHost()

    /// TV 通道是否就绪（至少一个 TV 端点解析成功；false → 调用方走兜底）。
    @Published private(set) var isListening = false
    @Published private(set) var pendingCount = 0
    /// 最近一次控制载荷（随条目一并 POST；TV 端幂等应用）。
    @Published private(set) var lastControl: TVControlPayload?

    private var browser: NWBrowser?
    /// .service endpoint → 解析用 NWConnection（ready → currentPath.remoteEndpoint
    /// 得 host/port 后取消连接——与旧接收端同款解析法）。
    private var resolvers: [NWEndpoint: NWConnection] = [:]
    /// 已解析的 TV 端点（键 = .service endpoint；多台 TV 各自独立）。
    private var tvEndpoints: [NWEndpoint: (host: NWEndpoint.Host, port: NWEndpoint.Port)] = [:]
    /// Y1：按 endpoint 存在途 POST 任务——新 flush 先 cancel 旧任务。
    /// 完成回调不主动清理（cancel 已完成任务为 no-op，下次 flush 直接覆盖）；
    /// 端点 .removed 时统一移除。
    private var inflightTasks: [NWEndpoint: URLSessionTask] = [:]

    private var queue: [SendPayload] = []

    func start() {
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        // bonjourWithTXTRecord：结果带 TXT 元数据——配对码 `pair=` 从这里自动采用。
        let newBrowser = NWBrowser(for: .bonjourWithTXTRecord(type: SendToTVService.tvBonjourType, domain: nil),
                                   using: parameters)
        newBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.refreshChannelState()
            }
        }
        newBrowser.browseResultsChangedHandler = { [weak self] _, changes in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for change in changes {
                    switch change {
                    case .added(let result):
                        self.adoptPairCode(from: result.metadata)
                        self.resolveAndFlush(result)
                    case .changed(_, let new, let flags):
                        // TXT 变化（TV 重新配对换码）或新接口可用 → 重解析 + flush。
                        if flags.contains(.metadataChanged) || flags.contains(.interfaceAdded) {
                            self.adoptPairCode(from: new.metadata)
                            self.resolveAndFlush(new)
                        }
                    case .removed(let result):
                        self.resolvers[result.endpoint]?.cancel()
                        self.resolvers[result.endpoint] = nil
                        self.inflightTasks[result.endpoint]?.cancel()
                        self.inflightTasks.removeValue(forKey: result.endpoint)
                        self.tvEndpoints.removeValue(forKey: result.endpoint)
                        self.refreshChannelState()
                    case .identical:
                        break  // 结果重播且内容未变——无需重解析。
                    @unknown default:
                        break  // SDK 未来新增 case 保守忽略（无 default 在 Swift 6 下即错）。
                    }
                }
            }
        }
        self.browser = newBrowser
        newBrowser.start(queue: .main)
    }

    /// 入队（FIFO ≤20 条）+ flush；TV 未发现时返回 false（调用方走兜底）。
    func send(_ payload: SendPayload) -> Bool {
        start()
        guard !tvEndpoints.isEmpty else { return false }
        queue.append(payload)
        if queue.count > SendToTVService.queueLimit {
            queue.removeFirst(queue.count - SendToTVService.queueLimit)
        }
        flush()
        return true
    }

    /// G10：下发控制载荷（栏目 / 字体 / 线路 / 自定义栏目）；返回通道是否就绪。
    /// 控制载荷存 lastControl——下一次 flush 即随条目 POST（TV 端幂等应用）。
    ///
    /// Y2（多手机并发语义）：多台手机同时在线时各自持有自己的队列并 POST
    /// 全量——TV 端 `received` 以最后一次 POST 为准（last-write-wins，不合并），
    /// 已知语义而非缺陷（PLAN-REMAINING §4.1 Y2）。
    func sendControl(_ payload: TVControlPayload) -> Bool {
        start()
        lastControl = payload
        guard !tvEndpoints.isEmpty else { return false }
        flush()
        return true
    }

    // MARK: 内部

    /// 组装 POST 体：队列 + lastControl 副本，逐载荷 HMAC 签名
    /// （无密钥 → 未签名；TV 无钥时才接受未签名载荷）。
    private func signedList() -> SendPayloadList {
        var items = queue
        var control = lastControl
        if let keyHex = PairingStore.shared.keyHex {
            for index in items.indices {
                items[index].sign(withKeyHex: keyHex)
            }
            control?.sign(withKeyHex: keyHex)
        }
        return SendPayloadList(items: items, control: control)
    }

    /// 全量载荷 POST 到每个已解析 TV 端点。
    /// Y2：多手机并发时 TV 端 last-write-wins——每机全量 POST，后到覆盖先到。
    private func flush() {
        pendingCount = queue.count
        guard !tvEndpoints.isEmpty else { return }
        guard let body = SendToTVService.encode(signedList()) else { return }
        for (endpoint, hostPort) in tvEndpoints {
            guard let url = SendToTVService.payloadURL(host: hostPort.host, port: hostPort.port) else { continue }
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
            // Y1：同端点旧任务先 cancel——旧响应后到不覆盖新载荷。
            inflightTasks[endpoint]?.cancel()
            let task = URLSession.shared.dataTask(with: request) { _, _, _ in
                // 完成回调不做清理（identity 比对无任务句柄可用；见 inflightTasks 注）。
            }
            inflightTasks[endpoint] = task
            task.resume()
        }
    }

    /// 通道状态刷新（browser 状态回调与端点增删共用）。
    private func refreshChannelState() {
        isListening = !tvEndpoints.isEmpty
    }

    /// 从 TXT `pair=` 采用 TV 配对码（自动配对；同码 adopt 幂等 no-op）。
    private func adoptPairCode(from metadata: NWBrowser.Result.Metadata) {
        // NWBrowser.Result.Metadata 是枚举：.bonjour(NWTXTRecord) 携带 TXT；
        // NWTXTRecord 的 subscript 直接返回 String?（值为 UTF-8 解码后的字符串）。
        guard case let .bonjour(txt) = metadata,
              let candidate = txt["pair"] else { return }
        PairingStore.shared.adopt(candidate)
    }

    /// .service endpoint → NWConnection ready → currentPath.remoteEndpoint
    /// 解析 host/port → 登记端点 + flush（覆盖 TV 重启场景）。
    private func resolveAndFlush(_ result: NWBrowser.Result) {
        let endpoint = result.endpoint
        resolvers[endpoint]?.cancel()
        let connection = NWConnection(to: endpoint, using: .tcp)
        resolvers[endpoint] = connection
        connection.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                guard self.resolvers[connection.endpoint] === connection else { return }
                switch state {
                case .ready:
                    guard case .hostPort(let host, let port) = connection.currentPath?.remoteEndpoint else { return }
                    // 解析目的已达成——取消连接（释放 TV 端 listener 空闲挂接）。
                    connection.cancel()
                    self.tvEndpoints[connection.endpoint] = (host, port)
                    self.refreshChannelState()
                    self.flush()
                case .failed, .cancelled:
                    if self.resolvers[connection.endpoint] === connection {
                        self.resolvers[connection.endpoint] = nil
                    }
                default:
                    break
                }
            }
        }
        connection.start(queue: .main)
    }
}
