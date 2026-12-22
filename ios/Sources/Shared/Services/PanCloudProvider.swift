import Foundation

// MARK: - 网盘内容源（batch4b G12：115 / 123 先行；天翼 / 光鸭 4c 再补）

/// 115 网盘 provider（开放 API 形态）：
/// - 认证：登录 Cookie 存 ContentSourceConfig.token（SecretStore 通道，
///   与 Alist token / WebDAV 密码同模式）；请求带 `Cookie` + `X-115-Device` 头；
/// - 列目录：`GET {base}?ct=directory&fid={fid}`（根 fid = 0）；
/// - 取下载地址：`GET {base}?ct=file&fid={fid}`；
/// - 基址默认 https://proapi.115.com——**运行时未验证**（jadx 反编译无 115
///   端点线索），config.url 可填 webapi.115.com 等替代基址；
/// - 不做分享链接直读（PLAN-PRO-GAP §5 已排除；alist_dialog_tips 提示兜底）；
/// - 首版单页取前 200 条（超大目录截断——「加载更多」按钮留给浏览器侧后续）。
struct Pan115Provider: ContentSourceProvider {
    let config: ContentSourceConfig
    private let session: URLSession

    init(config: ContentSourceConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    var sourceName: String { config.name }

    /// 单页上限（PLAN：首版前 200 条）。
    static let pageLimit = 200

    /// 路径 → fid 解析缓存（configKey → 前缀路径 → fid；跨请求复用，
    /// 避免每次浏览逐级重列目录）。内存量级：栏目路径数，可忽略。
    private static var fidCaches: [String: [String: String]] = [:]

    private var baseURL: URL {
        let trimmed = config.url.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme != nil {
            return url
        }
        return URL(string: "https://proapi.115.com")!
    }

    private func request(queryItems: [URLQueryItem]) async throws -> Data {
        guard var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false) else {
            throw EmbyError.badURL
        }
        components.queryItems = queryItems
        guard let url = components.url else { throw EmbyError.badURL }
        var request = URLRequest(url: url)
        if !config.token.isEmpty {
            request.setValue(config.token, forHTTPHeaderField: "Cookie")
        }
        request.setValue("Afusekt", forHTTPHeaderField: "X-115-Device")
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw EmbyError.http(status: http.statusCode, body: "115 接口返回 \(http.statusCode)")
        }
        return data
    }

    // MARK: 响应解析（JSONSerialization——115 各端点包裹形态不一，宽松取值）

    /// 从 {error, data:[…]} / {data:{…}} 包裹中宽松提取条目数组。
    private static func extractEntries(data: Data) throws -> [[String: Any]] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw EmbyError.decoding("115 JSON")
        }
        if let error = root["error"] as? Int, error != 0 {
            let message = (root["msg"] as? String) ?? (root["error_msg"] as? String) ?? ""
            throw EmbyError.transport("115 错误码 \(error)\(message.isEmpty ? "" : "：" + message)")
        }
        switch root["data"] {
        case let list as [Any]:
            return list.compactMap { $0 as? [String: Any] }
        case let dict as [String: Any]:
            for key in ["files", "list", "rank", "content"] {
                if let list = dict[key] as? [Any] {
                    return list.compactMap { $0 as? [String: Any] }
                }
            }
            return []
        default:
            return []
        }
    }

    /// 条目 → 统一模型（键名多写宽松匹配：file_name/name、cid/fid/id、
    /// is_dir/category/type 等——运行时形态未验证，取值兜底）。
    private static func toContentFile(parentPath: String, entry: [String: Any]) -> ContentFile? {
        let name = (entry["file_name"] as? String)
            ?? (entry["name"] as? String)
            ?? (entry["short_name"] as? String)
        guard let name, !name.isEmpty else { return nil }
        let id = (entry["cid"] as? String) ?? (entry["fid"] as? String)
            ?? (entry["id"] as? Int).map(String.init)
            ?? (entry["file_id"] as? Int).map(String.init)
            ?? name
        let size = (entry["size"] as? Int).flatMap(Int64.init)
        let isDirectory = Self.detectFolder(entry: entry, name: name)
        let childPath = parentPath.isEmpty ? "/\(name)" : "\(parentPath)/\(name)"
        return ContentFile(id: "fid:\(id)",
                           name: name,
                           path: childPath,
                           isDirectory: isDirectory,
                           size: size)
    }

    /// 目录判定：is_dir / dir / folder / is_folder 标志优先，
    /// 其次 category == -1（经典 115 API 目录语义），再次 name 尾斜杠。
    private static func detectFolder(entry: [String: Any], name: String) -> Bool {
        for key in ["is_dir", "isdir", "dir", "folder", "is_folder"] {
            if let flag = entry[key] as? Bool { return flag }
            if let number = entry[key] as? Int { return number != 0 }
        }
        if let category = entry["category"] as? Int { return category == -1 }
        return name.hasSuffix("/")
    }

    // MARK: 协议实现

    func listChildren(path: String) async throws -> [ContentFile] {
        let fid = try await resolveFID(for: path)
        let data = try await request(queryItems: [
            URLQueryItem(name: "ct", value: "directory"),
            URLQueryItem(name: "fid", value: fid),
            URLQueryItem(name: "offset", value: "0"),
            URLQueryItem(name: "limit", value: "\(Self.pageLimit)"),
        ])
        let files = try Self.extractEntries(data: data)
            .compactMap { Self.toContentFile(parentPath: path, entry: $0) }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        // 首版前 200 条截断（PLAN 边界；截断不提示——ContentFile 无 hasMore 通道）。
        return Array(files.prefix(Self.pageLimit))
    }

    func fileURL(for file: ContentFile) async throws -> URL {
        let fid = Self.fidFromID(file.id) ?? file.id
        let data = try await request(queryItems: [
            URLQueryItem(name: "ct", value: "file"),
            URLQueryItem(name: "fid", value: fid),
        ])
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let urlText = Self.extractDownloadURL(root["data"]) else {
            throw EmbyError.decoding("115 下载地址")
        }
        guard let url = URL(string: urlText) else { throw EmbyError.badURL }
        return url
    }

    var playbackHeaders: [String: String] {
        var headers: [String: String] = ["X-115-Device": "Afusekt"]
        if !config.token.isEmpty {
            headers["Cookie"] = config.token
        }
        return headers
    }

    // MARK: 路径 → fid 解析（逐级列目录缓存命中）

    /// 从 file.id（"fid:{id}" 形态，listChildren 写入）还原 fid。
    private static func fidFromID(_ id: String) -> String? {
        guard id.hasPrefix("fid:") else { return nil }
        let value = String(id.dropFirst(4))
        return value.isEmpty ? nil : value
    }

    /// 下载地址宽松提取：data.url / data[0].url / data 本身是 URL 字符串。
    private static func extractDownloadURL(_ data: Any?) -> String? {
        switch data {
        case let dict as [String: Any]:
            return (dict["url"] as? String)
                ?? (dict["down_url"] as? String)
                ?? (dict["urls"] as? [Any])?.first as? String
        case let list as [Any]:
            return (list.first as? [String: Any]).flatMap { $0["url"] as? String }
        case let text as String:
            return text
        default:
            return nil
        }
    }

    /// 路径逐级解析为 fid（每级结果进静态缓存；根 fid = "0"）。
    private func resolveFID(for path: String) async throws -> String {
        let segments = path.split(separator: "/").map(String.init)
        guard !segments.isEmpty else { return "0" }
        var cache = Self.fidCaches[config.id.uuidString] ?? [:]
        Self.fidCaches[config.id.uuidString] = cache
        var currentFID = "0"
        var prefix = ""
        for segment in segments {
            if let cached = cache[prefix + segment] {
                currentFID = cached
                prefix = prefix + segment + "/"
                continue
            }
            let data = try await request(queryItems: [
                URLQueryItem(name: "ct", value: "directory"),
                URLQueryItem(name: "fid", value: currentFID),
                URLQueryItem(name: "limit", value: "\(Self.pageLimit)"),
            ])
            let entries = try Self.extractEntries(data: data)
            guard let match = entries.first(where: {
                let name = ($0["file_name"] as? String) ?? ($0["name"] as? String) ?? ""
                return name == segment
            }) else {
                throw EmbyError.transport("115 目录不存在：\(segment)")
            }
            let fid = (match["cid"] as? String) ?? (match["fid"] as? String)
                ?? (match["id"] as? Int).map(String.init) ?? ""
            guard !fid.isEmpty else { throw EmbyError.decoding("115 fid") }
            cache[prefix + segment] = fid
            currentFID = fid
            prefix = prefix + segment + "/"
        }
        return currentFID
    }
}

