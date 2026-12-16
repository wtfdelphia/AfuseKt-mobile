import Foundation

// MARK: - 官方账号（https://www.attemptd.work）

/// 官方账号信息。roles/tier 对应 Android 版 native 库离线校验的「官方角色 + Google tier」。
struct OfficialAccount: Codable, Equatable {
    var userID: String
    var displayName: String
    var roles: [String]
    var tier: String?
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
    func login(username: String, password: String) async throws -> OfficialAccount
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
    private let tokenStoreKey = "afusekt.account.token"

    private(set) var token: String? {
        didSet { UserDefaults.standard.set(token, forKey: tokenStoreKey) }
    }

    init(baseURL: URL = RemoteOfficialAccountService.defaultBaseURL,
         session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
        self.token = UserDefaults.standard.string(forKey: tokenStoreKey)
    }

    var isLoggedIn: Bool { token != nil }

    func currentAccount() async -> OfficialAccount? {
        try? await request(path: "api/account/me", method: "GET", body: nil, as: OfficialAccount.self)
    }

    func login(username: String, password: String) async throws -> OfficialAccount {
        struct LoginBody: Encodable { var username: String; var password: String }
        struct LoginResponse: Decodable {
            var token: String
            var account: OfficialAccount
        }
        let response: LoginResponse = try await request(
            path: "api/account/login",
            method: "POST",
            body: try JSONEncoder().encode(LoginBody(username: username, password: password)),
            as: LoginResponse.self)
        token = response.token
        return response.account
    }

    func logout() async {
        token = nil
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

    func login(username: String, password: String) async throws -> OfficialAccount {
        try await currentAccount() ?? OfficialAccount(userID: "local", displayName: "本地用户", roles: [], tier: nil)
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
