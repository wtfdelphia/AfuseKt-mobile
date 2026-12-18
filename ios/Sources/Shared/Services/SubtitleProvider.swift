import Foundation

// MARK: - 在线字幕（Phase C C3：assrt.net / OpenSubtitles / 射手网）

/// 搜索结果条目（三 provider 统一模型）。
struct SubtitleResult: Identifiable, Equatable {
    var id: String
    var provider: String
    var title: String
    var language: String
    /// 直接下载地址（nil 时下载流程先请求详情换取链接，assrt detail 语义）。
    var downloadURL: URL?
}

/// 字幕语言匹配（batch4b-0 N3，宽松匹配：语言代码 / 常见英文名 / 中文名）。
/// PlayerView 首选字幕选轨与 SubtitleSearchView 结果排序共用，避免两套判定漂移。
enum SubtitleLanguageMatcher {
    static func matches(_ label: String, language: String) -> Bool {
        let lowered = label.lowercased()
        switch language {
        case "zh":
            return lowered.contains("zh") || lowered.contains("chinese") || label.contains("中")
        case "en":
            return lowered.contains("english") || label.hasPrefix("English")
        case "ja":
            return lowered.contains("japanese") || label.contains("日本語")
        case "ko":
            return lowered.contains("korean") || label.contains("한국어") || label.contains("韩语")
        default:
            return !language.isEmpty && lowered.contains(language.lowercased())
        }
    }
}

/// 在线字幕提供方协议。
protocol SubtitleProvider {
    var displayName: String { get }
    /// 是否需要 key（无 key 的显示「去配置」）。
    var requiresKey: Bool { get }
    var isConfigured: Bool { get }
    func search(query: String) async throws -> [SubtitleResult]
    /// 可选：search 未给 downloadURL 时换取下载地址（assrt detail）。
    func downloadURL(for result: SubtitleResult) async throws -> URL?
}

// MARK: assrt.net（免 key；strings.xml: assrt_attribution「字幕服务由assrt.net提供」）

/// assrt.net provider：REST v1（https://api.assrt.net/v1）。
/// - 搜索 /sub/search?q=（token 可选，免 key 可用）；
/// - 结果无直链时 /sub/detail?id= 换下载 URL。
/// 反编译未直接给出端点 URL（网络层在 Kotlin 模块），按 assrt.net 公开 API 形态实现，
/// 字段全部可选解码，容错 schema 差异。
struct AssrtSubtitleProvider: SubtitleProvider {
    /// 空 = 免 key 模式（displayName「射手网字幕（免 key）」）。
    var token: String

    var displayName: String { "assrt.net" }
    var requiresKey: Bool { false }
    var isConfigured: Bool { true }

    private struct SubEntry: Decodable {
        var id: Int64?
        var lang: String?
        var name: String?
        var filename: String?
        var url: String?
        var score: Double?
    }

    private struct SearchResponse: Decodable {
        var status: Int?
        var msg: String?
        var subs: SubContainer?

        struct SubContainer: Decodable {
            var subs: [SubEntry]?
        }
    }

    func search(query: String) async throws -> [SubtitleResult] {
        var items: [URLQueryItem] = [URLQueryItem(name: "q", value: query)]
        if !token.isEmpty {
            items.append(URLQueryItem(name: "token", value: token))
        }
        let data = try await Self.get("https://api.assrt.net/v1/sub/search", query: items)
        let response = try JSONDecoder().decode(SearchResponse.self, from: data)
        return (response.subs?.subs ?? []).enumerated().map { index, entry in
            SubtitleResult(id: "assrt-\(entry.id.map(String.init) ?? "\(index)")",
                           provider: "assrt",
                           title: entry.name ?? entry.filename ?? "字幕 #\(entry.id.map(String.init) ?? "-")",
                           language: entry.lang ?? "-",
                           downloadURL: entry.url.flatMap(URL.init(string:)))
        }
    }

