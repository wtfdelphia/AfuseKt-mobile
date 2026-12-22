import Foundation
import Combine

/// 定制点 4：EmbyLANWriteBridge —— iOS → Emby 服务器局域网写入桥。
///
/// 通过 App Group（group.com.attempt.afusekt）共享：
/// - Emby 服务器配置（tvOS 端读到同一台服务器）；
/// - 「最近写入」记录（WriteLogView 展示，两端各看各的写入历史）；
/// - 资源库缓存（LibrarySyncService 写入，tvOS 端直接读）。
///
/// 所有写操作统一走 perform(...)：执行 + 计时 + 落记录 + 广播。
@MainActor
final class EmbyLANWriteBridge: ObservableObject {
    static let shared = EmbyLANWriteBridge()
    /// 非隔离常量：@MainActor 类的静态成员被大量非隔离上下文引用
    /// （Swift 6 模式下 isolated 访问会报错；String 字面量天然 Sendable）。
    nonisolated static let appGroupID = "group.com.attempt.afusekt"

    private static let recordsLimit = 200

    private let defaults: UserDefaults

    private enum Keys {
        static let serverConfig = "afusekt.bridge.serverConfig"
        static let writeRecords = "afusekt.bridge.writeRecords"
        static let libraryCache = "afusekt.bridge.libraryCache"
    }

    /// 共享的 Emby 服务器配置（iOS 写入，tvOS 读取）。
    @Published private(set) var serverConfig: EmbyServerConfig?
    /// 最近写入记录（新在前）。
    @Published private(set) var writeRecords: [WriteRecord] = []
    /// 资源库缓存（LibrarySyncService 用）。
    @Published private(set) var libraryCache: [EmbyItem] = []
    /// 当前进行中的写入数（WriteLogView 顶部展示）。
    @Published private(set) var pendingWrites = 0

    init(defaults: UserDefaults? = nil) {
        // 无 App Group（如单元测试/预览）时退回 standard。
        let store = defaults ?? UserDefaults(suiteName: Self.appGroupID) ?? .standard
        self.defaults = store
        self.serverConfig = Self.decode(EmbyServerConfig.self, from: store, key: Keys.serverConfig)
        self.writeRecords = Self.decode([WriteRecord].self, from: store, key: Keys.writeRecords) ?? []
        self.libraryCache = Self.decode([EmbyItem].self, from: store, key: Keys.libraryCache) ?? []
    }

    // MARK: 共享服务器配置

    func saveServerConfig(_ config: EmbyServerConfig) {
        serverConfig = config
        Self.encode(config, to: defaults, key: Keys.serverConfig)
    }

    func loadServerConfig() -> EmbyServerConfig? {
        serverConfig
    }

    /// 清空共享单份配置（审核返工 #1：ServerManager 删空最后一台服务器时调用，防复活）。
    func clearServerConfig() {
        serverConfig = nil
        defaults.removeObject(forKey: Keys.serverConfig)
    }

    /// 按「含 token 字段的快照」解码单份配置：
    /// 兼容升级前 JSON（token 在 JSON 里）；新 JSON 无 token 字段时快照 token 为空串。
    func loadServerConfigSnapshot() -> LegacyServerConfigSnapshot? {
        Self.decode(LegacyServerConfigSnapshot.self, from: defaults, key: Keys.serverConfig)
    }

    // MARK: 写入队列

    /// 执行一次写操作并记录结果。body 返回给 tvOS 展示的结果摘要。
    @discardableResult
    func perform(_ kind: WriteRecord.Kind,
                 itemID: String = "",
                 itemName: String = "",
                 _ body: () async throws -> String) async -> Bool {
        pendingWrites += 1
        defer { pendingWrites -= 1 }
        do {
            let detail = try await body()
            appendRecord(WriteRecord(kind: kind, itemID: itemID, itemName: itemName,
                                     detail: detail, success: true))
            return true
        } catch {
            appendRecord(WriteRecord(kind: kind, itemID: itemID, itemName: itemName,
                                     detail: error.localizedDescription, success: false))
            return false
        }
    }

    func appendRecord(_ record: WriteRecord) {
        writeRecords.insert(record, at: 0)
        if writeRecords.count > Self.recordsLimit {
            writeRecords.removeLast(writeRecords.count - Self.recordsLimit)
        }
        Self.encode(writeRecords, to: defaults, key: Keys.writeRecords)
    }

    func clearWriteRecords() {
        writeRecords = []
        Self.encode(writeRecords, to: defaults, key: Keys.writeRecords)
    }

    // MARK: 资源库缓存（LibrarySyncService 用）

    func saveLibraryCache(_ items: [EmbyItem]) {
        libraryCache = items
        Self.encode(items, to: defaults, key: Keys.libraryCache)
    }

    func loadLibraryCache() -> [EmbyItem] {
        libraryCache
    }

    // MARK: 编解码

    private static func encode<T: Encodable>(_ value: T, to defaults: UserDefaults, key: String) {
        if let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        }
    }

    private static func decode<T: Decodable>(_ type: T.Type, from defaults: UserDefaults, key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}
