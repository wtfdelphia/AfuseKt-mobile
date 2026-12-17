import SwiftUI
import UIKit

// MARK: - 轻量图片加载（无 Kingfisher，URLSession + NSCache）

/// ImageLoader：URLSession 异步拉图 + NSCache 内存缓存。
/// - 缓存上限 totalCostLimit ≈ 64MB，cost 按图片原始字节数计；
/// - 缓存 key 去掉 URL 里的 api_key 参数（换 token 缓存不失效）；
/// - 同一 key 的并发请求合并（in-flight completions 字典，只发一次网络请求）。
///
/// 平台差异集中说明：UIImage 在 iOS / tvOS 的 UIKit 中都存在，
/// 故本文件（及 CachedPosterImage）无需 #if 分支即可双端编译。
final class ImageLoader: ObservableObject {
    private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 0)
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }()

    /// 同一 key 的等待中回调（并发请求合并）。
    private static let lock = NSLock()
    private static var inFlightCompletions = [String: [(UIImage?) -> Void]]()

    /// 清空内存缓存（设置页「清理缓存」用；URLCache 由系统管理不计）。
    static func clearCache() {
        cache.removeAllObjects()
    }

    /// 内存缓存上限（字节）；设置页展示用。
    static var totalCostLimitBytes: Int {
        cache.totalCostLimit
    }

    @Published var image: UIImage?
    private var loadedKey: String?

    /// 加载 URL（nil / 相同 key 重复调用时直接返回，避免重复请求）。
    func load(_ url: URL?) {
        guard let url else { return }
        let key = Self.cacheKey(for: url)
        if key == loadedKey { return }
        if let cached = Self.cache.object(forKey: key as NSString) {
            loadedKey = key
            image = cached
            return
        }
        loadedKey = key

        Self.lock.lock()
        let shouldStart = Self.inFlightCompletions[key] == nil
        Self.inFlightCompletions[key, default: []].append { [weak self] image in
            DispatchQueue.main.async {
                guard let self, self.loadedKey == key, let image else { return }
                self.image = image
            }
        }
        Self.lock.unlock()
        guard shouldStart else { return }

        Self.session.dataTask(with: url) { data, _, _ in
            let image = data.flatMap(UIImage.init(data:))
            if let image, let data {
                Self.cache.setObject(image, forKey: key as NSString, cost: data.count)
            }
            Self.lock.lock()
            let completions = Self.inFlightCompletions.removeValue(forKey: key) ?? []
            Self.lock.unlock()
            for completion in completions {
                completion(image)
            }
        }.resume()
    }

    /// 缓存 key：去掉 api_key 查询参数（token 更换后缓存仍可命中）。
    private static func cacheKey(for url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url.absoluteString
        }
        components.queryItems = components.queryItems?.filter { $0.name != "api_key" }
        return (components.url ?? url).absoluteString
    }
}

/// 海报图片：ImageLoader + 占位态（海报墙 / 横向 row / 轮播共用）。
struct CachedPosterImage: View {
    let url: URL?
    var cornerRadius: CGFloat = 10

    @StateObject private var loader = ImageLoader()

    var body: some View {
        Group {
            if let image = loader.image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Rectangle().fill(Color.gray.opacity(0.2))
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius))
        .onAppear { loader.load(url) }
    }
}

// MARK: - 海报单元 / 横向海报行

/// 海报单元：图片 + 名称 + 信息行（网格 / 横向行共用）。
/// - 评分角标：ratingBadgeEnabled 开启且有 CommunityRating 时右下角显示 ★ 评分；
/// - 已看角标（G3）：UserData.Played == true 时右上角 checkmark.circle.fill；
/// - 在播进度条（G3）：playbackPositionTicks / runTimeTicks 底部绿色进度；
/// - 艺术图优先（preferArtwork）：当前统一走 itemImageURL 海报接口，
///   接入点在此处——后续可按设置改走 fanart/logo 图片接口（仅存设置未接后端）。
struct PosterCell: View {
    let item: EmbyItem
    let client: EmbyClient?
    var posterWidth: CGFloat = 110

