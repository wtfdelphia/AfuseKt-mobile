import Foundation

// MARK: - 官方账号（https://www.attemptd.work）

/// 官方账号信息。roles/tier 对应 Android 版 native 库离线校验的「官方角色 + Google tier」。
struct OfficialAccount: Codable, Equatable {
    var userID: String
    var displayName: String
    var roles: [String]
    var tier: String?
}

/// 官方账号设备（G1 设备管理；字段名按 Retrofit 形状宽松解码）。
struct OfficialAccountDevice: Codable, Equatable, Identifiable {
    var deviceID: String
    var name: String?

    var id: String { deviceID }

    private enum CodingKeys: String, CodingKey {
        case deviceId = "DeviceId"
        case deviceIdAlt = "device_id"
        case deviceIdLower = "id"
        case name = "Name"
        case nameAlt = "name"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // ?? 右操作数是非抛出 autoclosure，`?? try` 不编译——分步提出。
        let devMain = try container.decodeIfPresent(String.self, forKey: .deviceId)
        let devAlt = try container.decodeIfPresent(String.self, forKey: .deviceIdAlt)
        let devLower = try container.decodeIfPresent(String.self, forKey: .deviceIdLower)
        deviceID = devMain ?? devAlt ?? devLower ?? UUID().uuidString
        let nameMain = try container.decodeIfPresent(String.self, forKey: .name)
        let nameAlt = try container.decodeIfPresent(String.self, forKey: .nameAlt)
        name = nameMain ?? nameAlt
    }

    /// 自定义 CodingKeys（deviceId/deviceIdAlt/deviceIdLower/name/nameAlt）无
    /// deviceID/name 同名 case → Encodable 合成失败，手写回编码。
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(deviceID, forKey: .deviceId)
        try container.encodeIfPresent(name, forKey: .name)
    }
}

/// 登录结果（G1）：直接拿到 token，或服务器要求二步验证码
/// （strings.xml: otp_code「二步验证码」）。
enum AccountLoginResult: Equatable {
    case success(OfficialAccount)
    case twoFactorRequired
}

struct WatchHistoryEntry: Codable, Equatable {
    var itemID: String
    var itemName: String
    var positionTicks: Int
    var updatedAt: Date
}

/// 官方账号服务协议：账号/扫码登录、资源库同步（TV 端资源库仅能通过移动端同步）、观看历史同步。
protocol OfficialAccountService {
    var isLoggedIn: Bool { get }
    func currentAccount() async -> OfficialAccount?
    func login(username: String, password: String, otpCode: String?) async throws -> AccountLoginResult
    func logout() async
    /// 移动端把资源库推送到账号服务器，TV 端再拉取（Android 版行为）。
    func pushLibrary(items: [EmbyItem]) async throws
    func fetchWatchHistory(limit: Int) async throws -> [WatchHistoryEntry]
}

// MARK: - 实现一：远端账号服务（iOS 默认）

/// Retrofit REST 的 iOS 对应实现：URLSession + async/await。
final class RemoteOfficialAccountService: OfficialAccountService {
    static let defaultBaseURL = URL(string: "https://www.attemptd.work")!

    private let baseURL: URL
    private let session: URLSession
    /// 旧版 token 键（一次性迁移进 Keychain 后删除）。
    private static let legacyTokenKey = "afusekt.account.token"
    private static let emailKey = "afusekt.account.email"

    private(set) var token: String? {
        didSet {
            // G1：token 走共享 Keychain（service afusekt.official.account）。
            if let token {
                SecretStore.shared.set(token,
                                       service: SecretStore.Service.officialAccount,
                                       account: "token")
            } else {
                SecretStore.shared.remove(service: SecretStore.Service.officialAccount,
                                          account: "token")
            }
        }
    }

    /// 登录邮箱（非敏感，UserDefaults 即可；状态卡展示用）。
    private(set) var email: String? {
        didSet { UserDefaults.standard.set(email, forKey: Self.emailKey) }
    }

    init(baseURL: URL = RemoteOfficialAccountService.defaultBaseURL,
         session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
        self.email = UserDefaults.standard.string(forKey: Self.emailKey)
        // 一次性迁移：旧 UserDefaults token → Keychain（G1）。
        if let stored = SecretStore.shared.get(service: SecretStore.Service.officialAccount,
                                               account: "token") {
            self.token = stored
        } else if let legacy = UserDefaults.standard.string(forKey: Self.legacyTokenKey),
                  !legacy.isEmpty {
            self.token = legacy
            // init 内赋值不触发 didSet——显式写 Keychain 后再删旧键
            // （否则 token 静默丢失：旧键已删、新键没写）。写失败则保留旧键，
            // 下次启动重做迁移。
            if SecretStore.shared.set(legacy,
                                      service: SecretStore.Service.officialAccount,
                                      account: "token") {
                UserDefaults.standard.removeObject(forKey: Self.legacyTokenKey)
            }
        } else {
            self.token = nil
        }
    }

    var isLoggedIn: Bool { token != nil }

    func currentAccount() async -> OfficialAccount? {
        try? await request(path: "api/account/me", method: "GET", body: nil, as: OfficialAccount.self)
    }

