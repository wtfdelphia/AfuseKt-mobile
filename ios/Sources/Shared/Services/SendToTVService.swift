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
/// 4c-0S 信封字段（复审项 5 防重放 + 复审项 7 per-phone 密钥路由）：
/// 签名算在整包 body 字节上（X-Afusekt-Sig 头），信封字段随包受签。
struct SendPayloadList: Codable {
    var items: [SendPayload]
    /// G10：最近一次控制载荷（栏目 / 字体 / 线路）——TV 端幂等应用；
    /// 无控制载荷时缺省（旧 JSON 解码兼容）。
    var control: TVControlPayload? = nil
    /// 手机身份 ID（TV 按此查 per-phone 密钥；未知 → 401 重新配对）。
    var phoneID: String? = nil
    /// 发送时刻（unix ts；TV 端 ±tsWindow 校验，时钟漂移重放防线）。
    var ts: Double? = nil
    /// 单调递增序号（手机侧持久化；TV 拒 ≤ 该手机已见 seq——旧载荷不再覆盖新载荷）。
    var seq: Int? = nil
}

// MARK: G10 配对握手（4c-0S；/pair.json，无签名——密钥尚未建立）

/// 配对请求：手机 → TV（码 = 手机手动输入 TV 屏幕显示的 6 位码）。
struct PairRequest: Codable {
    var phoneID: String
    /// 手机 Curve25519 公钥（hex；TV 私钥 ECDH 得共享秘密）。
    var phonePublicKey: String
    var code: String
}

/// 配对应答：{ok, reason?}（reason: code / decode）。
struct PairResponse: Codable {
    var ok: Bool
    var reason: String? = nil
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
/// 与条目队列共用同一 HTTP 端点（SendPayloadList.control）；签名在整包
/// body 字节上（X-Afusekt-Sig 头，4c-0S 复审项 4——不再逐字段带 sig）。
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
/// 通道形态（App Group 不跨设备，故走 LAN；4c-0 反转 + 4c-0S 安全重构）：
/// - tvOS 侧 SendToTVReceiver：NWListener 广播 `_afusekt-tv._tcp`
///   （TXT 只带身份 `id=` tvID + `pub=` TV Curve25519 公钥——**不带码**，
///   防同网伪服务劫持）+ HTTP POST /pair.json 配对握手、/payload.json 收全量载荷；
/// - iOS 侧 SendToTVHost：NWBrowser 发现 TV → 手机手动输码配对（ECDH + HKDF
///   派生 per-TV 密钥）→ 只向「已发现 ∧ 已配对」的 TV POST（整包 body 字节
///   HMAC 入 X-Afusekt-Sig 头；信封 ts + seq 防重放）；
/// - 兜底：TV 未送达（未发现 / 401 / 400）→ 写 Emby 播放列表「来自 iPhone」；
/// - App 启动即 start()（AppDelegate）——冷启动首次 send 不等 browser 就绪。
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
    /// 载荷端点路径。
    static let payloadPath = "/payload.json"
    /// 配对握手端点路径。
    static let pairPath = "/pair.json"
    /// 签名头：HMAC-SHA256（整包 body 字节, per-TV 密钥）hex（复审项 4）。
    static let signatureHeader = "X-Afusekt-Sig"
    /// 信封 ts 容差窗口（秒；±600s 吸收手机/TV 时钟漂移）。
    static let tsWindow: TimeInterval = 600

    /// 解析出的 host/port → 端点 URL（payloadPath / pairPath 共用）。
    /// IPv6（含 %en0 scope）须加 [] 并把 % 转义为 %25，否则 URL 非法；
    /// IPv4 原样。手工拼 URL 字符串（URLComponents.host 对括号/转义不稳）。
    static func endpointURL(host: NWEndpoint.Host, port: NWEndpoint.Port, path: String) -> URL? {
        let hostText = String(describing: host)
        let escaped = hostText.replacingOccurrences(of: "%", with: "%25")
        let hostPart = hostText.contains(":") ? "[\(escaped)]" : hostText
        return URL(string: "http://\(hostPart):\(port.rawValue)\(path)")
    }

    static func payloadURL(host: NWEndpoint.Host, port: NWEndpoint.Port) -> URL? {
        endpointURL(host: host, port: port, path: payloadPath)
    }

    static func encode(_ list: SendPayloadList) -> Data? {
        try? JSONEncoder().encode(list)
    }

    static func decode(_ data: Data) -> SendPayloadList? {
        try? JSONDecoder().decode(SendPayloadList.self, from: data)
    }
}

