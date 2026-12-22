import Foundation

// MARK: - 购买服务（定制点 1：保留协议，方便以后换回 StoreKit）

struct PurchaseProduct: Identifiable, Equatable {
    var id: String
    var title: String
    var priceDisplay: String
}

/// Android 版 Google Play 商品 ID 集合（对齐保留）。
enum PurchaseProductID {
    static let monthly = "afusekt_monthly"
    static let yearly = "afusekt_yearly"
    static let lifetime = "afusekt_lifetime"
    static let lifetimePro = "afusekt_lifetime_pro"
    static let lifetimeProUpgrade = "afusekt_lifetime_pro_upgrade"

    static let all: [String] = [monthly, yearly, lifetime, lifetimePro, lifetimeProUpgrade]
}

protocol PurchaseService {
    var products: [PurchaseProduct] { get }
    func purchase(_ productID: String) async throws
    func restorePurchases() async throws
}

/// 定制点 1 的实现：本地解锁，不走 StoreKit / Google Play。
/// purchase/restore 一律直接置 permanentPro = true。
/// 以后要接回 StoreKit，只需再写一个 StoreKitPurchaseService 并替换注入。
final class LocalUnlockPurchaseService: PurchaseService {
    private let entitlements: EntitlementStore

    init(entitlements: EntitlementStore = .shared) {
        self.entitlements = entitlements
    }

    var products: [PurchaseProduct] {
        let suffix = entitlements.isPro ? "已解锁" : "含于永久 PRO"
        return [
            PurchaseProduct(id: PurchaseProductID.monthly, title: "月度会员", priceDisplay: suffix),
            PurchaseProduct(id: PurchaseProductID.yearly, title: "年度会员", priceDisplay: suffix),
            PurchaseProduct(id: PurchaseProductID.lifetime, title: "永久会员", priceDisplay: suffix),
            PurchaseProduct(id: PurchaseProductID.lifetimePro, title: "永久 PRO", priceDisplay: suffix),
            PurchaseProduct(id: PurchaseProductID.lifetimeProUpgrade, title: "永久 PRO 升级", priceDisplay: suffix),
        ]
    }

    func purchase(_ productID: String) async throws {
        guard PurchaseProductID.all.contains(productID) else {
            throw EmbyError.transport("未知商品：\(productID)")
        }
        entitlements.setPermanentPro(true)
    }

    func restorePurchases() async throws {
        entitlements.setPermanentPro(true)
    }
}
