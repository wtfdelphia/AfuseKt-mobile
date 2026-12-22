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
/// 4c-0T：body 经 ChaChaPoly AEAD 封装（🟠 可选项）——phoneID 同时走
/// `X-Afusekt-Phone` 头，TV 先按头路由密钥再解密 body。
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

// MARK: G10 配对握手（4c-0S + 4c-0T 加固；/pair.json，无签名——密钥尚未建立）

/// 配对请求（4c-0T：**不传码、传证明**）。码只参与双端 K = ECDH + HKDF
/// (salt: 码) 推导，不上线——嗅探重放旧请求（含旧码）在 TV regenerate 后
/// 即失效；TV 只在「配对新手机」2 分钟窗口内接受本请求。
struct PairRequest: Codable {
    var phoneID: String
    /// 手机展示名（TV 弹层「「XX 的 iPhone」请求配对」）。
    var phoneName: String
    /// 手机 Curve25519 公钥（hex；TV 私钥 ECDH 得共享秘密）。
    var phonePublicKey: String
    /// 手机声明的对端（TV）公钥——TV 自检与本机 pub 一致（TXT 伪服务防线）。
    var tvPublicKey: String
    /// HMAC(K, "pair-phone"|phoneID|phonePub|tvPub)——TV 用自己的码推 K 校验。
    var proof: String
}

/// 配对应答（4c-0T）：{ok, reason?, tvProof?}。
/// reason: window（窗口未开）/ proof（证明不符）/ decode / pub / cancelled。
/// tvProof = HMAC(K, "pair-tv"|…)——TV 遥控器「允许」后随 200 回传，
/// 手机校验通过才存钥（🔴 3 双向证明）。
struct PairResponse: Codable {
    var ok: Bool
    var reason: String? = nil
    var tvProof: String? = nil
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
    /// 手机身份头（4c-0T）：AEAD body 内 phoneID 需先解密才能读，TV 按头
    /// 先路由 per-phone 密钥再解密（明文旧 body 兼容走信封字段）。
    static let phoneHeader = "X-Afusekt-Phone"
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

/// 递送结果（postEnvelope 聚合产物；errorText 为人话文案——复审项 6）。
/// cancelled（4c-0T 🟡）：本任务被更新一次发送 cancel（Y1 在途任务替换）——
/// 后一次全量载荷已含前一次，调用方**不走播放列表兜底**（免重复写入）。
struct DeliveryOutcome {
    var delivered: Bool
    var errorText: String?
    var cancelled: Bool = false
}

/// 多 TV 应答聚合盒（4c-0T 🟡）：等**全部**目标应答再定胜负——任一台 200
/// 即算送达（原首应答定胜负：一台快 401 会盖住另一台 200 → 误走兜底）；
/// 全部 cancelled → cancelled（连续快速发送被新载荷取代）。
/// class 盒 + NSLock——dataTask 完成回调跑在后台线程，跨线程写回；
/// `@unchecked Sendable` 修 CI 告警（NSLock 已护全部可变状态）。
private final class DeliveryResultBox: @unchecked Sendable {
    private let lock = NSLock()
    private let expectedCount: Int
    private var completedCount = 0
    private var outcomes: [DeliveryOutcome] = []

    init(expectedCount: Int) {
        self.expectedCount = expectedCount
    }

    func complete(_ outcome: DeliveryOutcome,
                  continuation: CheckedContinuation<DeliveryOutcome, Never>) {
        lock.lock()
        completedCount += 1
        outcomes.append(outcome)
        guard completedCount >= expectedCount else {
            lock.unlock()
            return
        }
        let all = outcomes
        lock.unlock()
        continuation.resume(returning: Self.aggregate(all))
    }