// MARK: - 123 网盘

/// 123 网盘 provider（开放 API open-api.123pan.com——jadx fq.java:29 确认基址；
/// PLAN 钉死 /xpan/file/list + Bearer token + 签名 URL 直链）：
/// - 认证：API token 存 ContentSourceConfig.token（SecretStore 通道），
///   `Authorization: Bearer {token}`；
/// - 列目录：`GET /xpan/file/list?parent={id}`（根 parent = 0）；
/// - 直链：`GET /xpan/file/download?file_id={id}` → data.url；
///   签名 URL 缓存 25 分钟（PLAN 边界「过期 >25min 重新取」——
///   fileURL 为协议 async 实现，每次播放现取或命中缓存均可）。
struct Pan123Provider: ContentSourceProvider {
    let config: ContentSourceConfig
    private let session: URLSession

    init(config: ContentSourceConfig, session: URLSession = .shared) {
        self.config = config
        self.session = session
    }

    var sourceName: String { config.name }

    /// 签名 URL 缓存（file_id → (URL, 过期时间)；静态跨实例，25 分钟有效）。
    private static var signedURLCache: [String: (url: String, expiresAt: Date)] = [:]
    /// parent id 解析缓存（configKey → 前缀路径 → parent id）。
    private static var parentCaches: [String: [String: String]] = [:]

