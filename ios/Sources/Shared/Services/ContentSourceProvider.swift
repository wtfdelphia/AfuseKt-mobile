import Foundation

// MARK: - 内容源（Phase C C2：Alist / WebDAV / Strm；batch4b G12：115 / 123 网盘）

/// 内容源类型（服务器配置可选类型语义：Emby/Jellyfin 走 EmbyServerConfig.kind，
/// Alist/WebDAV 走内容源；Strm 为内容源内的文件形态——.strm 文件内容即播放 URL）。
enum ContentSourceKind: String, Codable, CaseIterable, Identifiable {
    case alist
    case webdav
    /// batch4b G12：115 网盘（Cookie 登录态 + 开放 API；不做分享链接直读）。
    case pan115
    /// batch4b G12：123 网盘（open-api.123pan.com + Bearer token）。
    case pan123

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .alist: return "AList"      // strings.xml: alist_text
        case .webdav: return "WebDAV"    // strings.xml: webdav_text
        case .pan115: return "115网盘"   // strings.xml: drive_115
        case .pan123: return "123网盘"   // strings.xml: pan_123
        }
    }
}

/// 内容源配置（App Group JSON 持久化，ContentSourceManager 管理）。
/// 返工 #10：token / username / password 为敏感字段，**不入 JSON**——
/// 由 ContentSourceManager 转存 SecretStore（service = afusekt.content.source）；
/// 旧 JSON 里的明文在一次性迁移（afusekt.content.sources.migrated）时写入 Keychain。
struct ContentSourceConfig: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var kind: ContentSourceKind
    /// Alist / WebDAV 基础地址（如 https://alist.example.com 或 http://nas:8080/dav）。
    var url: String
    /// Alist token（Authorization 头；Keychain 存储）。
    var token: String = ""
    /// WebDAV 用户名（Keychain 存储）。
    var username: String = ""
    /// WebDAV 密码（Basic 认证；Alist 时忽略；Keychain 存储）。
    var password: String = ""

    // 敏感字段不进 JSON：持久化只含 id / name / kind / url。
    private enum CodingKeys: String, CodingKey {
        case id, name, kind, url
    }
}

/// 内容源目录节点（统一浏览模型）。
struct ContentFile: Identifiable, Equatable {
    /// 完整路径（唯一键）。
    var id: String
    var name: String
    var path: String
    var isDirectory: Bool
    var size: Int64?

    /// .strm 文件（内容即 URL，直接播放）。
    var isStrm: Bool {
        name.lowercased().hasSuffix(".strm")
    }
}

// MARK: - Provider 协议与实现

/// 内容源提供方协议（C2）：列目录 + 文件直链。
protocol ContentSourceProvider {
    var sourceName: String { get }
    /// 列出目录下子项（path 为 "" 或 "/" 时列根目录）。
    func listChildren(path: String) async throws -> [ContentFile]
    /// 文件可播放 / 可下载 URL（batch4b G12：改 async——115/123 网盘需
    /// 现取下载地址 / 签名 URL；Alist/WebDAV 同步实现自动满足 async 要求）。
    func fileURL(for file: ContentFile) async throws -> URL
    /// 播放 / 取文件所需请求头（返工 #11：WebDAV Basic 认证不再拼进 URL，
    /// PlayerView 经 AVURLAsset HTTPHeaderFields 注入；Alist 私有源同用 Authorization）。
    var playbackHeaders: [String: String] { get }
}

extension ContentSourceProvider {
    var playbackHeaders: [String: String] { [:] }
}

/// 路径逐段百分号编码一次（保留 / 分隔符；返工 #8——
/// 避免「逐段编码后再 appendingPathComponent」把 % 二次编码成 %25）。
func percentEncodedPathSegments(_ path: String) -> String {
    path.split(separator: "/", omittingEmptySubsequences: false)
        .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
        .joined(separator: "/")
}

// MARK: Alist

/// Alist provider：POST /api/fs/list（路径 + 页码）解析目录树；
/// 文件直链 = 基础地址 + /d/{path}（API 返回的 thumb 不做直链，播放统一走 /d）。
struct AlistSourceProvider: ContentSourceProvider {
    let config: ContentSourceConfig
    private let session: URLSession