/// 递送结果（postEnvelope 首应答产物；errorText 为人话文案——复审项 6）。
struct DeliveryOutcome {
    var delivered: Bool
    var errorText: String?
}

/// 首应答定胜负盒：多台已配对 TV 并发 POST，首个应答结束 await，后续完成
/// 忽略。class 盒 + NSLock——dataTask 完成回调跑在后台线程，跨线程写回。
private final class FirstResultBox {
    private let lock = NSLock()
    private var done = false

    func complete(_ outcome: DeliveryOutcome,
                  continuation: CheckedContinuation<DeliveryOutcome, Never>) {
        lock.lock()
        if done {
            lock.unlock()
            return
        }
        done = true
        lock.unlock()
        continuation.resume(returning: outcome)
    }
}

// MARK: - 发送端（iOS 主用；NWBrowser/NWConnection 双端可编译）

/// 已发现 TV 端点（TXT 身份 + 解析后的 host/port）。
struct DiscoveredTV {
    var tvID: String
    var publicKeyHex: String
    var host: NWEndpoint.Host
    var port: NWEndpoint.Port
}

/// 发送端（4c-0 反转 + 4c-0S 安全重构）：
/// - NWBrowser 发现 TV 的 `_afusekt-tv._tcp` 广播（TXT `id=`/`pub=`）；
/// - 配对：手机手动输码 → POST /pair.json（ECDH + HKDF 派生 per-TV 密钥）；
/// - 发送：只向「已发现 ∧ 已配对」的 TV POST 全量载荷（信封 phoneID/ts/seq，
///   整包 body HMAC 入 X-Afusekt-Sig 头）——手机切后台不再影响 TV 收数；
/// - 应答驱动（复审项 6）：TV 401/400 → 返回 false + lastDeliveryError
///   → 调用方走兜底写 Emby 播放列表「来自 iPhone」并提示原因；
/// - Y1：按 endpoint 存在途 POST 任务——新发送先 cancel 旧任务；
/// - Y2：多手机并发 → TV 端 received last-write-wins（seq per-phone 各自单调）。
@MainActor
final class SendToTVHost: ObservableObject {
    static let shared = SendToTVHost()

    /// 是否发现至少一台 TV（false → 配对/发送都走兜底）。
    @Published private(set) var isListening = false
    @Published private(set) var pendingCount = 0
    /// 最近一次控制载荷（随条目一并 POST；TV 端幂等应用）。
    @Published private(set) var lastControl: TVControlPayload?
    /// 最近一次递送失败原因（人话文案；UI 提示——复审项 6）。nil = 无错误。
    @Published private(set) var lastDeliveryError: String?

    private var browser: NWBrowser?
    /// browser .failed 重启调度中（防紧循环）。
    private var restartScheduled = false
    /// .service endpoint → 解析用 NWConnection（ready → currentPath.remoteEndpoint
    /// 得 host/port 后取消连接）。
    private var resolvers: [NWEndpoint: NWConnection] = [:]
    /// 已发现且解析完成的 TV（键 = .service endpoint）。
    private var discovered: [NWEndpoint: DiscoveredTV] = [:]
    /// Y1：按 endpoint 存在途 POST 任务——新发送先 cancel 旧任务。
    private var inflightTasks: [NWEndpoint: URLSessionTask] = [:]

    private var queue: [SendPayload] = []

    // MARK: 生命周期

