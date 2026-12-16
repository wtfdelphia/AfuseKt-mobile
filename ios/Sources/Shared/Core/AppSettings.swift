import Foundation
import Combine

/// 用户偏好设置（Core/Settings 层）。
/// 服务器连接信息在 EmbyServerConfig / EmbyLANWriteBridge；这里只放 UI 行为偏好。
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    private let defaults: UserDefaults

    private enum Keys {
        static let skipIntro = "afusekt.settings.skipIntro"
        static let autoDiscovery = "afusekt.settings.autoDiscovery"
        static let preferHTTPS = "afusekt.settings.preferHTTPS"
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

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.skipIntroEnabled = (defaults.object(forKey: Keys.skipIntro) as? Bool) ?? true
        self.preferLANDiscovery = (defaults.object(forKey: Keys.autoDiscovery) as? Bool) ?? true
        self.preferHTTPS = (defaults.object(forKey: Keys.preferHTTPS) as? Bool) ?? false
    }
}
