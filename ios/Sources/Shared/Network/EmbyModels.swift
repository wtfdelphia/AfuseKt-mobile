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
    /// AccessToken：存共享 Keychain（EmbyTokenStore），不再进 UserDefaults JSON；
    /// EmbyClient.init 在为空时从 Keychain 回填。
    var accessToken: String = ""
    var userID: String
    var userName: String

    init(id: UUID = UUID(),
         name: String,
         host: String,
         port: Int = 8096,
         useHTTPS: Bool = false,
         username: String = "",
         accessToken: String = "",
         userID: String = "",
         userName: String = "") {
        self.id = id
        self.name = name
        self.host = host
        self.port = port
        self.useHTTPS = useHTTPS
        self.username = username
        self.accessToken = accessToken
        self.userID = userID
        self.userName = userName
    }

    /// 自定义 CodingKeys：排除 accessToken（Keychain 化，审核返工 #3）。
    /// 旧 JSON 里的 accessToken 字段解码时被忽略，由 ServerManager 一次性迁移入 Keychain。
    private enum CodingKeys: String, CodingKey {
        case id, name, host, port, useHTTPS, username, userID, userName
    }

    var baseURL: URL {
        var components = URLComponents()
        components.scheme = useHTTPS ? "https" : "http"
        components.host = host
        components.port = port
        return components.url ?? URL(string: "http://localhost:8096")!
    }

    /// 是否具备可访问凭据（token 或 userID 任一）。
    var hasCredentials: Bool { !accessToken.isEmpty || !userID.isEmpty }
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

        var label: String {
            switch self {
            case .remoteSearchApply: return "刮削写回"
            case .metadataUpdate: return "元数据更新"
            case .imageUpload: return "图片上传"
            case .playbackProgress: return "进度上报"
            case .playbackStop: return "停止上报"
            case .playlistWrite: return "播放列表写入"
            case .librarySync: return "资源库同步"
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
