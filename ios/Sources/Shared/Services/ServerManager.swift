import Foundation
import Combine

// MARK: - 多服务器管理（Phase A §3-2 + 审核返工 #1/#3/#4/#5）

/// ServerManager：App Group（group.com.attempt.afusekt）内保存多份 EmbyServerConfig
/// （JSON 编码，token 不入 JSON——见 EmbyTokenStore）+ currentServerID，
/// 提供 list / add / update / remove / setCurrent。
///
/// 写路径约定（审核返工 #5）：bridge 的单份配置写回只发生在 persist() 内部
/// （当前服务器变化时同步写，供 tvOS 读）；AppState.configure 等外部路径只调本类。
///
/// 迁移与防复活（审核返工 #1）：
/// - 一次性迁移：afusekt.servers.migrated 标记，之后不再从 bridge 导入旧单份配置；
/// - 防复活：删空列表时 bridge.clearServerConfig()，重启不再把已删服务器带回来；
/// - 收编 TV 写入：migrated 后若 bridge 里出现列表中没有的配置
///   （TVQuickConnectScreen 直写 bridge），按 host+port+userID 去重后 add，TV 端写入不丢。
@MainActor
final class ServerManager: ObservableObject {
    static let shared = ServerManager()

    private let defaults: UserDefaults
    private let bridge: EmbyLANWriteBridge
    private let tokens: EmbyTokenStore

    private enum Keys {
        static let servers = "afusekt.servers.list"
        static let currentID = "afusekt.servers.currentID"
        static let migrated = "afusekt.servers.migrated"
    }

    /// 全部服务器（按添加顺序）。
    @Published private(set) var servers: [EmbyServerConfig] = []
    /// 当前服务器 ID（nil 表示未显式选择，currentServer 回退到第一台）。
    @Published private(set) var currentServerID: UUID?
    /// 当前服务器（持久化投影；AppState / 各视图经此订阅变化）。
    @Published private(set) var currentServer: EmbyServerConfig?

    init(defaults: UserDefaults? = nil,
         bridge: EmbyLANWriteBridge = .shared,
         tokens: EmbyTokenStore = .shared) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        self.bridge = bridge
        self.tokens = tokens

        // 读取多服务器列表（token 从共享 Keychain 回填）。
        if let data = store.data(forKey: Keys.servers),
           let decoded = try? JSONDecoder().decode([EmbyServerConfig].self, from: data) {
            self.servers = decoded.map { fillingToken($0) }
        }
        if let idString = store.string(forKey: Keys.currentID) {
            self.currentServerID = UUID(uuidString: idString)
        }

        // 一次性迁移 / TV 写入收编（见类型注释）。
        let migrated = store.bool(forKey: Keys.migrated)
        if let snapshot = bridge.loadServerConfigSnapshot() {
            let snapshotConfig = snapshot.config
            if !migrated, servers.isEmpty {
                // 旧版单份配置 → 多服务器列表（含旧 JSON 里的 token 一次性入 Keychain）。
                if !snapshot.accessToken.isEmpty {
                    tokens.setToken(snapshot.accessToken, for: snapshotConfig.id)
                }
                servers = [snapshotConfig]
                currentServerID = snapshotConfig.id
            } else if migrated,
                      !matchesAnyServer(host: snapshotConfig.host,
                                        port: snapshotConfig.port,
                                        userID: snapshotConfig.userID) {
                // TV 快捷连接直写了 bridge：收编进列表（去重键 host+port+userID）。
                if !snapshot.accessToken.isEmpty {
                    tokens.setToken(snapshot.accessToken, for: snapshotConfig.id)
                }
                servers.append(snapshotConfig)
            }
        }
        if !migrated {
            store.set(true, forKey: Keys.migrated)
        }

        self.currentServer = resolveCurrent()
        syncBridge()
    }

    // MARK: 增删改查

    /// 新增一台服务器。
    /// 去重（审核返工 #4）：host+port+userID 已存在时转为 update——
    /// 保留原 id 与旧 token，除非新 token 非空。
    func add(_ config: EmbyServerConfig, makeCurrent: Bool = true) {
        if let existing = servers.first(where: { $0.host == config.host
                                                     && $0.port == config.port
                                                     && $0.userID == config.userID }) {
            var merged = config
            merged.id = existing.id
            if merged.accessToken.isEmpty {
                merged.accessToken = existing.accessToken
            }
            if makeCurrent {
                currentServerID = existing.id
            }
            update(merged)
            return
        }
        servers.append(config)
        if makeCurrent {
            currentServerID = config.id
        }
        storeTokenIfNeeded(config)
        persist()
    }

    /// 更新一台服务器（id 不存在时退化为 add）；新 token 为空时保留旧 token。
    func update(_ config: EmbyServerConfig) {
        guard let index = servers.firstIndex(where: { $0.id == config.id }) else {
            add(config)
            return
        }
        var merged = config
        if merged.accessToken.isEmpty {
            merged.accessToken = servers[index].accessToken
        }
        servers[index] = merged
        storeTokenIfNeeded(merged)
        persist()
    }

    /// 删除一台服务器（连同 Keychain token）；若删的是当前服务器，回退到列表首台；
    /// 删空后 bridge 一并清空（防复活，审核返工 #1）。
    func remove(_ config: EmbyServerConfig) {
        servers.removeAll { $0.id == config.id }
        tokens.removeToken(for: config.id)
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

    private func matchesAnyServer(host: String, port: Int, userID: String) -> Bool {
        servers.contains { $0.host == host && $0.port == port && $0.userID == userID }
    }

    /// 列表 JSON 不再含 token：解码后从 Keychain 回填。
    private func fillingToken(_ config: EmbyServerConfig) -> EmbyServerConfig {
        guard config.accessToken.isEmpty else { return config }
        guard let token = tokens.token(for: config.id) else { return config }
        var filled = config
        filled.accessToken = token
        return filled
    }

    private func storeTokenIfNeeded(_ config: EmbyServerConfig) {
        if !config.accessToken.isEmpty {
            tokens.setToken(config.accessToken, for: config.id)
        }
    }

    /// 持久化 + bridge 同步（唯一的 bridge 写回路径，审核返工 #5）。
    private func persist() {
        if let data = try? JSONEncoder().encode(servers) {
            defaults.set(data, forKey: Keys.servers)
        }
        defaults.set(currentServerID?.uuidString, forKey: Keys.currentID)
        syncBridge()
    }

    private func syncBridge() {
        currentServer = resolveCurrent()
        if let current = currentServer {
            bridge.saveServerConfig(current)
        } else {
            // 删空最后一台：清空 bridge，防止重启时「复活」（审核返工 #1）。
            bridge.clearServerConfig()
        }
    }
}
