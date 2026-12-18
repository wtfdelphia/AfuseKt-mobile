import Foundation

// MARK: - 本地播放记录（首页「继续观看」数据源之一）

/// 一条本地播放记录（条目快照 + 最近观看时间），App Group 持久化。
struct LocalWatchRecord: Codable, Identifiable {
    var id: String { itemID }
    var itemID: String
    var itemName: String
    var type: String?
    var productionYear: Int?
    /// 记录时所属服务器（serverID.uuidString）。
    /// nil = serverID 改造之前的旧记录（一次性归入当前服务器，见 adoptLegacyRecords）。
    var serverID: String?
    /// 最近观看位置（秒；Phase B 续播记忆）。旧记录缺键解码为 nil。
    var positionSeconds: Double?
    var lastWatched: Date
}

/// 播放记录存储（App Group 共享）：
/// PlayerView 播放开始时记录；首页「继续观看」按当前服务器过滤后与服务端 Resume 合并展示。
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

    /// 记录一次播放（同 id 去重、刷新最近观看时间、绑定当前服务器）。
    func record(item: EmbyItem, serverID: String? = nil) {
        var updated = records.filter { $0.itemID != item.id }
        updated.insert(LocalWatchRecord(itemID: item.id,
                                        itemName: item.name,
                                        type: item.type,
                                        productionYear: item.productionYear,
                                        serverID: serverID,
                                        positionSeconds: nil,
                                        lastWatched: Date()), at: 0)
        if updated.count > Self.limit {
            updated = Array(updated.prefix(Self.limit))
        }
        records = updated
        Self.encode(updated, to: defaults)
    }

    /// 更新观看位置（播放器定时上报时调用；续播记忆数据源）。
    func updatePosition(itemID: String, serverID: String?, seconds: Double) {
        var updated = false
        let newRecords = records.map { record -> LocalWatchRecord in
            guard record.itemID == itemID,
                  (record.serverID == nil && serverID == nil) || record.serverID == serverID,
                  seconds > 0 else { return record }
            updated = true
            var modified = record
            modified.positionSeconds = seconds
            return modified
        }
        guard updated else { return }
        records = newRecords
        Self.encode(records, to: defaults)
    }

    /// 最近观看位置（秒）；无记录返回 nil。
    func position(itemID: String, serverID: String?) -> Double? {
        records.first { record in
            record.itemID == itemID &&
            ((record.serverID == nil && serverID == nil) || record.serverID == serverID)
        }?.positionSeconds
    }

    /// 旧记录（serverID == nil）一次性迁移：归入当前服务器。
    /// 选「归入」而非「丢弃」：单服务器用户升级后不应清空全部历史（审核返工说明）。
    func adoptLegacyRecords(serverID: String) {
        guard records.contains(where: { $0.serverID == nil }) else { return }
        records = records.map { record in
            guard record.serverID == nil else { return record }
            var updated = record
            updated.serverID = serverID
            return updated
        }
        Self.encode(records, to: defaults)
    }

    /// 当前服务器的观看记录（新在前）；serverID 为 nil 时返回全部（无服务器兜底）。
    func records(forServerID serverID: String?) -> [LocalWatchRecord] {
        guard let serverID else {
            return records.sorted { $0.lastWatched > $1.lastWatched }
        }
        return records
            .filter { $0.serverID == serverID }
            .sorted { $0.lastWatched > $1.lastWatched }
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
