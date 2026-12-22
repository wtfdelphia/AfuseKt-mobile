import Foundation

// MARK: - 服务器配置

/// Emby 服务器连接配置（Codable，经 App Group 在 iOS/tvOS 间共享）。
struct EmbyServerConfig: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var useHTTPS: Bool
    var username: String
    /// AccessToken：存共享 Keychain（SecretStore），不再进 UserDefaults JSON；
    /// EmbyClient.init 在为空时从 Keychain 回填。
    var accessToken: String = ""
    var userID: String
    var userName: String
    /// 服务类型（Phase C C2）：Emby / Jellyfin 探测结果与类型徽标；
    /// API 基本兼容，路径差异见 EmbyClient 注释。
    var kind: ServerKind = .emby
    /// 多线路（Phase C C1）：挂在服务器条目下的附属线路列表。
    var lines: [ServerLine] = []
    /// 当前显式选择的线路（nil = 按回退链自动解析：局域网优先 → 主线路 → 备用线路 → 原始地址）。
    var currentLineID: UUID?

    init(id: UUID = UUID(),
         name: String,
         host: String,
         port: Int = 8096,
         useHTTPS: Bool = false,
         username: String = "",
         accessToken: String = "",
         userID: String = "",
         userName: String = "",
         kind: ServerKind = .emby,
         lines: [ServerLine] = [],
         currentLineID: UUID? = nil) {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.useHTTPS = useHTTPS
        self.username = username
        self.accessToken = accessToken
        self.userID = userID
        self.userName = userName
        self.kind = kind
        self.lines = lines
        self.currentLineID = currentLineID
    }

    /// 自定义 CodingKeys：排除 accessToken（Keychain 化，审核返工 #3）。
    /// 旧 JSON 里的 accessToken 字段解码时被忽略，由 ServerManager 一次性迁移入 Keychain。
    /// lines / currentLineID / kind 为 Phase C 新字段：手写 Codable，
    /// 旧 JSON 缺键时回退默认值（空线路列表 / emby），列表解码不整体失败。
    private enum CodingKeys: String, CodingKey {
        case id, name, host, port, useHTTPS, username, userID, userName
        case kind, lines, currentLineID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        host = try container.decode(String.self, forKey: .host)
        port = try container.decode(Int.self, forKey: .port)
        useHTTPS = try container.decodeIfPresent(Bool.self, forKey: .useHTTPS) ?? false
        username = try container.decodeIfPresent(String.self, forKey: .username) ?? ""
        userID = try container.decodeIfPresent(String.self, forKey: .userID) ?? ""
        userName = try container.decodeIfPresent(String.self, forKey: .userName) ?? ""
        kind = try container.decodeIfPresent(ServerKind.self, forKey: .kind) ?? .emby
        lines = try container.decodeIfPresent([ServerLine].self, forKey: .lines) ?? []
        currentLineID = try container.decodeIfPresent(UUID.self, forKey: .currentLineID)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(host, forKey: .host)
        try container.encode(port, forKey: .port)
        try container.encode(useHTTPS, forKey: .useHTTPS)
        try container.encode(username, forKey: .username)
        try container.encode(userID, forKey: .userID)
        try container.encode(userName, forKey: .userName)
        try container.encode(kind, forKey: .kind)
        try container.encode(lines, forKey: .lines)
        try container.encodeIfPresent(currentLineID, forKey: .currentLineID)
    }

    var baseURL: URL {
        var components = URLComponents()
        components.scheme = useHTTPS ? "https" : "http"
        components.host = host
        components.port = port
        return components.url ?? URL(string: "http://localhost:8096")!
    }

    // MARK: 多线路（Phase C C1）

    /// 当前显式选择的线路（currentLineID 命中时）。
    var selectedLine: ServerLine? {
        guard let currentLineID else { return nil }
        return lines.first { $0.id == currentLineID }
    }

    /// 生效线路解析（回退链）：显式选择 → 局域网优先线路 → 主线路（非备用）→ 第一条备用线路 → nil（原始地址）。
    var activeLine: ServerLine? {
        if let selected = selectedLine { return selected }
        if let lan = lines.first(where: { $0.lanPriority && Self.isLANAddress($0.host) }) { return lan }
        if let primary = lines.first(where: { !$0.isBackup }) { return primary }
        return lines.first
    }

    /// 生效 baseURL：EmbyClient 的 REST / 播放地址 / 图片地址统一走这里。
    var effectiveBaseURL: URL {
        activeLine?.url ?? baseURL
    }

    /// 局域网地址判断（线路「优先使用局域网线路」用；strings.xml: lan_auto_select_desc）。
    static func isLANAddress(_ host: String) -> Bool {
        if host == "localhost" || host.hasPrefix("192.168.") || host.hasPrefix("10.") {
            return true
        }
        if host.hasPrefix("172.") {
            // 172.16.0.0/12：172.16 – 172.31。
            let parts = host.split(separator: ".")
            if parts.count >= 2, let second = Int(parts[1]), (16...31).contains(second) {
                return true
            }
        }
        return false
    }

    /// 是否具备可访问凭据（三轮返工 #2）：userID 非空**且**
    /// （accessToken 非空 或 共享 Keychain 对该 serverID 有 token）。
    /// 旧判定「有 userID 即 true」会在 Keychain 读不到 token 时卡 401。
    /// SecretStore 为全局单例，struct 计算属性内直接查（account = id.uuidString）。
    var hasCredentials: Bool {
        guard !userID.isEmpty else { return false }
        if !accessToken.isEmpty { return true }
        return SecretStore.shared.token(for: id) != nil
    }
}

