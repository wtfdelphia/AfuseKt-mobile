import Foundation
import Combine

// MARK: - 多服务器管理（Phase A §3-2）

/// ServerManager：App Group（group.com.attempt.afusekt）内保存多份 EmbyServerConfig
/// （JSON 编码）+ currentServerID，提供 list / add / update / remove / setCurrent。
///
/// 兼容迁移：
/// - 首次启动（列表为空）时，若 WriteBridge 里已有单份配置（旧版写入），
///   自动迁移为多服务器列表并设为当前；
/// - 当前服务器切换 / 变更时同步写回 WriteBridge 的单份配置，
///   保证 tvOS 端（TVHomeView 读 bridge.serverConfig）行为不变。
@MainActor
final class ServerManager: ObservableObject {
    static let shared = ServerManager()

    private let defaults: UserDefaults
    private let bridge: EmbyLANWriteBridge

    private enum Keys {
        static let servers = "afusekt.servers.list"
        static let currentID = "afusekt.servers.currentID"
    }

    /// 全部服务器（按添加顺序）。
    @Published private(set) var servers: [EmbyServerConfig] = []
    /// 当前服务器 ID（nil 表示未显式选择，currentServer 回退到第一台）。
    @Published private(set) var currentServerID: UUID?
    /// 当前服务器（持久化投影；AppState / 各视图经此订阅变化）。
    @Published private(set) var currentServer: EmbyServerConfig?

    init(defaults: UserDefaults? = nil, bridge: EmbyLANWriteBridge = .shared) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        self.bridge = bridge

        // 读取多服务器列表（可能为空 → 走迁移）。
        if let data = store.data(forKey: Keys.servers),
           let decoded = try? JSONDecoder().decode([EmbyServerConfig].self, from: data) {
            self.servers = decoded
        }
        if let idString = store.string(forKey: Keys.currentID) {
            self.currentServerID = UUID(uuidString: idString)
        }

        // 迁移：旧版单份配置 → 多服务器列表。
        if servers.isEmpty, let legacy = bridge.loadServerConfig() {
            servers = [legacy]
            currentServerID = legacy.id
        }

        self.currentServer = resolveCurrent()

        // 写回：保持 WriteBridge 单份配置与当前服务器一致（tvOS 端行为不变）。
        if let current = currentServer, current != bridge.loadServerConfig() {
            bridge.saveServerConfig(current)
        }
    }

    // MARK: 增删改查

    /// 新增（或按 id 覆盖）一台服务器；默认设为当前。
    func add(_ config: EmbyServerConfig, makeCurrent: Bool = true) {
        servers.removeAll { $0.id == config.id }
        servers.append(config)
        if makeCurrent {
            currentServerID = config.id
        }
        persist()
    }

    /// 更新一台服务器（id 不存在时退化为 add）。
    func update(_ config: EmbyServerConfig) {
        guard let index = servers.firstIndex(where: { $0.id == config.id }) else {
            add(config)
            return
        }
        servers[index] = config
        persist()
    }

    /// 删除一台服务器；若删的是当前服务器，回退到列表首台。
    func remove(_ config: EmbyServerConfig) {
        servers.removeAll { $0.id == config.id }
        if currentServerID == config.id {
            currentServerID = servers.first?.id
        }
        persist()
    }

    /// 切换当前服务器。
    func setCurrent(id: UUID) {
        guard servers.contains(where: { $0.id == id }) else { return }
        currentServerID = id
        persist()
    }

    // MARK: 内部

    private func resolveCurrent() -> EmbyServerConfig? {
        if let id = currentServerID {
            return servers.first { $0.id == id }
        }
        return servers.first
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(servers) {
            defaults.set(data, forKey: Keys.servers)
        }
        defaults.set(currentServerID?.uuidString, forKey: Keys.currentID)
        currentServer = resolveCurrent()
        // 同步 WriteBridge 单份配置（iOS/tvOS 共享的既有读写路径）。
        if let current = currentServer {
            bridge.saveServerConfig(current)
        }
    }
}