    /// B+C 返工 #15：持订阅读 ratingBadgeEnabled——
    /// 原来直读 AppSettings.shared 无 @ObservedObject，开关切换不刷新。
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            posterWithBadge
                .frame(width: posterWidth, height: posterWidth * 1.5)
            Text(item.name)
                .font(.subheadline)
                .lineLimit(1)
            Text(item.metaLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        // P-d（GAP-ROUND2 §3）：无障碍合并朗读（片名 + 信息行 + 已看状态）。
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Self.accessibilityText(for: item))
    }

    /// P-d 无障碍文案：片名 + metaLine + 已看状态（VoiceOver / tvOS 朗读）。
    private static func accessibilityText(for item: EmbyItem) -> String {
        var text = item.name
        if !item.metaLine.isEmpty { text += "，\(item.metaLine)" }
        if item.userData?.played == true { text += "，已观看" }
        return text
    }

    /// 海报 + 角标/进度覆盖层（各组件独立条件，缺省即隐藏）。
    private var posterWithBadge: some View {
        poster
            .overlay(alignment: .bottomTrailing) { ratingBadge }
            .overlay(alignment: .topTrailing) { playedBadge }
            .overlay(alignment: .bottom) { progressBar }
    }

    /// 评分角标（设置关闭或无评分时隐藏）。
    @ViewBuilder
    private var ratingBadge: some View {
        if settings.ratingBadgeEnabled,
           let rating = item.communityRating, rating > 0 {
            Text(String(format: "★ %.1f", rating))
                .font(.caption2.bold())
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(Color.black.opacity(0.6)))
                .foregroundStyle(.yellow)
                .padding(4)
        }
    }

    /// 已看角标（G3：UserData.Played）。
    @ViewBuilder
    private var playedBadge: some View {
        if item.userData?.played == true {
            Image(systemName: "checkmark.circle.fill")
                .font(.headline)
                .foregroundStyle(.green)
                .padding(4)
                .background(Circle().fill(Color.black.opacity(0.55)))
                .padding(4)
                .accessibilityLabel("已观看")
        }
    }

    /// 在播进度条（G3：底部绿色；已看或无进度时隐藏）。
    @ViewBuilder
    private var progressBar: some View {
        if let fraction = playbackFraction, fraction > 0.001, fraction < 0.999 {
            GeometryReader { geo in
                ZStack(alignment: .bottomLeading) {
                    Color.black.opacity(0.35)
                    Color.green.frame(width: geo.size.width * fraction)
                }
                .frame(height: 3)
            }
            .allowsHitTesting(false)
            .clipShape(Capsule())
        }
    }

    /// 在播比例：已看 = 1；否则 playbackPositionTicks / runTimeTicks。
    private var playbackFraction: Double? {
        if item.userData?.played == true { return 1 }
        guard let position = item.userData?.playbackPositionTicks, position > 0,
              let runtime = item.runTimeTicks, runtime > 0 else { return nil }
        return min(1, Double(position) / Double(runtime))
    }

    @ViewBuilder
    private var poster: some View {
        if let url = client?.itemImageURL(itemID: item.id, maxWidth: 300) {
            CachedPosterImage(url: url)
        } else {
            ZStack {
                Rectangle().fill(Color.gray.opacity(0.2))
                Image(systemName: "photo")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// 横向海报行（标题 + 横向滑动 Poster 列表，点按跳目标详情）。
struct HorizontalPosterRow<Destination: View>: View {
    let title: String
    let items: [EmbyItem]
    let client: EmbyClient?
    /// G8：是否展示栏目标题（carouselHideFirstRowTitle 开启时首行隐藏，
    /// strings.xml: history_titl_tip）。默认展示，既有调用方零改动。
    var showsTitle: Bool = true
    @ViewBuilder let destination: (EmbyItem) -> Destination

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsTitle {
                SectionHeader(title: title)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(items) { item in
                        NavigationLink {
                            destination(item)
                        } label: {
                            PosterCell(item: item, client: client, posterWidth: 110)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 2)
            }
        }
        .padding(.horizontal)
    }
}
