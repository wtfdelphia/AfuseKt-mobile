import Foundation

// MARK: - 错误

enum EmbyError: LocalizedError {
    case badURL
    case http(status: Int, body: String)
    case decoding(String)
    case noConfig
    case transport(String)

    var errorDescription: String? {
        switch self {
        case .badURL:
            return "服务器地址无效"
        case .http(let status, let body):
            return "HTTP \(status)：\(body.isEmpty ? "无响应体" : body)"
        case .decoding(let raw):
            return "响应解析失败：\(raw)"
        case .noConfig:
            return "尚未配置 Emby 服务器"
        case .transport(let message):
            return "网络错误：\(message)"
        }
    }
}

// MARK: - Emby REST 客户端（读 + 写，定制点 4）

/// EmbyClient：URLSession + async/await 封装 Emby REST API。
/// - 认证：POST /emby/Users/AuthenticateByName，或直接用已有 AccessToken。
/// - 认证头：X-Emby-Authorization（MediaBrowser Client/Device/DeviceId/Version/Token）。
/// - 写操作（对齐 Android 版能力并扩展局域网写入）：
///   RemoteSearch/Apply、Items MetadataEditor、Images 上传、
///   Sessions/Playing/Progress 进度上报、Playlists 写入。
final class EmbyClient {
    static let clientName = "AfusektSwift"
    static let clientVersion = "1.0.0"
    static let defaultPlaylistName = "Afusekt 收藏"

    private static let deviceIDKey = "afusekt.client.deviceID"

    var config: EmbyServerConfig

    /// 401 回调（三轮返工 #2）：非登录请求收到 401 时触发——
    /// AppState.makeClient 注入，置 needsRelogin 供 UI 提示重新登录。
    var onUnauthorized: (() -> Void)?

    private let session: URLSession
    private let deviceID: String

    init(config: EmbyServerConfig, session: URLSession? = nil) {
        // AccessToken 存共享 Keychain（SecretStore，Phase A 返工 #3）：
        // 服务器 JSON 不再持久化 token，为空时在此回填——
        // AppState.makeClient / TVHomeView / 设置页等所有构造路径统一受益。
        var resolved = config
        if resolved.accessToken.isEmpty,
           let token = SecretStore.shared.token(for: resolved.id) {
            resolved.accessToken = token
        }
        self.config = resolved
        // 返工 #17：忽略证书域名列表非空时走带 delegate 的专用 session
        //（didReceive challenge 放行列表内 host）；否则沿用 .shared。
        if let session {
            self.session = session
        } else if !Self.ignoredCertificateHostPatterns().isEmpty {
            self.session = Self.certificateSession
        } else {
            self.session = .shared
        }
        if let cached = UserDefaults.standard.string(forKey: Self.deviceIDKey) {
            self.deviceID = cached
        } else {
            let fresh = UUID().uuidString
            UserDefaults.standard.set(fresh, forKey: Self.deviceIDKey)
            self.deviceID = fresh
        }
    }

    private var deviceName: String {
        #if os(tvOS)
        return "Apple TV"
        #else
        return "iPhone / iPad"
        #endif
    }

    // MARK: 认证头

    /// X-Emby-Authorization 头（Android 版同款封装思路）。
    private var authorizationHeader: String {
        var parts = [
            "MediaBrowser",
            "Client=\"\(Self.clientName)\"",
            "Device=\"\(deviceName)\"",
            "DeviceId=\"\(deviceID)\"",
            "Version=\"\(Self.clientVersion)\"",
        ]
        if !config.accessToken.isEmpty {
            parts.append("Token=\"\(config.accessToken)\"")
        }
        return parts.joined(separator: ", ")
    }

    // MARK: 请求核心

