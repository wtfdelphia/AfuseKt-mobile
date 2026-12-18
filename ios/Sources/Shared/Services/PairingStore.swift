import Foundation
import CryptoKit

// MARK: - G10 配对码 + ECDH/HMAC 共享通道密钥（4c-0 安全重构）

/// PairingStore：6 位配对码 → Curve25519 ECDH → HKDF 共享密钥 → 逐载荷 HMAC。
/// 安全模型（4c-0S 复审）：
/// - TXT 只广播身份（`id=` tvID + `pub=` TV 公钥），**不带码**——同网伪同类
///   服务抢不走真 TV 的配对；码只在 TV 屏幕显示、手机手动输入。
/// - 密钥 = HKDF(ECDH(phonePriv, tvPub), info: 盐版本, salt: 配对码)——被动
///   嗅探拿不到 ECDH 秘密即破解不了；主动中间人只有一次在线猜码机会
///   （TV 连续错 N 次 regenerate）。
/// - 密钥按 TV 身份分开存（手机侧 `tv.<tvID>`；TV 侧 `phone.<phoneID>`）——
///   多台 TV 互不抢；手机只向「已发现 ∧ 已配对」的 TV POST。
/// - 防重放：信封带 ts + 单调 seq（手机侧持久化）；TV 拒 ±窗口外 ts 与
///   ≤ 已见 seq（顺带解「旧载荷覆盖新载荷」）。
/// - 零第三方依赖：CryptoKit（Curve25519/HKDF/SHA256，iOS/tvOS 13+）。
@MainActor
final class PairingStore: ObservableObject {
    static let shared = PairingStore()

    // MARK: 持久化键

    private static let codeStorageKey = "afusekt.pairing.code"          // TV 配对码
    private static let tvIDStorageKey = "afusekt.pairing.tv.id"         // TV 身份
    private static let phoneIDStorageKey = "afusekt.pairing.phone.id"   // 手机身份
    private static let pairedTVsStorageKey = "afusekt.pairing.tv.list"  // 手机侧已配对 TV 列表
    private static let seqStorageKey = "afusekt.pairing.seq"            // 手机发送序号（持久化）
    /// HKDF info 盐（版本化；升级即作废旧钥重协商）。
    private static let keySalt = "afusekt.pair.v2"
    /// Keychain service（SecretStore）。
    static let secretService = SecretStore.Service.pairing
    /// 连续错码上限 → regenerate（防离线/在线暴力破解，复审项 2）。
    static let maxWrongCodeAttempts = 5

    private static let tvPrivateKeyAccount = "tv.private"
    private static let phonePrivateKeyAccount = "phone.private"

    private func tvKeyAccount(_ tvID: String) -> String { "tv.\(tvID)" }
    private func phoneKeyAccount(_ phoneID: String) -> String { "phone.\(phoneID)" }

    private let defaults: UserDefaults
    private let secret: SecretStore

    /// 错码连续计数（TV 侧内存态；成功或 regenerate 归零）。
    private var wrongCodeAttempts = 0
    /// TV 侧 per-phone 最后接受 seq（防重放；内存态——TV 重启归零后由 ts 窗口兜底）。
    private var phoneSeqs: [String: Int] = [:]
    /// 手机侧 seq 缓存（与 UserDefaults 同步；懒加载）。
    private var seqCache: Int?

    /// TV 侧 6 位配对码（TV 屏幕显示；手机手动输入）。
    @Published private(set) var code: String?
    /// 手机侧已配对 TV 的 tvID 列表（Keychain 存对应密钥）。
    @Published private(set) var pairedTVs: [String]

