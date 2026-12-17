import Foundation

// MARK: - TMDB（Phase C C4：首页轮播 / 一键获取详情）

/// TMDB 条目（/trending、/search/multi 的公共字段投影；只取需要的字段）。
struct TmdbItem: Identifiable, Equatable {
    var id: Int
    /// movie / tv（search/multi 里可能是 person——过滤掉）。
    var mediaType: String
    var name: String
    var overview: String?
    /// 年份（release_date / first_air_date 前 4 位）。
    var year: String?
    var posterPath: String?
    var voteAverage: Double?

    /// 图片完整地址（image.tmdb.org/t/p/w500）。
    var posterURL: URL? {
        guard let posterPath else { return nil }
        return URL(string: "\(TmdbClient.imageBase)\(posterPath)")
    }
}

/// TMDB 详情（详情页「一键获取详情」回填建议用：名称 / 剧情 / 年份）。
struct TmdbDetail: Equatable {
    var name: String
    var overview: String?
    var year: String?
    var runtimeMinutes: Int?
    /// 站点平均评分（0–10；batch4b-0 N2 外部评分源之一。vote_average 缺失为 nil）。
    var rating: Double?
}

/// TmdbClient：URLSession + async/await 封装 TMDB REST v3。
/// - 认证：api_key 查询参数（v3 key 或 read token 皆可，设置里存一个即可）；
/// - 图片：image.tmdb.org/t/p/w500。
final class TmdbClient {
    static let imageBase = "https://image.tmdb.org/t/p/w500"

    let apiKey: String
    private let session: URLSession

    init(apiKey: String, session: URLSession = .shared) {
        self.apiKey = apiKey
        self.session = session
    }

    /// 便利构造：从 AppSettings 取 key（空 key 时调用方应先判 isConfigured）。
    convenience init(settings: AppSettings = .shared) {
        self.init(apiKey: settings.tmdbApiKey)
    }

    // MARK: 请求核心

