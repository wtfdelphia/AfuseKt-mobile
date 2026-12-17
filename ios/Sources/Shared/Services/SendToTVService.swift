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

/// TV 控制载荷：经 G4 通道（NWListener + payload.json）下发，
/// 与条目队列共用同一 HTTP 端点（SendPayloadList.control）。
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

/// 线路同步应用（TV 端）：用发送端线路替换 TV 当前服务器配置的线路，
/// 局域网优先线路存在时同步设为当前线路；无服务器配置时忽略。
enum TVLineSync {
    @MainActor
    static func apply(lines: [ServerLine]) {
        guard !lines.isEmpty,
              var config = EmbyLANWriteBridge.shared.loadServerConfig() else { return }
        config.lines = lines
        config.currentLineID = lines.first(where: { $0.lanPriority })?.id
        EmbyLANWriteBridge.shared.saveServerConfig(config)
    }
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
    /// mDNS 服务名（start 广播与 updateTXTRecord 重设 service 共用）。
    static let bonjourName = "Afusekt Send"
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
/// - 每个连接只回一份 {items:[…]} JSON 后关闭（tvOS 端一次拉全量）；
/// - 架构遗留：手机切后台 → listener 挂起 → TV 拉不到。长期改「TV 开
///   listener、手机主动 POST」，与配对码/HMAC 同设（4c）。
@MainActor
final class SendToTVHost: ObservableObject {
    static let shared = SendToTVHost()

    /// listener 是否就绪（false → 调用方走兜底）。
    @Published private(set) var isListening = false
    @Published private(set) var pendingCount = 0
    /// G10：最近一次控制载荷（随 payload.json 一并下发）。
    @Published private(set) var lastControl: TVControlPayload?

    private var listener: NWListener?
    private var queue: [SendPayload] = []
    /// 单调递增版本号：每次 send/sendControl +1 并写入 TXT。队列满 20 条走
    /// FIFO 时 pending 数不变，rev 仍变 → TV 端 .metadataChanged 触发重拉。
    private var rev = 0

    func start() {
        guard listener == nil else { return }
        do {
            let newListener = try NWListener(using: .tcp)
            newListener.service = NWListener.Service(name: SendToTVService.bonjourName,
                                                     type: SendToTVService.bonjourType)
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
        rev += 1
        updateTXTRecord()
        return true
    }

    /// G10：下发控制载荷（栏目 / 字体 / 线路）；返回 listener 是否就绪。
    /// 控制载荷存 lastControl——TV 端下次拉取即应用（幂等）。
    /// 注：.lines / .font 接收端暂 no-op（安全临时措施，见
    /// SendToTVReceiver.applyControl 的 TODO——配对 HMAC 签名上线后恢复）。
    func sendControl(_ payload: TVControlPayload) -> Bool {
        start()
        lastControl = payload
        // 控制载荷也要主动通知 TV：rev +1 → TXT 变化 → .metadataChanged →
        // 重拉。（否则「发送栏目到 TV」要等下一次 send 条目才被顺带带到。）
        rev += 1
        updateTXTRecord()
        return listener != nil
    }

    /// TXT 记录带 rev + pending（tvOS/系统侧可见）。txtRecord 是只读原始字节
    /// （Data?），更新 = 同名同 type 重设 service；Bonjour TXT 编码 =
    /// 1 字节键值段长度 + 段内容。
    private func updateTXTRecord() {
        var txt = Data()
        for entry in [Data("rev=\(rev)".utf8), Data("pending=\(queue.count)".utf8)] {
            txt.append(UInt8(entry.count))
            txt.append(entry)
        }
        listener?.service = NWListener.Service(name: SendToTVService.bonjourName,
                                               type: SendToTVService.bonjourType,
                                               txtRecord: txt)
    }

    // MARK: 连接处理

    private func handle(_ connection: NWConnection) {
        connection.stateUpdateHandler = { state in
            guard case .ready = state else { return }
            // 请求行不解析：任意 GET 都回全量载荷（简单可靠）。
            // [weak self]：单例本不泄漏，补上免得闭包链吊住实例。
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, _, _ in
                // receive 回调跑在 start(queue: .main) 的主队列上，但编译器证明不了；
                // Task { @MainActor } 显式跳回主 actor（assumeIsolated 需 iOS 17+，
                // 部署目标 16——与 listener 两处既有 Task 写法保持一致）。
                Task { @MainActor in self?.respond(connection) }
            }
        }
        connection.start(queue: .main)
    }

    private func respond(_ connection: NWConnection) {
        let body = SendToTVService.encode(SendPayloadList(items: queue,
                                                          control: lastControl)) ?? Data("[]".utf8)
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
