import SwiftUI

// MARK: - 弹幕模型与存储（Phase B §4）

/// 一条弹幕评论。
struct DanmakuComment: Codable, Identifiable, Equatable {
    var id = UUID()
    /// 出现时间点（秒，按播放进度）。
    var time: Double
    var text: String
    /// 顶部弹幕（固定停留，不滚动）。
    var isTop: Bool = false
}

/// 弹幕存储：App Group JSON，按 itemID 一份。
/// 数据源取舍（Phase B）：不做在线弹幕 API，本地导入 .json / 简易 .xml
/// （Bilibili 风格 `<d p="秒,...">文本</d>`）即够用；无数据时播放器不显示弹幕层。
final class DanmakuStore: ObservableObject {
    static let shared = DanmakuStore()

    /// 单次渲染条数上限（超出截断并提示）。
    static let renderLimit = 200

    private let defaults: UserDefaults
    private static let prefix = "afusekt.danmaku."

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
    }

    func comments(for itemID: String) -> [DanmakuComment] {
        guard let data = defaults.data(forKey: Self.prefix + itemID) else { return [] }
        return (try? JSONDecoder().decode([DanmakuComment].self, from: data)) ?? []
    }

    func save(_ comments: [DanmakuComment], for itemID: String) {
        if let data = try? JSONEncoder().encode(comments) {
            defaults.set(data, forKey: Self.prefix + itemID)
            objectWillChange.send()
        }
    }

    func clear(for itemID: String) {
        defaults.removeObject(forKey: Self.prefix + itemID)
        objectWillChange.send()
    }

    // MARK: 在线弹幕缓存（batch4 G14）

    /// 在线结果独立键前缀——不覆盖 DetailView 本地导入的弹幕文件。
    private static let onlinePrefix = "afusekt.danmaku.online."

    func onlineComments(for itemID: String) -> [DanmakuComment] {
        guard let data = defaults.data(forKey: Self.onlinePrefix + itemID) else { return [] }
        return (try? JSONDecoder().decode([DanmakuComment].self, from: data)) ?? []
    }

    func saveOnline(_ comments: [DanmakuComment], for itemID: String) {
        if let data = try? JSONEncoder().encode(comments) {
            defaults.set(data, forKey: Self.onlinePrefix + itemID)
            objectWillChange.send()
        }
    }

    /// 导入解析：顶层数组 JSON、{"comments":[…]} JSON、或 `<d p="秒,…">文本</d>` XML。
    /// 返回 nil 表示文件无法识别。
    static func parse(data: Data) -> [DanmakuComment]? {
        // JSON
        if let array = try? JSONDecoder().decode([DanmakuComment].self, from: data) {
            return array
        }
        if let wrapped = try? JSONDecoder().decode(CommentWrapper.self, from: data) {
            return wrapped.comments
        }
        // XML（Bilibili 风格）
        let pattern = "<d\\s+p=\"([0-9.]+)[^\"]*\"[^>]*>([^<]*)</d>"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let text = (String(data: data, encoding: .utf8)) ?? ""
        let nsText = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
        guard !matches.isEmpty else { return nil }
        return matches.compactMap { match in
            guard let timeRange = Range(match.range(at: 1), in: text),
                  let textRange = Range(match.range(at: 2), in: text),
                  let time = Double(text[timeRange]) else { return nil }
            let content = String(text[textRange]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !content.isEmpty else { return nil }
            return DanmakuComment(time: time, text: content)
        }
    }

    private struct CommentWrapper: Codable {
        var comments: [DanmakuComment]
    }
}

// MARK: - 弹幕覆盖层

/// 弹幕覆盖层：TimelineView(.animation) 逐帧驱动 + Canvas 绘制（右 → 左滚动，
/// 顶部弹幕固定停留）。位置直接读播放器时间（timeProvider），暂停即静止。
/// - 速度 / 大小 / 透明度 / 顶部弹幕 / 屏蔽词全部来自 AppSettings（App Group）；
/// - 单次渲染上限 DanmakuStore.renderLimit，超出截断；
/// - Canvas / TimelineView 双端可用（tvOS 16+），tvOS 由设置默认关闭。
struct DanmakuOverlay: View {
    let comments: [DanmakuComment]
    /// 当前播放时间（秒）。
    var timeProvider: () -> Double

