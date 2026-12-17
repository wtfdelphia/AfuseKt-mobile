import Foundation
import CryptoKit

// MARK: - G10 配对码 + HMAC 共享密钥（4c-0 通道安全）

/// PairingStore：6 位配对码 → 共享密钥 → 每载荷 HMAC 签名
/// （销 SendToTVReceiver.applyControl 的 TODO(G10-pairing)）。
/// - 码的归属：TV 端生成（SendToTVReceiver.start 首启 ensureCode，App Group
///   UserDefaults 持久化，经 listener TXT `pair=` 广播）；iPhone 端发现 TV 时
///   从 TXT 自动采用，或设置 → TV 增强 手动输入。
/// - 共享密钥由码确定性推导：SHA256("afusekt.pair.v1." + code)，hex 存
///   SecretStore（Keychain）——两端同码即同钥，无需额外握手。
/// - 签名方案：HMAC-SHA256（sig 字段置 nil 后的载荷 JSON 字节），hex 输出；
///   验签方把收到的结构体 sig 置 nil 重新编码重算比对（同一结构体定义 +
///   同一 JSONEncoder 配置，两端字节流一致）。
/// - 零第三方依赖：CryptoKit 为系统 SDK（iOS 13+ / tvOS 13+）。
@MainActor
final class PairingStore: ObservableObject {
    static let shared = PairingStore()

    /// 密钥推导盐（版本化；升级即作废旧钥重推）。
    /// nonisolated：nonisolated 的 deriveKeyHex 也要引用（免隔离诊断）。
    private nonisolated static let keySalt = "afusekt.pair.v1."
    /// 配对码持久化键（UserDefaults；App Group 容器按设备独立——TV / iPhone 各存各的）。
    private static let codeStorageKey = "afusekt.pairing.code"
    /// SecretStore keychain 条目（共享密钥 hex）。
    static let secretService = SecretStore.Service.pairing
    private static let secretAccount = "key"

    private let defaults: UserDefaults
    private let secret: SecretStore
    /// 推导密钥缓存（hex）；码变更置 nil 懒重算。
    private var cachedKeyHex: String?

    /// 当前配对码（nil = 本端未配对）。
    @Published private(set) var code: String?

    init(defaults: UserDefaults? = nil, secret: SecretStore = .shared) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        self.secret = secret
        self.code = store.string(forKey: Self.codeStorageKey)
    }

    /// 是否已配对（共享密钥可用）。
    var isPaired: Bool { keyHex != nil }

    /// 当前共享密钥（hex）。优先回读 Keychain；缺失由码推导并回写。
    var keyHex: String? {
        if let cachedKeyHex { return cachedKeyHex }
        guard let code else { return nil }
        if let stored = secret.get(service: Self.secretService, account: Self.secretAccount),
           stored.count == 64 {
            cachedKeyHex = stored
            return stored
        }
        let derived = Self.deriveKeyHex(code: code)
        secret.set(derived, service: Self.secretService, account: Self.secretAccount)
        cachedKeyHex = derived
        return derived
    }

    // MARK: 码生命周期

    /// TV 端：缺码即生成 6 位配对码（幂等；SendToTVReceiver.start 调用）。
    func ensureCode() {
        if code == nil {
            regenerate()
        }
    }

    /// 生成 / 覆盖配对码（重新配对；旧钥作废，两端须重新采用）。
    func regenerate() {
        let newCode = String(format: "%06d", Int.random(in: 0...999_999))
        code = newCode
        defaults.set(newCode, forKey: Self.codeStorageKey)
        cachedKeyHex = nil
        secret.remove(service: Self.secretService, account: Self.secretAccount)
    }

    /// 采用对端码（iPhone 从 TXT 自动采用 / 手动输入）。同码幂等 no-op；
    /// 非 6 位数字输入忽略。
    func adopt(_ candidate: String) {
        let normalized = candidate
            .trimmingCharacters(in: .whitespaces)
            .filter { $0.isNumber }
        guard normalized.count == 6, normalized != code else { return }
        code = normalized
        defaults.set(normalized, forKey: Self.codeStorageKey)
        cachedKeyHex = nil
        secret.remove(service: Self.secretService, account: Self.secretAccount)
    }

    /// 清空码与密钥（重新配对入口）。
    func clear() {
        code = nil
        defaults.removeObject(forKey: Self.codeStorageKey)
        cachedKeyHex = nil
        secret.remove(service: Self.secretService, account: Self.secretAccount)
    }

    // MARK: HMAC

    /// HMAC-SHA256(data, key) → hex。keyHex 非 64 位 hex 返回空串。
    /// nonisolated：纯函数无状态——载荷签名扩展（SendPayload/TVControlPayload，
    /// nonisolated 上下文）也要能调，且 Swift 6 模式下免隔离诊断。
    nonisolated static func hmacHex(_ data: Data, keyHex: String) -> String {
        guard let keyData = Self.dataFromHex(keyHex) else { return "" }
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: keyData))
        return Self.hex(from: Data(mac))
    }

    // MARK: 内部

    /// 密钥推导：SHA256(salt + code) → hex。
    private nonisolated static func deriveKeyHex(code: String) -> String {
        let digest = SHA256.hash(data: Data((keySalt + code).utf8))
        return hex(from: Data(digest))
    }

    private nonisolated static func hex(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    private nonisolated static func dataFromHex(_ hex: String) -> Data? {
        guard hex.count % 2 == 0 else { return nil }
        var data = Data(capacity: hex.count / 2)
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2, limitedBy: hex.endIndex) ?? hex.endIndex
            guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }
}
