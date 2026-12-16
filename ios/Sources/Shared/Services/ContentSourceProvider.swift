import Foundation

// MARK: - 内容源（Phase C C2：Alist / WebDAV / Strm）

/// 内容源类型（服务器配置可选类型语义：Emby/Jellyfin 走 EmbyServerConfig.kind，
/// Alist/WebDAV 走内容源；Strm 为内容源内的文件形态——.strm 文件内容即播放 URL）。
enum ContentSourceKind: String, Codable, CaseIterable, Identifiable {
    case alist
    case webdav

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .alist: return "AList"      // strings.xml: alist_text
        case .webdav: return "WebDAV"    // strings.xml: webdav_text
        }
    }
}

/// 内容源配置（App Group JSON 持久化，ContentSourceManager 管理）。
struct ContentSourceConfig: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var name: String
    var kind: ContentSourceKind
    /// Alist / WebDAV 基础地址（如 https://alist.example.com 或 http://nas:8080/dav）。
    var url: String
    /// Alist token（Authorization 头）。
    var token: String = ""
    /// WebDAV 用户名。
    var username: String = ""
    /// WebDAV 密码（Basic 认证；Alist 时忽略）。
    var password: String = ""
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
    /// 文件可播放 / 可下载 URL。
    func fileURL(for file: ContentFile) throws -> URL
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

    func fileURL(for file: ContentFile) throws -> URL {
        let base = try Self.baseURL(for: config)
        // /d/{path}：逐段百分号编码，保留路径分隔符。
        let encoded = file.path.split(separator: "/")
            .map { $0.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? String($0) }
            .joined(separator: "/")
        return base.appendingPathComponent("/d\(encoded)")
    }

    static func baseURL(for config: ContentSourceConfig) throws -> URL {
        guard let url = URL(string: config.url), url.scheme != nil else {
            throw EmbyError.badURL
        }
        return url
    }
}

// MARK: WebDAV

/// WebDAV provider：PROPFIND(depth:1) + XMLDocument 解析；
/// 播放 = GET（URLSession 基础实现；Basic 认证——URL 内嵌凭据供 AVPlayer 使用，
/// Digest 挑战未单独实现，失败时提示改填账号密码或换 Alist，见 SubtitleSearchView 语义）。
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

    func fileURL(for file: ContentFile) throws -> URL {
        guard var components = URLComponents(string: "\(baseString())\(file.path)") else {
            throw EmbyError.badURL
        }
        // URL 内嵌凭据：AVPlayer 直接可用（Basic）；请求头方式仅覆盖 URLSession 路径。
        if !config.username.isEmpty {
            components.user = config.username
            components.password = config.password
        }
        return components.url ?? URL(string: "\(baseString())\(file.path)")!
    }

    /// PROPFIND XML 解析（XMLDocument，双端可用）：
    /// 遍历 response 节点取 href / resourcetype(collection) / getcontentlength，跳过自身。
    static func parsePropfind(data: Data, requestPath: String) throws -> [ContentFile] {
        let document = try XMLDocument(data: data, options: [])
        guard let root = document.rootElement() else { return [] }

        func descendants(_ element: XMLElement, named name: String) -> [XMLElement] {
            var result: [XMLElement] = []
            for child in element.elements(forName: name) ?? [] {
                result.append(child)
                result.append(contentsOf: descendants(child, named: name))
            }
            return result
        }

        // 节点带 d: 前缀（Apache/Nginx 常见）或无前缀：两种都找。
        let responses = descendants(root, named: "response") + descendants(root, named: "d:response")
        var result: [ContentFile] = []
        var seen = Set<String>()
        for response in responses {
            let children = descendants(response, named: "href") + descendants(response, named: "d:href")
            guard let hrefElement = children.first, let href = hrefElement.string else { continue }
            let decoded = href.removingPercentEncoding ?? href
            // 去掉 base 前缀，只留路径；目录 href 以 / 结尾。
            let pathOnly = decoded.hasPrefix(requestPath.isEmpty ? "/" : requestPath)
                ? String(decoded.dropFirst(requestPath.isEmpty ? 1 : requestPath.count))
                : decoded
            let isDirectory = pathOnly.hasSuffix("/")
            let key = isDirectory ? String(pathOnly.dropLast()) : pathOnly
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)

            let isCollection = !(descendants(response, named: "resourcetype")
                                    + descendants(response, named: "d:resourcetype")).isEmpty
            var size: Int64?
            let lengthElements = descendants(response, named: "getcontentlength")
                + descendants(response, named: "d:getcontentlength")
            if let text = lengthElements.first?.string {
                size = Int64(text.trimmingCharacters(in: .whitespacesAndNewlines))
            }
            let name = (key.split(separator: "/").last).map(String.init) ?? key
            result.append(ContentFile(id: key,
                                      name: name,
                                      path: key,
                                      isDirectory: isCollection || isDirectory,
                                      size: size))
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

    @Published private(set) var sources: [ContentSourceConfig] = []

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        if let data = store.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([ContentSourceConfig].self, from: data) {
            self.sources = decoded
        }
    }

    func add(_ config: ContentSourceConfig) {
        sources.append(config)
        persist()
    }

    func update(_ config: ContentSourceConfig) {
        guard let index = sources.firstIndex(where: { $0.id == config.id }) else {
            sources.append(config)
            persist()
            return
        }
        sources[index] = config
        persist()
    }

    func remove(_ config: ContentSourceConfig) {
        sources.removeAll { $0.id == config.id }
        persist()
    }

    func provider(for config: ContentSourceConfig) -> ContentSourceProvider {
        switch config.kind {
        case .alist: return AlistSourceProvider(config: config)
        case .webdav: return WebDAVSourceProvider(config: config)
        }
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(sources) {
            defaults.set(data, forKey: Self.key)
        }
    }
}
