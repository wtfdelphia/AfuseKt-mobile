import Foundation
import Combine

// MARK: - 多服务器管理（Phase A §3-2 + 审核返工 #1/#3/#4/#5）

/// ServerManager：App Group（group.com.attempt.afusekt）内保存多份 EmbyServerConfig
/// （JSON 编码，token 不入 JSON——见 SecretStore）+ currentServerID，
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
    private let tokens: SecretStore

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
    /// Token Keychain 写失败标志（三轮返工 #1）：ServerSetupView 顶部提示条
    /// 「token 未安全保存，重启后可能需重新登录」；下次写成功时复位。
    @Published private(set) var tokenSaveWarning = false

    init(defaults: UserDefaults? = nil,
         bridge: EmbyLANWriteBridge? = nil,
         tokens: SecretStore = .shared) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        // 默认参数在 nonisolated 上下文求值（@MainActor 的 .shared 会警告，
        // Swift 6 模式下是错误）→ nil 默认 + init 体内回退。同名局部 bridge
        // 遮蔽 Optional 参数，下方收编块的裸 bridge. 引用保持不变。
        let bridge = bridge ?? EmbyLANWriteBridge.shared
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
                // B+C 返工 #13：收编后设为当前服务器——但仅当列表此前没有
                // 当前选择（currentServerID == nil）时；用户已有选择时不覆盖，
                // 避免每次 TV 端写入都把 iOS 的当前服务器抢走。
                if currentServerID == nil {
                    currentServerID = snapshotConfig.id
                }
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

    // MARK: - 多线路（Phase C C1）

    /// 某台服务器的线路列表（不存在返回空）。
    func lines(of serverID: UUID) -> [ServerLine] {
        servers.first { $0.id == serverID }?.lines ?? []
    }

    /// 添加线路（urlString 重复时忽略）。
    func addLine(_ line: ServerLine, to serverID: UUID) {
        guard let index = servers.firstIndex(where: { $0.id == serverID }) else { return }
        let urlString = line.urlString.trimmingCharacters(in: .whitespaces)
        guard !urlString.isEmpty else { return }
        var config = servers[index]
        guard !config.lines.contains(where: { $0.urlString == urlString }) else { return }
        var newLine = line
        newLine.urlString = urlString
        config.lines.append(newLine)
        servers[index] = config
        persist()
    }

    /// 更新线路（按 id 命中；找不到退化为忽略）。
    func updateLine(_ line: ServerLine, on serverID: UUID) {
        guard let index = servers.firstIndex(where: { $0.id == serverID }),
              let lineIndex = servers[index].lines.firstIndex(where: { $0.id == line.id }) else { return }
        servers[index].lines[lineIndex] = line
        persist()
    }

    /// 删除线路（strings.xml: delete_line_confirm「当前线路被删除后将使用原始线路」——
    /// 被删线路若正是 currentLineID，一并清回自动解析）。
    func removeLine(_ line: ServerLine, from serverID: UUID) {
        guard let index = servers.firstIndex(where: { $0.id == serverID }) else { return }
        servers[index].lines.removeAll { $0.id == line.id }
        if servers[index].currentLineID == line.id {
            servers[index].currentLineID = nil
        }
        persist()
    }

    /// 局域网优先标记（strings.xml: lan_auto_select_desc「优先使用局域网线路，启用后优先于手动选择」
    /// ——本实现回退链里局域网优先排在主线路之前，语义一致）。
    func setLANPriority(_ line: ServerLine, on serverID: UUID, enabled: Bool) {
        guard let index = servers.firstIndex(where: { $0.id == serverID }),
              let lineIndex = servers[index].lines.firstIndex(where: { $0.id == line.id }) else { return }
        servers[index].lines[lineIndex].lanPriority = enabled
        persist()
    }

    /// 显式设置当前生效线路（nil = 回退自动解析「原始线路」）。
    func setCurrentLine(_ line: ServerLine?, on serverID: UUID) {
        guard let index = servers.firstIndex(where: { $0.id == serverID }) else { return }
        if let line {
            servers[index].currentLineID = servers[index].lines.contains { $0.id == line.id } ? line.id : nil
        } else {
            servers[index].currentLineID = nil
        }
        persist()
    }

    /// 线路导出（JSON Data；配合 fileExporter「导出后可用于快捷配置其他APP」）。
    func exportLinesJSON(for serverID: UUID) -> Data? {
        guard let config = servers.first(where: { $0.id == serverID }) else { return nil }
        let payload = LineExport(serverName: config.name,
                                 lines: config.lines.map {
                                     ServerLine.ExportedLine(name: $0.name,
                                                             urlString: $0.urlString,
                                                             isBackup: $0.isBackup,
                                                             lanPriority: $0.lanPriority)
                                 })
        return try? JSONEncoder().encode(payload)
    }

    /// 线路导入（按 urlString 去重；返回新增条数）。
    @discardableResult
    func importLinesJSON(_ data: Data, into serverID: UUID) -> Int {
        guard let payload = try? JSONDecoder().decode(LineExport.self, from: data),
              let index = servers.firstIndex(where: { $0.id == serverID }) else { return 0 }
        var added = 0
        for exported in payload.lines {
            let urlString = exported.urlString.trimmingCharacters(in: .whitespaces)
            guard !urlString.isEmpty,
                  !servers[index].lines.contains(where: { $0.urlString == urlString }) else { continue }
            servers[index].lines.append(ServerLine(name: exported.name,
                                                   urlString: urlString,
                                                   isBackup: exported.isBackup,
                                                   lanPriority: exported.lanPriority))
            added += 1
        }
        if added > 0 { persist() }
        return added
    }

    /// 线路导出文件形态：{serverName, lines: [{name, urlString, isBackup, lanPriority}]}。
    struct LineExport: Codable {
        var serverName: String
        var lines: [ServerLine.ExportedLine]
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
        guard !config.accessToken.isEmpty else { return }
        if tokens.setToken(config.accessToken, for: config.id) {
            tokenSaveWarning = false
        } else {
            tokenSaveWarning = true
        }
    }

    // MARK: 云同步快照（batch2 G6）

    /// 导出服务器列表快照（含线路；token 沿用 JSON 约定不入快照，
    /// 拉取端经 Keychain 回填——fillingToken）。
    func exportSnapshot() throws -> Data {
        try JSONEncoder().encode(servers)
    }

    /// 导入（云端拉取）快照：整体替换本地列表。
    /// 返回 (已同步数, 本机移除数)——对应 strings.xml:
    /// library_sync_pull_result「已同步 %1$d 个资源库，从本机移除 %2$d 个」
    /// （本定制版「资源库」映射为媒体服务条目；解码失败返回 nil，
    /// UI 走 library_sync_invalid_data 语义「云端数据无效，已保留本地」）。
    @discardableResult
    func importSnapshot(_ data: Data) -> (synced: Int, removed: Int)? {
        guard let imported = try? JSONDecoder().decode([EmbyServerConfig].self, from: data) else {
            return nil
        }
        let importedIDs = Set(imported.map { $0.id })
        let removedCount = servers.filter { !importedIDs.contains($0.id) }.count
        servers = imported.map { fillingToken($0) }
        if !servers.contains(where: { $0.id == currentServerID }) {
            currentServerID = servers.first?.id
        }
        persist()
        return (servers.count, removedCount)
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