    @discardableResult
    private func send(method: String,
                      path: String,
                      query: [URLQueryItem] = [],
                      body: Data? = nil,
                      contentType: String = "application/json") async throws -> Data {
        // 多线路（Phase C C1）：REST 走生效线路（局域网优先 → 主线路 → 备用 → 原始地址）。
        let url = config.effectiveBaseURL.appendingPathComponent(path)
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if !query.isEmpty {
            components?.queryItems = query
        }
        guard let finalURL = components?.url else { throw EmbyError.badURL }

        var request = URLRequest(url: finalURL)
        request.httpMethod = method
        request.setValue(authorizationHeader, forHTTPHeaderField: "X-Emby-Authorization")
        if let body {
            request.httpBody = body
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            throw EmbyError.transport(error.localizedDescription)
        }
        let http = response as? HTTPURLResponse
        if let http, http.statusCode == 401,
           !path.contains("AuthenticateByName") {
            // 三轮返工 #2：凭据失效（登录请求本身的 401 是「密码错误」，不算）。
            onUnauthorized?()
        }
        guard let http, (200..<300).contains(http.statusCode) else {
            let snippet = String(data: data.prefix(240), encoding: .utf8) ?? ""
            throw EmbyError.http(status: http?.statusCode ?? -1, body: snippet)
        }
        return data
    }