// MARK: - 服务类型与线路（Phase C）

/// 媒体服务类型（C2）：Emby 与 Jellyfin API 基本兼容（路径差异处见 EmbyClient 注释）；
/// Plex 为 stretch 预留（独立 REST，Phase D 接入）。
enum ServerKind: String, Codable, CaseIterable, Identifiable {
    case emby
    case jellyfin
    case plex

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .emby: return "Emby"
        case .jellyfin: return "Jellyfin"
        case .plex: return "Plex"
        }
    }

    var systemImage: String {
        switch self {
        case .emby: return "play.tv"
        case .jellyfin: return "j"
        case .plex: return "p"
        }
    }
}

/// 附属线路（C1，strings.xml: multiple_line_manager「多线路管理」/ attached_line_title「备用线路」）：
/// - url 替换原始 host:port 生效；
/// - isBackup = 备用线路（主线路全部不可用时回退）；
/// - lanPriority = 优先使用局域网线路（strings.xml: lan_auto_select_desc）。
struct ServerLine: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var urlString: String
    var isBackup: Bool = false
    var lanPriority: Bool = false

    var url: URL {
        URL(string: urlString.trimmingCharacters(in: .whitespaces)) ?? baseURLFallback
    }

    private var baseURLFallback: URL { URL(string: "http://localhost")! }

    /// 线路主机（局域网优先判断用）。
    var host: String { url.host ?? "" }

    /// 导出/导入 JSON 的单条形态（与 strings.xml: config_export_tip「导出后可用于快捷配置其他APP」配套）。
    struct ExportedLine: Codable {
        var name: String
        var urlString: String
        var isBackup: Bool
        var lanPriority: Bool
    }
}

/// 旧版单份配置快照（含 accessToken）：
/// - 兼容解码升级前的 App Group JSON（当时 token 还在 JSON 里）；
/// - TVQuickConnectScreen 直写 bridge 的读取路径（新 JSON 无 token 字段，默认空串）。
struct LegacyServerConfigSnapshot: Decodable {
    var id: UUID
    var name: String
    var host: String
    var port: Int
    var useHTTPS: Bool
    var username: String
    var accessToken: String = ""
    var userID: String
    var userName: String

    var config: EmbyServerConfig {
        EmbyServerConfig(id: id,
                         name: name,
                         host: host,
                         port: port,
                         useHTTPS: useHTTPS,
                         username: username,
                         accessToken: accessToken,
                         userID: userID,
                         userName: userName)
    }
}

// MARK: - Emby 条目

