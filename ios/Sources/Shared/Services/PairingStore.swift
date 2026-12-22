import Foundation
import CryptoKit

#if canImport(UIKit)
import UIKit
#endif

// MARK: - G10 配对码 + ECDH/HMAC 共享通道密钥（4c-0 安全重构）

/// 已配对手机（TV 侧列表项；🟡 4c-0T：TV 端展示 + 解除配对入口）。
struct PairedPhone: Codable, Identifiable, Equatable {
    var id: String
    var name: String
}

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
///
/// 4c-0T 配对握手加固（复审缺口收口）：
/// - 配对窗口：TV 只在「配对新手机」后 2 分钟内接受 /pair.json；码只在
///   窗口里显示，用即焊（成功即 regenerate + 关窗）——嗅探重放旧证明失效。
/// - 不传码、传证明：手机发 phonePub + HMAC(K, "pair-phone"|…)，TV 用自己的
///   码推 K 校验；TV 回 HMAC(K, "pair-tv"|…) 手机校验通过才存钥——码不上线。
/// - TV 端指纹确认：SHA256(tvPub‖phonePub) 前 8 位双端同显，遥控器「允许」
///   才存钥——挡主动中间人（离线穷举码伪造证明）。
/// - 公钥固定：配对时 tvPub 与共享密钥一起存（per-TV）；只向 pub 一致的
///   端点 POST——防伪服务同 id= 异 pub= 收不到手机明文 POST。
/// - lastSeq / wrongCodeAttempts 持久化（TV 重启不再归零重放/重猜）。
@MainActor
final class PairingStore: ObservableObject {
    static let shared = PairingStore()

    // MARK: 持久化键

    private static let codeStorageKey = "afusekt.pairing.code"          // TV 配对码
    private static let tvIDStorageKey = "afusekt.pairing.tv.id"         // TV 身份
    private static let phoneIDStorageKey = "afusekt.pairing.phone.id"   // 手机身份
    private static let pairedTVsStorageKey = "afusekt.pairing.tv.list"  // 手机侧已配对 TV 列表
    private static let seqStorageKey = "afusekt.pairing.seq"            // 手机发送序号（持久化）
    /// TV 侧已配对手机列表（🟡 4c-0T：TV 端展示 + 解除配对）。
    private static let pairedPhonesStorageKey = "afusekt.pairing.phone.list"
    /// TV 侧连续错证明计数（🟡 4c-0T：持久化，重启不归零）。
    private static let wrongCodeAttemptsStorageKey = "afusekt.pairing.wrong"
    /// 配对窗口时长（🔴 1：「配对新手机」后 2 分钟）。
    private static let pairingWindowDuration: TimeInterval = 120

    /// per-TV 固定公钥键（🟠：防伪服务同 id= 异 pub=）。
    private static func tvPubStorageKey(_ tvID: String) -> String { "afusekt.pairing.tv.pub.\(tvID)" }
    /// TV 侧 per-phone 最后接受 seq 键（🟠：持久化，TV 重启不重放旧全量）。
    private static func phoneSeqStorageKey(_ phoneID: String) -> String { "afusekt.pairing.seq.\(phoneID)" }
    /// TV 侧 per-phone 名称键（配对弹层「「XX 的 iPhone」」展示）。
    private static func phoneNameStorageKey(_ phoneID: String) -> String { "afusekt.pairing.phone.name.\(phoneID)" }

    /// HKDF info 盐（版本化；升级即作废旧钥重协商）。
    private static let keySalt = "afusekt.pair.v2"
    /// Keychain service（SecretStore）。
    static let secretService = SecretStore.Service.pairing
    /// 连续错证明上限 → regenerate（防离线/在线暴力破解，复审项 2）。
    static let maxWrongCodeAttempts = 5

    private static let tvPrivateKeyAccount = "tv.private"
    private static let phonePrivateKeyAccount = "phone.private"

    private func tvKeyAccount(_ tvID: String) -> String { "tv.\(tvID)" }
    private func phoneKeyAccount(_ phoneID: String) -> String { "phone.\(phoneID)" }

    private let defaults: UserDefaults
    private let secret: SecretStore