    private func get(_ path: String, extraQuery: [URLQueryItem] = []) async throws -> Data {
        guard var components = URLComponents(string: "https://api.tmdb.org/3\(path)") else {
            throw EmbyError.badURL
        }
        var items = [URLQueryItem(name: "api_key", value: apiKey),
                     URLQueryItem(name: "language", value: "zh-CN")]
        items.append(contentsOf: extraQuery)
        components.queryItems = items
        guard let url = components.url else { throw EmbyError.badURL }
        let (data, response) = try await session.data(from: url)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw EmbyError.http(status: http.statusCode, body: "")
        }
        return data
    }

    // MARK: 接口

    /// 热门（/trending/all/day；strings.xml: popular_banner_type_tip 轮播数据源语义）。
    func trending() async throws -> [TmdbItem] {
        let data = try await get("/trending/all/day")
        return try Self.decodeResults(data)
    }

    /// 本周热门（备选轮播源）。
    func trendingWeek() async throws -> [TmdbItem] {
        let data = try await get("/trending/all/week")
        return try Self.decodeResults(data)
    }

    /// 热门电影（batch4b G15 自定义栏目：tmdbPopular）。
    func popular() async throws -> [TmdbItem] {
        let data = try await get("/movie/popular")
        return try Self.decodeResults(data)
    }

    /// 类型发现（batch4b G15 自定义栏目：tmdbGenre）——param 为类型名或 ID：
    /// 名称先经 /genre/movie/list（再 /genre/tv/list）查 ID，未命中按 ID 原样用；
    /// 取 /discover/movie 按热度降序。
    func genreDiscover(genre: String) async throws -> [TmdbItem] {
        let trimmed = genre.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw EmbyError.badURL }
        var genreID = trimmed
        if Int(trimmed) == nil {
            if let id = try await findGenreID(named: trimmed, listPath: "/genre/movie/list") {
                genreID = String(id)
            } else if let id = try await findGenreID(named: trimmed, listPath: "/genre/tv/list") {
                genreID = String(id)
            }
            // 两表都未命中：按原样传（API 可能容忍名称或忽略——失败走错误降级）。
        }
        let data = try await get("/discover/movie", extraQuery: [
            URLQueryItem(name: "with_genres", value: genreID),
            URLQueryItem(name: "sort_by", value: "popularity.desc"),
        ])
        return try Self.decodeResults(data)
    }

    /// 类型名 → ID（genre list 的 results 数组宽松解析）。
    private func findGenreID(named name: String, listPath: String) async throws -> Int? {
        let data = try await get(listPath)
        struct GenreListResponse: Decodable {
            struct Genre: Decodable { var id: Int; var name: String }
            var results: [Genre]?
        }
        let response = try JSONDecoder().decode(GenreListResponse.self, from: data)
        return response.results?.first { $0.name == name }?.id
    }

    /// 关键词搜索（电影 + 电视剧；person 结果过滤）。
    func search(_ query: String) async throws -> [TmdbItem] {
        let data = try await get("/search/multi",
                                 extraQuery: [URLQueryItem(name: "query", value: query)])
        return try Self.decodeResults(data)
    }

    /// 详情（movie / tv 通用字段）。
    func detail(id: Int, mediaType: String) async throws -> TmdbDetail {
        let data = try await get("/\(mediaType)/\(id)")
        return try JSONDecoder().decode(TmdbDetailResponse.self, from: data).toDetail()
    }

    /// 匹配策略（详情页「一键获取详情」）：按名称搜索 + 年份对齐优先，
    /// 无年份命中时取第一条；strings.xml 语义「填写 ID 时按电视剧 ID 匹配」——
    /// 若 TMDB id 已知（Emby ProviderIds.Tmdb）直接走 detail。
    func match(name: String, year: String?, tmdbID: String?) async throws -> TmdbDetail? {
        if let tmdbID, let id = Int(tmdbID) {
            let mediaType = (year == nil) ? "movie" : "movie"
            return try? await detail(id: id, mediaType: mediaType)
        }
        let results = try await search(name)
        let candidates = results.filter { $0.mediaType == "movie" || $0.mediaType == "tv" }
        let matched = candidates.first { item in
            guard let year, let itemYear = item.year else { return false }
            return itemYear == year
        } ?? candidates.first
        guard let matched else { return nil }
        return try? await detail(id: matched.id, mediaType: matched.mediaType)
    }

    // MARK: 解码

    private struct SearchResponse: Decodable {
        var results: [TmdbItem]?
    }

    private struct TmdbDetailResponse: Decodable {
        var name: String?
        var title: String?
        var overview: String?
        var releaseDate: String?
        var firstAirDate: String?
        var runtime: Int?
        /// N2：TMDB 站点评分（vote_average，0 视为无评分）。
        var voteAverage: Double?

        enum CodingKeys: String, CodingKey {
            case name, title, overview, runtime
            case releaseDate = "release_date"
            case firstAirDate = "first_air_date"
            case voteAverage = "vote_average"
        }

        func toDetail() -> TmdbDetail {
            let rating = voteAverage ?? 0
            return TmdbDetail(name: name ?? title ?? "",
                              overview: overview,
                              year: Self.yearOf(releaseDate ?? firstAirDate),
                              runtimeMinutes: runtime,
                              rating: rating > 0 ? rating : nil)
        }

        static func yearOf(_ date: String?) -> String? {
            guard let date, date.count >= 4 else { return nil }
            return String(date.prefix(4))
        }
    }

    private static func decodeResults(_ data: Data) throws -> [TmdbItem] {
        let response = try JSONDecoder().decode(SearchResponse.self, from: data)
        return (response.results ?? []).filter { $0.mediaType == "movie" || $0.mediaType == "tv" }
    }
}

// TmdbItem 的宽松解码（trending/search 字段名对齐）。
extension TmdbItem: Decodable {
    private enum CodingKeys: String, CodingKey {
        case id
        case mediaType = "media_type"
        case name
        case title
        case overview
        case releaseDate = "release_date"
        case firstAirDate = "first_air_date"
        case posterPath = "poster_path"
        case voteAverage = "vote_average"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(Int.self, forKey: .id)
        mediaType = try container.decodeIfPresent(String.self, forKey: .mediaType) ?? "movie"
        // ?? 右操作数是非抛出 autoclosure，`?? try` 不编译——分步提出。
        let nameVal = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        let titleVal = try container.decodeIfPresent(String.self, forKey: .title) ?? "未知"
        name = nameVal.ifEmpty(as: titleVal)
        overview = try container.decodeIfPresent(String.self, forKey: .overview)
        let relDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
        let airDate = try container.decodeIfPresent(String.self, forKey: .firstAirDate)
        let date = relDate ?? airDate
        year = TmdbClient.yearPrefix(date)
        posterPath = try container.decodeIfPresent(String.self, forKey: .posterPath)
        voteAverage = try container.decodeIfPresent(Double.self, forKey: .voteAverage)
    }

    /// year 取日期前 4 位。
    private static func yearPrefix(_ date: String?) -> String? {
        guard let date, date.count >= 4 else { return nil }
        return String(date.prefix(4))
    }
}

private extension String {
    /// 空串兜底（TMDB person 结果 name 可能为空）。
    func ifEmpty(as fallback: String) -> String {
        isEmpty ? fallback : self
    }
}
