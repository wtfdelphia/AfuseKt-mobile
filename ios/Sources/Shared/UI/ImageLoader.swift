import SwiftUI
import UIKit

// MARK: - 轻量图片加载（Phase A：无 Kingfisher，URLSession + NSCache）

/// ImageLoader：URLSession 异步拉图 + NSCache 内存缓存。
/// 平台差异集中说明：UIImage 在 iOS / tvOS 的 UIKit 中都存在，
/// 故本文件（及 CachedPosterImage）无需 #if 分支即可双端编译。
final class ImageLoader: ObservableObject {
    /// 共享缓存（进程级；所有实例复用）。
    private static let cache = NSCache<NSString, UIImage>()

    private static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 32 * 1024 * 1024, diskCapacity: 0)
        config.requestCachePolicy = .returnCacheDataElseLoad
        return URLSession(configuration: config)
    }()

    @Published var image: UIImage?
    private var loadedURL: URL?

    /// 加载 URL（nil / 相同 URL 重复调用时直接返回，避免重复请求）。
    func load(_ url: URL?) {
        guard let url else { return }
        if url == loadedURL { return }
        let key = url.absoluteString as NSString
        if let cached = Self.cache.object(forKey: key) {
            loadedURL = url
            image = cached
            return
        }
        loadedURL = url
        Self.session.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, let image = UIImage(data: data) else { return }
            Self.cache.setObject(image, forKey: key, cost: 1)
            DispatchQueue.main.async {
                guard let self, self.loadedURL == url else { return }
                self.image = image
            }
        }.resume()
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
struct PosterCell: View {
    let item: EmbyItem
    let client: EmbyClient?
    var posterWidth: CGFloat = 110

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            poster
                .frame(width: posterWidth, height: posterWidth * 1.5)
            Text(item.name)
                .font(.subheadline)
                .lineLimit(1)
            Text(item.metaLine)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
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
    @ViewBuilder let destination: (EmbyItem) -> Destination

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title)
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