    init(config: ContentSourceConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    var sourceName: String { config.name }

    private struct ListEntry: Decodable {
        var name: String
        var size: Int64?
        var isDir: Bool?

        enum CodingKeys: String, CodingKey {
            case name
            case size
            case isDir = "is_dir"
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decode(String.self, forKey: .name)
            size = try? container.decode(Int64.self, forKey: .size)
            // is_dir 在部分 fork 里是 0/1 整数：宽松解码。
            if let flag = try? container.decode(Bool.self, forKey: .isDir) {
                isDir = flag
            } else if let number = try? container.decode(Int.self, forKey: .isDir) {
                isDir = number != 0
            } else {
                isDir = nil
            }
        }
    }

    private struct ListResponse: Decodable {
        var code: Int?
        var message: String?
        var content: [ListEntry]?

        enum CodingKeys: String, CodingKey {
            case code, message, data
        }

        // data.content 两层包裹：先解 data 再取 content。
        private struct DataWrapper: Decodable {
            var content: [ListEntry]?
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            code = try? container.decode(Int.self, forKey: .code)
            message = try? container.decode(String.self, forKey: .message)
            let wrapper = try container.decodeIfPresent(DataWrapper.self, forKey: .data)
            content = wrapper?.content
        }
    }

    /// /api/fs/list 请求体（Codable struct，避免 [String: Any] 编码不确定性）。
    private struct ListRequest: Encodable {
        var path: String
        var page: Int = 1
        var perPage: Int = 500
        var refresh: Bool = false

        enum CodingKeys: String, CodingKey {
            case path, page, refresh
            case perPage = "per_page"
        }
    }

    func listChildren(path: String) async throws -> [ContentFile] {
        let base = try Self.baseURL(for: config)
        let endpoint = base.appendingPathComponent("api/fs/list")
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !config.token.isEmpty {
            request.setValue(config.token, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = try JSONEncoder().encode(ListRequest(path: path.isEmpty ? "/" : path))
        let (data, _) = try await session.data(for: request)
        let response = try JSONDecoder().decode(ListResponse.self, from: data)
        if let code = response.code, code != 200 {
            throw EmbyError.transport(response.message ?? "Alist 返回错误码 \(code)")
        }
        return (response.content ?? []).map { entry in
            let childPath = path.isEmpty ? "/\(entry.name)" : "\(path)/\(entry.name)"
            return ContentFile(id: childPath,
                               name: entry.name,
                               path: childPath,
                               isDirectory: entry.isDir ?? false,
                               size: entry.size)
        }
    }

    var playbackHeaders: [String: String] {
        config.token.isEmpty ? [:] : ["Authorization": config.token]
    }

    func fileURL(for file: ContentFile) throws -> URL {
        let base = try Self.baseURL(for: config)
        // 返工 #8：URLComponents.percentEncodedPath 整体设置编码路径
        // （base 地址可能带路径前缀，保留之；中文/空格文件名不再双重编码）。
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw EmbyError.badURL
        }
        let baseSegments = components.percentEncodedPath
        let prefix = baseSegments.isEmpty || baseSegments.hasSuffix("/")
            ? baseSegments
            : baseSegments + "/"
        components.percentEncodedPath = prefix + "d" + percentEncodedPathSegments(file.path)
        return components.url ?? base
    }

    static func baseURL(for config: ContentSourceConfig) throws -> URL {
        guard let url = URL(string: config.url), url.scheme != nil else {
            throw EmbyError.badURL
        }
        return url
    }
}

// MARK: WebDAV

/// WebDAV provider：PROPFIND(depth:1) + XMLParser(SAX) 解析（返工 #3——
/// 原 DOM 解析类为 macOS-only，SAX 双端可用）；
/// 播放 = GET（Basic 认证经 playbackHeaders 请求头——PlayerView 用
/// AVURLAsset HTTPHeaderFields 注入，返工 #11；Digest 挑战未单独实现，
/// 失败时提示改填账号密码或换 Alist）。
struct WebDAVSourceProvider: ContentSourceProvider {
    let config: ContentSourceConfig
    private let session: URLSession

    init(config: ContentSourceConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    var sourceName: String { config.name }

    private var authorizationHeader: String? {
        guard !config.username.isEmpty || !config.password.isEmpty else { return nil }
        let raw = "\(config.username):\(config.password)"
        let base64 = Data(raw.utf8).base64EncodedString()
        return "Basic \(base64)"
    }

    /// 基础地址（去尾部斜杠）。
    private func baseString() -> String {
        var url = config.url
        while url.hasSuffix("/") { url.removeLast() }
        return url
    }

    func listChildren(path: String) async throws -> [ContentFile] {
        let normalized = path.isEmpty || path == "/" ? "" : path
        let target = URL(string: "\(baseString())\(normalized)")
        guard let target else { throw EmbyError.badURL }
        var request = URLRequest(url: target)
        request.httpMethod = "PROPFIND"
        request.setValue("1", forHTTPHeaderField: "Depth")
        if let auth = authorizationHeader {
            request.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            // 401 常见于 Digest-only 服务：给出可行动提示。
            let hint = http.statusCode == 401 ? "（认证失败，请检查账号密码；Digest-only 服务可试 Alist 中转）" : ""
            throw EmbyError.http(status: http.statusCode, body: hint)
        }
        return try Self.parsePropfind(data: data, requestPath: normalized)
    }

    var playbackHeaders: [String: String] {
        authorizationHeader.map { ["Authorization": $0] } ?? [:]
    }

    func fileURL(for file: ContentFile) throws -> URL {
        guard let base = URL(string: baseString()) else { throw EmbyError.badURL }
        // 返工 #11：不再把 user:pass 拼进 URL（特殊字符密码无需转义）——
        // 播放认证走 playbackHeaders；这里只产直链地址。
        guard var components = URLComponents(url: base, resolvingAgainstBaseURL: false) else {
            throw EmbyError.badURL
        }
        let baseSegments = components.percentEncodedPath
        let prefix = baseSegments.isEmpty || baseSegments.hasSuffix("/")
            ? baseSegments
            : baseSegments + "/"
        let relative = file.path.hasPrefix("/") ? String(file.path.dropFirst()) : file.path
        components.percentEncodedPath = prefix + percentEncodedPathSegments(relative)
        return components.url ?? base
    }

    /// PROPFIND XML 解析（返工 #3：SAX XMLParser——原 DOM 解析类是
    /// macOS-only；XMLParser 双端可用）：跟踪 <d:response> 节点，收集
    /// href / getcontentlength / resourcetype(collection)；元素名统一取
    /// ":" 后段（d: 前缀与无前缀写法通用）。
    static func parsePropfind(data: Data, requestPath: String) throws -> [ContentFile] {
        let parser = PropfindParser(requestPath: requestPath)
        guard parser.parse(data: data) else {
            throw EmbyError.decoding("PROPFIND XML")
        }
        return parser.files
    }
}

/// PROPFIND SAX 解析器：逐 <d:response> 收集条目，最终去重 + 目录优先排序
/// （排序语义与原实现一致：目录优先 + 名称排序）。
private final class PropfindParser: NSObject, XMLParserDelegate {
    private struct Entry {
        var href: String?
        var size: Int64?
        var isCollection = false
    }

    private let requestPath: String
    private var entries: [Entry] = []
    private var current = Entry()
    private var inResponse = false
    private var inResourcetype = false
    private var textBuffer = ""

    /// 解析产物（去重 + 目录优先 + 名称排序）。
    private(set) var files: [ContentFile] = []

    init(requestPath: String) {
        self.requestPath = requestPath
        super.init()
    }

    func parse(data: Data) -> Bool {
        let parser = XMLParser(data: data)
        parser.delegate = self
        guard parser.parse() else { return false }
        files = buildFiles()
        return true
    }

    /// "d:response" / "response" 统一取冒号后段。
    private func localName(_ name: String) -> String {
        guard let colon = name.lastIndex(of: ":") else { return name }
        return String(name[name.index(after: colon)...])
    }

    func parser(_ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        textBuffer = ""
        let local = localName(elementName)
        switch local {
        case "response":
            inResponse = true
            current = Entry()
        case "resourcetype" where inResponse:
            inResourcetype = true
        case "collection" where inResponse && inResourcetype:
            current.isCollection = true
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer += string
    }

    func parser(_ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?) {
        let local = localName(elementName)
        if local == "resourcetype" {
            inResourcetype = false
        }
        guard inResponse else { return }
        switch local {
        case "href":
            current.href = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        case "getcontentlength":
            current.size = Int64(textBuffer.trimmingCharacters(in: .whitespacesAndNewlines))
        case "response":
            entries.append(current)
            inResponse = false
        default:
            break
        }
    }

    private func buildFiles() -> [ContentFile] {
        var result: [ContentFile] = []
        var seen = Set<String>()
        for entry in entries {
            guard let href = entry.href, !href.isEmpty else { continue }
            let decoded = href.removingPercentEncoding ?? href
            // 去掉 base 前缀，只留路径；目录 href 以 / 结尾。
            let pathOnly = decoded.hasPrefix(requestPath.isEmpty ? "/" : requestPath)
                ? String(decoded.dropFirst(requestPath.isEmpty ? 1 : requestPath.count))
                : decoded
            let isDirectory = pathOnly.hasSuffix("/")
            let key = isDirectory ? String(pathOnly.dropLast()) : pathOnly
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            let name = (key.split(separator: "/").last).map(String.init) ?? key
            result.append(ContentFile(id: key,
                                      name: name,
                                      path: key,
                                      isDirectory: entry.isCollection || isDirectory,
                                      size: entry.size))
        }
        return result.sorted { lhs, rhs in
            if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }
}

// MARK: - 内容源管理（App Group 持久化）

/// ContentSourceManager：内容源配置列表（App Group JSON）+ provider 工厂。
@MainActor
final class ContentSourceManager: ObservableObject {
    static let shared = ContentSourceManager()

    private let defaults: UserDefaults
    private static let key = "afusekt.content.sources"
    private static let migratedKey = "afusekt.content.sources.migrated"

    @Published private(set) var sources: [ContentSourceConfig] = []

    /// 旧 JSON 形态（含明文密钥字段）——只读，供一次性迁移（返工 #10）。
    private struct LegacyConfig: Decodable {
        var id: UUID
        var name: String
        var kind: ContentSourceKind
        var url: String
        var token: String?
        var username: String?
        var password: String?
    }

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        guard let data = store.data(forKey: Self.key),
              let legacy = try? JSONDecoder().decode([LegacyConfig].self, from: data) else { return }
        // 一次性迁移（参考 servers.migrated 模式）：旧 JSON 明文密钥 → Keychain；
        // 迁移后 JSON 只含 id/name/kind/url，读取时从 Keychain 回填。
        let alreadyMigrated = store.bool(forKey: Self.migratedKey)
        self.sources = legacy.map { legacy in
            var config = ContentSourceConfig(id: legacy.id,
                                             name: legacy.name,
                                             kind: legacy.kind,
                                             url: legacy.url)
            if alreadyMigrated {
                config.token = SecretStore.shared.contentSecret("token", for: legacy.id) ?? ""
                config.username = SecretStore.shared.contentSecret("username", for: legacy.id) ?? ""
                config.password = SecretStore.shared.contentSecret("password", for: legacy.id) ?? ""
            } else {
                config.token = legacy.token ?? ""
                config.username = legacy.username ?? ""
                config.password = legacy.password ?? ""
            }
            return config
        }
        if !alreadyMigrated {
            // 三轮返工 #1 复核：全部密钥写入 Keychain 成功才落 migrated 标记；
            // 失败则下次启动重迁（幂等），旧 JSON 明文不丢。
            var allSaved = true
            for source in sources {
                allSaved = storeSecrets(source) && allSaved
            }
            if allSaved {
                store.set(true, forKey: Self.migratedKey)
            }
        }
    }

    func add(_ config: ContentSourceConfig) {
        sources.append(config)
        storeSecrets(config)
        persist()
    }

    func update(_ config: ContentSourceConfig) {
        guard let index = sources.firstIndex(where: { $0.id == config.id }) else {
            sources.append(config)
            storeSecrets(config)
            persist()
            return
        }
        sources[index] = config
        storeSecrets(config)
        persist()
    }

    func remove(_ config: ContentSourceConfig) {
        sources.removeAll { $0.id == config.id }
        SecretStore.shared.removeContentSecrets(for: config.id)
        persist()
    }

    @discardableResult
    private func storeSecrets(_ config: ContentSourceConfig) -> Bool {
        SecretStore.shared.setContentSecrets(token: config.token,
                                             username: config.username,
                                             password: config.password,
                                             for: config.id)
    }

    func provider(for config: ContentSourceConfig) -> ContentSourceProvider {
        switch config.kind {
        case .alist: return AlistSourceProvider(config: config)
        case .webdav: return WebDAVSourceProvider(config: config)
        case .pan115: return Pan115Provider(config: config)
        case .pan123: return Pan123Provider(config: config)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(sources) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
