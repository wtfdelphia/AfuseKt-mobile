import Foundation

// MARK: - 下载队列（Phase B §5）

/// 下载任务状态（对应原版「下载列表」语义）。
enum DownloadState: String, Codable {
    case waiting
    case running
    case paused
    case completed
    case failed

    var displayName: String {
        switch self {
        case .waiting: return "等待中"
        case .running: return "正在下载"
        case .paused: return "已暂停"
        case .completed: return "已完成"
        case .failed: return "失败"
        }
    }
}

/// 一条下载任务（App Group JSON 持久化；delegate 恢复后按 url 对账）。
struct DownloadTaskRecord: Codable, Identifiable, Equatable {
    var id: UUID
    var itemID: String
    var name: String
    var url: URL
    var fileName: String
    var state: DownloadState
    var progress: Double
    /// 完成后落盘路径（Application Support/downloads/<fileName>）。
    var savedPath: String?

    init(id: UUID = UUID(),
         itemID: String,
         name: String,
         url: URL,
         fileName: String,
         state: DownloadState = .waiting,
         progress: Double = 0,
         savedPath: String? = nil) {
        self.id = id
        self.itemID = itemID
        self.name = name
        self.url = url
        self.fileName = fileName
        self.state = state
        self.progress = progress
        self.savedPath = savedPath
    }
}

/// DownloadManager：URLSession background + delegate 回主线程；
/// - 状态机：等待 / 进行中 / 完成 / 失败 / 暂停（suspend）；取消、重试、删除；
/// - 持久化：App Group JSON（afusekt.downloads.tasks）；
/// - 完成文件存 App Group 容器 Application Support/downloads（tvOS 端可读同一目录）；
/// - delegate 恢复：background session 自动重投递任务；init 时 getTasksWithCompletionHandler 对账。
///
/// 注：不加 @MainActor——URLSessionDelegate 协议方法要求非隔离调用，
/// delegateQueue 固定 .main，所有 @Published 更新天然在主线程。
final class DownloadManager: ObservableObject, URLSessionDownloadDelegate {
    static let shared = DownloadManager()

    static let sessionIdentifier = "com.attempt.afusekt.downloads"

    private let defaults: UserDefaults
    private let session: URLSession
    private static let tasksKey = "afusekt.downloads.tasks"
    private static let lock = NSLock()

    /// 全部下载任务（新在前）。
    @Published private(set) var tasks: [DownloadTaskRecord] = []

