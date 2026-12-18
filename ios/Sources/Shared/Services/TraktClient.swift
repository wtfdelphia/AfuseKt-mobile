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

// MARK: - G16 Trakt 推送 / 评分（batch4）

/// Trakt 外部 ID（G16）：EmbyProviderIds → Trakt ids 字典。
/// tmdb / tvdb 在 Trakt 侧是数字；imdb 保留「tt…」前缀。
struct TraktItemIDs {
    var tmdb: Int?
    var imdb: String?
    var tvdb: Int?

    init(imdb: String? = nil, tmdb: Int? = nil, tvdb: Int? = nil) {
        self.imdb = imdb
        self.tmdb = tmdb
        self.tvdb = tvdb
    }

    /// 从 Emby 条目 ProviderIds 构建（数字解析失败按缺失处理）。
    init(providerIds: EmbyProviderIds?) {
        self.imdb = providerIds?.imdb
        self.tmdb = providerIds?.tmdb.flatMap(Int.init)
        self.tvdb = providerIds?.tvdb.flatMap(Int.init)
    }

    var isEmpty: Bool {
        tmdb == nil && (imdb ?? "").isEmpty && tvdb == nil
    }
}

extension TraktClient {
    /// 推送观看历史（G16：POST /sync/history）。
    /// - Movie / 其他：movies + 外部 id（ProviderIds 缺失时 /search 按标题+年份兜底）；
    /// - Episode：episodes + show id + season/episode 号。
    /// 幂等：Trakt 服务端去重，重复推送安全。
    @discardableResult
    func pushHistory(item: EmbyItem) async throws -> Bool {
        guard !accessToken.isEmpty else { throw EmbyError.transport("Trakt 未登录") }
        if item.type == "Episode" {
            // episodes：Trakt 接受 show 级 id + season/number；
            // 剧集条目自身的 ProviderIds 也先试（Emby 集级 id 同样可解析）。
            var ids = TraktItemIDs(providerIds: item.providerIds)
            if ids.isEmpty {
                let query = item.seriesName ?? item.name
                ids = (try? await searchIDs(type: "show", query: query, year: item.productionYear)) ?? ids
            }
            guard !ids.isEmpty else {
                throw EmbyError.transport("无可用 ID（ProviderIds 缺失且搜索未命中）")
            }
            var entry: [String: Any] = ["ids": idsJSON(ids)]
            if let season = item.seasonNumber { entry["season"] = season }
            if let number = item.episodeNumber { entry["number"] = number }
            return try await apiPost("/sync/history", body: ["episodes": [entry]])
        }
        var ids = TraktItemIDs(providerIds: item.providerIds)
        if ids.isEmpty {
            ids = (try? await searchIDs(type: "movie", query: item.name, year: item.productionYear)) ?? ids
        }
        guard !ids.isEmpty else {
            throw EmbyError.transport("无可用 ID（ProviderIds 缺失且搜索未命中）")
        }
        let entry: [String: Any] = ["ids": idsJSON(ids)]
        return try await apiPost("/sync/history", body: ["movies": [entry]])
    }

    /// 推送评分（G16：POST /sync/ratings，1–10）。
    /// contentType 传 Trakt body 键："movies" / "shows" / "episodes"。
    @discardableResult
    func pushRating(contentType: String, ids: TraktItemIDs, rating: Int) async throws -> Bool {
        guard !accessToken.isEmpty else { throw EmbyError.transport("Trakt 未登录") }
        guard (1...10).contains(rating) else { throw EmbyError.transport("评分需在 1–10") }
        let body: [String: Any] = [contentType: [["ids": idsJSON(ids), "rating": rating]]]
        return try await apiPost("/sync/ratings", body: body)
    }

    /// /search/{type} 匹配（ProviderIds 缺失兜底）：取第一条结果的 ids。
    func searchIDs(type: String, query: String, year: Int?) async throws -> TraktItemIDs? {
        guard !accessToken.isEmpty, !query.isEmpty else { return nil }
        var components = URLComponents(string: "\(Self.apiBase)/search/\(type)")
        components?.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "year", value: year.map(String.init)),
            URLQueryItem(name: "limit", value: "5"),
        ]
        guard let url = components?.url else { return nil }
        let data = try await authedGet(url)
        guard let array = try JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let first = array.first else { return nil }
        let refKey = (type == "movie") ? "movie" : (type == "episode" ? "episode" : "show")
        guard let ref = first[refKey] as? [String: Any],
              let ids = ref["ids"] as? [String: Any] else { return nil }
        return TraktItemIDs(imdb: ids["imdb"] as? String,
                            tmdb: (ids["tmdb"] as? NSNumber)?.intValue,
                            tvdb: (ids["tvdb"] as? NSNumber)?.intValue)
    }

    // MARK: 内部

    /// ids → JSONSerialization 字典（G16 踩坑预警：嵌套 body 用
    /// JSONSerialization 组 [String: Any] 再编码，不碰 Codable 嵌套）。
    private func idsJSON(_ ids: TraktItemIDs) -> [String: Any] {
        var dict: [String: Any] = [:]
        if let tmdb = ids.tmdb { dict["tmdb"] = tmdb }
        if let imdb = ids.imdb, !imdb.isEmpty { dict["imdb"] = imdb }
        if let tvdb = ids.tvdb { dict["tvdb"] = tvdb }
        return dict
    }

    /// POST /sync/*（trakt 认证头 + JSONSerialization body）。
    private func apiPost(_ path: String, body: [String: Any]) async throws -> Bool {
        guard let url = URL(string: "\(Self.apiBase)\(path)") else { throw EmbyError.badURL }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("trakt-v2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(clientID, forHTTPHeaderField: "trakt-api-key")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard (200..<300).contains(status) else {
            throw EmbyError.http(status: status,
                                 body: String(data: data.prefix(160), encoding: .utf8) ?? "")
        }
        return true
    }
}

// MARK: - N2 外部评分查询（batch4b-0）

extension TraktClient {
    /// 查询站点评分（GET /movies/{id} 或 /shows/{id}，`rating` 字段 0–10）。
    /// - id 优先级：tmdb > imdb（`id_type` 对应传参）；无 id 返回 nil。
    /// - 未登录降级：Trakt 详情端点接受仅 api-key——Authorization 头缺省即可。
    /// - 404 / 解析失败返回 nil（调用方隐藏评分行，不抛错）。
    func fetchRating(contentType: String, ids: TraktItemIDs) async throws -> Double? {
        var idValue: String
        var idType: String
        if let tmdb = ids.tmdb {
            idValue = String(tmdb)
            idType = "tmdb"
        } else if let imdb = ids.imdb, !imdb.isEmpty {
            idValue = imdb
            idType = "imdb"
        } else {
            return nil
        }
        guard var components = URLComponents(string: "\(Self.apiBase)/\(contentType)/\(idValue)") else {
            return nil
        }
        components.queryItems = [URLQueryItem(name: "id_type", value: idType)]
        guard let url = components.url else { return nil }

        var request = URLRequest(url: url)
        request.setValue("trakt-v2", forHTTPHeaderField: "trakt-api-version")
        request.setValue(clientID, forHTTPHeaderField: "trakt-api-key")
        if !accessToken.isEmpty {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            return nil
        }
        struct RatingResponse: Decodable { var rating: Double? }
        guard let decoded = try? JSONDecoder().decode(RatingResponse.self, from: data) else {
            return nil
        }
        let rating = decoded.rating ?? 0
        return rating > 0 ? rating : nil
    }
}