/// Emby BaseItemDto 的最小映射：覆盖电影 / 剧集 / 季 / 集。
struct EmbyItem: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    /// Movie / Series / Season / Episode / Video 等。
    var type: String?
    var overview: String?
    var productionYear: Int?
    var runTimeTicks: Int?
    var seriesName: String?
    var seasonNumber: Int?
    var episodeNumber: Int?
    var communityRating: Double?
    var dateCreated: String?
    /// 类型 / 流派（BasicFilter「类型筛选」数据源；Emby 返回逗号无关数组）。
    var genres: [String]?
    /// 官方分级（家长分级展示用）。
    var officialRating: String?
    /// 所属剧集 id（单集 → 季/剧集维度记忆与队列的关联键）。
    var seriesID: String?
    /// 演职员（/Items/{id} 的 People 字段；详情页展示导演/演员）。
    var people: [EmbyPerson]?
    /// Imdb / TMDB / TVDB 标识（详情页评分行展示）。
    var providerIds: EmbyProviderIds?
    /// 用户数据（已看 / 收藏；详情页收藏切换用）。
    var userData: EmbyUserData?
    /// 章节（拿到才展示，拿不到隐藏该节）。
    var chapters: [EmbyChapter]?
    /// 工作室（出品信息展示）。
    var studios: [String]?
    /// 出品国家（Emby/Jellyfin 字段差异大，缺失即隐藏）。
    var productionCountries: [String]?
    /// 媒体流（G2「其他版本」：bitrate / container 解析来源；拿不到即隐藏信息）。
    var mediaStreams: [EmbyMediaStream]?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case type = "Type"
        case overview = "Overview"
        case productionYear = "ProductionYear"
        case runTimeTicks = "RunTimeTicks"
        case seriesName = "SeriesName"
        case seasonNumber = "ParentIndexNumber"
        case episodeNumber = "IndexNumber"
        case communityRating = "CommunityRating"
        case dateCreated = "DateCreated"
        case genres = "Genres"
        case officialRating = "OfficialRating"
        case seriesID = "SeriesId"
        case people = "People"
        case providerIds = "ProviderIds"
        case userData = "UserData"
        case chapters = "Chapters"
        case studios = "Studios"
        case productionCountries = "Countries"
        case mediaStreams = "MediaStreams"
    }

    var runTimeMinutes: Int? {
        runTimeTicks.map { $0 / 600_000_000 }
    }

    var isPlayable: Bool {
        guard let type else { return false }
        return type == "Movie" || type == "Episode" || type == "Video"
    }

    var typeLabel: String {
        switch type {
        case "Movie": return "电影"
        case "Series": return "剧集"
        case "Season": return "季"
        case "Episode": return "第\(episodeNumber.map { " \($0) 集" } ?? "")集"
        case "Video": return "视频"
        default: return type ?? "条目"
        }
    }

    /// 列表副标题信息行。
    var metaLine: String {
        var parts: [String] = [typeLabel]
        if let productionYear { parts.append(String(productionYear)) }
        if let minutes = runTimeMinutes, minutes > 0 { parts.append("\(minutes) 分钟") }
        if let rating = communityRating { parts.append(String(format: "★ %.1f", rating)) }
        return parts.joined(separator: " · ")
    }

    /// 导演名（People 中 Type == "Director"）。
    var directorNames: [String] {
        (people ?? []).filter { $0.type == "Director" }.map(\.name)
    }

    /// 演员名（People 中 Type == "Actor"，最多取前若干展示由调用方截断）。
    var actorNames: [String] {
        (people ?? []).filter { $0.type == "Actor" }.map(\.name)
    }

    // MARK: G2 多服务版本（「按码率大小排序」）

    /// 码率（bps）：取所有媒体流的最大 Bitrate。
    var bitrate: Int? {
        mediaStreams?.compactMap { $0.bitrate }.max()
    }

    /// 容器（mkv / mp4 等；取首个非空 Container）。
    var container: String? {
        mediaStreams?.compactMap(\.container).first { !$0.isEmpty }
    }

    /// 「码率 · 容器 · 年份」信息行（「其他版本」行内展示）。
    var versionMetaLine: String {
        var parts: [String] = []
        if let bitrate { parts.append(String(format: "%.1f Mbps", Double(bitrate) / 1_000_000)) }
        if let container, !container.isEmpty { parts.append(container.uppercased()) }
        if let productionYear { parts.append(String(productionYear)) }
        return parts.isEmpty ? metaLine : parts.joined(separator: " · ")
    }
}

// MARK: - 媒体流（G2）

/// 媒体流（BaseItemDto.MediaStreams 元素；G2 取 Bitrate / Container 做跨服务版本排序）。
struct EmbyMediaStream: Codable, Equatable, Hashable {
    var codec: String?
    var bitrate: Int?
    var container: String?

    enum CodingKeys: String, CodingKey {
        case codec = "Codec"
        case bitrate = "Bitrate"
        case container = "Container"
    }
}

// MARK: - 详情增强模型（Phase B §2）

/// 演职员（BaseItemDto.People 元素）。
struct EmbyPerson: Codable, Identifiable, Equatable, Hashable {
    /// Director / Actor / Writer 等。
    var type: String?
    var name: String

    var id: String { "\(type ?? "-")|\(name)" }

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case type = "Type"
    }
}

/// 外部标识（BaseItemDto.ProviderIds）。
struct EmbyProviderIds: Codable, Equatable, Hashable {
    var imdb: String?
    var tmdb: String?
    var tvdb: String?

    enum CodingKeys: String, CodingKey {
        case imdb = "Imdb"
        case tmdb = "Tmdb"
        case tvdb = "Tvdb"
    }

