import Foundation
import Combine

// MARK: - ASS 覆盖模式（设置对齐：字幕）

/// 默认 ASS 覆盖模式（strings.xml: default_ass_override）。
enum AssOverrideMode: String, CaseIterable, Identifiable {
    case auto
    case force
    case strip

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .auto: return "auto（字幕自带样式）"
        case .force: return "force（使用所选字体）"
        case .strip: return "strip（仅保留文本）"
        }
    }
}

// MARK: - 用户偏好设置（Core/Settings 层）

/// 用户偏好设置（Phase B 起改为 App Group 持久化：iOS/tvOS 两端共享）。
/// 服务器连接信息在 EmbyServerConfig / ServerManager / EmbyLANWriteBridge；这里只放 UI 行为偏好。
/// 兼容：旧版本写在 UserDefaults.standard 的三项（skipIntro 等）在 App Group 缺键时回读一次。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults: UserDefaults

    private enum Keys {
        static let skipIntro = "afusekt.settings.skipIntro"
        static let autoDiscovery = "afusekt.settings.autoDiscovery"
        static let preferHTTPS = "afusekt.settings.preferHTTPS"
        // Phase B —— 播放器
        static let defaultPlaybackRate = "afusekt.settings.defaultPlaybackRate"
        static let autoNextEpisode = "afusekt.settings.autoNextEpisode"
        static let promptPlayFromStart = "afusekt.settings.promptPlayFromStart"
        static let backgroundPlayback = "afusekt.settings.backgroundPlayback"
        static let screenshotEnabled = "afusekt.settings.screenshotEnabled"
        // Phase B —— 字幕
        static let subtitleSize = "afusekt.settings.subtitleSize"
        static let subtitleDelay = "afusekt.settings.subtitleDelay"
        static let subtitleMemoryEnabled = "afusekt.settings.subtitleMemoryEnabled"
        static let assOverrideMode = "afusekt.settings.assOverrideMode"
        // Phase B —— 弹幕
        static let danmakuEnabled = "afusekt.settings.danmakuEnabled"
        static let danmakuSpeed = "afusekt.settings.danmakuSpeed"
        static let danmakuSize = "afusekt.settings.danmakuSize"
        static let danmakuOpacity = "afusekt.settings.danmakuOpacity"
        static let danmakuShowTop = "afusekt.settings.danmakuShowTop"
        static let danmakuBlockWords = "afusekt.settings.danmakuBlockWords"
        // Phase B —— 外观 / 资源库 / 网络
        static let glassUIEnabled = "afusekt.settings.glassUIEnabled"
        static let libraryGridLayout = "afusekt.settings.libraryGridLayout"
        static let ratingBadgeEnabled = "afusekt.settings.ratingBadgeEnabled"
        static let preferArtwork = "afusekt.settings.preferArtwork"
        static let ignoredCertificateHosts = "afusekt.settings.ignoredCertificateHosts"
        // Phase C —— 在线字幕 / TMDB / Trakt
        static let onlineSubtitleEnabled = "afusekt.settings.onlineSubtitleEnabled"
        static let assrtToken = "afusekt.settings.assrtToken"
        static let openSubtitlesApiKey = "afusekt.settings.openSubtitlesApiKey"
        static let shooterToken = "afusekt.settings.shooterToken"
        static let tmdbApiKey = "afusekt.settings.tmdbApiKey"
        static let useTmdbHome = "afusekt.settings.useTmdbHome"
        static let homeCarouselSource = "afusekt.settings.homeCarouselSource"
        static let traktAccessToken = "afusekt.settings.traktAccessToken"
        static let traktCalendarEnabled = "afusekt.settings.traktCalendarEnabled"
    }

    /// 片头片尾跳过（PRO 功能之一，默认开）。
    @Published var skipIntroEnabled: Bool {
        didSet { defaults.set(skipIntroEnabled, forKey: Keys.skipIntro) }
    }

    /// 服务器发现优先走局域网 mDNS（找不到时手动 IP 兜底）。
    @Published var preferLANDiscovery: Bool {
        didSet { defaults.set(preferLANDiscovery, forKey: Keys.autoDiscovery) }
    }

    /// 新连接默认使用 HTTPS。
    @Published var preferHTTPS: Bool {
        didSet { defaults.set(preferHTTPS, forKey: Keys.preferHTTPS) }
    }

    // MARK: 播放器（Phase B）

    /// 默认倍速（0.5 / 0.75 / 1.0 / 1.25 / 1.5 / 2.0）。
    @Published var defaultPlaybackRate: Double {
        didSet { defaults.set(defaultPlaybackRate, forKey: Keys.defaultPlaybackRate) }
    }

    /// 自动播放下一集（strings.xml: auto_next）。
    @Published var autoNextEpisode: Bool {
        didSet { defaults.set(autoNextEpisode, forKey: Keys.autoNextEpisode) }
    }

    /// 上次播放接近结尾时询问是否从头播放（strings.xml: resume_near_end_prompt_tip）。
    @Published var promptPlayFromStart: Bool {
        didSet { defaults.set(promptPlayFromStart, forKey: Keys.promptPlayFromStart) }
    }

    /// 后台播放：返回桌面继续播放（strings.xml: setting_play_background_tip）。
    @Published var backgroundPlayback: Bool {
        didSet { defaults.set(backgroundPlayback, forKey: Keys.backgroundPlayback) }
    }

    /// 播放器截图开关。
    @Published var screenshotEnabled: Bool {
        didSet { defaults.set(screenshotEnabled, forKey: Keys.screenshotEnabled) }
    }

    // MARK: 字幕（Phase B）

    /// 默认字幕大小倍率（strings.xml: default_subtitle_size）。
    @Published var subtitleSize: Double {
        didSet { defaults.set(subtitleSize, forKey: Keys.subtitleSize) }
    }

    /// 默认字幕延迟（秒，正延后负提前；strings.xml: danmaku_delay 同语义）。
    @Published var subtitleDelay: Double {
        didSet { defaults.set(subtitleDelay, forKey: Keys.subtitleDelay) }
    }

    /// 字幕记忆（影片/季维度，见 SubtitleMemoryStore）。
    @Published var subtitleMemoryEnabled: Bool {
        didSet { defaults.set(subtitleMemoryEnabled, forKey: Keys.subtitleMemoryEnabled) }
    }

    /// 默认 ASS 覆盖模式。
    @Published var assOverrideMode: AssOverrideMode {
        didSet { defaults.set(assOverrideMode.rawValue, forKey: Keys.assOverrideMode) }
    }

    // MARK: 弹幕（Phase B）

    /// 弹幕总开关（tvOS 默认关，iOS 默认开）。
    @Published var danmakuEnabled: Bool {
        didSet { defaults.set(danmakuEnabled, forKey: Keys.danmakuEnabled) }
    }

    /// 弹幕速度倍率。
    @Published var danmakuSpeed: Double {
        didSet { defaults.set(danmakuSpeed, forKey: Keys.danmakuSpeed) }
    }

    /// 弹幕大小倍率。
    @Published var danmakuSize: Double {
        didSet { defaults.set(danmakuSize, forKey: Keys.danmakuSize) }
    }

    /// 弹幕透明度（0–1）。
    @Published var danmakuOpacity: Double {
        didSet { defaults.set(danmakuOpacity, forKey: Keys.danmakuOpacity) }
    }

    /// 显示顶部弹幕。
    @Published var danmakuShowTop: Bool {
        didSet { defaults.set(danmakuShowTop, forKey: Keys.danmakuShowTop) }
    }

    /// 弹幕屏蔽词（逗号分隔，本地匹配）。
    @Published var danmakuBlockWords: String {
        didSet { defaults.set(danmakuBlockWords, forKey: Keys.danmakuBlockWords) }
    }

    // MARK: 外观 / 资源库 / 网络（Phase B）

    /// 玻璃 UI 容器开关（GlassContainer 是否启用毛玻璃）。
    @Published var glassUIEnabled: Bool {
        didSet { defaults.set(glassUIEnabled, forKey: Keys.glassUIEnabled) }
    }

    /// 资源库默认网格布局（false = 列表）。
    @Published var libraryGridLayout: Bool {
        didSet { defaults.set(libraryGridLayout, forKey: Keys.libraryGridLayout) }
    }

    /// 封面评分标识开关（PosterCell 角标）。
    @Published var ratingBadgeEnabled: Bool {
        didSet { defaults.set(ratingBadgeEnabled, forKey: Keys.ratingBadgeEnabled) }
    }

    /// 优先展示艺术图（strings.xml: fan_art_first；接入点见 LibraryView/PosterCell 注释）。
    @Published var preferArtwork: Bool {
        didSet { defaults.set(preferArtwork, forKey: Keys.preferArtwork) }
    }

    /// APP 全局忽略 HTTPS 证书域名（逗号分隔；strings.xml: app_ignored_certificate_hosts）。
    /// EmbyClient 接入点：当前仅存设置（自定义 URLSession _challenge 待接）。
    @Published var ignoredCertificateHosts: String {
        didSet { defaults.set(ignoredCertificateHosts, forKey: Keys.ignoredCertificateHosts) }
    }

    // MARK: 在线字幕（Phase C C3）

    /// 在线字幕总开关（详情页 / 播放器「在线字幕」入口用）。
    @Published var onlineSubtitleEnabled: Bool {
        didSet { defaults.set(onlineSubtitleEnabled, forKey: Keys.onlineSubtitleEnabled) }
    }

    /// assrt.net token（免 key 可用；配置后走完整搜索/下载，strings.xml: assrt_attribution）。
    @Published var assrtToken: String {
        didSet { defaults.set(assrtToken, forKey: Keys.assrtToken) }
    }

    /// OpenSubtitles API key（strings.xml: online_subtitle_login_required 语义）。
    @Published var openSubtitlesApiKey: String {
        didSet { defaults.set(openSubtitlesApiKey, forKey: Keys.openSubtitlesApiKey) }
    }

    /// 射手网 API 密钥（strings.xml: assrt_token_error「射手网 API 密钥无效」）。
    @Published var shooterToken: String {
        didSet { defaults.set(shooterToken, forKey: Keys.shooterToken) }
    }

    // MARK: TMDB（Phase C C4）

    /// TMDB API key（v3 key 或 read token）。
    @Published var tmdbApiKey: String {
        didSet { defaults.set(tmdbApiKey, forKey: Keys.tmdbApiKey) }
    }

    /// TMDB 首页开关（strings.xml: use_tmdb_home_tip「开启后首页将展示 TMDB 热门内容」）。
    @Published var useTmdbHome: Bool {
        didSet { defaults.set(useTmdbHome, forKey: Keys.useTmdbHome) }
    }

    /// 首页轮播数据源（媒体库 / TMDB；「选择后次日生效」简化为即时）。
    @Published var homeCarouselSource: HomeCarouselSource {
        didSet { defaults.set(homeCarouselSource.rawValue, forKey: Keys.homeCarouselSource) }
    }

    // MARK: Trakt（Phase C C5）

    /// Trakt access token（设备码激活后写入；空 = 未登录）。
    @Published var traktAccessToken: String {
        didSet { defaults.set(traktAccessToken, forKey: Keys.traktAccessToken) }
    }

    /// Trakt 追剧日历（与聚合历史互斥语义，strings.xml:
    /// aggregate_history_navigation_tip「与 Trakt 追剧日历互斥」；默认开）。
    @Published var traktCalendarEnabled: Bool {
        didSet { defaults.set(traktCalendarEnabled, forKey: Keys.traktCalendarEnabled) }
    }

    init(defaults: UserDefaults? = nil) {
        let suite = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = suite

        self.skipIntroEnabled = Self.bool(Keys.skipIntro, in: suite, fallback: true)
        self.preferLANDiscovery = Self.bool(Keys.autoDiscovery, in: suite, fallback: true)
        self.preferHTTPS = Self.bool(Keys.preferHTTPS, in: suite, fallback: false)

        self.defaultPlaybackRate = Self.double(Keys.defaultPlaybackRate, in: suite, fallback: 1.0)
        self.autoNextEpisode = Self.bool(Keys.autoNextEpisode, in: suite, fallback: true)
        self.promptPlayFromStart = Self.bool(Keys.promptPlayFromStart, in: suite, fallback: true)
        self.backgroundPlayback = Self.bool(Keys.backgroundPlayback, in: suite, fallback: true)
        self.screenshotEnabled = Self.bool(Keys.screenshotEnabled, in: suite, fallback: true)

        self.subtitleSize = Self.double(Keys.subtitleSize, in: suite, fallback: 1.0)
        self.subtitleDelay = Self.double(Keys.subtitleDelay, in: suite, fallback: 0)
        self.subtitleMemoryEnabled = Self.bool(Keys.subtitleMemoryEnabled, in: suite, fallback: true)
        if let raw = Self.string(Keys.assOverrideMode, in: suite),
           let mode = AssOverrideMode(rawValue: raw) {
            self.assOverrideMode = mode
        } else {
            self.assOverrideMode = .auto
        }

        #if os(tvOS)
        // 弹幕：tvOS 默认关闭（Phase B 验收说明）。
        self.danmakuEnabled = Self.bool(Keys.danmakuEnabled, in: suite, fallback: false)
        #else
        self.danmakuEnabled = Self.bool(Keys.danmakuEnabled, in: suite, fallback: true)
        #endif
        self.danmakuSpeed = Self.double(Keys.danmakuSpeed, in: suite, fallback: 1.0)
        self.danmakuSize = Self.double(Keys.danmakuSize, in: suite, fallback: 1.0)
        self.danmakuOpacity = Self.double(Keys.danmakuOpacity, in: suite, fallback: 1.0)
        self.danmakuShowTop = Self.bool(Keys.danmakuShowTop, in: suite, fallback: false)
        self.danmakuBlockWords = Self.string(Keys.danmakuBlockWords, in: suite) ?? ""

        self.glassUIEnabled = Self.bool(Keys.glassUIEnabled, in: suite, fallback: true)
        self.libraryGridLayout = Self.bool(Keys.libraryGridLayout, in: suite, fallback: true)
        self.ratingBadgeEnabled = Self.bool(Keys.ratingBadgeEnabled, in: suite, fallback: true)
        self.preferArtwork = Self.bool(Keys.preferArtwork, in: suite, fallback: false)
        self.ignoredCertificateHosts = Self.string(Keys.ignoredCertificateHosts, in: suite) ?? ""

        self.onlineSubtitleEnabled = Self.bool(Keys.onlineSubtitleEnabled, in: suite, fallback: true)
        self.assrtToken = Self.string(Keys.assrtToken, in: suite) ?? ""
        self.openSubtitlesApiKey = Self.string(Keys.openSubtitlesApiKey, in: suite) ?? ""
        self.shooterToken = Self.string(Keys.shooterToken, in: suite) ?? ""
        self.tmdbApiKey = Self.string(Keys.tmdbApiKey, in: suite) ?? ""
        self.useTmdbHome = Self.bool(Keys.useTmdbHome, in: suite, fallback: false)
        if let raw = Self.string(Keys.homeCarouselSource, in: suite),
           let source = HomeCarouselSource(rawValue: raw) {
            self.homeCarouselSource = source
        } else {
            self.homeCarouselSource = .mediaServer
        }
        self.traktAccessToken = Self.string(Keys.traktAccessToken, in: suite) ?? ""
        self.traktCalendarEnabled = Self.bool(Keys.traktCalendarEnabled, in: suite, fallback: true)
    }

    // MARK: 读取兼容（App Group 缺键时回读旧版 .standard）

    private static func bool(_ key: String, in suite: UserDefaults, fallback: Bool) -> Bool {
        if let value = suite.object(forKey: key) as? Bool { return value }
        return (UserDefaults.standard.object(forKey: key) as? Bool) ?? fallback
    }

    private static func double(_ key: String, in suite: UserDefaults, fallback: Double) -> Double {
        if let value = suite.object(forKey: key) as? Double { return value }
        if let value = UserDefaults.standard.object(forKey: key) as? Double { return value }
        return fallback
    }

    private static func string(_ key: String, in suite: UserDefaults) -> String? {
        suite.string(forKey: key) ?? UserDefaults.standard.string(forKey: key)
    }
}