    func downloadURL(for result: SubtitleResult) async throws -> URL? {
        guard result.provider == "assrt",
              let id = result.id.split(separator: "-").last,
              let rawID = Int64(id) else { return result.downloadURL }
        var items: [URLQueryItem] = [URLQueryItem(name: "id", value: String(rawID))]
        if !token.isEmpty {
            items.append(URLQueryItem(name: "token", value: token))
        }
        let data = try await Self.get("https://api.assrt.net/v1/sub/detail", query: items)
        let response = try JSONDecoder().decode(SearchResponse.self, from: data)
        return response.subs?.subs?.first?.url.flatMap(URL.init(string:))
    }

    static func get(_ urlString: String, query: [URLQueryItem]) async throws -> Data {
        guard var components = URLComponents(string: urlString) else { throw EmbyError.badURL }
        components.queryItems = query
        guard let url = components.url else { throw EmbyError.badURL }
        var request = URLRequest(url: url)
        request.setValue("text/plain", forHTTPHeaderField: "Accept")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw EmbyError.http(status: http.statusCode, body: "")
        }
        return data
    }
}

// MARK: OpenSubtitles（REST v1；key 在设置）

/// OpenSubtitles provider（strings.xml: online_subtitle_login_required /
/// online_subtitle_quota「今日下载额度已用完」）：
/// - 搜索 GET /api/v1/subtitles?query=（Api-Key 头）；
/// - 下载 POST /api/v1/download（file_id → link）。
struct OpenSubtitlesProvider: SubtitleProvider {
    var apiKey: String

    var displayName: String { "OpenSubtitles" }
    var requiresKey: Bool { true }
    var isConfigured: Bool { !apiKey.isEmpty }

    private struct AttributeFile: Decodable {
        var fileId: Int64?

        enum CodingKeys: String, CodingKey {
            case fileId = "file_id"
        }
    }

    private struct Attributes: Decodable {
        var id: Int64?
        var language: String?
        var release: String?
        var files: [AttributeFile]?
        var downloadCount: Int?

        enum CodingKeys: String, CodingKey {
            case id, language, release, files
            case downloadCount = "download_count"
        }
    }

    private struct Entry: Decodable {
        var attributes: Attributes?
    }

    private struct Response: Decodable {
        var data: [Entry]?
    }

    func search(query: String) async throws -> [SubtitleResult] {
        guard !apiKey.isEmpty else {
            throw EmbyError.transport("请在设置中填写 OpenSubtitles API key")
        }
        guard var components = URLComponents(string: "https://api.opensubtitles.com/api/v1/subtitles") else {
            throw EmbyError.badURL
        }
        components.queryItems = [
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "query_type", value: "keyword"),
        ]
        guard let url = components.url else { throw EmbyError.badURL }
        var request = URLRequest(url: url)
        request.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, http.statusCode == 401 {
            throw EmbyError.transport("OpenSubtitles key 无效（strings.xml: online_subtitle_login_required）")
        }
        if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
            throw EmbyError.http(status: http.statusCode, body: "")
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        return (decoded.data ?? []).compactMap { entry in
            guard let attributes = entry.attributes else { return nil }
            // 下载走 files[].file_id（POST /api/v1/download）；无 file 的条目跳过。
            guard let fileId = attributes.files?.first?.fileId else { return nil }
            return SubtitleResult(id: "os-\(fileId)",
                                  provider: "opensubtitles",
                                  title: attributes.release ?? "OpenSubtitles #\(fileId)",
                                  language: attributes.language ?? "-",
                                  downloadURL: nil)
        }
    }

    func downloadURL(for result: SubtitleResult) async throws -> URL? {
        guard result.provider == "opensubtitles", !apiKey.isEmpty else { return result.downloadURL }
        // id 形如 os-{file_id}：直接当 file_id 用（搜索与下载共用 attributes.id）。
        guard let rawID = result.id.split(separator: "-").last, let fileId = Int64(rawID) else {
            return result.downloadURL
        }
        var request = URLRequest(url: URL(string: "https://api.opensubtitles.com/api/v1/download")!)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "Api-Key")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["file_id": fileId])
        let (data, _) = try await URLSession.shared.data(for: request)
        struct DownloadResponse: Decodable { var link: String? }
        let decoded = try JSONDecoder().decode(DownloadResponse.self, from: data)
        return decoded.link.flatMap(URL.init(string:))
    }
}

