import Foundation
import Security

// MARK: - AccessToken 共享 Keychain（Phase A 审核返工 #3）

/// EmbyTokenStore：AccessToken 存共享 Keychain（kSecAttrAccessGroup = App Group），
/// UserDefaults 里的服务器 JSON 只留非敏感字段（EmbyServerConfig 的 CodingKeys 已排除 token）。
/// - service：afusekt.emby.token；account：serverID（UUID 字符串）；
/// - iOS/tvOS 两个 target 经 keychain-access-groups entitlement 共享同一份 token。
final class EmbyTokenStore {
    static let shared = EmbyTokenStore()

    static let service = "afusekt.emby.token"
    static let accessGroup = EmbyLANWriteBridge.appGroupID

    private let service: String
    private let accessGroup: String?

    init(service: String = EmbyTokenStore.service,
         accessGroup: String? = EmbyTokenStore.accessGroup) {
        self.service = service
        self.accessGroup = accessGroup
    }

    /// 读取某台服务器的 token；缺失（旧数据未迁移 / 匿名访问）返回 nil。
    func token(for serverID: UUID) -> String? {
        var query = baseQuery(serverID)
        query[kSecReturnData as String] = kCFBooleanTrue
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// 写入 / 覆盖 token（空串忽略）。
    func setToken(_ token: String, for serverID: UUID) {
        guard !token.isEmpty else { return }
        let data = Data(token.utf8)
        let query = baseQuery(serverID)
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        if status == errSecSuccess {
            SecItemUpdate(query as CFDictionary,
                          [kSecValueData as String: data] as CFDictionary)
        } else {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            SecItemAdd(addQuery as CFDictionary, nil)
        }
    }

    /// 删除 token（服务器被移除时调用）。
    func removeToken(for serverID: UUID) {
        SecItemDelete(baseQuery(serverID) as CFDictionary)
    }

    private func baseQuery(_ serverID: UUID) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: serverID.uuidString,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}
