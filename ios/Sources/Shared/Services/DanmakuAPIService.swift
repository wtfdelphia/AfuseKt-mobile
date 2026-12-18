import Foundation

// MARK: - 在线弹幕 API（batch4 G14）

/// 弹幕 API 源（strings.xml: danmaku_api「弹幕API」/ danmaku_api_tip）。
/// urlTemplate 占位符：{name}（标题）/ {episode}（集号）/ {id}（Emby 条目 id）；
/// 缺占位符时原样请求。排序 = 数组序（「优先级为第一个」）。
struct DanmakuAPISource: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var urlTemplate: String

    init(id: UUID = UUID(), name: String, urlTemplate: String) {
        self.id = id
        self.name = name
        self.urlTemplate = urlTemplate
    }
}

/// 在线弹幕服务（G14）：按数组序（优先级）逐个请求，第一个成功即返回。
/// 解析复用 DanmakuStore.parse（JSON / Bilibili XML）——不写第二套解析。
/// 超时 8 秒；失败静默（不打断播放）；空结果按失败处理（不写缓存）。
enum DanmakuAPIService {
    /// 请求超时（PLAN §2 G14：API 超时 8s）。
    static let timeout: TimeInterval = 8

    /// 拉取条目弹幕：返回命中的源 + 弹幕列表（全部失败抛最后一个错误）。
    static func fetch(sources: [DanmakuAPISource],
                      item: EmbyItem) async throws -> (source: DanmakuAPISource, comments: [DanmakuComment]) {
        guard !sources.isEmpty else { throw EmbyError.transport("未配置弹幕 API") }
        var lastError: Error = EmbyError.transport("未配置弹幕 API")
        for source in sources {
            let urlString = fillTemplate(source.urlTemplate, item: item)
            guard let url = URL(string: urlString) else {
                lastError = EmbyError.badURL
                continue
            }
            var request = URLRequest(url: url)
            request.timeoutInterval = Self.timeout
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                if let http = response as? HTTPURLResponse, http.statusCode >= 400 {
                    lastError = EmbyError.http(status: http.statusCode, body: "")
                    continue
                }
                guard let comments = DanmakuStore.parse(data: data), !comments.isEmpty else {
                    lastError = EmbyError.decoding("弹幕格式无法识别或为空")
                    continue
                }
                return (source, comments)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// 模板替换：{name} / {episode} / {id}；模板缺占位符时原样返回。
    static func fillTemplate(_ template: String, item: EmbyItem) -> String {
        template
            .replacingOccurrences(of: "{name}", with: item.name)
            .replacingOccurrences(of: "{episode}", with: String(item.episodeNumber ?? 1))
            .replacingOccurrences(of: "{id}", with: item.id)
    }
}