    init(defaults: UserDefaults? = nil, secret: SecretStore = .shared) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        self.secret = secret
        self.code = store.string(forKey: Self.codeStorageKey)
        if let data = store.data(forKey: Self.pairedTVsStorageKey),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            self.pairedTVs = decoded
        } else {
            self.pairedTVs = []
        }
    }

    // MARK: 手机侧——配对 TV 管理（复审项 7：per-TV 密钥）

    /// 是否已配对任意 TV。
    var isPaired: Bool { !pairedTVs.isEmpty }

    /// 某 TV 的共享密钥（hex；未配对/丢失返回 nil）。
    func keyForTV(_ tvID: String) -> String? {
        secret.get(service: Self.secretService, account: tvKeyAccount(tvID))
    }

    /// 存某 TV 的共享密钥 + 登记已配对列表（配对成功时调用）。
    func storeTVKey(_ keyHex: String, for tvID: String) {
        secret.set(keyHex, service: Self.secretService, account: tvKeyAccount(tvID))
        if !pairedTVs.contains(tvID) {
            pairedTVs.append(tvID)
            persistPairedTVs()
        }
    }

    /// 解除某 TV 配对（密钥删除；列表移除）。
    func unpair(_ tvID: String) {
        secret.remove(service: Self.secretService, account: tvKeyAccount(tvID))
        pairedTVs.removeAll { $0 == tvID }
        persistPairedTVs()
    }

    /// 清除全部配对（设置页「清除」入口）。
    func clearAll() {
        for tvID in pairedTVs {
            secret.remove(service: Self.secretService, account: tvKeyAccount(tvID))
        }
        pairedTVs = []
        persistPairedTVs()
        wrongCodeAttempts = 0
    }

    // MARK: 防重放 seq（复审项 5）

    /// 手机侧：取下一个单调 seq 并持久化（TV 重启不清手机序号——持久化保证
    /// TV 端 lastSeq 永远低于新序号）。
    func advanceSeq() -> Int {
        let value = (seqCache ?? defaults.integer(forKey: Self.seqStorageKey)) + 1
        seqCache = value
        defaults.set(value, forKey: Self.seqStorageKey)
        return value
    }

    /// TV 侧：某手机最后接受的 seq（未见过返回 0）。
    func lastSeq(forPhone phoneID: String) -> Int { phoneSeqs[phoneID] ?? 0 }

    /// TV 侧：记录接受的 seq（取 max——乱序到达不降档）。
    func noteSeq(_ seq: Int, forPhone phoneID: String) {
        phoneSeqs[phoneID] = max(seq, phoneSeqs[phoneID] ?? 0)
    }

    // MARK: TV 身份 + 配对码（复审项 1/2）

    /// TV 侧：确保身份三件套——tvID / Curve25519 密钥对 / 6 位配对码（幂等；
    /// SendToTVReceiver.start 调用）。
    func ensureTVIdentity() {
        if defaults.string(forKey: Self.tvIDStorageKey) == nil {
            defaults.set(UUID().uuidString, forKey: Self.tvIDStorageKey)
        }
        _ = privateKeyHex(account: Self.tvPrivateKeyAccount)
        ensureCode()
    }

    /// TV 身份 ID（TXT `id=` 广播；手机 per-TV 存钥的键）。
    var tvID: String? { defaults.string(forKey: Self.tvIDStorageKey) }

    /// TV 公钥（hex；私钥派生——手机 ECDH 用，TXT `pub=` 广播）。
    var tvPublicKeyHex: String? {
        publicKeyHex(privateAccount: Self.tvPrivateKeyAccount)
    }

    /// 生成 / 覆盖配对码（重新配对；错码计数归零）。
    func regenerateCode() {
        code = String(format: "%06d", Int.random(in: 0...999_999))
        defaults.set(code, forKey: Self.codeStorageKey)
        wrongCodeAttempts = 0
    }

    /// 缺码即生成（幂等）。
    func ensureCode() {
        if code == nil {
            regenerateCode()
        }
    }

    /// TV 侧：配对码校验 + 共享密钥推导（ECDH + HKDF）。
    /// 码不符 → 计数 +1；达 `maxWrongCodeAttempts` → regenerate（在线猜码
    /// 被限次）。返回 nil = 本次配对失败（码错 / 钥推导失败）。
    func verifyCodeAndDerive(phonePublicKeyHex: String, code: String) -> String? {
        guard code == self.code else {
            wrongCodeAttempts += 1
            if wrongCodeAttempts >= Self.maxWrongCodeAttempts {
                regenerateCode()
            }
            return nil
        }
        wrongCodeAttempts = 0
        return deriveSharedKey(privateAccount: Self.tvPrivateKeyAccount,
                               peerPublicKeyHex: phonePublicKeyHex,
                               code: code)
    }

    /// TV 侧：某手机的共享密钥（未知手机返回 nil → 401 重新配对）。
    func keyForPhone(_ phoneID: String) -> String? {
        secret.get(service: Self.secretService, account: phoneKeyAccount(phoneID))
    }

    /// TV 侧：存某手机的共享密钥（配对成功时调用）。
    func rememberPhoneKey(_ keyHex: String, for phoneID: String) {
        secret.set(keyHex, service: Self.secretService, account: phoneKeyAccount(phoneID))
    }

    // MARK: 手机身份 + 配对推导

    /// 手机身份 ID（稳定 UUID，持久化；TV per-phone 存钥的键）。
    var phoneID: String {
        if let existing = defaults.string(forKey: Self.phoneIDStorageKey) {
            return existing
        }
        let newID = UUID().uuidString
        defaults.set(newID, forKey: Self.phoneIDStorageKey)
        return newID
    }

    /// 手机 Curve25519 公钥（hex；私钥缺失即生成——ECDH 用）。
    var phonePublicKeyHex: String? {
        publicKeyHex(privateAccount: Self.phonePrivateKeyAccount)
    }

    /// 手机侧：配对推导（TV 公钥来自 TXT `pub=`；码已由 TV 校验）。
    func derivePairKey(tvPublicKeyHex: String, code: String) -> String? {
        deriveSharedKey(privateAccount: Self.phonePrivateKeyAccount,
                        peerPublicKeyHex: tvPublicKeyHex,
                        code: code)
    }

    // MARK: 密码核心（Curve25519 ECDH + HKDF；复审项 2）

    /// ECDH(本端私钥, 对端公钥) → HKDF(salt: 配对码) → hex。
    private func deriveSharedKey(privateAccount: String,
                                 peerPublicKeyHex: String,
                                 code: String) -> String? {
        guard let privateHex = privateKeyHex(account: privateAccount),
              let privateData = Self.dataFromHex(privateHex),
              let privateKey = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateData),
              let peerData = Self.dataFromHex(peerPublicKeyHex),
              let peerPublicKey = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: peerData)
        else { return nil }
        guard let sharedSecret = try? privateKey.sharedSecretFromKeyAgreement(with: peerPublicKey) else { return nil }
        let derived = sharedSecret.hkdfDerivedSymmetricKey(using: SHA256.self,
                                                           salt: Data(code.utf8),
                                                           sharedInfo: Data(Self.keySalt.utf8),
                                                           outputByteCount: 32)
        return Self.hex(from: derived.withUnsafeBytes { Data($0) })
    }

    /// Curve25519 私钥（hex）；Keychain 缺失即生成并回存。
    private func privateKeyHex(account: String) -> String? {
        if let stored = secret.get(service: Self.secretService, account: account),
           !stored.isEmpty {
            return stored
        }
        let key = Curve25519.KeyAgreement.PrivateKey()
        let hex = Self.hex(from: key.rawRepresentation)
        secret.set(hex, service: Self.secretService, account: account)
        return hex
    }

    /// 由私钥条目派生公钥 hex。
    private func publicKeyHex(privateAccount: String) -> String? {
        guard let privateHex = privateKeyHex(account: privateAccount),
              let privateData = Self.dataFromHex(privateHex),
              let key = try? Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateData)
        else { return nil }
        return Self.hex(from: key.publicKey.rawRepresentation)
    }

    // MARK: 签名原语

    /// HMAC-SHA256(data, key) → hex（对**原始 body 字节**计算——复审项 4，
    /// 不再依赖重编码确定性）。keyHex 非 64 位 hex 返回空串。
    /// nonisolated：纯函数无状态，免隔离诊断。
    nonisolated static func hmacHex(_ data: Data, keyHex: String) -> String {
        guard let keyData = Self.dataFromHex(keyHex) else { return "" }
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: keyData))
        return Self.hex(from: Data(mac))
    }

    // MARK: 内部

    private func persistPairedTVs() {
        if let data = try? JSONEncoder().encode(pairedTVs) {
            defaults.set(data, forKey: Self.pairedTVsStorageKey)
        }
    }

    /// hex 编码（纯函数）。nonisolated：nonisolated 的 hmacHex 也要调用，
    /// 同步跨隔离上下文免诊断。
    private nonisolated static func hex(from data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    /// hex 解码（纯函数）。nonisolated：同上，供 hmacHex 同步调用。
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