    /// 进行中的 URLSessionDownloadTask（按 record.id 匹配；后台恢复时可能为 nil）。
    private var liveTasks: [UUID: URLSessionDownloadTask] = [:]

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        self.tasks = (Self.decode(from: store)) ?? []
        // 对账：background session 恢复后把仍存活的 downloadTask 接回。
        session.getTasksWithCompletionHandler { dataTasks, _, _ in
            Self.lock.lock()
            let live = Dictionary(uniqueKeysWithValues: dataTasks.compactMap { task -> (UUID, URLSessionDownloadTask)? in
                guard let idString = task.taskDescription, let id = UUID(uuidString: idString) else { return nil }
                return (id, task)
            })
            Self.lock.unlock()
            DispatchQueue.main.async {
                Self.lock.lock()
                self.liveTasks = live
                Self.lock.unlock()
            }
        }
    }

    /// 完成文件目录：App Group 容器 /Application Support/downloads（不存在则创建）。
    static var downloadsDirectory: URL {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: EmbyLANWriteBridge.appGroupID)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Application Support/downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: 入队与控制

    /// 入队（同 itemID 已有未删除任务时跳过；completed 重新下载）。
    @discardableResult
    func enqueue(itemID: String, name: String, url: URL) -> DownloadTaskRecord? {
        if let existing = tasks.first(where: { $0.itemID == itemID && $0.state != .completed }) {
            return existing
        }
        if var completed = tasks.first(where: { $0.itemID == itemID }),
           completed.state == .completed {
            // 重新下载：重置状态。
            tasks.removeAll { $0.id == completed.id }
        }
        let safeName = name.replacingOccurrences(of: "/", with: "_")
        let record = DownloadTaskRecord(itemID: itemID,
                                        name: name,
                                        url: url,
                                        fileName: "\(itemID)-\(safeName).m3u8.mp4")
        tasks.insert(record, at: 0)
        persist()
        let task = session.downloadTask(with: url)
        task.taskDescription = record.id.uuidString
        liveTasks[record.id] = task
        task.resume()
        return record
    }

    /// 暂停（进行中任务 suspend；恢复用 retry）。
    func pause(_ record: DownloadTaskRecord) {
        updateState(record.id) { task, snapshot in
            task?.suspend()
            snapshot.state = .paused
        }
    }

    /// 恢复 / 重试。
    func retry(_ record: DownloadTaskRecord) {
        guard var snapshot = tasks.first(where: { $0.id == record.id }) else { return }
        snapshot.state = .waiting
        snapshot.progress = 0
        apply(snapshot)
        if let task = liveTasks[record.id] {
            task.resume()
        } else {
            // 后台恢复丢失句柄：按 url 重新发起。
            let task = session.downloadTask(with: record.url)
            task.taskDescription = record.id.uuidString
            liveTasks[record.id] = task
            task.resume()
        }
    }

    /// 取消（进行中的直接 cancel；其余按删除处理）。
    func cancel(_ record: DownloadTaskRecord) {
        if let task = liveTasks[record.id] {
            task.cancel()
            liveTasks[record.id] = nil
        }
        updateState(record.id) { _, snapshot in
            snapshot.state = .paused
            snapshot.progress = 0
        }
    }

    /// 删除记录（顺带删完成文件）。
    func remove(_ record: DownloadTaskRecord) {
        liveTasks[record.id]?.cancel()
        liveTasks[record.id] = nil
        if let path = record.savedPath {
            try? FileManager.default.removeItem(atPath: path)
        }
        tasks.removeAll { $0.id == record.id }
        persist()
    }

    // MARK: URLSessionDownloadDelegate（delegateQueue = .main）

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0,
              let id = taskRecordID(downloadTask) else { return }
        let fraction = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        updateState(id) { _, snapshot in
            snapshot.state = .running
            snapshot.progress = fraction
        }
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        guard let id = taskRecordID(downloadTask),
              var snapshot = tasks.first(where: { $0.id == id }) else { return }
        let destination = Self.downloadsDirectory.appendingPathComponent(snapshot.fileName)
        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            snapshot.state = .completed
            snapshot.progress = 1
            snapshot.savedPath = destination.path
        } catch {
            snapshot.state = .failed
        }
        liveTasks[id] = nil
        apply(snapshot)
    }

    func urlSession(_ session: URLSession,
                    downloadTask: URLSessionDownloadTask,
                    didCompleteWithError error: Error?) {
        guard let id = taskRecordID(downloadTask) else { return }
        // didFinishDownloadingTo 已处理成功路径；这里只兜错误。
        if let error, tasks.first(where: { $0.id == id })?.state != .completed {
            updateState(id) { _, snapshot in
                snapshot.state = .failed
            }
        }
        liveTasks[id] = nil
    }

    // MARK: 内部

    private func taskRecordID(_ task: URLSessionDownloadTask) -> UUID? {
        guard let idString = task.taskDescription else { return nil }
        return UUID(uuidString: idString)
    }

    private func updateState(_ id: UUID, _ mutate: (URLSessionDownloadTask?, inout DownloadTaskRecord) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        var snapshot = tasks[index]
        mutate(liveTasks[id], &snapshot)
        tasks[index] = snapshot
        persist()
    }

    private func apply(_ record: DownloadTaskRecord) {
        guard let index = tasks.firstIndex(where: { $0.id == record.id }) else { return }
        tasks[index] = record
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(tasks) {
            defaults.set(data, forKey: Self.tasksKey)
        }
    }

    private static func decode(from defaults: UserDefaults) -> [DownloadTaskRecord]? {
        guard let data = defaults.data(forKey: tasksKey) else { return nil }
        return try? JSONDecoder().decode([DownloadTaskRecord].self, from: data)
    }
}
