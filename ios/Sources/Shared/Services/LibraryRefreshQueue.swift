import Foundation
import Combine

// MARK: - 库级刷新（batch4 G18）

/// 刷新模式（LibraryView / DetailView 菜单与模式面板共用）。
enum LibraryRefreshMode: String, CaseIterable, Identifiable {
    case metadata
    case rescan
    case fullRefresh
    case diffDelete

    var id: String { rawValue }

    /// 菜单文案（strings.xml: refresh_meta_info「刷新元数据」/ scan_library「扫描媒体库文件」）。
    var label: String {
        switch self {
        case .metadata: return "刷新元数据"
        case .rescan: return "扫描媒体库文件"
        case .fullRefresh: return "完整刷新"
        case .diffDelete: return "差异删除"
        }
    }

    /// Emby Refresh 端点的 MetadataRefreshMode 参数（映射见 EmbyClient.refreshItem）。
    var metadataRefreshMode: String {
        switch self {
        case .metadata, .fullRefresh, .diffDelete: return "FullRefresh"
        case .rescan: return "RescanAllMetadata"
        }
    }
}

/// 单次刷新任务。**不持久化**（PLAN §4：杀进程丢失可接受——刷新是幂等操作）。
struct LibraryRefreshTask: Identifiable, Equatable {
    let id = UUID()
    var libraryName: String
    var itemID: String
    var mode: LibraryRefreshMode
    /// 入队时的服务器配置快照（token 执行时由 EmbyClient 从 Keychain 回填）。
    var config: EmbyServerConfig
}

/// 库刷新队列（G18）：串行并发 1（防网盘风控）+ 上限 10
/// （strings.xml: folder_refresh_limit「同时刷新过多文件夹容易触发网盘风控…」）。
/// NSObject + ObservableObject（DownloadManager 已验证模式）；@MainActor 保证
/// 变更与发布都在主线程（入队来自视图、回调来自后台 Task）。
@MainActor
final class LibraryRefreshQueue: NSObject, ObservableObject {
    static let shared = LibraryRefreshQueue()

    /// 单次批量上限（folder_refresh_limit 的 %1$d = 10）。
    static let maxBatch = 10

    /// 排队中的任务。
    @Published private(set) var pendingTasks: [LibraryRefreshTask] = []
    /// 当前执行中的任务（nil = 空闲）。
    @Published private(set) var runningTask: LibraryRefreshTask?
    /// 最近一条队列消息（UI toast 展示；folder_refresh_* 文案）。
    @Published var lastMessage: String?

    private var isProcessing = false

    private override init() { super.init() }

    /// 进行中任务总数（LibraryView 角标展示）。
    var activeCount: Int {
        pendingTasks.count + (runningTask == nil ? 0 : 1)
    }

    /// 入队单个任务。去重：同 itemID + mode 的排队任务被替换。
    func enqueue(name: String, itemID: String, mode: LibraryRefreshMode, config: EmbyServerConfig) {
        pendingTasks.removeAll { $0.itemID == itemID && $0.mode == mode }
        guard pendingTasks.count < Self.maxBatch else {
            lastMessage = "同时刷新过多文件夹容易触发网盘风控，每次最多 \(Self.maxBatch) 个。"
            return
        }
        pendingTasks.append(LibraryRefreshTask(libraryName: name,
                                               itemID: itemID,
                                               mode: mode,
                                               config: config))
        // strings.xml: folder_refresh_queued「「%1$s」已加入后台刷新队列」
        lastMessage = "「\(name)」已加入后台刷新队列"
        processNext()
    }

    /// 批量入队（上限 maxBatch，超出截断；folder_refresh_batch_queued 文案）。
    func enqueueBatch(_ targets: [(name: String, itemID: String, mode: LibraryRefreshMode)],
                      config: EmbyServerConfig) {
        var accepted = 0
        for target in targets {
            pendingTasks.removeAll { $0.itemID == target.itemID && $0.mode == target.mode }
            guard pendingTasks.count < Self.maxBatch else { break }
            pendingTasks.append(LibraryRefreshTask(libraryName: target.name,
                                                   itemID: target.itemID,
                                                   mode: target.mode,
                                                   config: config))
            accepted += 1
        }
        guard accepted > 0 else {
            lastMessage = "同时刷新过多文件夹容易触发网盘风控，每次最多 \(Self.maxBatch) 个。"
            return
        }
        // strings.xml: folder_refresh_batch_queued「已为 %1$d 个文件夹安排后台刷新」
        lastMessage = "已为 \(accepted) 个文件夹安排后台刷新"
        processNext()
    }

    /// 移除排队中的任务（不影响执行中任务）。
    func cancel(_ task: LibraryRefreshTask) {
        pendingTasks.removeAll { $0.id == task.id }
    }

    /// 串行推进：空闲且有排队任务时取队首执行。
    private func processNext() {
        guard !isProcessing, let task = pendingTasks.first else { return }
        isProcessing = true
        pendingTasks.removeAll { $0.id == task.id }
        runningTask = task
        let client = EmbyClient(config: task.config)
        Task { [weak self] in
            guard let self else { return }
            do {
                try await client.refreshItem(itemID: task.itemID, mode: task.mode)
                // strings.xml: folder_refresh_finished「文件夹扫描完成」
                self.lastMessage = "文件夹扫描完成"
            } catch let error as EmbyError {
                if case .http(404, _) = error {
                    // 旧服务器可能没有该 Refresh 端点 → 降级提示。
                    self.lastMessage = "刷新端点不受支持（旧服务器），已跳过该项"
                } else {
                    // strings.xml: folder_refresh_failed「文件夹刷新失败」
                    self.lastMessage = "文件夹刷新失败"
                }
            } catch {
                self.lastMessage = "文件夹刷新失败"
            }
            self.runningTask = nil
            self.isProcessing = false
            self.processNext()
        }
    }
}
