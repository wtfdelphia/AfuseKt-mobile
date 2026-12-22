import Foundation

// MARK: - 云同步（batch2 G6）

/// CloudSyncService —— 官方账号服务器（attemptd.work）承载的快照上传/拉取。
///
/// - 端点为 best-effort（Retrofit 形状参照 REVERSE-ENGINEERING.md §3）：
///   `api/v1/cloud/file`（POST 上传 / GET 拉取 / DELETE 删除，?kind= 区分）；
///   服务器无对应端点时抛错，由设置页提示、不崩；
/// - 鉴权：Bearer 官方账号 token（SecretStore service afusekt.official.account）；
/// - 签名头 X-Timestamp/X-Nonce/X-Signature：AesCryptNative 校验仅 Android
///   native 库有，iOS 无 native——缺省，接入点留此注释；
/// - token 不进云端：快照的服务器 JSON 沿用 ServerManager 约定
///   （accessToken 只存本地 Keychain），云端拉取后 token 走 Keychain 回填。
final class CloudSyncService {
    static let defaultBaseURL = URL(string: "https://www.attemptd.work")!

    /// 云端快照种类。
    enum Kind: String {
        /// APP 配置快照（AppSettingsSnapshot）。
        case appSettings = "app_settings"
        /// 资源库快照（ServerManager 服务器列表 JSON，含线路）。
        case library = "library"
    }

    private let baseURL: URL
    private let session: URLSession

    init(baseURL: URL = CloudSyncService.defaultBaseURL, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.session = session
    }

    private var authToken: String? {
        SecretStore.shared.get(service: SecretStore.Service.officialAccount, account: "token")
    }

    /// 上传快照（payload 为 JSON Data）。
    func upload(kind: Kind, payload: Data) async throws {
        struct Body: Encodable {
            var kind: String
            var payload: Data
            var updatedAt: Date
        }
        try await requestVoid(path: "api/v1/cloud/file",
                              method: "POST",
                              body: try JSONEncoder().encode(
                                Body(kind: kind.rawValue, payload: payload, updatedAt: Date())))
    }

    /// 拉取快照；云端无该文件（404）返回 nil。
    func fetch(kind: Kind) async throws -> Data? {
        struct Body: Decodable {
            var payload: Data?
            var content: String?
        }
        do {
            let response: Body = try await request(
                path: "api/v1/cloud/file?kind=\(kind.rawValue)",
                method: "GET",
                body: nil)
            if let payload = response.payload {
                return payload
            }
            return response.content?.data(using: .utf8)
        } catch let error {
            // 云端无文件视为「未上传」，不报错。
            if case EmbyError.http(status: 404, _) = error {
                return nil
            }
            throw error
        }
    }

    /// 删除云端快照。
    func delete(kind: Kind) async throws {
        try await requestVoid(path: "api/v1/cloud/file?kind=\(kind.rawValue)",
                              method: "DELETE",
                              body: nil)
    }

    /// 构建 + 执行 + 状态码校验，返回 Data（upload/delete 经 requestVoid 消费）。
    private func requestData(path: String,
                             method: String,
                             body: Data?) async throws -> Data {
        guard let requestURL = URL(string: path, relativeTo: baseURL) else {
            throw EmbyError.badURL
        }
        var request = URLRequest(url: requestURL)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let authToken {
            request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body
        let (data, response) = try await session.data(for: request)
        let http = response as? HTTPURLResponse
        guard let http, (200..<300).contains(http.statusCode) else {
            let snippet = String(data: data.prefix(200), encoding: .utf8) ?? ""
            throw EmbyError.http(status: http?.statusCode ?? -1, body: snippet)
        }
        return data
    }

    private func request<T: Decodable>(path: String,
                                       method: String,
                                       body: Data?) async throws -> T {
        let data = try await requestData(path: path, method: method, body: body)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw EmbyError.decoding(String(describing: error))
        }
    }

    /// 空 body 响应（DELETE / 部分 POST）：只校验状态码，不解码。
    private func requestVoid(path: String,
                             method: String,
                             body: Data?) async throws {
        _ = try await requestData(path: path, method: method, body: body)
    }
}