    /// 聚合：任一 delivered → 该结果；全 cancelled → cancelled；否则取最后
    /// 一个非 cancelled 错误（人话文案优先）。
    private static func aggregate(_ outcomes: [DeliveryOutcome]) -> DeliveryOutcome {
        if let hit = outcomes.first(where: { $0.delivered }) {
            return hit
        }
        if outcomes.allSatisfy({ $0.cancelled }) {
            return DeliveryOutcome(delivered: false, errorText: nil, cancelled: true)
        }
        return outcomes.last(where: { !$0.cancelled })
            ?? outcomes.last
            ?? DeliveryOutcome(delivered: false, errorText: "TV 应答失败，请重试。")
    }
}

// MARK: - 发送端（iOS 主用；NWBrowser/NWConnection 双端可编译）

/// 已发现 TV 端点（TXT 身份 + 解析后的 host/port）。
/// Identifiable（id = tvID）：SettingsView 多 TV 选择列表用。
struct DiscoveredTV: Identifiable, Equatable {
    var id: String { tvID }
    var tvID: String
    var publicKeyHex: String
    var host: NWEndpoint.Host
    var port: NWEndpoint.Port
}

/// 发送端（4c-0 反转 + 4c-0S 安全重构）：
/// - NWBrowser 发现 TV 的 `_afusekt-tv._tcp` 广播（TXT `id=`/`pub=`）；
/// - 配对：手机手动输码 → POST /pair.json（**不传码传证明**，4c-0T）——
///   TV 2 分钟窗口内校验证明 + 指纹弹层遥控器确认 → 双端 ECDH + HKDF 派生
///   per-TV 密钥（tvPub 一并固定）；多台已发现 TV 由用户选择配对哪一台；
/// - 发送：只向「已发现 ∧ 已配对」的 TV POST 全量载荷（信封 phoneID/ts/seq，
///   整包 body HMAC 入 X-Afusekt-Sig 头 + ChaChaPoly AEAD 封装）——手机切
///   后台不再影响 TV 收数；只向固定公钥一致的端点 POST（防伪服务）；
/// - 应答驱动（复审项 6）：TV 401/400 → 返回 false + lastDeliveryError
///   → 调用方走兜底写 Emby 播放列表「来自 iPhone」并提示原因；
///   多 TV 时任一台 200 即算送达（4c-0T 🟡）；全被新发送取代 →
///   lastDeliveryCancelled（调用方免兜底重复写入，🟡）；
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
    /// 最近一次递送被更新发送取代（全部在途任务 URLError.cancelled——
    /// 4c-0T 🟡：后一次全量载荷已含前一次，调用方跳过播放列表兜底）。
    @Published private(set) var lastDeliveryCancelled = false
    /// 已发现且解析完成的 TV 列表（按 tvID 排序；🔴 5：配对目标由用户选择，
    /// 不再取 discovered.first）。
    @Published private(set) var discoveredTVs: [DiscoveredTV] = []
    /// 配对握手中的指纹（🔴 4：手机显示与 TV 弹层同一值——SHA256(tvPub‖phonePub)
    /// 前 8 位；用户在 TV 遥控器按「允许」前比对）。nil = 非配对中。
    @Published private(set) var pendingPairFingerprint: String?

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

    // MARK: 配对（4c-0T：证明握手 + 指纹确认 + 多 TV 用户选择）