// MARK: - 首页轮播数据源（Phase C C4）

/// 轮播数据源类型（strings.xml: popular_banner_type_tip「当选择TMDB为轮播数据源时…」；
/// 「选择后次日生效」简化为即时生效）。「本地库」与「媒体库」当前共用实现，留枚举位。
enum HomeCarouselSource: String, CaseIterable, Identifiable, Codable {
    case mediaServer
    case tmdb
    case localLibrary

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mediaServer: return "媒体库"
        case .tmdb: return "TMDB"
        case .localLibrary: return "本地库"
        }
    }
}

// MARK: - 字幕记忆（影片 / 季维度）

/// 字幕记忆存储：App Group JSON，按「记忆键」（影片/集本体 id；单集归入所属剧集 id）保存
/// 字幕轨 / 大小 / 延迟。开启 subtitleMemoryEnabled 后播放器优先读这里（strings.xml:
/// default_subtitle_size_tip「开启字幕记忆后，影片或季已保存的大小优先」）。
final class SubtitleMemoryStore {
    static let shared = SubtitleMemoryStore()

    struct Memory: Codable {
        var trackID: String?
        var size: Double?
        var delay: Double?
    }

    private let defaults: UserDefaults
    private static let prefix = "afusekt.subtitle.memory."

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
    }

    /// 记忆键：单集用所属剧集 id（季维度记忆），其余用条目自身 id。
    static func memoryKey(for item: EmbyItem) -> String {
        if item.type == "Episode", let seriesID = item.seriesID, !seriesID.isEmpty {
            return seriesID
        }
        return item.id
    }

    func memory(forKey key: String) -> Memory? {
        guard let data = defaults.data(forKey: Self.prefix + key) else { return nil }
        return try? JSONDecoder().decode(Memory.self, from: data)
    }

    func save(_ memory: Memory, forKey key: String) {
        if let data = try? JSONEncoder().encode(memory) {
            defaults.set(data, forKey: Self.prefix + key)
        }
    }
}
