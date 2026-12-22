import Foundation
import Combine
#if os(iOS)
import UIKit
#endif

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

// MARK: - 播放器选择与地址模式（batch2 G5）

/// 当前播放器（strings.xml: select_play「当前播放器」/ select_play_tip「选择适合你的播放器」）。
/// embedded = 内建 AVPlayer；其余为「使用第三方播放器」
/// （strings.xml: go_other_player / setting_third_party_player_tip「默认使用第三方播放器，无播放记录」）。
enum PlayerChoice: String, CaseIterable, Identifiable {
    case embedded
    case vlc
    case infuse
    case system

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .embedded: return "内建（AVPlayer）"
        case .vlc: return "VLC"
        case .infuse: return "Infuse"
        case .system: return "系统播放器"
        }
    }
}

/// 播放地址模式（strings.xml: guangya_original_quality「原画」）。
/// original = 原文件直出（Videos/{id}/stream?static=true，服务器不转码）；
/// transcode = HLS 转码流（Videos/{id}/master.m3u8）。
enum StreamAddressMode: String, CaseIterable, Identifiable {
    case original
    case transcode

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .original: return "原画（直出）"
        case .transcode: return "转码（HLS）"
        }
    }
}

// MARK: - 首页形态（batch2 G8）

/// 首页形态（PLAN G8；strings.xml: home_banner「首页轮播」/
/// home_banner_tip「打开后首页将呈现新的样式，推荐轮播」）。
/// - carousel：推荐轮播（现状：轮播 + 继续观看 + 最近添加）；
/// - mediaLibrary：媒体库首页（按类型分面的横排）；
/// - localLibrary：本地库首页（播放记录展示——G7 本地库未做，退化实现见 HomeView）。
enum HomeMode: String, CaseIterable, Identifiable {
    case carousel
    case mediaLibrary
    case localLibrary

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .carousel: return "推荐轮播"
        case .mediaLibrary: return "媒体库首页"
        case .localLibrary: return "本地库首页（播放记录）"
        }
    }
}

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
        // B+C 返工 #9：Trakt OAuth 应用凭据（用户自己注册后填入）
        static let traktClientID = "afusekt.settings.traktClientID"
        static let traktClientSecret = "afusekt.settings.traktClientSecret"
        // B+C 返工 #10：refresh token 属敏感项，入 Keychain
        static let traktRefreshToken = "afusekt.settings.traktRefreshToken"
        // batch2 G5 —— 播放器选择 / 地址模式
        static let preferredPlayer = "afusekt.settings.preferredPlayer"
        static let streamAddressMode = "afusekt.settings.streamAddressMode"
        // batch2 G8 —— 首页形态 / 轮播细配
        static let homeMode = "afusekt.settings.homeMode"
        static let carouselShowOverview = "afusekt.settings.carouselShowOverview"
        static let carouselHideFirstRowTitle = "afusekt.settings.carouselHideFirstRowTitle"
        static let carouselLowerQuality = "afusekt.settings.carouselLowerQuality"
        // batch2 G9 —— 导航 / 启动配置
        static let hiddenTabs = "afusekt.settings.hiddenTabs"
        static let launchTab = "afusekt.settings.launchTab"
        // batch2 G6 —— 云同步
        static let lastCloudSync = "afusekt.settings.lastCloudSync"
        // batch3 G17 —— 应用图标 / 主题视频
        static let appIconName = "afusekt.settings.appIconName"
        static let themeVideoURL = "afusekt.settings.themeVideoURL"
        // batch4 G16 —— Trakt 推送 / 评分
        static let traktSyncEnabled = "afusekt.settings.traktSyncEnabled"
        static let traktRatingSyncEnabled = "afusekt.settings.traktRatingSyncEnabled"
        // batch4 G14 —— 在线弹幕 API
        static let danmakuAPIs = "afusekt.settings.danmakuAPIs"
        // batch4b-0 —— N1 片头片尾时长 / N2 外部评分 / N3 首选字幕语言
        static let introSeconds = "afusekt.settings.introSeconds"
        static let outroSeconds = "afusekt.settings.outroSeconds"
        static let showExternalRatings = "afusekt.settings.showExternalRatings"
        static let defaultSubtitleLanguage = "afusekt.settings.defaultSubtitleLanguage"
    }

    /// 片头片尾跳过（PRO 功能之一，默认开）。
    @Published var skipIntroEnabled: Bool {
        didSet { defaults.set(skipIntroEnabled, forKey: Keys.skipIntro) }
    }

    /// 跳过片头时长（秒；GAP-ROUND2 N1。strings.xml: video_start_time「跳过片头时长」，
    /// 默认 30——与原硬编码一致；0 = 禁用跳转）。
    @Published var introSeconds: Double {
        didSet { defaults.set(introSeconds, forKey: Keys.introSeconds) }
    }

    /// 跳过片尾时长（秒；N1。strings.xml: video_end_time「跳过片尾时长」，默认 10——
    /// 片尾提示条/自动下一集的剩余阈值，替代原硬编码 15 秒）。
    @Published var outroSeconds: Double {
        didSet { defaults.set(outroSeconds, forKey: Keys.outroSeconds) }
    }

    /// 详情页展示平台评分（N2；strings.xml: detail_show_external_ratings
    /// 「详情页展示平台评分」。TMDB + Trakt 两源，取不到整行隐藏；默认开）。
    @Published var showExternalRatings: Bool {
        didSet { defaults.set(showExternalRatings, forKey: Keys.showExternalRatings) }
    }

    /// 首选字幕语言（N3；strings.xml: first_sub_lan / default_subtitle_language_tip
    /// 「选择语言后会在详情页和播放页优先选择匹配字幕」。"" = 自动/沿用现状）。
    @Published var defaultSubtitleLanguage: String {
        didSet { defaults.set(defaultSubtitleLanguage, forKey: Keys.defaultSubtitleLanguage) }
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

    /// 当前播放器（G5；tvOS 恒走内建——PlayerView.isExternalPlayer 在 tvOS 恒 false）。
    @Published var preferredPlayer: PlayerChoice {
        didSet { defaults.set(preferredPlayer.rawValue, forKey: Keys.preferredPlayer) }
    }

    /// 播放地址模式（G5；双端生效——tvOS 无外部播放器，仅地址模式生效）。
    @Published var streamAddressMode: StreamAddressMode {
        didSet { defaults.set(streamAddressMode.rawValue, forKey: Keys.streamAddressMode) }
    }

    /// 首页形态（G8；仅 iOS HomeView 消费——tvOS 首页是 TVHomeView）。
    @Published var homeMode: HomeMode {
        didSet { defaults.set(homeMode.rawValue, forKey: Keys.homeMode) }
    }

    /// 轮播展示介绍（strings.xml: banner_show_overview_tip「关闭后，轮播将不展示影视简介」）。
    @Published var carouselShowOverview: Bool {
        didSet { defaults.set(carouselShowOverview, forKey: Keys.carouselShowOverview) }
    }

    /// 隐藏首栏目标题（strings.xml: history_titl_tip「打开轮播后关闭首个栏目标题达到更简洁」）。
    @Published var carouselHideFirstRowTitle: Bool {
        didSet { defaults.set(carouselHideFirstRowTitle, forKey: Keys.carouselHideFirstRowTitle) }
    }

    /// 降低轮播画质（strings.xml: banner_lower_quality_tip「为提升性能降低首页轮播图清晰度」）。
    @Published var carouselLowerQuality: Bool {
        didSet { defaults.set(carouselLowerQuality, forKey: Keys.carouselLowerQuality) }
    }

    /// 隐藏的底栏 tab key 列表（G9；strings.xml: app_home_config「APP导航配置」/
    /// app_home_config_tip「配置APP的底部导航栏目」。首页与设置恒显——RootTabView 保证）。
    @Published var hiddenTabs: [String] {
        didSet { defaults.set(hiddenTabs.joined(separator: ","), forKey: Keys.hiddenTabs) }
    }

    /// 启动首页 tab key（G9；首屏落点跟随。杀进程重进生效——TabView 初始 selection）。
    @Published var launchTab: String {
        didSet { defaults.set(launchTab, forKey: Keys.launchTab) }
    }

    /// 上次云同步时间（G6；设置页「云同步」分节展示，nil = 从未同步）。
    @Published var lastCloudSync: Date? {
        didSet {
            if let lastCloudSync {
                defaults.set(lastCloudSync, forKey: Keys.lastCloudSync)
            } else {
                defaults.removeObject(forKey: Keys.lastCloudSync)
            }
        }
    }

    /// 应用图标（G17）："" = 默认；"AppIconDark" / "AppIconGold" = 备选图标
    /// （Resources/ 下 PNG + Info.plist CFBundleAlternateIcons；tvOS 无切换 API，落空）。
    @Published var appIconName: String {
        didSet {
            defaults.set(appIconName, forKey: Keys.appIconName)
            Self.applyIcon(appIconName)
        }
    }

    /// 主题视频 URL（G17；iOS 首页背景循环静音视频，空 = 无背景）。
    @Published var themeVideoURL: String {
        didSet { defaults.set(themeVideoURL, forKey: Keys.themeVideoURL) }
    }

    /// 切换应用图标（G17；iOS only——setAlternateIconName 失败静默，
    /// 如图标名未注册回退默认）。
    static func applyIcon(_ name: String) {
        #if os(iOS)
        UIApplication.shared.setAlternateIconName(name.isEmpty ? nil : name) { _ in }
        #endif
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

    /// 弹幕 API 列表（batch4 G14）：数组序 = 优先级
    /// （strings.xml: danmaku_api_tip「优先级为第一个，可长按修改排序」）。
    /// JSON 存 App Group UserDefaults；编辑器见 DanmakuAPIEditorView。
    @Published var danmakuAPIs: [DanmakuAPISource] {
        didSet {
            if let data = try? JSONEncoder().encode(danmakuAPIs) {
                defaults.set(data, forKey: Keys.danmakuAPIs)
            }
        }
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
        // 返工 #10：敏感项写共享 Keychain（UserDefaults 不再落明文）。
        didSet { Self.persistSecret(assrtToken, forKey: Keys.assrtToken) }
    }

    /// OpenSubtitles API key（strings.xml: online_subtitle_login_required 语义）。
    @Published var openSubtitlesApiKey: String {
        // 返工 #10：敏感项写共享 Keychain（UserDefaults 不再落明文）。
        didSet { Self.persistSecret(openSubtitlesApiKey, forKey: Keys.openSubtitlesApiKey) }
    }

    /// 射手网 API 密钥（strings.xml: assrt_token_error「射手网 API 密钥无效」）。
    @Published var shooterToken: String {
        // 返工 #10：敏感项写共享 Keychain（UserDefaults 不再落明文）。
        didSet { Self.persistSecret(shooterToken, forKey: Keys.shooterToken) }
    }

    // MARK: TMDB（Phase C C4）

    /// TMDB API key（v3 key 或 read token）。
    @Published var tmdbApiKey: String {
        // 返工 #10：敏感项写共享 Keychain（UserDefaults 不再落明文）。
        didSet { Self.persistSecret(tmdbApiKey, forKey: Keys.tmdbApiKey) }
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
        // 返工 #10：敏感项写共享 Keychain（UserDefaults 不再落明文）。
        didSet { Self.persistSecret(traktAccessToken, forKey: Keys.traktAccessToken) }
    }

    /// Trakt 追剧日历（与聚合历史互斥语义，strings.xml:
    /// aggregate_history_navigation_tip「与 Trakt 追剧日历互斥」；默认开）。
    @Published var traktCalendarEnabled: Bool {
        didSet { defaults.set(traktCalendarEnabled, forKey: Keys.traktCalendarEnabled) }
    }

    /// Trakt OAuth client id（返工 #9：用户自行注册 trakt.tv/api/apps 后填入；
    /// 未填时设备码登录按钮禁用）。
    @Published var traktClientID: String {
        didSet { defaults.set(traktClientID, forKey: Keys.traktClientID) }
    }

    /// Trakt OAuth client secret（同上；公开仓库不放默认值）。
    /// 三轮返工 #3：secret 属敏感项，与 access token 同形态走 Keychain；
    /// clientID 非敏感留 UserDefaults。
    @Published var traktClientSecret: String {
        didSet { Self.persistSecret(traktClientSecret, forKey: Keys.traktClientSecret) }
    }

    /// Trakt refresh token（设备码激活后随 access token 一起入 Keychain；
    /// 刷新流留 Phase D）。
    @Published var traktRefreshToken: String {
        didSet { Self.persistSecret(traktRefreshToken, forKey: Keys.traktRefreshToken) }
    }

    /// Trakt 历史推送（batch4 G16；strings.xml: vip_feature_sync_trakt
    /// 「Trakt 同步：同步观看历史与播放进度。」）。播放进度 >80% 停止时推送，
    /// 避免误推；默认开。
    @Published var traktSyncEnabled: Bool {
        didSet { defaults.set(traktSyncEnabled, forKey: Keys.traktSyncEnabled) }
    }

    /// Trakt 评分推送（batch4 G16：/sync/ratings，详情页评分入口）。
    @Published var traktRatingSyncEnabled: Bool {
        didSet { defaults.set(traktRatingSyncEnabled, forKey: Keys.traktRatingSyncEnabled) }
    }

    init(defaults: UserDefaults? = nil) {
        let suite = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = suite

        self.skipIntroEnabled = Self.bool(Keys.skipIntro, in: suite, fallback: true)
        self.introSeconds = Self.double(Keys.introSeconds, in: suite, fallback: 30)
        self.outroSeconds = Self.double(Keys.outroSeconds, in: suite, fallback: 10)
        self.showExternalRatings = Self.bool(Keys.showExternalRatings, in: suite, fallback: true)
        self.defaultSubtitleLanguage = Self.string(Keys.defaultSubtitleLanguage, in: suite) ?? ""
        self.preferLANDiscovery = Self.bool(Keys.autoDiscovery, in: suite, fallback: true)
        self.preferHTTPS = Self.bool(Keys.preferHTTPS, in: suite, fallback: false)

        self.defaultPlaybackRate = Self.double(Keys.defaultPlaybackRate, in: suite, fallback: 1.0)
        self.autoNextEpisode = Self.bool(Keys.autoNextEpisode, in: suite, fallback: true)
        self.promptPlayFromStart = Self.bool(Keys.promptPlayFromStart, in: suite, fallback: true)
        self.backgroundPlayback = Self.bool(Keys.backgroundPlayback, in: suite, fallback: true)
        self.screenshotEnabled = Self.bool(Keys.screenshotEnabled, in: suite, fallback: true)
        // G5：默认内建播放器 + 转码（HLS）地址——与升级前行为一致。
        if let raw = Self.string(Keys.preferredPlayer, in: suite),
           let choice = PlayerChoice(rawValue: raw) {
            self.preferredPlayer = choice
        } else {
            self.preferredPlayer = .embedded
        }
        if let raw = Self.string(Keys.streamAddressMode, in: suite),
           let mode = StreamAddressMode(rawValue: raw) {
            self.streamAddressMode = mode
        } else {
            self.streamAddressMode = .transcode
        }
        // G8：默认推荐轮播（现状形态）。
        if let raw = Self.string(Keys.homeMode, in: suite),
           let mode = HomeMode(rawValue: raw) {
            self.homeMode = mode
        } else {
            self.homeMode = .carousel
        }
        self.carouselShowOverview = Self.bool(Keys.carouselShowOverview, in: suite, fallback: true)
        self.carouselHideFirstRowTitle = Self.bool(Keys.carouselHideFirstRowTitle, in: suite, fallback: false)
        self.carouselLowerQuality = Self.bool(Keys.carouselLowerQuality, in: suite, fallback: false)
        // G9：导航配置（hiddenTabs 存 CSV；launchTab 默认首页）。
        self.hiddenTabs = (Self.string(Keys.hiddenTabs, in: suite) ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        self.launchTab = Self.string(Keys.launchTab, in: suite) ?? "home"
        self.lastCloudSync = suite.object(forKey: Keys.lastCloudSync) as? Date
        // G17：图标 / 主题视频（只落键，不主动切图标——启动时系统已按上次注册名显示）。
        self.appIconName = Self.string(Keys.appIconName, in: suite) ?? ""
        self.themeVideoURL = Self.string(Keys.themeVideoURL, in: suite) ?? ""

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
        self.useTmdbHome = Self.bool(Keys.useTmdbHome, in: suite, fallback: false)
        if let raw = Self.string(Keys.homeCarouselSource, in: suite),
           let source = HomeCarouselSource(rawValue: raw) {
            self.homeCarouselSource = source
        } else {
            self.homeCarouselSource = .mediaServer
        }
        self.traktCalendarEnabled = Self.bool(Keys.traktCalendarEnabled, in: suite, fallback: true)
        self.traktSyncEnabled = Self.bool(Keys.traktSyncEnabled, in: suite, fallback: true)
        self.traktRatingSyncEnabled = Self.bool(Keys.traktRatingSyncEnabled, in: suite, fallback: true)
        // G14：弹幕 API 列表存 JSON Data（缺键 = 空列表）。
        if let data = suite.data(forKey: Keys.danmakuAPIs),
           let sources = try? JSONDecoder().decode([DanmakuAPISource].self, from: data) {
            self.danmakuAPIs = sources
        } else {
            self.danmakuAPIs = []
        }
        // 三轮返工 #3：clientID 非敏感，留 UserDefaults。
        self.traktClientID = Self.string(Keys.traktClientID, in: suite) ?? ""

        // 返工 #10：敏感项从 Keychain 读；缺失时回读旧 UserDefaults 键
        // 一次性迁移（迁移后即写入 Keychain）。静态实现——init 两阶段初始化
        // 要求全部属性就位后才能用 self 调实例方法。
        self.assrtToken = Self.loadSecret(Keys.assrtToken, in: suite)
        self.openSubtitlesApiKey = Self.loadSecret(Keys.openSubtitlesApiKey, in: suite)
        self.shooterToken = Self.loadSecret(Keys.shooterToken, in: suite)
        self.tmdbApiKey = Self.loadSecret(Keys.tmdbApiKey, in: suite)
        self.traktClientSecret = Self.loadSecret(Keys.traktClientSecret, in: suite)
        self.traktAccessToken = Self.loadSecret(Keys.traktAccessToken, in: suite)
        self.traktRefreshToken = Self.loadSecret(Keys.traktRefreshToken, in: suite)
    }

    // MARK: 敏感项 Keychain 读写（返工 #10）

    /// 读敏感设置：Keychain 优先；缺失时回读旧 UserDefaults 键并迁移入 Keychain。
    private static func loadSecret(_ key: String, in suite: UserDefaults) -> String {
        if let value = SecretStore.shared.get(service: SecretStore.Service.settings, account: key) {
            return value
        }
        if let legacy = Self.string(key, in: suite) {
            // 三轮返工 #1：只有写入成功才删旧明文键——
            // 写失败保留旧值，下次启动再迁。
            if SecretStore.shared.set(legacy, service: SecretStore.Service.settings, account: key) {
                suite.removeObject(forKey: key)
            }
            return legacy
        }
        return ""
    }

    /// 写敏感设置：只进 Keychain（UserDefaults 不落明文）。
    private static func persistSecret(_ value: String, forKey key: String) {
        if value.isEmpty {
            SecretStore.shared.remove(service: SecretStore.Service.settings, account: key)
        } else {
            SecretStore.shared.set(value, service: SecretStore.Service.settings, account: key)
        }
    }

    // MARK: 云同步快照（batch2 G6）

    /// 导出配置快照：全部非敏感 published 键按字符串表导出。
    /// 敏感项（assrt/OpenSubtitles/射手/TMDB key、Trakt token/secret）
    /// 只存本地 Keychain，不进云端（PLAN G6 语义）。
    func exportSettingsSnapshot() -> Data {
        var values: [String: String] = [:]
        values[Keys.skipIntro] = String(skipIntroEnabled)
        values[Keys.autoDiscovery] = String(preferLANDiscovery)
        values[Keys.preferHTTPS] = String(preferHTTPS)
        values[Keys.defaultPlaybackRate] = String(defaultPlaybackRate)
        values[Keys.autoNextEpisode] = String(autoNextEpisode)
        values[Keys.introSeconds] = String(introSeconds)
        values[Keys.outroSeconds] = String(outroSeconds)
        values[Keys.showExternalRatings] = String(showExternalRatings)
        values[Keys.defaultSubtitleLanguage] = defaultSubtitleLanguage
        values[Keys.promptPlayFromStart] = String(promptPlayFromStart)
        values[Keys.backgroundPlayback] = String(backgroundPlayback)
        values[Keys.screenshotEnabled] = String(screenshotEnabled)
        values[Keys.preferredPlayer] = preferredPlayer.rawValue
        values[Keys.streamAddressMode] = streamAddressMode.rawValue
        values[Keys.homeMode] = homeMode.rawValue
        values[Keys.carouselShowOverview] = String(carouselShowOverview)
        values[Keys.carouselHideFirstRowTitle] = String(carouselHideFirstRowTitle)
        values[Keys.carouselLowerQuality] = String(carouselLowerQuality)
        values[Keys.hiddenTabs] = hiddenTabs.joined(separator: ",")
        values[Keys.launchTab] = launchTab
        values[Keys.subtitleSize] = String(subtitleSize)
        values[Keys.subtitleDelay] = String(subtitleDelay)
        values[Keys.subtitleMemoryEnabled] = String(subtitleMemoryEnabled)
        values[Keys.assOverrideMode] = assOverrideMode.rawValue
        values[Keys.danmakuEnabled] = String(danmakuEnabled)
        values[Keys.danmakuSpeed] = String(danmakuSpeed)
        values[Keys.danmakuSize] = String(danmakuSize)
        values[Keys.danmakuOpacity] = String(danmakuOpacity)
        values[Keys.danmakuShowTop] = String(danmakuShowTop)
        values[Keys.danmakuBlockWords] = danmakuBlockWords
        values[Keys.glassUIEnabled] = String(glassUIEnabled)
        values[Keys.libraryGridLayout] = String(libraryGridLayout)
        values[Keys.ratingBadgeEnabled] = String(ratingBadgeEnabled)
        values[Keys.preferArtwork] = String(preferArtwork)
        values[Keys.ignoredCertificateHosts] = ignoredCertificateHosts
        values[Keys.onlineSubtitleEnabled] = String(onlineSubtitleEnabled)
        values[Keys.useTmdbHome] = String(useTmdbHome)
        values[Keys.homeCarouselSource] = homeCarouselSource.rawValue
        values[Keys.traktCalendarEnabled] = String(traktCalendarEnabled)
        values[Keys.traktSyncEnabled] = String(traktSyncEnabled)
        values[Keys.traktRatingSyncEnabled] = String(traktRatingSyncEnabled)
        if let data = try? JSONEncoder().encode(danmakuAPIs),
           let json = String(data: data, encoding: .utf8) {
            values[Keys.danmakuAPIs] = json
        }
        values[Keys.traktClientID] = traktClientID
        return (try? JSONEncoder().encode(AppSettingsSnapshot(values: values))) ?? Data()
    }

    /// 导入配置快照（合并语义：快照缺键保留本机值；枚举解码失败回退）。
    func importSettingsSnapshot(_ data: Data) throws {
        guard let snapshot = try? JSONDecoder().decode(AppSettingsSnapshot.self, from: data) else {
            throw EmbyError.decoding("云端配置快照无效")
        }
        let values = snapshot.values
        func flag(_ key: String) -> Bool? { values[key].flatMap { Bool($0) } }
        func number(_ key: String) -> Double? { values[key].flatMap { Double($0) } }

        if let v = flag(Keys.skipIntro) { skipIntroEnabled = v }
        if let v = flag(Keys.autoDiscovery) { preferLANDiscovery = v }
        if let v = flag(Keys.preferHTTPS) { preferHTTPS = v }
        if let v = number(Keys.defaultPlaybackRate) { defaultPlaybackRate = v }
        if let v = flag(Keys.autoNextEpisode) { autoNextEpisode = v }
        if let v = number(Keys.introSeconds) { introSeconds = v }
        if let v = number(Keys.outroSeconds) { outroSeconds = v }
        if let v = flag(Keys.showExternalRatings) { showExternalRatings = v }
        if let v = values[Keys.defaultSubtitleLanguage] { defaultSubtitleLanguage = v }
        if let v = flag(Keys.promptPlayFromStart) { promptPlayFromStart = v }
        if let v = flag(Keys.backgroundPlayback) { backgroundPlayback = v }
        if let v = flag(Keys.screenshotEnabled) { screenshotEnabled = v }
        if let v = values[Keys.preferredPlayer].flatMap(PlayerChoice.init(rawValue:)) {
            preferredPlayer = v
        }
        if let v = values[Keys.streamAddressMode].flatMap(StreamAddressMode.init(rawValue:)) {
            streamAddressMode = v
        }
        if let v = values[Keys.homeMode].flatMap(HomeMode.init(rawValue:)) {
            homeMode = v
        }
        if let v = flag(Keys.carouselShowOverview) { carouselShowOverview = v }
        if let v = flag(Keys.carouselHideFirstRowTitle) { carouselHideFirstRowTitle = v }
        if let v = flag(Keys.carouselLowerQuality) { carouselLowerQuality = v }
        if let raw = values[Keys.hiddenTabs] {
            hiddenTabs = raw.split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
        }
        if let v = values[Keys.launchTab], !v.isEmpty { launchTab = v }
        if let v = number(Keys.subtitleSize) { subtitleSize = v }
        if let v = number(Keys.subtitleDelay) { subtitleDelay = v }
        if let v = flag(Keys.subtitleMemoryEnabled) { subtitleMemoryEnabled = v }
        if let v = values[Keys.assOverrideMode].flatMap(AssOverrideMode.init(rawValue:)) {
            assOverrideMode = v
        }
        if let v = flag(Keys.danmakuEnabled) { danmakuEnabled = v }
        if let v = number(Keys.danmakuSpeed) { danmakuSpeed = v }
        if let v = number(Keys.danmakuSize) { danmakuSize = v }
        if let v = number(Keys.danmakuOpacity) { danmakuOpacity = v }
        if let v = flag(Keys.danmakuShowTop) { danmakuShowTop = v }
        if let v = values[Keys.danmakuBlockWords] { danmakuBlockWords = v }
        if let v = flag(Keys.glassUIEnabled) { glassUIEnabled = v }
        if let v = flag(Keys.libraryGridLayout) { libraryGridLayout = v }
        if let v = flag(Keys.ratingBadgeEnabled) { ratingBadgeEnabled = v }
        if let v = flag(Keys.preferArtwork) { preferArtwork = v }
        if let v = values[Keys.ignoredCertificateHosts] { ignoredCertificateHosts = v }
        if let v = flag(Keys.onlineSubtitleEnabled) { onlineSubtitleEnabled = v }
        if let v = flag(Keys.useTmdbHome) { useTmdbHome = v }
        if let v = values[Keys.homeCarouselSource].flatMap(HomeCarouselSource.init(rawValue:)) {
            homeCarouselSource = v
        }
        if let v = flag(Keys.traktCalendarEnabled) { traktCalendarEnabled = v }
        if let v = flag(Keys.traktSyncEnabled) { traktSyncEnabled = v }
        if let v = flag(Keys.traktRatingSyncEnabled) { traktRatingSyncEnabled = v }
        if let raw = values[Keys.danmakuAPIs],
           let data = raw.data(using: .utf8),
           let sources = try? JSONDecoder().decode([DanmakuAPISource].self, from: data) {
            danmakuAPIs = sources
        }
        if let v = values[Keys.traktClientID] { traktClientID = v }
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

// MARK: - 云配置快照模型（batch2 G6）

/// 云配置快照（PLAN G6）：非敏感设置键值表；解码失败由 UI 报错不崩。
struct AppSettingsSnapshot: Codable {
    var values: [String: String]
}

// MARK: - 首页轮播数据源（Phase C C4）

/// 轮播数据源类型（strings.xml: popular_banner_type_tip「当选择TMDB为轮播数据源时…」；
/// 「选择后次日生效」简化为即时生效）。「本地库」与「媒体库」当前共用实现，留枚举位。
enum HomeCarouselSource: String, CaseIterable, Identifiable, Codable {
    case mediaServer
    case tmdb
    /// 本周热门（/trending/all/week；T1 接线 TmdbClient.trendingWeek）。
    case tmdbWeek
    case localLibrary

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mediaServer: return "媒体库"
        case .tmdb: return "TMDB"
        case .tmdbWeek: return "TMDB 本周"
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
