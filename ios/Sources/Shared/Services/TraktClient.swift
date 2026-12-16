import Foundation

// MARK: - Trakt（Phase C C5 基础版：设备码激活 + 历史 + 追剧日历）

/// 设备码激活响应（POST /oauth/device/code）。
struct TraktDeviceCode: Decodable {
    var deviceCode: String
    var userCode: String
    var verificationURL: String
    var expiresIn: Int
    var interval: Int

    enum CodingKeys: String, CodingKey {
        case deviceCode = "device_code"
        case userCode = "user_code"
        case verificationURL = "verification_url"
        case expiresIn = "expires_in"
        case interval
    }
}

/// 追剧日历条目（GET /shows/calendar?days=7）。
struct TraktCalendarEpisode: Identifiable, Equatable {
    var id: String
    var showTitle: String
    var episodeTitle: String
    var season: Int?
    var number: Int?
    /// 首播日期（yyyy-MM-dd，分组键）。
    var date: String
}

/// 观看历史条目（GET /users/me/history，简化投影）。
struct TraktHistoryItem: Identifiable, Equatable {
    var id: String
    var title: String
    /// movie / show。
    var kind: String
    var watchedAt: String
}

/// 设备 token 响应（返工 #9：轮询成功后同时拿 access / refresh token）。
struct TraktDeviceToken: Decodable {
    var accessToken: String
    var refreshToken: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
    }
}

/// TraktClient：URLSession + async/await。
/// - 认证：设备码激活流（jadx fq.java 同端点）——
///   POST https://auth.trakt.tv/oauth/device/code → 显示 user_code + verification_url →
///   轮询 POST /oauth/device/token（400 = pending/slow_down，200 = 拿 token；
///   返工 #9：请求体补 client_secret）；
///   拿不到时 UI 提供「手动粘贴 token」兜底（AppSettings.traktAccessToken）。
/// - client_id / client_secret（返工 #9）：移入设置页（AppSettings 两键，
///   去 trakt.tv/api/apps 注册）——公开仓库不放别人的 OAuth 应用，删硬编码常量；
///   默认值从 AppSettings.shared 读取，调用方无需改动。
final class TraktClient {
    static let apiBase = "https://api.trakt.tv"
    static let authBase = "https://auth.trakt.tv"

    var accessToken: String
    private let clientID: String
    private let clientSecret: String
    private let session: URLSession

    init(accessToken: String = "",
         clientID: String = AppSettings.shared.traktClientID,
         clientSecret: String = AppSettings.shared.traktClientSecret,
         session: URLSession = .shared) {
        self.accessToken = accessToken
        self.clientID = clientID
        self.clientSecret = clientSecret
        self.session = session
    }

    // MARK: 设备码激活

    /// 请求设备码（显示 user_code + verification_url 给用户）。
    func requestDeviceCode() async throws -> TraktDeviceCode {
        let (data, status) = try await post(urlString: "\(Self.authBase)/oauth/device/code",
                                            body: ["client_id": clientID])
        guard status == 200 else {
            throw EmbyError.http(status: status, body: String(data: data.prefix(160), encoding: .utf8) ?? "")
        }
        return try JSONDecoder().decode(TraktDeviceCode.self, from: data)
    }

    /// 轮询设备 token：nil = 仍在等待（pending / slow_down），非 nil = token 对。
    func pollDeviceToken(deviceCode: String) async throws -> TraktDeviceToken? {
        // 返工 #9：请求体补 client_secret（Trakt 设备码流要求）。
        let body: [String: String] = ["code": deviceCode,
                                      "client_id": clientID,
                                      "client_secret": clientSecret]
        let (data, status) = try await post(urlString: "\(Self.authBase)/oauth/device/token", body: body)
        switch status {
        case 200:
            return try JSONDecoder().decode(TraktDeviceToken.self, from: data)
        case 400, 404:
            return nil
        default:
            throw EmbyError.http(status: status, body: String(data: data.prefix(160), encoding: .utf8) ?? "")
        }
    }

    // MARK: 历史 / 日历（登录后）

    /// 观看历史（最近 N 条；推送语义 /sync/history 留 Phase D——当前只读拉取）。
    func history(limit: Int = 20) async throws -> [TraktHistoryItem] {
        guard !accessToken.isEmpty else { throw EmbyError.transport("Trakt 未登录") }
        var components = URLComponents(string: "\(Self.apiBase)/users/me/history")
        components?.queryItems = [URLQueryItem(name: "limit", value: String(limit)),
                                  URLQueryItem(name: "extended", value: "full")]
        guard let url = components?.url else { throw EmbyError.badURL }
        let data = try await authedGet(url)
        struct HistoryEntry: Decodable {
            var watchedAt: String?
            var movie: MovieRef?
            var episode: EpisodeRef?

            struct MovieRef: Decodable { var title: String? }
            struct EpisodeRef: Decodable {
                var show: ShowRef?
                var title: String?
                struct ShowRef: Decodable { var title: String? }
            }
        }
        // history 顶层直接是数组。
        let entries = try JSONDecoder().decode([HistoryEntry].self, from: data)
        return entries.enumerated().compactMap { index, entry in
            if let movie = entry.movie {
                return TraktHistoryItem(id: "movie-\(index)",
                                        title: movie.title ?? "未知",
                                        kind: "movie",
                                        watchedAt: entry.watchedAt ?? "")
            }
            if let episode = entry.episode {
                let title = episode.show?.title ?? episode.title ?? "未知"
                return TraktHistoryItem(id: "show-\(index)",
                                        title: title,
                                        kind: "show",
                                        watchedAt: entry.watchedAt ?? "")
            }
            return nil
        }
    }

    /// 追剧日历（未来 7 天；strings.xml: show_trakt_calendar_tab / trakt_calendar_empty）。
    func calendar() async throws -> [TraktCalendarEpisode] {
        guard !accessToken.isEmpty else { throw EmbyError.transport("Trakt 未登录") }
        var components = URLComponents(string: "\(Self.apiBase)/shows/calendar")
        components?.queryItems = [URLQueryItem(name: "days", value: "7")]
        guard let url = components?.url else { throw EmbyError.badURL }
        let data = try await authedGet(url)
        struct CalendarEntry: Decodable {
            var firstAired: String?
            var episode: Episode?
            var show: Show?

            struct Episode: Decodable {
                var title: String?
                var season: Int?
                var number: Int?
            }
            struct Show: Decodable {
                var title: String?
            }
        }
        let entries = try JSONDecoder().decode([CalendarEntry].self, from: data)
        return entries.enumerated().map { index, entry in
            TraktCalendarEpisode(id: "cal-\(index)",
                                 showTitle: entry.show?.title ?? "未知",
                                 episodeTitle: entry.episode?.title ?? "-",
                                 season: entry.episode?.season,
                                 number: entry.episode?.number,
                                 date: String((entry.firstAired ?? "").prefix(10)))
        }
    }

    // MARK: 请求核心

    private func authedGet(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url)
        request.setValue("trakt-v2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(clientID, forHTTPHeaderField: "trakt-api-key")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw EmbyError.http(status: http.statusCode, body: "")
        }
        return data
    }

    /// POST JSON（返回 data + 状态码；轮询需要区分 400 pending）。
    private func post(urlString: String, body: [String: String]) async throws -> (Data, Int) {
        guard let url = URL(string: urlString) else { throw EmbyError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        return (data, status)
    }
}
