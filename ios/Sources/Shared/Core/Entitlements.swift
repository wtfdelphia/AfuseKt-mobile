import Foundation
import Combine

/// 定制点 1：权益存储（对应 Android 版 libnative-lib 的「官方角色 role + Google tier」离线校验）。
/// 本定制版默认 permanentPro = true，所有 isPro 门控直接放行；
/// 结构上保留 PurchaseService 协议（Services/PurchaseService.swift），以后可换回 StoreKit。
final class EntitlementStore: ObservableObject {
    static let shared = EntitlementStore()

    static let permanentProKey = "afusekt.entitlement.permanentPro"

    private let defaults: UserDefaults

    /// 是否已永久解锁 PRO。默认 true（从未写入过该键时视为 true）。
    @Published var permanentPro: Bool {
        didSet { defaults.set(permanentPro, forKey: Self.permanentProKey) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.permanentPro = (defaults.object(forKey: Self.permanentProKey) as? Bool) ?? true
    }

    /// 统一权益入口：相当于 Android 版 Google tier 判定。
    var tier: String { permanentPro ? "pro" : "free" }

    /// 官方角色（Android 版 native 库校验的 role 概念），本定制版恒为官方。
    var officialRoles: [String] { ["official"] }

    var isPro: Bool { permanentPro }

    func setPermanentPro(_ value: Bool) {
        permanentPro = value
    }
}
