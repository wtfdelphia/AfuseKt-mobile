import SwiftUI
import AVKit

/// 主题视频背景（batch3 G17）：首页背景循环静音视频（AVPlayerLayer）。
/// - urlString 空 / 非法 / 加载失败 → 无背景（静态深色，退化即语义）；
/// - 播放结束 seek 回零循环；isMuted = true（静音）；
/// - iOS only（HomeView 在 iOS 目录；tvOS 静态背景不受影响）。
struct ThemeVideoBackground: UIViewRepresentable {
    let urlString: String

    func makeUIView(context: Context) -> LoopingVideoUIView {
        let view = LoopingVideoUIView()
        view.load(urlString: urlString)
        return view
    }

    func updateUIView(_ uiView: LoopingVideoUIView, context: Context) {
        uiView.load(urlString: urlString)
    }
}

/// AVPlayerLayer 承载视图（sublayer 方案，避免 layerClass 与 SwiftUI 布局打架）。
final class LoopingVideoUIView: UIView {
    private let playerLayer = AVPlayerLayer()
    private var player: AVPlayer?
    private var currentURLString = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        playerLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        playerLayer.videoGravity = .resizeAspectFill
        layer.addSublayer(playerLayer)
    }

    /// 加载 URL（同串跳过；空串清空播放器）。
    func load(urlString: String) {
        let trimmed = urlString.trimmingCharacters(in: .whitespaces)
        guard trimmed != currentURLString else { return }
        currentURLString = trimmed
        player?.pause()
        player = nil
        playerLayer.player = nil
        guard let url = URL(string: trimmed),
              url.scheme == "http" || url.scheme == "https" else { return }
        let item = AVPlayerItem(url: url)
        let newPlayer = AVPlayer(playerItem: item)
        newPlayer.isMuted = true
        newPlayer.actionAtItemEnd = .none
        player = newPlayer
        playerLayer.player = newPlayer
        NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main) { [weak self, weak item] _ in
                item?.seek(to: .zero, completionHandler: nil)
                self?.player?.play()
            }
        newPlayer.play()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        playerLayer.frame = bounds
    }

    deinit {
        player?.pause()
    }
}
