import Foundation

// MARK: - 本地播放记录（Phase A §3-3「继续观看」）

/// 一条本地播放记录（条目快照 + 最近观看时间），App Group 持久化。
struct LocalWatchRecord: Codable, Identifiable {
    var id: String { itemID }
    var itemID: String
    var itemName: String
    var type: String?
    var productionYear: Int?
    var lastWatched: Date
}

/// 播放记录存储（App Group 共享）：
/// PlayerView 播放开始时记录；首页「继续观看」与服务端 Resume 合并展示。
final class WatchHistoryStore: ObservableObject {
    static let shared = WatchHistoryStore()

    private let defaults: UserDefaults
    private static let key = "afusekt.watch.history"
    private static let limit = 100

    /// 播放记录（新在前）。
    @Published private(set) var records: [LocalWatchRecord] = []

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        self.records = (Self.decode(from: store) ?? []).sorted { $0.lastWatched > $1.lastWatched }
    }

    /// 记录一次播放（同 id 去重、刷新最近观看时间）。
    func record(item: EmbyItem) {
        var updated = records.filter { $0.itemID != item.id }
        updated.insert(LocalWatchRecord(itemID: item.id,
                                        itemName: item.name,
                                        type: item.type,
                                        productionYear: item.productionYear,
                                        lastWatched: Date()), at: 0)
        if updated.count > Self.limit {
            updated = Array(updated.prefix(Self.limit))
        }
        records = updated
        Self.encode(updated, to: defaults)
    }

    func clear() {
        records = []
        Self.encode(records, to: defaults)
    }

    private static func encode(_ records: [LocalWatchRecord], to defaults: UserDefaults) {
        if let data = try? JSONEncoder().encode(records) {
            defaults.set(data, forKey: key)
        }
    }

    private static func decode(from defaults: UserDefaults) -> [LocalWatchRecord]? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode([LocalWatchRecord].self, from: data)
    }
}