    /// 登录（G1）：服务器返回 token 直接成功；twoFactorRequired 时回
    /// .twoFactorRequired 让 UI 出「二步验证码」输入（otp_code）。
    func login(username: String, password: String, otpCode: String? = nil) async throws -> AccountLoginResult {
        struct LoginBody: Encodable {
            var username: String
            var password: String
            var otpCode: String?

            enum CodingKeys: String, CodingKey {
                case username
                case password
                case otpCode = "OtpCode"
            }
        }
        struct LoginResponse: Decodable {
            var token: String?
            var twoFactorRequired: Bool?
            var account: OfficialAccount?
        }
        let response: LoginResponse = try await request(
            path: "api/account/login",
            method: "POST",
            body: try JSONEncoder().encode(LoginBody(username: username,
                                                     password: password,
                                                     otpCode: otpCode)),
            as: LoginResponse.self)
        email = username
        if let account = response.account, let token = response.token {
            self.token = token
            return .success(account)
        }
        if response.twoFactorRequired == true {
            return .twoFactorRequired
        }
        throw EmbyError.transport("登录响应缺少 token")
    }

    /// 注册（G1；服务器无该端点时抛错，UI 保留按钮并提示）。
    func register(email: String, password: String) async throws -> OfficialAccount {
        struct RegisterBody: Encodable { var email: String; var password: String }
        struct RegisterResponse: Decodable { var account: OfficialAccount? }
        let response: RegisterResponse = try await request(
            path: "api/account/register",
            method: "POST",
            body: try JSONEncoder().encode(RegisterBody(email: email, password: password)),
            as: RegisterResponse.self)
        if let account = response.account { return account }
        throw EmbyError.transport("注册响应缺少账号")
    }

    /// 设备列表（G1 设备管理；服务器无该端点时抛错 → UI 隐藏该节）。
    func fetchDevices() async throws -> [OfficialAccountDevice] {
        try await request(path: "api/account/devices", method: "GET", body: nil,
                          as: [OfficialAccountDevice].self)
    }

    /// 删除设备（strings.xml: delete_device「删除设备」）。
    func deleteDevice(_ device: OfficialAccountDevice) async throws {
        struct Ack: Decodable { var ok: Bool? }
        _ = try await request(path: "api/account/devices/\(device.deviceID)",
                              method: "DELETE", body: nil, as: Ack.self)
    }

    /// 修改邮箱（strings.xml: change_email_title「修改邮箱」；端点 best-effort）。
    func updateEmail(_ newEmail: String) async throws {
        struct Body: Encodable { var email: String }
        struct Ack: Decodable { var ok: Bool? }
        _ = try await request(path: "api/account/email", method: "PUT",
                              body: try JSONEncoder().encode(Body(email: newEmail)),
                              as: Ack.self)
        email = newEmail
    }

    /// 修改密码（端点 best-effort）。
    func updatePassword(_ newPassword: String) async throws {
        struct Body: Encodable { var password: String }
        struct Ack: Decodable { var ok: Bool? }
        _ = try await request(path: "api/account/password", method: "PUT",
                              body: try JSONEncoder().encode(Body(password: newPassword)),
                              as: Ack.self)
    }

    func logout() async {
        token = nil
        email = nil
    }

    func pushLibrary(items: [EmbyItem]) async throws {
        struct LibraryPayload: Encodable {
            var serverName: String
            var items: [EmbyItem]
        }
        struct Ack: Decodable { var accepted: Int }
        let payload = LibraryPayload(serverName: "ios-device", items: Array(items.prefix(500)))
        let ack: Ack = try await request(path: "api/library/sync", method: "POST",
                                         body: try JSONEncoder().encode(payload), as: Ack.self)
        _ = ack
    }

    func fetchWatchHistory(limit: Int) async throws -> [WatchHistoryEntry] {
        try await request(path: "api/history", method: "GET", body: nil, as: [WatchHistoryEntry].self)
    }

    private func request<T: Decodable>(path: String, method: String, body: Data?, as type: T.Type) async throws -> T {
        guard let requestURL = URL(string: path, relativeTo: baseURL) else { throw EmbyError.badURL }
        var request = URLRequest(url: requestURL)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let token {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        guard let http, (200..<300).contains(http.statusCode) else {
            let snippet = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw EmbyError.http(status: http?.statusCode ?? -1, body: snippet)
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw EmbyError.decoding(String(describing: error))
        }
    }
}

// MARK: - 实现二：无登录服务（tvOS 默认，定制点 3）

/// 定制点 3：tvOS 上默认跳过官方账号 —— 启动即进媒体库，
/// 本地直接用 App Group 共享的 Emby 配置；账号相关方法全部落空。
final class NoLoginAccountService: OfficialAccountService {
    var isLoggedIn: Bool { true }

    func currentAccount() async -> OfficialAccount? {
        OfficialAccount(userID: "local", displayName: "本地用户", roles: ["official"], tier: "pro")
    }

    func login(username: String, password: String, otpCode: String?) async throws -> AccountLoginResult {
        .success(await currentAccount()
            ?? OfficialAccount(userID: "local", displayName: "本地用户", roles: [], tier: nil))
    }

    func logout() async {}

    func pushLibrary(items: [EmbyItem]) async throws {}

    func fetchWatchHistory(limit: Int) async throws -> [WatchHistoryEntry] { [] }
}

// MARK: - 工厂

enum AccountServiceFactory {
    /// tvOS：NoLoginAccountService（绕过登录）；iOS：RemoteOfficialAccountService。
    static func makeDefault() -> OfficialAccountService {
        #if os(tvOS)
        return NoLoginAccountService()
        #else
        return RemoteOfficialAccountService()
        #endif
    }
}