    private var baseURL: URL {
        let trimmed = config.url.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty, let url = URL(string: trimmed), url.scheme != nil {
            return url
        }
        return URL(string: "https://open-api.123pan.com")!
    }

    private func request(path: String, queryItems: [URLQueryItem] = []) async throws -> Data {
        let endpoint = baseURL.appendingPathComponent(path)
        guard var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
            throw EmbyError.badURL
        }
        components.queryItems = queryItems.isEmpty ? nil : queryItems
        guard let url = components.url else { throw EmbyError.badURL }
        var request = URLRequest(url: url)
        if !config.token.isEmpty {
            request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw EmbyError.http(status: http.statusCode, body: "123 接口返回 \(http.statusCode)")
        }
        return data
    }

    // MARK: 响应解析

    /// {code, message, data} 包裹校验 + data 内条目数组宽松提取。
    private static func extractEntries(data: Data) throws -> [[String: Any]] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw EmbyError.decoding("123 JSON")
        }
        if let code = root["code"] as? Int, code != 200 {
            let message = (root["message"] as? String) ?? (root["msg"] as? String) ?? ""
            throw EmbyError.transport("123 错误码 \(code)\(message.isEmpty ? "" : "：" + message)")
        }
        switch root["data"] {
        case let list as [Any]:
            return list.compactMap { $0 as? [String: Any] }
        case let dict as [String: Any]:
            for key in ["content", "list", "files", "records"] {
                if let list = dict[key] as? [Any] {
                    return list.compactMap { $0 as? [String: Any] }
                }
            }
            return []
        default:
            return []
        }
    }

    /// 条目 → 统一模型（file_id/fileID/id、name/short_name 宽松匹配；
    /// 目录判定 type == "folder"/"dir" 或数字 1、is_folder 标志）。
    private static func toContentFile(parentPath: String, entry: [String: Any]) -> ContentFile? {
        let name = (entry["name"] as? String)
            ?? (entry["short_name"] as? String)
            ?? (entry["file_name"] as? String)
        guard let name, !name.isEmpty else { return nil }
        let rawID = (entry["file_id"] as? Int).map(String.init)
            ?? (entry["fileID"] as? Int).map(String.init)
            ?? (entry["id"] as? String)
            ?? name
        let size = (entry["size"] as? Int).flatMap(Int64.init)
        var isDirectory = false
        if let type = entry["type"] as? String {
            isDirectory = type.lowercased() == "folder" || type.lowercased() == "dir"
        } else if let type = entry["type"] as? Int {
            isDirectory = type == 1
        } else if let flag = entry["is_folder"] as? Bool {
            isDirectory = flag
        }
        let childPath = parentPath.isEmpty ? "/\(name)" : "\(parentPath)/\(name)"
        return ContentFile(id: "pid:\(rawID)",
                           name: name,
                           path: childPath,
                           isDirectory: isDirectory,
                           size: size)
    }

    // MARK: 协议实现

    func listChildren(path: String) async throws -> [ContentFile] {
        let parent = try await resolveParent(for: path)
        let data = try await request(path: "/xpan/file/list", queryItems: [
            URLQueryItem(name: "parent", value: parent),
            URLQueryItem(name: "simple", value: "0"),
            URLQueryItem(name: "page", value: "1"),
            URLQueryItem(name: "limit", value: "200"),
        ])
        let files = try Self.extractEntries(data: data)
            .compactMap { Self.toContentFile(parentPath: path, entry: $0) }
            .sorted { lhs, rhs in
                if lhs.isDirectory != rhs.isDirectory { return lhs.isDirectory }
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            }
        return Array(files.prefix(200))
    }

    func fileURL(for file: ContentFile) async throws -> URL {
        let fileID = file.id.hasPrefix("pid:") ? String(file.id.dropFirst(4)) : file.id
        // 签名 URL 25 分钟内命中缓存（PLAN 边界：过期重新取）。
        if let cached = Self.signedURLCache[fileID], cached.expiresAt > Date(),
           let url = URL(string: cached.url) {
            return url
        }
        let data = try await request(path: "/xpan/file/download", queryItems: [
            URLQueryItem(name: "file_id", value: fileID),
        ])
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let dict = root["data"] as? [String: Any],
              let urlText = dict["url"] as? String,
              let url = URL(string: urlText) else {
            throw EmbyError.decoding("123 签名地址")
        }
        Self.signedURLCache[fileID] = (urlText, Date().addingTimeInterval(25 * 60))
        return url
    }

    var playbackHeaders: [String: String] {
        config.token.isEmpty ? [:] : ["Authorization": "Bearer \(config.token)"]
    }

    // MARK: 路径 → parent id 解析（逐级缓存）

    private func resolveParent(for path: String) async throws -> String {
        let segments = path.split(separator: "/").map(String.init)
        guard !segments.isEmpty else { return "0" }
        var cache = Self.parentCaches[config.id.uuidString] ?? [:]
        Self.parentCaches[config.id.uuidString] = cache
        var currentParent = "0"
        var prefix = ""
        for segment in segments {
            if let cached = cache[prefix + segment] {
                currentParent = cached
                prefix = prefix + segment + "/"
                continue
            }
            let data = try await request(path: "/xpan/file/list", queryItems: [
                URLQueryItem(name: "parent", value: currentParent),
                URLQueryItem(name: "simple", value: "0"),
                URLQueryItem(name: "page", value: "1"),
                URLQueryItem(name: "limit", value: "200"),
            ])
            let entries = try Self.extractEntries(data: data)
            guard let match = entries.first(where: {
                let name = ($0["name"] as? String) ?? ($0["short_name"] as? String) ?? ""
                return name == segment
            }) else {
                throw EmbyError.transport("123 目录不存在：\(segment)")
            }
            let id = (match["file_id"] as? Int).map(String.init)
                ?? (match["fileID"] as? Int).map(String.init)
                ?? (match["id"] as? String) ?? ""
            guard !id.isEmpty else { throw EmbyError.decoding("123 file_id") }
            cache[prefix + segment] = id
            currentParent = id
            prefix = prefix + segment + "/"
        }
        return currentParent
    }
}