    private func getJSON<T: Decodable>(_ path: String,
                                       query: [URLQueryItem] = [],
                                       as type: T.Type) async throws -> T {
        let data = try await send(method: "GET", path: path, query: query)
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw EmbyError.decoding(String(describing: error))
        }
    }

    private func encoded<T: Encodable>(_ value: T) throws -> Data {
        do {
            return try JSONEncoder().encode(value)
        } catch {
            throw EmbyError.decoding(String(describing: error))
        }
    }

    // MARK: 认证

    /// POST /emby/Users/AuthenticateByName（用户名 + 密码）。成功后更新 config 的 token/user 信息。
    @discardableResult
    func authenticate(username: String, password: String) async throws -> EmbyAuthenticationResult {
        let body = try encoded(["Username": username, "Pw": password])
        let data = try await send(method: "POST", path: "emby/Users/AuthenticateByName", body: body)
        do {
            let result = try JSONDecoder().decode(EmbyAuthenticationResult.self, from: data)
            config.accessToken = result.accessToken
            config.userID = result.user.id
            config.userName = result.user.name
            return result
        } catch {
            throw EmbyError.decoding(String(describing: error))
        }
    }

    // MARK: 读取

    /// 首页条目：最新加入的电影与剧集。
    func fetchHomeItems(limit: Int = 40) async throws -> [EmbyItem] {
        try await fetchItems(types: ["Movie", "Series"],
                             parentID: nil,
                             search: nil,
                             recursive: true,
                             limit: limit,
                             sortBy: "DateCreated",
                             descending: true)
    }

    func fetchItems(types: [String],
                    parentID: String?,
                    search: String? = nil,
                    recursive: Bool = false,
                    limit: Int = 100,
                    sortBy: String = "SortName",
                    descending: Bool = false) async throws -> [EmbyItem] {
        var query: [URLQueryItem] = [
            URLQueryItem(name: "IncludeItemTypes", value: types.joined(separator: ",")),
            URLQueryItem(name: "Recursive", value: recursive ? "true" : "false"),
            URLQueryItem(name: "Limit", value: "\(limit)"),
            URLQueryItem(name: "SortBy", value: sortBy),
            URLQueryItem(name: "SortOrder", value: descending ? "Descending" : "Ascending"),
            URLQueryItem(name: "Fields", value: "Overview,ProductionYear,RunTimeTicks,CommunityRating,DateCreated,Genres,OfficialRating"),
        ]
        if let parentID {
            query.append(URLQueryItem(name: "ParentId", value: parentID))
        }
        if let search, !search.isEmpty {
            query.append(URLQueryItem(name: "SearchTerm", value: search))
        }
        let page: EmbyBaseItemPage<EmbyItem> =
            try await getJSON("emby/Items", query: query, as: EmbyBaseItemPage<EmbyItem>.self)
        return page.items
    }

    /// 最近播放（Resume）—— 首页「继续观看」服务端数据源。
    /// 仅 404（老版本 Emby 无该端点）或匿名访问（无 userID）时走退化路径；
    /// 401 / 网络错误照常 throw（审核返工）。
    func fetchResumeItems(limit: Int = 30) async throws -> [EmbyItem] {
        guard !config.userID.isEmpty else {
            return try await fetchResumeFallback(limit: limit)
        }
        do {
            let page: EmbyBaseItemPage<EmbyItem> = try await getJSON(
                "emby/Users/\(config.userID)/Items/Resume",
                query: [
                    URLQueryItem(name: "Limit", value: "\(limit)"),
                    URLQueryItem(name: "Fields",
                                 value: "Overview,ProductionYear,RunTimeTicks,CommunityRating,Genres"),
                ],
                as: EmbyBaseItemPage<EmbyItem>.self)
            return page.items
        } catch EmbyError.http(let status, _) where status == 404 {
            return try await fetchResumeFallback(limit: limit)
        }
    }

    /// Resume 退化路径：按 DatePlayed 降序取电影/单集。
    private func fetchResumeFallback(limit: Int) async throws -> [EmbyItem] {
        try await fetchItems(types: ["Movie", "Episode"],
                             parentID: nil,
                             recursive: true,
                             limit: limit,
                             sortBy: "DatePlayed",
                             descending: true)
    }

    func fetchItem(id: String) async throws -> EmbyItem {
        // Phase B 详情增强：一次拉全 People/ProviderIds/UserData/Chapters/出品信息。
        try await getJSON("emby/Users/\(config.userID)/Items/\(id)",
                          query: [URLQueryItem(name: "Fields",
                                               value: "People,ProviderIds,UserData,Chapters,Studios,Countries,Genres,OfficialRating,Overview,ProductionYear,RunTimeTicks,CommunityRating,DateCreated,SeriesId,MediaStreams")],
                          as: EmbyItem.self)
    }

    func fetchChildren(of itemID: String) async throws -> [EmbyItem] {
        try await fetchItems(types: ["Movie", "Series", "Season", "Episode"],
                             parentID: itemID,
                             recursive: false)
    }

    /// 相似推荐（详情页；端点不存在或出错时由调用方隐藏该节）。
    func fetchSimilar(itemID: String, limit: Int = 20) async throws -> [EmbyItem] {
        try await getJSON("emby/Items/\(itemID)/Similar",
                          query: [
                              URLQueryItem(name: "Limit", value: "\(limit)"),
                              URLQueryItem(name: "Fields",
                                           value: "Overview,ProductionYear,RunTimeTicks,CommunityRating"),
                          ],
                          as: EmbyBaseItemPage<EmbyItem>.self)
        .items
    }

    /// 删除条目（DELETE /Items/{id}；需服务器删除权限，失败由调用方提示）。
    func deleteItem(id: String) async throws {
        _ = try await send(method: "DELETE", path: "emby/Items/\(id)")
    }

    /// 收藏 / 取消收藏（POST / DELETE /Users/{u}/FavoriteItems/{id}）。
    func setFavorite(itemID: String, favorite: Bool) async throws {
        _ = try await send(method: favorite ? "POST" : "DELETE",
                           path: "emby/Users/\(config.userID)/FavoriteItems/\(itemID)")
    }

    /// 标记已看 / 未看（G3：POST | DELETE /Users/{u}/PlayedItems/{id}）。
    func setPlayed(itemID: String, played: Bool) async throws {
        _ = try await send(method: played ? "POST" : "DELETE",
                           path: "emby/Users/\(config.userID)/PlayedItems/\(itemID)")
    }

    // MARK: 库级刷新（batch4 G18）

    /// 刷新元数据 / 扫描媒体库（G18）：POST /emby/Items/{id}/Refresh。
    /// 模式映射（best-effort——Emby 各版本 Refresh 参数漂移）：
    /// - metadata → MetadataRefreshMode=FullRefresh（仅元数据）；
    /// - rescan → RescanAllMetadata（重扫媒体文件）；
    /// - fullRefresh → FullRefresh + ReplaceAllImages=True；
    /// - diffDelete → FullRefresh + ReplaceAllMetadata=False
    ///   （「按差异删除」的 sync_mode_tip 语义为服务端对比，此处近似）。
    func refreshItem(itemID: String, mode: LibraryRefreshMode) async throws {
        var query = [URLQueryItem(name: "Recursive", value: "true"),
                     URLQueryItem(name: "MetadataRefreshMode", value: mode.metadataRefreshMode)]
        switch mode {
        case .metadata, .rescan:
            break
        case .fullRefresh:
            query.append(URLQueryItem(name: "ReplaceAllImages", value: "True"))
        case .diffDelete:
            query.append(URLQueryItem(name: "ReplaceAllMetadata", value: "False"))
        }
        _ = try await send(method: "POST", path: "emby/Items/\(itemID)/Refresh", query: query)
    }

    /// 库级扫描：与元数据刷新共用 Refresh 端点（Recursive=true）——
    /// PLAN §2 G18 允许两端点二选一；VirtualFolders 变体在旧版 Emby
    /// 上端点漂移更大，统一走 Items/{id}/Refresh（队列侧对 404 降级提示）。
    func scanLibrary(itemID: String) async throws {
        try await refreshItem(itemID: itemID, mode: .rescan)
    }

    /// 聚合搜索（PRO 功能）：电影 + 剧集 + 集，跨全库递归。
    func fetchSearchResults(term: String, limit: Int = 50) async throws -> [EmbyItem] {
        try await fetchItems(types: ["Movie", "Series", "Episode"],
                             parentID: nil,
                             search: term,
                             recursive: true,
                             limit: limit,
                             sortBy: "SortName")
    }

    /// 图片 URL：Emby 支持 api_key 查询参数，可直接喂给 AsyncImage。
    func itemImageURL(itemID: String, type: String = "Primary", maxWidth: Int = 480) -> URL? {
        var components = URLComponents(
            url: config.effectiveBaseURL.appendingPathComponent("emby/Items/\(itemID)/Images/\(type)"),
            resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: config.accessToken),
            URLQueryItem(name: "maxWidth", value: "\(maxWidth)"),
        ]
        return components?.url
    }

    // MARK: 系统信息 / 线路探测（Phase C）

    /// 系统信息（Public 端点，匿名可读）：ProductName 用于 Jellyfin 探测（C2），
    /// LocalAddresses 用于「向当前服务请求可用线路」（C1；拿不到时 UI 提示手动添加）。
    struct SystemInfo: Decodable {
        var productName: String?
        var version: String?
        var localAddresses: [String]?

        enum CodingKeys: String, CodingKey {
            case productName = "ProductName"
            case version = "Version"
            case localAddresses = "LocalAddresses"
        }

        /// 探测服务类型（ProductName 含 jellyfin → .jellyfin，否则按 .emby 处理）。
        var detectedKind: ServerKind {
            (productName ?? "").lowercased().contains("jellyfin") ? .jellyfin : .emby
        }
    }

    /// GET /emby/System/Info/Public。
    func fetchSystemInfo() async throws -> SystemInfo {
        try await getJSON("emby/System/Info/Public", as: SystemInfo.self)
    }

    /// 从服务获取线路候选：SystemInfo.LocalAddresses 过滤 http(s) 地址、去重、
    /// 排除当前地址本身；空数组 = 「服务未返回可用线路，请手动添加」。
    func fetchLineCandidates() async throws -> [String] {
        let info = try await fetchSystemInfo()
        let currentString = "\(config.useHTTPS ? "https" : "http")://\(config.host):\(config.port)"
        var seen: Set<String> = [currentString]
        var result: [String] = []
        for raw in info.localAddresses ?? [] {
            let candidate = raw.trimmingCharacters(in: .whitespaces)
            guard candidate.hasPrefix("http://") || candidate.hasPrefix("https://"),
                  !seen.contains(candidate) else { continue }
            seen.insert(candidate)
            result.append(candidate)
        }
        return result
    }

    /// 播放流地址（HLS），供 AVPlayer 使用。
    func streamingURL(itemID: String) -> URL? {
        var components = URLComponents(
            // Jellyfin 路径与 Emby 基本兼容（/emby 前缀两端通用）；
            // Plex 独立 REST 接入点在 Phase D（GAP R2）。
            url: config.effectiveBaseURL.appendingPathComponent("emby/Items/\(itemID)/master.m3u8"),
            resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "api_key", value: config.accessToken),
            URLQueryItem(name: "mediaSourceId", value: itemID),
        ]
        return components?.url
    }

    /// 下载源地址（返工 #4）：Emby 原文件流——Videos/{id}/stream?static=true
    /// 不做转码，下载到的就是原始文件；播放仍走 streamingURL 的 HLS。
    /// DownloadManager 重试 / 重新发起时现拼（带当前 token 与生效线路），
    /// 下载记录里不再出现 api_key。
    func downloadURL(itemID: String) -> URL? {
        var components = URLComponents(
            url: config.effectiveBaseURL.appendingPathComponent("emby/Videos/\(itemID)/stream"),
            resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "static", value: "true"),
            URLQueryItem(name: "api_key", value: config.accessToken),
        ]
        return components?.url
    }

    /// 转码地址（batch2 G5）：/emby/Videos/{id}/master.m3u8——videoBitrate 可选，
    /// 按模式/带宽选参数；不传时服务器自行选档。
    func transcodeURL(itemID: String, videoBitrate: Int? = nil) -> URL? {
        var components = URLComponents(
            url: config.effectiveBaseURL.appendingPathComponent("emby/Videos/\(itemID)/master.m3u8"),
            resolvingAgainstBaseURL: false)
        var items = [
            URLQueryItem(name: "api_key", value: config.accessToken),
            URLQueryItem(name: "mediaSourceId", value: itemID),
        ]
        if let videoBitrate {
            items.append(URLQueryItem(name: "videoBitrate", value: String(videoBitrate)))
        }
        components?.queryItems = items
        return components?.url
    }

    /// 按地址模式取播放地址（batch2 G5）：original = 原文件直出（downloadURL）；
    /// transcode = HLS 转码流。
    func streamURL(itemID: String, mode: StreamAddressMode) -> URL? {
        switch mode {
        case .original:
            return downloadURL(itemID: itemID)
        case .transcode:
            return transcodeURL(itemID: itemID)
        }
    }

    // MARK: 证书忽略（返工 #17）

    /// 忽略证书域名列表（逗号分隔，支持 *.domain 通配）。
    /// internal（非 private）：同文件 IgnoredCertificateDelegate 需访问。
    static func ignoredCertificateHostPatterns() -> [String] {
        AppSettings.shared.ignoredCertificateHosts
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }
    }

    /// 专用 session（懒加载单例；URLSession 持有 delegate 强引用）。
    private static let certificateSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        return URLSession(configuration: configuration,
                          delegate: IgnoredCertificateDelegate(),
                          delegateQueue: nil)
    }()

    // MARK: 写操作（定制点 4）

    /// 把 RemoteSearch 结果写回 Emby：POST /emby/Items/{id}/RemoteSearch/Apply。
    @discardableResult
    func applyRemoteSearch(itemID: String,
                           remoteItemID: String,
                           remoteName: String? = nil,
                           remoteOverview: String? = nil) async throws -> EmbyItem {
        let payload = RemoteSearchApplyPayload(id: remoteItemID,
                                               name: remoteName,
                                               overview: remoteOverview)
        let data = try await send(method: "POST",
                                  path: "emby/Items/RemoteSearch/Apply/\(itemID)",
                                  body: try encoded(payload))
        do {
            return try JSONDecoder().decode(EmbyItem.self, from: data)
        } catch {
            // 部分 Emby 版本返回空体，视为写回成功。
            return EmbyItem(id: itemID, name: remoteName ?? "")
        }
    }

    /// 元数据更新：POST /emby/Items/{id}/MetadataEditor。
    func updateMetadata(itemID: String, name: String, overview: String?, productionYear: Int?) async throws {
        struct MetadataPayload: Encodable {
            var name: String
            var overview: String?
            var productionYear: Int?

            enum CodingKeys: String, CodingKey {
                case name = "Name"
                case overview = "Overview"
                case productionYear = "ProductionYear"
            }
        }
        let payload = MetadataPayload(name: name, overview: overview, productionYear: productionYear)
        _ = try await send(method: "POST",
                           path: "emby/Items/\(itemID)/MetadataEditor",
                           body: try encoded(payload))
    }

    /// 图片上传：POST /emby/Items/{id}/Images/{type}（原始字节 + MIME）。
    func uploadImage(itemID: String, imageType: String, data: Data, mimeType: String) async throws {
        _ = try await send(method: "POST",
                           path: "emby/Items/\(itemID)/Images/\(imageType)",
                           body: data,
                           contentType: mimeType)
    }

    /// 播放进度上报：POST /emby/Sessions/Playing/Progress。
    func reportPlaybackProgress(itemID: String,
                                positionTicks: Int,
                                runtimeTicks: Int? = nil,
                                mediaSourceID: String? = nil,
                                isPaused: Bool = false) async throws {
        struct ProgressPayload: Encodable {
            var itemID: String
            var positionTicks: Int
            var runtimeTicks: Int?
            var mediaSourceID: String?
            var isPaused: Bool

            enum CodingKeys: String, CodingKey {
                case itemID = "ItemId"
                case positionTicks = "PositionTicks"
                case runtimeTicks = "RuntimeTicks"
                case mediaSourceID = "MediaSourceId"
                case isPaused = "IsPaused"
            }
        }
        let payload = ProgressPayload(itemID: itemID,
                                      positionTicks: positionTicks,
                                      runtimeTicks: runtimeTicks,
                                      mediaSourceID: mediaSourceID ?? itemID,
                                      isPaused: isPaused)
        _ = try await send(method: "POST",
                           path: "emby/Sessions/Playing/Progress",
                           body: try encoded(payload))
    }

    /// 播放开始：POST /emby/Sessions/Playing。
    func reportPlaybackStart(itemID: String) async throws {
        struct StartPayload: Encodable {
            var itemID: String
            enum CodingKeys: String, CodingKey { case itemID = "ItemId" }
        }
        _ = try await send(method: "POST",
                           path: "emby/Sessions/Playing",
                           body: try encoded(StartPayload(itemID: itemID)))
    }

    /// 播放停止：POST /emby/Sessions/Playing/Stopped。
    func reportPlaybackStopped(itemID: String, positionTicks: Int) async throws {
        struct StoppedPayload: Encodable {
            var itemID: String
            var positionTicks: Int
            enum CodingKeys: String, CodingKey {
                case itemID = "ItemId"
                case positionTicks = "PositionTicks"
            }
        }
        _ = try await send(method: "POST",
                           path: "emby/Sessions/Playing/Stopped",
                           body: try encoded(StoppedPayload(itemID: itemID, positionTicks: positionTicks)))
    }

    /// 播放列表写入：按名字查找（GET /emby/Playlists），不存在则创建
    /// （PUT /emby/Playlists/{新 GUID}，Emby Web 同款做法），再追加条目。
    /// 返回播放列表 ID。
    @discardableResult
    func savePlaylist(name: String, itemIDs: [String]) async throws -> String {
        var playlistID: String?
        if let page = try? await getJSON("emby/Playlists",
                                         query: [URLQueryItem(name: "Limit", value: "100")],
                                         as: EmbyBaseItemPage<EmbyPlaylist>.self) {
            playlistID = page.items.first(where: { $0.name == name })?.id
        }
        if playlistID == nil {
            let newID = UUID().uuidString
            _ = try? await send(method: "PUT", path: "emby/Playlists/\(newID)")
            playlistID = newID
        }
        guard let playlistID else { throw EmbyError.transport("无法创建播放列表") }

        struct PlaylistItemsPayload: Encodable {
            var ids: [String]
            enum CodingKeys: String, CodingKey { case ids = "Ids" }
        }
        // 不同 Emby 版本的追加端点略有差异，这里用 Playlists/{id}/Items 追加。
        _ = try await send(method: "POST",
                           path: "emby/Playlists/\(playlistID)/Items",
                           body: try encoded(PlaylistItemsPayload(ids: itemIDs)))
        return playlistID
    }
}

// MARK: - 证书忽略 delegate（B+C 返工 #17）

/// 对 AppSettings.ignoredCertificateHosts 列表内的 host 放行 TLS 挑战：
/// - 精确匹配：host == pattern；
/// - 通配 *.domain：匹配 .domain 后缀（含其全部子域）。
/// 列表读的是实时设置，改设置即生效（session 本身懒加载复用）。
private final class IgnoredCertificateDelegate: NSObject, URLSessionDelegate {
    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let host = challenge.protectionSpace.host else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let lowered = host.lowercased()
        let matches = EmbyClient.ignoredCertificateHostPatterns().contains { pattern in
            if pattern.hasPrefix("*.") {
                // "*.domain" → ".domain" 后缀匹配。
                return lowered.hasSuffix(String(pattern.dropFirst(1)))
            }
            return lowered == pattern
        }
        if matches, let trust = challenge.protectionSpace.serverTrust {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }
}
