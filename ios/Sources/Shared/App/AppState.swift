import Foundation
import Combine

/// 全局应用状态（iOS/tvOS 共用）。
@MainActor
final class AppState: ObservableObject {
    /// 当前 Emby 服务器配置；持久化在 App Group（group.com.attempt.afusekt），tvOS 端可读。
    @Published var serverConfig: EmbyServerConfig?

    /// 多服务器管理（Phase A）：列表 / 当前选择持久化在 App Group。
    let serverManager: ServerManager

    /// 凭据失效标志（三轮返工 #2）：EmbyClient 非登录请求收到 401 时置 true，
    /// RootTabView 顶部出「凭据失效，请重新登录」提示条。
    @Published var needsRelogin = false

    /// 内容源管理（Phase C C2）：Alist / WebDAV 配置持久化在 App Group。
    let contentSources: ContentSourceManager

    let entitlements: EntitlementStore
    let bridge: EmbyLANWriteBridge
    let purchaseService: PurchaseService
    let telemetry: Telemetry
    /// 官方账号服务（https://www.attemptd.work）；tvOS 上默认跳过登录。
    let accountService: OfficialAccountService

    /// ServerManager 订阅（当前服务器变化 → 同步 serverConfig）。
    private var cancellables = Set<AnyCancellable>()

    var isServerConfigured: Bool {
        serverConfig?.hasCredentials ?? false
    }

    var featureFlags: FeatureFlags {
        FeatureFlags(isPro: entitlements.isPro)
    }

    init() {
        self.entitlements = .shared
        self.bridge = .shared
        self.purchaseService = LocalUnlockPurchaseService(entitlements: .shared)
        self.telemetry = NullTelemetry()
        self.accountService = AccountServiceFactory.makeDefault()
        self.serverManager = .shared
        self.contentSources = .shared
        // 从 App Group 读取共享配置：iOS 端上次登录的服务器，tvOS 端直接可用。
        self.serverConfig = bridge.loadServerConfig()
        // 多服务器：当前服务器变化（新增 / 编辑 / 切换 / 删除）时同步 serverConfig；
        // WriteBridge 的写回由 ServerManager 内部完成（tvOS 端读取路径不变）。
        self.serverManager.$currentServer
            .removeDuplicates()
            .sink { [weak self] config in
                self?.serverConfig = config
            }
            .store(in: &self.cancellables)
    }

    func configure(_ config: EmbyServerConfig) {
        // 写路径统一（审核返工 #5）：token 入 Keychain、bridge 写回都发生在
        // ServerManager 内部（persist）；serverConfig 经 $currentServer 订阅更新。
        serverManager.add(config)
        telemetry.screenView("library")
        telemetry.logEvent("server_configured", parameters: ["host": config.host])
    }

    /// 切换当前服务器（多服务器管理）。
    func setCurrentServer(id: UUID) {
        serverManager.setCurrent(id: id)
    }

    /// 删除一台服务器（当前服务器被删时自动回退）。
    func removeServer(_ config: EmbyServerConfig) {
        serverManager.remove(config)
    }

    func makeClient() -> EmbyClient? {
        serverConfig.map { config in
            let client = EmbyClient(config: config)
            // 三轮返工 #2：401 → needsRelogin（client 为非隔离类，
            // @Published 写入统一回主线程）。
            client.onUnauthorized = { [weak self] in
                guard let self else { return }
                DispatchQueue.main.async { self.needsRelogin = true }
            }
            return client
        }
    }
}
