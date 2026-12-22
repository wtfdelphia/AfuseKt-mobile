import Foundation

/// 定制点 1：功能开关中心。
/// Android 版设置项数据模型带 isPro 布尔门控；本定制版全部读取
/// EntitlementStore.isPro（默认永久 PRO），逐项放行。
struct FeatureFlags {
    var isPro: Bool

    /// 聚合搜索（PRO）
    var aggregatedSearch: Bool { isPro }
    /// 播放器高级设置（PRO）
    var playerAdvancedSettings: Bool { isPro }
    /// 片头片尾跳过（PRO）
    var introSkip: Bool { isPro }
    /// 多服务版本（PRO）
    var multiServiceVersions: Bool { isPro }
    /// TV 端使用权（PRO）
    var tvUsageRights: Bool { isPro }

    /// 所有 PRO 开关的展示列表（供 SettingsView 渲染）。
    var proFeatureRows: [(name: String, enabled: Bool)] {
        [
            ("聚合搜索", aggregatedSearch),
            ("播放器高级设置", playerAdvancedSettings),
            ("片头片尾跳过", introSkip),
            ("多服务版本", multiServiceVersions),
            ("TV 端使用权", tvUsageRights),
        ]
    }

    static func current(from entitlements: EntitlementStore = .shared) -> FeatureFlags {
        FeatureFlags(isPro: entitlements.isPro)
    }
}