    /// 错证明连续计数（TV 侧；🟡 持久化——重启不归零）。成功或 regenerate 归零。
    private var wrongCodeAttempts: Int {
        get { defaults.integer(forKey: Self.wrongCodeAttemptsStorageKey) }
        set { defaults.set(newValue, forKey: Self.wrongCodeAttemptsStorageKey) }
    }
    /// 手机侧 seq 缓存（与 UserDefaults 同步；懒加载）。
    private var seqCache: Int?

    /// TV 侧 6 位配对码（TV 屏幕显示；手机手动输入）。
    @Published private(set) var code: String?
    /// 手机侧已配对 TV 的 tvID 列表（Keychain 存对应密钥）。
    @Published private(set) var pairedTVs: [String]
    /// TV 侧已配对手机列表（🟡 4c-0T）。
    @Published private(set) var pairedPhones: [PairedPhone]
    /// TV 侧配对窗口是否打开（🔴 1：仅「配对新手机」后 2 分钟内接受 /pair.json；
    /// 码只在窗口里显示，不常驻 TV 首页）。
    @Published private(set) var pairingWindowOpen = false
    /// 配对窗口到期时刻（nil = 关窗；TV 端 UI 可做倒计时）。
    @Published private(set) var pairingWindowEndsAt: Date?
    /// 关窗定时任务（openPairingWindow 调度；关窗/重开即 cancel）。
    private var pairingWindowTask: Task<Void, Never>?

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
        if let data = store.data(forKey: Self.pairedPhonesStorageKey),
           let decoded = try? JSONDecoder().decode([PairedPhone].self, from: data) {
            self.pairedPhones = decoded
        } else {
            self.pairedPhones = []
        }
    }

    // MARK: 手机侧——配对 TV 管理（复审项 7：per-TV 密钥）

    /// 是否已配对任意 TV。
    var isPaired: Bool { !pairedTVs.isEmpty }

    /// 某 TV 的共享密钥（hex；未配对/丢失返回 nil）。
    func keyForTV(_ tvID: String) -> String? {
        secret.get(service: Self.secretService, account: tvKeyAccount(tvID))
    }

    /// 存某 TV 的共享密钥 + 固定公钥 + 登记已配对列表（配对成功时调用）。
    /// 公钥固定（🟠）：发送只向 pub 一致的端点 POST——伪服务同 id= 异 pub=
    /// 也能收手机明文 POST、泄露 lines 里的服务器地址，固定后收不到。
    func storeTVKey(_ keyHex: String, for tvID: String, publicKeyHex: String) {
        secret.set(keyHex, service: Self.secretService, account: tvKeyAccount(tvID))
        pinPublicKey(publicKeyHex, for: tvID)
        if !pairedTVs.contains(tvID) {
            pairedTVs.append(tvID)
            persistPairedTVs()
        }
    }

    /// 固定某 TV 的公钥（per-TV；UserDefaults——公钥非敏感字段）。
    func pinPublicKey(_ publicKeyHex: String, for tvID: String) {
        defaults.set(publicKeyHex, forKey: Self.tvPubStorageKey(tvID))
    }

    /// 某 TV 的固定公钥（未配对返回 nil）。
    func pinnedPublicKeyForTV(_ tvID: String) -> String? {
        defaults.string(forKey: Self.tvPubStorageKey(tvID))
    }

    /// 解除某 TV 配对（密钥删除；列表移除）。
    func unpair(_ tvID: String) {
        secret.remove(service: Self.secretService, account: tvKeyAccount(tvID))
        defaults.removeObject(forKey: Self.tvPubStorageKey(tvID))
        pairedTVs.removeAll { $0 == tvID }
        persistPairedTVs()
    }

    /// 清除全部配对（设置页「清除」入口）。
    func clearAll() {
        for tvID in pairedTVs {
            secret.remove(service: Self.secretService, account: tvKeyAccount(tvID))
            defaults.removeObject(forKey: Self.tvPubStorageKey(tvID))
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
    /// 🟠 持久化 per-phoneID（UserDefaults）——TV 重启后不再出现 10 分钟内
    /// 重放旧全量状态的窗口（原内存态 + tsWindow 600s 的缺口）。
    func lastSeq(forPhone phoneID: String) -> Int {
        defaults.integer(forKey: Self.phoneSeqStorageKey(phoneID))
    }

    /// TV 侧：记录接受的 seq（取 max——乱序到达不降档；持久化）。
    func noteSeq(_ seq: Int, forPhone phoneID: String) {
        let key = Self.phoneSeqStorageKey(phoneID)
        defaults.set(max(seq, defaults.integer(forKey: key)), forKey: key)
    }

    // MARK: 配对窗口（🔴 1/2：TV 侧）

    /// 打开配对窗口（TV「配对新手机」按钮）：regenerate 新码 + 开 2 分钟窗口。
    /// 窗口内 /pair.json 才被接受；码只在窗口里显示，不常驻 TV 首页。
    func openPairingWindow() {
        regenerateCode()
        pairingWindowOpen = true
        let endsAt = Date().addingTimeInterval(Self.pairingWindowDuration)
        pairingWindowEndsAt = endsAt
        pairingWindowTask?.cancel()
        pairingWindowTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.pairingWindowDuration * 1_000_000_000))
            guard let self else { return }
            // 双保险：窗口已被手动关闭或重开（endsAt 变化）→ 不误关新窗口。
            guard self.pairingWindowEndsAt == endsAt else { return }
            self.closePairingWindow()
        }
    }

    /// 关闭配对窗口（幂等；定时任务取消）。配对成功也走这里（用即焊）。
    func closePairingWindow() {
        pairingWindowTask?.cancel()
        pairingWindowTask = nil
        pairingWindowOpen = false
        pairingWindowEndsAt = nil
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

    /// TV 侧：校验配对证明（🔴 3——码不再上线）。用**当前配对码**推导 K，
    /// 比对手机发来的 HMAC(K, "pair-phone"|phoneID|phonePub|tvPub)。
    /// 攻击者拿到证明后离线穷举 10⁶ 个码也无用——TV 只认真码推出的 K；
    /// 不符 → 错证明计数 +1（持久化）；达 `maxWrongCodeAttempts` → regenerate
    /// （在线暴破限次；4c-0T 窗口 + 用即焊进一步压攻击面）。
    /// 返回 K（hex）= 通过；nil = 失败。
    func verifyPairProof(phoneID: String, phonePublicKeyHex: String, proof: String) -> String? {
        guard let currentCode = code,
              let keyHex = deriveSharedKey(privateAccount: Self.tvPrivateKeyAccount,
                                           peerPublicKeyHex: phonePublicKeyHex,
                                           code: currentCode) else { return nil }
        let expected = Self.hmacHex(Self.pairProofMessage(prefix: "pair-phone",
                                                          phoneID: phoneID,
                                                          phonePublicKeyHex: phonePublicKeyHex,
                                                          tvPublicKeyHex: tvPublicKeyHex ?? ""),
                                    keyHex: keyHex)
        guard !proof.isEmpty, expected == proof else {
            wrongCodeAttempts += 1
            if wrongCodeAttempts >= Self.maxWrongCodeAttempts {
                regenerateCode()
            }
            return nil
        }
        wrongCodeAttempts = 0
        return keyHex
    }

    /// TV 侧：某手机的共享密钥（未知手机返回 nil → 401 重新配对）。
    func keyForPhone(_ phoneID: String) -> String? {
        secret.get(service: Self.secretService, account: phoneKeyAccount(phoneID))
    }

    /// TV 侧：存某手机的共享密钥 + 名称 + 登记已配对列表（遥控器「允许」时
    /// 调用；🟡 4c-0T——phone 密钥不再只增不减，TV 端可解除配对）。
    func rememberPhone(_ phoneID: String, name: String, keyHex: String) {
        secret.set(keyHex, service: Self.secretService, account: phoneKeyAccount(phoneID))
        defaults.set(name, forKey: Self.phoneNameStorageKey(phoneID))
        if let index = pairedPhones.firstIndex(where: { $0.id == phoneID }) {
            pairedPhones[index].name = name  // 重配对同名手机 → 刷新名称。
        } else {
            pairedPhones.append(PairedPhone(id: phoneID, name: name))
        }
        persistPairedPhones()
    }

    /// TV 侧：解除某手机配对（密钥 + 名称删除；列表移除）。
    func removePairedPhone(_ phoneID: String) {
        secret.remove(service: Self.secretService, account: phoneKeyAccount(phoneID))
        defaults.removeObject(forKey: Self.phoneNameStorageKey(phoneID))
        pairedPhones.removeAll { $0.id == phoneID }
        persistPairedPhones()
    }

    /// 本设备展示名（配对弹层「「XX 的 iPhone」请求配对」的 XX；
    /// Shared 双端：iOS/tvOS 均走 UIDevice.name，canImport 守卫兜底）。
    var deviceDisplayName: String {
        #if canImport(UIKit)
        return UIDevice.current.name
        #else
        return ProcessInfo.processInfo.hostName
        #endif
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

    // MARK: 配对证明 + 指纹 + AEAD（4c-0T）

    /// 证明消息（🔴 3）：`prefix|phoneID|phonePub|tvPub` 的 UTF-8 字节。
    /// prefix = "pair-phone"（手机 → TV）/ "pair-tv"（TV → 手机）——双端
    /// 各自用同一 K 校验对方证明；码只参与 HKDF 推导，不再上线。
    nonisolated static func pairProofMessage(prefix: String,
                                             phoneID: String,
                                             phonePublicKeyHex: String,
                                             tvPublicKeyHex: String) -> Data {
        Data("\(prefix)|\(phoneID)|\(phonePublicKeyHex)|\(tvPublicKeyHex)".utf8)
    }

    /// 配对指纹（🔴 4）：SHA256(tvPub‖phonePub) 前 8 位 hex——TV 弹层与手机
    /// 显示同一值供用户比对。主动中间人能离线穷举码伪造证明，只有这一步
    /// 数字比对能挡住（无 PAKE 前提下最稳）。
    nonisolated static func fingerprintHex(tvPublicKeyHex: String, phonePublicKeyHex: String) -> String {
        let digest = SHA256.hash(data: Data("\(tvPublicKeyHex)\(phonePublicKeyHex)".utf8))
        return String(hex(from: Data(digest)).prefix(8))
    }

    /// ChaChaPoly 封装载荷 body（🟠 可选 AEAD；key = 32B 共享密钥）：
    /// wire = combined 布局：nonce(12B 随机) + ciphertext + tag(16B)。
    /// 失败返回 nil → 调用方退回明文 body（TV 端 openBody 失败同样退回——
    /// 新旧互通）。nonisolated：纯函数免隔离诊断。
    nonisolated static func sealBody(_ body: Data, keyHex: String) -> Data? {
        guard let keyData = Self.dataFromHex(keyHex), keyData.count == 32 else { return nil }
        // nonce 省略 → ChaChaPoly 内部生成随机 12B nonce（combined 自带）。
        guard let sealed = try? ChaChaPoly.seal(body, using: SymmetricKey(data: keyData)) else { return nil }
        return sealed.combined
    }

    /// ChaChaPoly 开装载荷 body；失败（明文旧 body / 钥不符 / <28B）返回 nil →
    /// 调用方用原 body 继续（HMAC 验签兜底）。
    nonisolated static func openBody(_ wire: Data, keyHex: String) -> Data? {
        guard let keyData = Self.dataFromHex(keyHex), keyData.count == 32 else { return nil }
        // combined 字节重建 SealedBox（<28B 抛错 → nil，即明文旧 body）。
        guard let sealedBox = try? ChaChaPoly.SealedBox(combined: wire) else { return nil }
        return try? ChaChaPoly.open(sealedBox, using: SymmetricKey(data: keyData))
    }

    // MARK: 内部

    private func persistPairedTVs() {
        if let data = try? JSONEncoder().encode(pairedTVs) {
            defaults.set(data, forKey: Self.pairedTVsStorageKey)
        }
    }

    private func persistPairedPhones() {
        if let data = try? JSONEncoder().encode(pairedPhones) {
            defaults.set(data, forKey: Self.pairedPhonesStorageKey)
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