    /// 与指定已发现 TV 配对（🔴 5：目标由调用方选择，不取 discovered.first）：
    /// 手机本地推导 K = ECDH(phonePriv, tvPub) + HKDF(salt: 码) → 发
    /// phonePub + HMAC(K, "pair-phone"|…)（码不上线）→ TV 窗口内校验证明、
    /// 指纹弹层遥控器「允许」→ 回 tvProof → 手机校验通过才按 tvID 存钥 +
    /// 固定公钥。返回是否成功（失败原因入 lastDeliveryError）。
    ///
    /// TV 弹层等待遥控器确认可能较久：timeoutInterval 放宽到 150s。
    func pair(tv: DiscoveredTV, code: String) async -> Bool {
        start()
        guard let phonePublicKey = PairingStore.shared.phonePublicKeyHex else {
            lastDeliveryError = "配对密钥生成失败，请重试。"
            return false
        }
        // 手机侧先推导 K（TV 公钥来自 TXT pub=）——证明与 tvProof 校验都用它。
        guard let keyHex = PairingStore.shared.derivePairKey(tvPublicKeyHex: tv.publicKeyHex, code: code) else {
            lastDeliveryError = "配对密钥推导失败，请重试。"
            return false
        }
        let phoneID = PairingStore.shared.phoneID
        // 🔴 4：手机侧先亮指纹——与 TV 弹层同值，遥控器按「允许」前比对。
        pendingPairFingerprint = PairingStore.fingerprintHex(tvPublicKeyHex: tv.publicKeyHex,
                                                             phonePublicKeyHex: phonePublicKey)
        defer { pendingPairFingerprint = nil }
        let pairRequest = PairRequest(phoneID: phoneID,
                                      phoneName: PairingStore.shared.deviceDisplayName,
                                      phonePublicKey: phonePublicKey,
                                      tvPublicKey: tv.publicKeyHex,
                                      proof: PairingStore.hmacHex(
                                        PairingStore.pairProofMessage(prefix: "pair-phone",
                                                                      phoneID: phoneID,
                                                                      phonePublicKeyHex: phonePublicKey,
                                                                      tvPublicKeyHex: tv.publicKeyHex),
                                        keyHex: keyHex))
        guard let url = SendToTVService.endpointURL(host: tv.host, port: tv.port,
                                                    path: SendToTVService.pairPath),
              let body = try? JSONEncoder().encode(pairRequest) else {
            lastDeliveryError = "配对请求组装失败。"
            return false
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // TV 挂起等遥控器确认（指纹弹层）——默认 60s 超时不够。
        urlRequest.timeoutInterval = 150
        urlRequest.httpBody = body

        do {
            let (data, response) = try await URLSession.shared.data(for: urlRequest)
            let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
            let decoded = try? JSONDecoder().decode(PairResponse.self, from: data)
            guard statusCode == 200, let pairResponse = decoded, pairResponse.ok else {
                lastDeliveryError = Self.pairFailureMessage(decoded?.reason)
                return false
            }
            // 🔴 3 双向证明：TV 的 tvProof 校验通过才存钥。
            let expectedTVProof = PairingStore.hmacHex(
                PairingStore.pairProofMessage(prefix: "pair-tv",
                                              phoneID: phoneID,
                                              phonePublicKeyHex: phonePublicKey,
                                              tvPublicKeyHex: tv.publicKeyHex),
                keyHex: keyHex)
            guard pairResponse.tvProof == expectedTVProof else {
                lastDeliveryError = "TV 证明校验失败，请在 TV 上核对指纹后重试。"
                return false
            }
            // 手机侧按 tvID 存钥 + 固定公钥（🟠 per-TV 公钥固定）。
            PairingStore.shared.storeTVKey(keyHex, for: tv.tvID, publicKeyHex: tv.publicKeyHex)
            lastDeliveryError = nil
            lastDeliveryCancelled = false
            return true
        } catch {
            lastDeliveryError = "配对失败。请确认手机和 TV 在同一局域网。"
            return false
        }
    }

    /// 配对失败原因 → 人话文案（TV reason 语义见 PairResponse）。
    private static func pairFailureMessage(_ reason: String?) -> String {
        switch reason {
        case "window":
            return "TV 配对窗口未开——请先在 TV 上点「配对新手机」（2 分钟内有效）。"
        case "proof":
            return "配对证明校验失败，请核对 TV 上显示的 6 位配对码。"
        case "cancelled":
            return "已在 TV 上取消配对。"
        case "pub":
            return "TV 公钥不一致，请重新发现 TV 后再配对。"
        default:
            return "配对失败。请确认手机和 TV 在同一局域网。"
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

    /// 组装信封（phoneID/ts/seq + 队列/control 副本）→ 每目标 TV 用自己的
    /// 密钥对同一 body 字节签名 + ChaChaPoly AEAD 封装（🟠）→ 并发 POST；
    /// **全部**应答聚合定结果——任一台 200 即送达（4c-0T 🟡）；全被新发送
    /// 取代 → cancelled（Y1：每端点旧在途任务先 cancel）。
    private func postEnvelope() async -> Bool {
        let list = SendPayloadList(items: queue,
                                   control: lastControl,
                                   phoneID: PairingStore.shared.phoneID,
                                   ts: Date().timeIntervalSince1970,
                                   seq: PairingStore.shared.advanceSeq())
        guard let body = SendToTVService.encode(list) else { return false }

        var targets: [(endpoint: NWEndpoint, url: URL, keyHex: String)] = []
        for (endpoint, tv) in pairedTargets() {
            // 🟠 公钥固定：只向 pub 与配对时一致的端点 POST——伪服务同 id=
            // 异 pub= 收不到手机明文 POST（也泄露不了 lines 里的服务器地址）。
            // 旧配对未固定 pub → 以当前发现值补固定（自愈一次）。
            let pinned = PairingStore.shared.pinnedPublicKeyForTV(tv.tvID)
            if let pinned, pinned != tv.publicKeyHex { continue }
            if pinned == nil {
                PairingStore.shared.pinPublicKey(tv.publicKeyHex, for: tv.tvID)
            }
            guard let keyHex = PairingStore.shared.keyForTV(tv.tvID),
                  let url = SendToTVService.endpointURL(host: tv.host, port: tv.port,
                                                        path: SendToTVService.payloadPath) else { continue }
            targets.append((endpoint, url, keyHex))
        }
        guard !targets.isEmpty else { return false }

        let outcome: DeliveryOutcome = await withCheckedContinuation { continuation in
            let box = DeliveryResultBox(expectedCount: targets.count)
            for target in targets {
                var request = URLRequest(url: target.url)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.setValue(PairingStore.shared.phoneID,
                                 forHTTPHeaderField: SendToTVService.phoneHeader)
                request.setValue(PairingStore.hmacHex(body, keyHex: target.keyHex),
                                 forHTTPHeaderField: SendToTVService.signatureHeader)
                // 🟠 AEAD：每目标用自己的密钥封 body（签名仍算明文 body 字节）。
                request.httpBody = PairingStore.sealBody(body, keyHex: target.keyHex) ?? body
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
        lastDeliveryCancelled = outcome.cancelled
        return outcome.delivered
    }

    /// HTTP 应答 → 递送结果（复审项 6：200 送达；401 配对失效；400 时钟/解析；
    /// 传输错误单列；URLError.cancelled 单列 cancelled——连续快速发送时旧
    /// 任务被新任务 cancel，调用方据此跳过播放列表兜底，4c-0T 🟡）。
    /// nonisolated：dataTask 完成回调跑在后台线程（非隔离上下文），纯函数免隔离诊断。
    private nonisolated static func deliveryOutcome(response: URLResponse?, error: Error?) -> DeliveryOutcome {
        if let urlError = error as? URLError, urlError.code == .cancelled {
            return DeliveryOutcome(delivered: false, errorText: nil, cancelled: true)
        }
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
        // 🔴 5：已发现 TV 列表发布给 SettingsView 配对选择（按 tvID 稳定排序，
        // 不取 discovered.first——字典序不定会随机选 TV）。
        discoveredTVs = discovered.values.sorted { $0.tvID < $1.tvID }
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
