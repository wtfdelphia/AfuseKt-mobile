import Foundation

/// 资源库同步（对应 Android 版「TV 端资源库仅能通过移动端同步」的定制版实现）：
/// iOS 端把 Emby 条目写进 App Group 缓存；tvOS 端（无官方账号登录）直接读缓存，
/// 也可以在拿到共享的服务器配置后自行向 Emby 刷新。
@MainActor
final class LibrarySyncService: ObservableObject {
    @Published private(set) var lastSyncDate: Date?
    @Published private(set) var cachedItemCount: Int
    @Published private(set) var isSyncing = false

    private let bridge: EmbyLANWriteBridge

    init(bridge: EmbyLANWriteBridge? = nil) {
        self.bridge = bridge ?? EmbyLANWriteBridge.shared
        self.cachedItemCount = bridge.loadLibraryCache().count
        self.lastSyncDate = UserDefaults.standard.object(forKey: Self.lastSyncKey) as? Date
    }

    private static let lastSyncKey = "afusekt.library.lastSyncDate"

    /// 从 Emby 拉取首页条目并写入 App Group 缓存（iOS 端调用）。
    @discardableResult
    func syncFromEmby() async throws -> Int {
        guard let config = bridge.serverConfig else { throw EmbyError.noConfig }
        isSyncing = true
        defer { isSyncing = false }

        let client = EmbyClient(config: config)
        let items = try await client.fetchHomeItems()
        bridge.saveLibraryCache(items)
        cachedItemCount = items.count

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        let synced = await bridge.perform(.librarySync,
                                          itemName: config.name,
                                          detail: "同步 \(items.count) 个条目（\(formatter.string(from: Date()))）")
        _ = synced
        if synced {
            lastSyncDate = Date()
            UserDefaults.standard.set(lastSyncDate, forKey: Self.lastSyncKey)
        }
        return items.count
    }

    /// tvOS 端：缓存为空时用共享配置直接刷新一次。
    @discardableResult
    func ensureCache() async -> Int {
        if !bridge.loadLibraryCache().isEmpty {
            cachedItemCount = bridge.loadLibraryCache().count
            return cachedItemCount
        }
        return (try? await syncFromEmby()) ?? 0
    }
}