    func start() {
        guard browser == nil else { return }
        let parameters = NWParameters()
        parameters.includePeerToPeer = true
        // bonjourWithTXTRecord：结果带 TXT（id=/pub= 身份——码不在 TXT）。
        let newBrowser = NWBrowser(for: .bonjourWithTXTRecord(type: SendToTVService.tvBonjourType, domain: nil),
                                   using: parameters)
        newBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .failed:
                    // 复审：browser 失败后延迟重启（2s；scheduled 标志防紧循环）。
                    self.scheduleBrowserRestart()
                default:
                    break
                }
                self.refreshChannelState()
            }
        }
        newBrowser.browseResultsChangedHandler = { [weak self] _, changes in
            Task { @MainActor [weak self] in
                guard let self else { return }
                for change in changes {
                    switch change {
                    case .added(let result):
                        self.ingest(result)
                    case .changed(_, let new, let flags):
                        // TXT 变化（TV 重启换 id/pub）或新接口可用 → 重解析。
                        if flags.contains(.metadataChanged) || flags.contains(.interfaceAdded) {
                            self.ingest(new)
                        }
                    case .removed(let result):
                        self.resolvers[result.endpoint]?.cancel()
                        self.resolvers[result.endpoint] = nil
                        self.inflightTasks[result.endpoint]?.cancel()
                        self.inflightTasks.removeValue(forKey: result.endpoint)
                        self.discovered.removeValue(forKey: result.endpoint)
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

    // MARK: 配对（复审项 1/2/7：手动输码 + per-TV 密钥）

    /// 与首台已发现 TV 配对：POST /pair.json（手机公钥 + 码）→ 双端各自
    /// ECDH + HKDF 推导同一密钥 → 手机按 tvID 存钥。返回是否成功
    /// （失败原因入 lastDeliveryError）。
    func pairWithFirstDiscoveredTV(code: String) async -> Bool {
        start()
        guard let (_, tv) = firstDiscovered() else {
            lastDeliveryError = "未发现 TV。请确认手机和 TV 在同一局域网，TV 已打开。"
            return false
        }
        guard let phonePublicKey = PairingStore.shared.phonePublicKeyHex else {
            lastDeliveryError = "配对密钥生成失败，请重试。"
            return false
        }
        let pairRequest = PairRequest(phoneID: PairingStore.shared.phoneID,
                                      phonePublicKey: phonePublicKey,
                                      code: code)
        guard let url = SendToTVService.endpointURL(host: tv.host, port: tv.port,
                                                    path: SendToTVService.pairPath),
              let body = try? JSONEncoder().encode(pairRequest) else {
            lastDeliveryError = "配对请求组装失败。"
            return false
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.httpBody = body

        do {
            let (data, response) = try await URLSession.shared.data(for: urlRequest)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            let decoded = try? JSONDecoder().decode(PairResponse.self, from: data)
            guard statusCode == 200, let pairResponse = decoded, pairResponse.ok else {
                lastDeliveryError = (decoded?.reason == "code")
                    ? "配对码不匹配，请核对 TV 首页显示的 6 位配对码。"
                    : "配对失败。请确认手机和 TV 在同一局域网。"
                return false
            }
            // 手机侧推导同一密钥（TV 公钥来自 TXT pub=）并按 tvID 存。
            guard let keyHex = PairingStore.shared.derivePairKey(tvPublicKeyHex: tv.publicKeyHex, code: code) else {
                lastDeliveryError = "配对密钥推导失败，请重试。"
                return false
            }
            PairingStore.shared.storeTVKey(keyHex, for: tv.tvID)
            lastDeliveryError = nil
            return true
        } catch {
            lastDeliveryError = "配对失败。请确认手机和 TV 在同一局域网。"
            return false
        }
    }

    // MARK: 发送（async 应答驱动；复审项 6）

    /// Y2（多手机并发语义）：多台手机同时在线时各自持有队列并 POST 全量——
    /// TV 端 `received` 以最后一次 POST 为准（last-write-wins，不合并），
    /// 已知语义而非缺陷（seq per-phone 各自单调，互不干扰）。
    ///
    /// 返回是否送达（TV 应答 200）；false → 调用方走播放列表兜底，
    /// 原因读 lastDeliveryError（401 配对失效 / 400 时钟或解析）。
    func send(_ payload: SendPayload) async -> Bool {
        start()
        guard !pairedTargets().isEmpty else { return false }
        queue.append(payload)
        if queue.count > SendToTVService.queueLimit {
            queue.removeFirst(queue.count - SendToTVService.queueLimit)
        }
        pendingCount = queue.count
        return await postEnvelope()
    }

    /// G10：下发控制载荷（栏目 / 字体 / 线路 / 自定义栏目）；async 应答驱动，
    /// 语义同 send。控制载荷存 lastControl——每次 postEnvelope 随条目一并下发。
    func sendControl(_ payload: TVControlPayload) async -> Bool {
        start()
        lastControl = payload
        guard !pairedTargets().isEmpty else { return false }
        return await postEnvelope()
    }

    // MARK: 内部

    /// POST 目标 = 已发现 ∧ 已配对（tvID 有密钥）——只向已配对的 TV POST。
    private func pairedTargets() -> [(NWEndpoint, DiscoveredTV)] {
        discovered.compactMap { endpoint, tv in
            guard PairingStore.shared.keyForTV(tv.tvID) != nil else { return nil }
            return (endpoint, tv)
        }
    }

    private func firstDiscovered() -> (NWEndpoint, DiscoveredTV)? {
        discovered.first.map { (key: $0.key, value: $0.value) }
    }

    /// 组装信封（phoneID/ts/seq + 队列/control 副本）→ 每目标 TV 用自己的
    /// 密钥对同一 body 字节签名 → 并发 POST；首个应答定结果（多 TV 时其余
    /// 应答忽略——Y1：每端点旧在途任务先 cancel）。
    private func postEnvelope() async -> Bool {
        let list = SendPayloadList(items: queue,
                                   control: lastControl,
                                   phoneID: PairingStore.shared.phoneID,
                                   ts: Date().timeIntervalSince1970,
                                   seq: PairingStore.shared.advanceSeq())
        guard let body = SendToTVService.encode(list) else { return false }

        var targets: [(endpoint: NWEndpoint, url: URL, keyHex: String)] = []
        for (endpoint, tv) in pairedTargets() {
            guard let keyHex = PairingStore.shared.keyForTV(tv.tvID),
                  let url = SendToTVService.endpointURL(host: tv.host, port: tv.port,
                                                        path: SendToTVService.payloadPath) else { continue }
            targets.append((endpoint, url, keyHex))
        }
        guard !targets.isEmpty else { return false }

        let outcome: DeliveryOutcome = await withCheckedContinuation { continuation in
            let box = FirstResultBox()
            for target in targets {
                var request = URLRequest(url: target.url)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue(PairingStore.hmacHex(body, keyHex: target.keyHex),
                                 forHTTPHeaderField: SendToTVService.signatureHeader)
                request.httpBody = body
                // Y1：同端点旧在途任务先 cancel——旧响应后到不覆盖新载荷。
                inflightTasks[target.endpoint]?.cancel()
                let task = URLSession.shared.dataTask(with: request) { _, response, error in
                    box.complete(Self.deliveryOutcome(response: response, error: error),
                                 continuation: continuation)
                }
                inflightTasks[target.endpoint] = task
                task.resume()
            }
        }
        lastDeliveryError = outcome.errorText
        return outcome.delivered
    }

    /// HTTP 应答 → 递送结果（复审项 6：200 送达；401 配对失效；400 时钟/解析；
    /// 传输错误单列）。nonisolated：dataTask 完成回调跑在后台线程（非隔离
    /// 上下文），纯函数免隔离诊断。
    private nonisolated static func deliveryOutcome(response: URLResponse?, error: Error?) -> DeliveryOutcome {
        guard error == nil, let http = response as? HTTPURLResponse else {
            return DeliveryOutcome(delivered: false, errorText: "TV 应答失败，请重试。")
        }
        switch http.statusCode {
        case 200:
            return DeliveryOutcome(delivered: true, errorText: nil)
        case 401:
            return DeliveryOutcome(delivered: false,
                                   errorText: "配对码不匹配或已失效，请在设置 → TV 增强重新配对。")
        case 400:
            return DeliveryOutcome(delivered: false, errorText: "TV 拒收载荷（时钟偏差或解析失败）。")
        default:
            return DeliveryOutcome(delivered: false, errorText: "TV 应答失败（HTTP \(http.statusCode)）。")
        }
    }

    /// 通道状态刷新（browser 状态回调与端点增删共用）。
    private func refreshChannelState() {
        isListening = !discovered.isEmpty
    }

    /// browser .failed → 清态 + 2s 后重启（防紧循环：scheduled 标志）。
    private func scheduleBrowserRestart() {
        guard !restartScheduled else { return }
        restartScheduled = true
        browser?.cancel()
        browser = nil
        resolvers.values.forEach { $0.cancel() }
        resolvers.removeAll()
        inflightTasks.values.forEach { $0.cancel() }
        inflightTasks.removeAll()
        discovered.removeAll()
        refreshChannelState()
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self else { return }
            self.restartScheduled = false
            self.start()
        }
    }

    /// TXT `id=`/`pub=` 提取 → 解析 host/port → 登记 discovered。
    private func ingest(_ result: NWBrowser.Result) {
        // NWBrowser.Result.Metadata 是枚举：.bonjour(NWTXTRecord) 携带 TXT；
        // NWTXTRecord 的 subscript 直接返回 String?（值为 UTF-8 解码后的字符串）。
        guard case let .bonjour(txt) = result.metadata,
              let tvID = txt["id"], !tvID.isEmpty,
              let publicKeyHex = txt["pub"], !publicKeyHex.isEmpty else { return }
        resolveEndpoint(result.endpoint, tvID: tvID, publicKeyHex: publicKeyHex)
    }

    /// .service endpoint → NWConnection ready → currentPath.remoteEndpoint
    /// 解析 host/port → 登记 discovered（配对/发送前均需此解析）。
    private func resolveEndpoint(_ endpoint: NWEndpoint, tvID: String, publicKeyHex: String) {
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
                    self.discovered[connection.endpoint] = DiscoveredTV(tvID: tvID,
                                                                        publicKeyHex: publicKeyHex,
                                                                        host: host,
                                                                        port: port)
                    self.refreshChannelState()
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
