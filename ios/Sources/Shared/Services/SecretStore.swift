import Foundation
import Security

// MARK: - 共享 Keychain 密钥仓库（Phase A 返工 #3，B+C 返工 #10 泛化）

/// SecretStore：通用字符串密钥存共享 Keychain（kSecAttrAccessGroup = App Group）。
/// - accessGroup 用 group 字面量：entitlements 里写的是
///   `$(AppIdentifierPrefix)group.com.attempt.afusekt`（签名时展开 TeamID 前缀，
///   未签名/侧载由 AltStore/Sideloadly 重写）；data protection keychain
///   按 entitlement 组解析，程序内查询用字面量即命中同一条目（B+C 返工 #12）。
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
    }

    private let accessGroup: String?

    init(accessGroup: String? = EmbyLANWriteBridge.appGroupID) {
        self.accessGroup = accessGroup
    }

    // MARK: 通用读写

    /// 写入 / 覆盖；空串请改用 remove 语义。返回是否成功（写失败记日志）。
    @discardableResult
    func set(_ value: String, service: String, account: String) -> Bool {
        let data = Data(value.utf8)
        let query = baseQuery(service: service, account: account)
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

    /// 读取；Keychain 缺失或读失败一律返回 nil（按缺失处理）。
    func get(service: String, account: String) -> String? {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 删除（errSecItemNotFound 视为成功——幂等）。
    @discardableResult
    func remove(service: String, account: String) -> Bool {
        let status = SecItemDelete(baseQuery(service: service, account: account) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    // MARK: Emby token 便捷（Phase A 返工 #3 既有语义）

    /// 读取某台服务器的 token；缺失（旧数据未迁移 / 匿名访问）返回 nil。
    func token(for serverID: UUID) -> String? {
        get(service: Service.embyToken, account: serverID.uuidString)
    }

    /// 写入 / 覆盖 token（空串忽略）。
    func setToken(_ token: String, for serverID: UUID) {
        guard !token.isEmpty else { return }
        set(token, service: Service.embyToken, account: serverID.uuidString)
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

    /// 写内容源三个密钥字段（空串 = 删除该字段）。
    func setContentSecrets(token: String,
                           username: String,
                           password: String,
                           for sourceID: UUID) {
        let fields: [(String, String)] = [("token", token),
                                          ("username", username),
                                          ("password", password)]
        for (field, value) in fields {
            if value.isEmpty {
                remove(service: Service.contentSource, account: "\(sourceID.uuidString).\(field)")
            } else {
                set(value, service: Service.contentSource, account: "\(sourceID.uuidString).\(field)")
            }
        }
    }

    /// 删内容源全部密钥字段。
    func removeContentSecrets(for sourceID: UUID) {
        for field in ["token", "username", "password"] {
            remove(service: Service.contentSource, account: "\(sourceID.uuidString).\(field)")
        }
    }

    // MARK: 内部

    private func baseQuery(service: String, account: String) -> [String: Any] {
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

    private func logFailure(action: String, status: OSStatus, service: String, account: String) {
        guard status != errSecSuccess else { return }
        NSLog("SecretStore \(action) failed (status=\(status)) service=\(service) account=\(account)")
    }
}
