import Foundation
import Combine

/// 全局应用状态（iOS/tvOS 共用）。
@MainActor
final class AppState: ObservableObject {
    /// 当前 Emby 服务器配置；持久化在 App Group（group.com.attempt.afusekt），tvOS 端可读。
    @Published var serverConfig: EmbyServerConfig?

    let entitlements: EntitlementStore
    let bridge: EmbyLANWriteBridge
    let purchaseService: PurchaseService
    let telemetry: Telemetry
    /// 官方账号服务（https://www.attemptd.work）；tvOS 上默认跳过登录。
    let accountService: OfficialAccountService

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
        // 从 App Group 读取共享配置：iOS 端上次登录的服务器，tvOS 端直接可用。
        self.serverConfig = bridge.loadServerConfig()
    }

    func configure(_ config: EmbyServerConfig) {
        serverConfig = config
        bridge.saveServerConfig(config)
        telemetry.screenView("library")
        telemetry.logEvent("server_configured", parameters: ["host": config.host])
    }

    func makeClient() -> EmbyClient? {
        serverConfig.map { EmbyClient(config: $0) }
    }
}