    @ObservedObject private var settings = AppSettings.shared

    /// 屏蔽词预处理结果（返工 #16：split/trim 移到设置变化时做一次，
    /// 渲染循环不再每帧解析）。
    @State private var blockWords: [String] = []

    var body: some View {
        if !comments.isEmpty && settings.danmakuEnabled {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { _ in
                Canvas { context, size in
                    render(at: timeProvider(), in: size, context: &context)
                }
            }
            .allowsHitTesting(false)
            .onAppear { blockWords = Self.parseBlockWords(settings.danmakuBlockWords) }
            .onChange(of: settings.danmakuBlockWords) { newValue in
                blockWords = Self.parseBlockWords(newValue)
            }
        }
    }

    /// 屏蔽词解析（逗号分隔 + trim + 去空）。
    private static func parseBlockWords(_ raw: String) -> [String] {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private func render(at time: Double, in size: CGSize, context: inout GraphicsContext) {
        let opacity = min(1.0, max(0.1, settings.danmakuOpacity))
        let fontSize = max(11, 18 * settings.danmakuSize)
        let rowHeight = fontSize * 1.7
        let laneCount = max(3, Int((size.height * 0.72) / rowHeight))
        // 滚动速度：1x 时约 8 秒横穿屏幕。
        let pixelsPerSecond = max(40, size.width / 8.0) * max(0.2, settings.danmakuSpeed)

        // 返工 #16：先按屏蔽词过滤、再截 renderLimit（旧实现顺序反了——
        // 截断后的条目里再过滤会让实际渲染数不足上限）。
        let filtered = comments.filter { comment in
            blockWords.isEmpty || !blockWords.contains { comment.text.contains($0) }
        }
        .prefix(DanmakuStore.renderLimit)
        // 顶部弹幕开关：关时顶部弹幕按普通滚动处理（简单可靠，避免双布局）。
        let showTop = settings.danmakuShowTop

        var topLaneUsed = 0

        for comment in filtered {
            let elapsed = time - comment.time
            guard elapsed >= 0 else { continue }

            // 文本宽度估算（等宽近似，够用）。
            let textWidth = CGFloat(max(1, comment.text.count)) * fontSize
            let travelTime = (size.width + textWidth) / pixelsPerSecond

            let y: CGFloat
            let x: CGFloat

            if comment.isTop && showTop {
                // 顶部弹幕：屏幕居中，停留 5 秒。
                let lane = topLaneUsed
                topLaneUsed += 1
                guard elapsed <= 5.0, lane < laneCount else { continue }
                let estimatedWidth = CGFloat(max(1, comment.text.count)) * fontSize
                x = (size.width - estimatedWidth) / 2
                y = CGFloat(lane) * rowHeight
            } else {
                // 滚动弹幕：右 → 左；泳道按文本哈希分散（同屏内稳定）。
                let lane = abs(comment.text.hashValue) % laneCount
                guard elapsed <= travelTime + 0.5 else { continue }
                x = size.width - elapsed * pixelsPerSecond
                y = CGFloat(lane) * rowHeight
            }
            guard x > -textWidth else { continue }

            // Text.shadow 返回 some View，resolve(Text) 不收 → 投影改为
            // 再 resolve 一份黑色副本、下移 1pt 先画（双 draw 近似 drop shadow）。
            let resolved = context.resolve(
                Text(comment.text)
                    .font(.system(size: fontSize))
                    .foregroundColor(.white.opacity(opacity))
            )
            let shadowed = context.resolve(
                Text(comment.text)
                    .font(.system(size: fontSize))
                    .foregroundColor(.black.opacity(0.6 * opacity))
            )
            context.draw(shadowed, at: CGPoint(x: x + textWidth / 2, y: y + rowHeight / 2 + 1), anchor: .center)
            context.draw(resolved, at: CGPoint(x: x + textWidth / 2, y: y + rowHeight / 2), anchor: .center)
        }
    }
}