    /// 「Imdb: tt… · TMDB: …」信息行；全空返回 nil。
    var displayLine: String? {
        var parts: [String] = []
        if let imdb, !imdb.isEmpty { parts.append("Imdb \(imdb)") }
        if let tmdb, !tmdb.isEmpty { parts.append("TMDB \(tmdb)") }
        if let tvdb, !tvdb.isEmpty { parts.append("TVDB \(tvdb)") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// 用户数据（BaseItemDto.UserData）。
struct EmbyUserData: Codable, Equatable, Hashable {
    var played: Bool?
    var favorite: Bool?
    /// 播放进度（ticks；G3 PosterCell 在播进度条数据源）。
    var playbackPositionTicks: Int?

    enum CodingKeys: String, CodingKey {
        case played = "Played"
        case favorite = "IsFavorite"
        case playbackPositionTicks = "PlaybackPositionTicks"
    }
}

/// 章节（BaseItemDto.Chapters 元素；字段随 Emby 版本漂移，宽松解码）。
struct EmbyChapter: Codable, Identifiable, Equatable, Hashable {
    var name: String?
    var startPositionTicks: Int?

    var id: Int { startPositionTicks ?? -1 }

    enum CodingKeys: String, CodingKey {
        case name = "Name"
        case startPositionTicks = "StartPositionTicks"
    }

    var displayTitle: String {
        if let name, !name.isEmpty { return name }
        guard let ticks = startPositionTicks else { return "章节" }
        let seconds = ticks / 10_000_000
        return String(format: "%02d:%02d:%02d", seconds / 3600, (seconds % 3600) / 60, seconds % 60)
    }
}

/// Emby 分页容器（/emby/Items 等端点的返回结构）。
struct EmbyBaseItemPage<T: Decodable>: Decodable {
    var items: [T]
    var totalRecordCount: Int?

    enum CodingKeys: String, CodingKey {
        case items = "Items"
        case totalRecordCount = "TotalRecordCount"
    }
}

// MARK: - 用户 / 认证

struct EmbyUser: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    var serverName: String?
    var primaryImageTag: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case serverName = "ServerName"
        case primaryImageTag = "PrimaryImageTag"
    }
}

/// POST /emby/Users/AuthenticateByName 的返回。
struct EmbyAuthenticationResult: Codable, Equatable {
    var user: EmbyUser
    var accessToken: String

    enum CodingKeys: String, CodingKey {
        case user = "User"
        case accessToken = "AccessToken"
    }
}

// MARK: - 播放列表 / RemoteSearch

struct EmbyPlaylist: Codable, Equatable {
    var id: String
    var name: String

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
    }
}

/// RemoteSearch/Apply 的请求体（至少要有 Id；Name/Overview 可选覆盖）。
struct RemoteSearchApplyPayload: Encodable {
    var id: String
    var name: String?
    var overview: String?

    enum CodingKeys: String, CodingKey {
        case id = "Id"
        case name = "Name"
        case overview = "Overview"
    }
}

// MARK: - 写入记录（定制点 4）

/// 一次「iOS → Emby 写入」的记录，经 App Group 共享给 tvOS 展示。
struct WriteRecord: Codable, Identifiable {
    enum Kind: String, Codable {
        case remoteSearchApply
        case metadataUpdate
        case imageUpload
        case playbackProgress
        case playbackStop
        case playlistWrite
        case librarySync
        case favoriteToggle
        case deleteItem
        case playedToggle
        case sendToTV
        case traktSync
        case libraryRefresh

        var label: String {
            switch self {
            case .remoteSearchApply: return "刮削写回"
            case .metadataUpdate: return "元数据更新"
            case .imageUpload: return "图片上传"
            case .playbackProgress: return "进度上报"
            case .playbackStop: return "停止上报"
            case .playlistWrite: return "播放列表写入"
            case .librarySync: return "资源库同步"
            case .favoriteToggle: return "收藏切换"
            case .deleteItem: return "删除条目"
            case .playedToggle: return "观看状态"
            case .sendToTV: return "发送到 TV"
            case .traktSync: return "Trakt 同步"
            case .libraryRefresh: return "资源库刷新"
            }
        }

        var systemImage: String {
            switch self {
            case .remoteSearchApply: return "sparkles"
            case .metadataUpdate: return "pencil"
            case .imageUpload: return "photo"
            case .playbackProgress: return "clock.arrow.circlepath"
            case .playbackStop: return "stop.fill"
            case .playlistWrite: return "list.bullet"
            case .librarySync: return "arrow.triangle.2.circlepath"
            case .favoriteToggle: return "heart"
            case .deleteItem: return "trash"
            case .playedToggle: return "checkmark.circle"
            case .sendToTV: return "tv"
            case .traktSync: return "arrow.up.forward.app"
            case .libraryRefresh: return "arrow.clockwise"
            }
        }
    }

    var id: UUID
    var kind: Kind
    var itemID: String
    var itemName: String
    var detail: String
    var date: Date
    var success: Bool

    init(id: UUID = UUID(),
         kind: Kind,
         itemID: String = "",
         itemName: String = "",
         detail: String = "",
         date: Date = Date(),
         success: Bool = true) {
        self.id = id
        self.kind = kind
        self.itemID = itemID
        self.itemName = itemName
        self.detail = detail
        self.date = date
        self.success = success
    }
}
