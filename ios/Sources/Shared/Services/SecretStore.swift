import Foundation
import Security

// MARK: - 共享 Keychain 密钥仓库（Phase A 返工 #3，B+C 返工 #10 泛化）

/// SecretStore：通用字符串密钥存共享 Keychain。
/// - 查询用 kSecAttrAccessGroup 字面量 `group.com.attempt.afusekt`；
///   entitlements 只保留 application-groups（三轮返工 #4）——代码里的 group
///   字面量与 `TEAMID.group…` 形态是两条目，写失败（尤其 -34018）时
///   **去掉 accessGroup 再试一次**（两步写），读则先带组查、查不到再不带组查，
///   覆盖两种存储形态。
/// - 所有 OSStatus 都检查（B+C 返工 #10）：写失败 NSLog 记日志并返回 false；
///   读失败（非 errSecSuccess）按缺失处理返回 nil。
final class SecretStore {
    static let shared = SecretStore()

    // MARK: service 命名

    enum Service {
        /// Emby AccessToken（account = serverID UUID 字符串）。
        static let embyToken = "afusekt.emby.token"
        /// 内容源密钥（account = "<sourceID>.<field>"，field = token / username / password）。
        static let contentSource = "afusekt.content.source"
        /// AppSettings 敏感键（account = 设置键名，如 afusekt.settings.tmdbApiKey）。
        static let settings = "afusekt.settings.secret"
        /// 官方账号 token（G1；account = "token"）。
        static let officialAccount = "afusekt.official.account"
        /// G10 配对共享密钥（4c-0；account = "key"，hex 字符串）。
        static let pairing = "afusekt.pairing"
    }

    private let accessGroup: String?

    init(accessGroup: String? = EmbyLANWriteBridge.appGroupID) {
        self.accessGroup = accessGroup
    }

    // MARK: 通用读写

    /// 写入 / 覆盖；空串请改用 remove 语义。
    /// 两步写（三轮返工 #1）：带 accessGroup 失败（尤其 -34018）时去掉组重试一次。
    @discardableResult
    func set(_ value: String, service: String, account: String) -> Bool {
        let data = Data(value.utf8)
        if write(data, service: service, account: account, accessGroup: accessGroup) {
            return true
        }
        if accessGroup != nil,
           write(data, service: service, account: account, accessGroup: nil) {
            return true
        }
        return false
    }

    /// 读取；两步查（三轮返工 #1）：先带组查，查不到再不带组查——
    /// 覆盖「带组条目」与「无组条目」两种存储形态。缺失返回 nil。
    func get(service: String, account: String) -> String? {
        if let value = read(service: service, account: account, accessGroup: accessGroup) {
            return value
        }
        if accessGroup != nil {
            return read(service: service, account: account, accessGroup: nil)
        }
        return nil
    }

    /// 删除（两步，与 set/get 对称；errSecItemNotFound 视为成功——幂等）。
    @discardableResult
    func remove(service: String, account: String) -> Bool {
        if delete(service: service, account: account, accessGroup: accessGroup) {
            return true
        }
        if accessGroup != nil {
            return delete(service: service, account: account, accessGroup: nil)
        }
        return false
    }

    // MARK: Emby token 便捷（Phase A 返工 #3 既有语义）

    /// 读取某台服务器的 token；缺失（旧数据未迁移 / 匿名访问）返回 nil。
    func token(for serverID: UUID) -> String? {
        get(service: Service.embyToken, account: serverID.uuidString)
    }

    /// 写入 / 覆盖 token（空串忽略）；返回是否写成功——
    /// 调用方据此提示「token 未安全保存」（三轮返工 #1）。
    @discardableResult
    func setToken(_ token: String, for serverID: UUID) -> Bool {
        guard !token.isEmpty else { return true }
        return set(token, service: Service.embyToken, account: serverID.uuidString)
    }

    /// 删除 token（服务器被移除时调用）。
    func removeToken(for serverID: UUID) {
        remove(service: Service.embyToken, account: serverID.uuidString)
    }

    // MARK: 内容源密钥便捷（B+C 返工 #10）

    /// 读一个内容源密钥字段（token / username / password）；缺失返回 nil。
    func contentSecret(_ field: String, for sourceID: UUID) -> String? {
        get(service: Service.contentSource, account: "\(sourceID.uuidString).\(field)")
    }

    /// 写内容源三个密钥字段（空串 = 删除该字段）；返回全部字段是否成功
    /// （ContentSourceManager 迁移据此决定是否落 migrated 标记，三轮返工 #1）。
    @discardableResult
    func setContentSecrets(token: String,
                           username: String,
                           password: String,
                           for sourceID: UUID) -> Bool {
        let fields: [(String, String)] = [("token", token),
                                          ("username", username),
                                          ("password", password)]
        var allSaved = true
        for (field, value) in fields {
            let account = "\(sourceID.uuidString).\(field)"
            let saved: Bool
            if value.isEmpty {
                saved = remove(service: Service.contentSource, account: account)
            } else {
                saved = set(value, service: Service.contentSource, account: account)
            }
            allSaved = saved && allSaved
        }
        return allSaved
    }

    /// 删内容源全部密钥字段。
    func removeContentSecrets(for sourceID: UUID) {
        for field in ["token", "username", "password"] {
            remove(service: Service.contentSource, account: "\(sourceID.uuidString).\(field)")
        }
    }

    // MARK: 内部

    private func baseQuery(service: String, account: String, accessGroup: String?) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }

    private func write(_ data: Data, service: String, account: String, accessGroup: String?) -> Bool {
        let query = baseQuery(service: service, account: account, accessGroup: accessGroup)
        let probe = SecItemCopyMatching(query as CFDictionary, nil)
        if probe == errSecSuccess {
            let status = SecItemUpdate(query as CFDictionary,
                                       [kSecValueData as String: data] as CFDictionary)
            logFailure(action: "set", status: status, service: service, account: account)
            return status == errSecSuccess
        }
        guard probe == errSecItemNotFound else {
            logFailure(action: "set", status: probe, service: service, account: account)
            return false
        }
        var addQuery = query
        addQuery[kSecValueData as String] = data
        let status = SecItemAdd(addQuery as CFDictionary, nil)
        logFailure(action: "set", status: status, service: service, account: account)
        return status == errSecSuccess
    }

    private func read(service: String, account: String, accessGroup: String?) -> String? {
        var query = baseQuery(service: service, account: account, accessGroup: accessGroup)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private func delete(service: String, account: String, accessGroup: String?) -> Bool {
        let status = SecItemDelete(baseQuery(service: service, account: account, accessGroup: accessGroup) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private func logFailure(action: String, status: OSStatus, service: String, account: String) {
        guard status != errSecSuccess else { return }
        NSLog("SecretStore \(action) failed (status=\(status)) service=\(service) account=\(account)")
    }
}