// MARK: 射手网（key 在设置；assrt.net 同族 API）

/// 射手网 provider（strings.xml: assrt_subtitle「射手网字幕」/ assrt_token_error
/// 「射手网 API 密钥无效」/ assrt_rate_limit「每分钟 5 次上限」）：
/// 与 assrt.net 共用 v1 API，差别在强制 token（无效时报「射手网 API 密钥无效」语义）。
struct ShooterSubtitleProvider: SubtitleProvider {
    var token: String
    /// 内层 assrt provider（复用搜索/下载实现）。
    private var inner: AssrtSubtitleProvider { AssrtSubtitleProvider(token: token) }

    var displayName: String { "射手网" }
    var requiresKey: Bool { true }
    var isConfigured: Bool { !token.isEmpty }

    func search(query: String) async throws -> [SubtitleResult] {
        try await inner.search(query: query)
    }

    func downloadURL(for result: SubtitleResult) async throws -> URL? {
        try await inner.downloadURL(for: result)
    }
}

// MARK: - 字幕文件下载存储

/// 字幕下载存储：App Group 容器 subtitles/{itemID}/（.srt/.ass）。
/// 播放时若有已下载字幕 → 提示加载（AVPlayer 文本轨注入复杂，
/// 接入点注释见 PlayerView.selectSubtitle；当前提供「字幕文件已下载」状态 + 外部打开）。
final class SubtitleDownloadStore {
    static let shared = SubtitleDownloadStore()

    private let fileManager = FileManager.default

    private var subtitlesDirectory: URL {
        let base = fileManager.containerURL(forSecurityApplicationGroupIdentifier: EmbyLANWriteBridge.appGroupID)
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return base.appendingPathComponent("subtitles", isDirectory: true)
    }

    /// 某影片已下载的字幕文件。
    func downloadedFiles(itemID: String) -> [URL] {
        let directory = subtitlesDirectory.appendingPathComponent(itemID, isDirectory: true)
        guard let entries = try? fileManager.contentsOfDirectory(at: directory,
                                                                 includingPropertiesForKeys: nil) else {
            return []
        }
        return entries.filter { ["srt", "ass", "ssa"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// 下载结果到 subtitles/{itemID}/；返回落盘 URL。
    @discardableResult
    func download(_ result: SubtitleResult,
                  itemID: String,
                  provider: SubtitleProvider) async throws -> URL {
        let url = try await provider.downloadURL(for: result) ?? result.downloadURL
        guard let url else {
            throw EmbyError.transport("该结果未提供下载地址（射手网未返回可下载的字幕文件）")
        }
        let (data, _) = try await URLSession.shared.data(from: url)
        let directory = subtitlesDirectory.appendingPathComponent(itemID, isDirectory: true)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let name = Self.sanitizedFileName(result.title, fallbackURL: url)
        let target = directory.appendingPathComponent(name)
        try data.write(to: target)
        return target
    }

    func removeAll(itemID: String) {
        let directory = subtitlesDirectory.appendingPathComponent(itemID, isDirectory: true)
        try? fileManager.removeItem(at: directory)
    }

    private static func sanitizedFileName(_ title: String, fallbackURL: URL) -> String {
        var base = title.trimmingCharacters(in: .whitespacesAndNewlines)
        base = base.replacingOccurrences(of: "/", with: "_")
        if base.isEmpty {
            base = fallbackURL.lastPathComponent
        }
        if !["srt", "ass", "ssa"].contains((base as NSString).pathExtension.lowercased()) {
            base += ".srt"
        }
        return base
    }
}
