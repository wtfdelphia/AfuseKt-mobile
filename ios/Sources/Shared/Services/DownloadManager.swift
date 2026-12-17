import Foundation

// MARK: - 下载队列（Phase B §5；B+C 返工 #1/#2/#4/#5/#7）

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

/// 一条下载任务（App Group JSON 持久化）。
///
/// - 返工 #4：记录**不存 URL**（旧版存了带 api_key 的 m3u8 地址）——
///   只存 itemID + name；重试 / 重新发起时按当前服务器（token 与生效线路）
///   现拼 Emby 原文件地址（Videos/{id}/stream?static=true），api_key 不再落盘；
///   旧 JSON 里的多余 url 键解码时自动忽略。
/// - 返工 #7：resumeData（base64）支持后台会话暂停后续传。
struct DownloadTaskRecord: Codable, Identifiable, Equatable {
    var id: UUID
    var itemID: String
    var name: String
    var fileName: String
    var state: DownloadState
    var progress: Double
    /// 完成后落盘路径（Application Support/downloads/<fileName>）。
    var savedPath: String?
    /// cancel(byProducingResumeData:) 产出的续传数据（base64；仅暂停时非 nil）。
    var resumeDataBase64: String?

    init(id: UUID = UUID(),
         itemID: String,
         name: String,
         fileName: String,
         state: DownloadState = .waiting,
         progress: Double = 0,
         savedPath: String? = nil,
         resumeDataBase64: String? = nil) {
        self.id = id
        self.itemID = itemID
        self.name = name
        self.fileName = fileName
        self.state = state
        self.progress = progress
        self.savedPath = savedPath
        self.resumeDataBase64 = resumeDataBase64
    }
}

/// DownloadManager：URLSession background + delegate 回主线程。
/// - 返工 #1：继承 NSObject（URLSessionDownloadDelegate 约定）；
/// - 返工 #2：session 改 lazy——init 以 self 当 delegate，必须在 super.init()
///   之后创建；会话标识符固定常量（afusekt.downloads），单例保证同 identifier
///   的 background session 只创建一次；
/// - 状态机：等待 / 进行中 / 完成 / 失败 / 暂停（cancel(byProducingResumeData:)）；
///   取消、重试（不清零进度）、删除；
/// - 持久化：App Group JSON（afusekt.downloads.tasks）；
/// - 完成文件存 App Group 容器 Application Support/downloads（tvOS 端可读同一目录）；
/// - 后台系统回调：iOS AppDelegate 保存 completionHandler（返工 #6），
///   urlSessionDidFinishEvents 里回调并置 nil；
/// - delegate 恢复：init 时 getTasksWithCompletionHandler 对账
///   （返工 #5：下载任务是**第三个参数**）。
///
/// 注：不加 @MainActor——URLSessionDelegate 协议方法要求非隔离调用，
/// delegateQueue 固定 .main，所有 @Published 更新天然在主线程；
/// 需要访问 ServerManager（@MainActor）的入队 / 重试单独标 @MainActor。
final class DownloadManager: NSObject, ObservableObject, URLSessionDownloadDelegate {
    static let shared = DownloadManager()

    static let sessionIdentifier = "afusekt.downloads"

    private let defaults: UserDefaults
    private static let tasksKey = "afusekt.downloads.tasks"
    private static let lock = NSLock()

    /// 全部下载任务（新在前）。
    @Published private(set) var tasks: [DownloadTaskRecord] = []

    /// 进行中的 URLSessionDownloadTask（按 record.id 匹配；后台恢复时可能为 nil）。
    private var liveTasks: [UUID: URLSessionDownloadTask] = [:]

    /// iOS 后台会话系统回调（AppDelegate.handleEventsForBackgroundURLSession 注入）。
    var backgroundCompletionHandler: (() -> Void)?

    /// lazy：以 self 作 delegate，须待 super.init() 完成后首次访问才创建（返工 #2）。
    lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        return URLSession(configuration: config, delegate: self, delegateQueue: .main)
    }()

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        super.init()
        self.tasks = (Self.decode(from: store)) ?? []
        // 对账：background session 恢复后把仍存活的 downloadTask 接回（第三个参数）。
        session.getTasksWithCompletionHandler { _, _, downloadTasks in
            Self.lock.lock()
            let live = Dictionary(uniqueKeysWithValues: downloadTasks.compactMap { task -> (UUID, URLSessionDownloadTask)? in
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

    /// 入队（同 itemID 已有未完成任务时跳过；completed 重新下载）。
    /// 下载 URL 现拼（返工 #4）：Emby 原文件流（static=true，不转码直链），
    /// 带当前 token 与生效线路；无服务器配置返回 nil。
    @MainActor
    @discardableResult
    func enqueue(itemID: String, name: String) -> DownloadTaskRecord? {
        guard let url = resolveDownloadURL(itemID: itemID) else { return nil }
        if let existing = tasks.first(where: { $0.itemID == itemID }) {
            guard existing.state == .completed else { return existing }
            var record = existing
            record.name = name
            record.state = .waiting
            record.progress = 0
            record.savedPath = nil
            record.resumeDataBase64 = nil
            apply(record)
            startTask(recordID: record.id, url: url)
            return record
        }
        let record = DownloadTaskRecord(itemID: itemID,
                                        name: name,
                                        fileName: Self.fileName(itemID: itemID, url: url))
        apply(record)
        startTask(recordID: record.id, url: url)
        return record
    }

    /// 暂停（返工 #7）：后台 session 不用 suspend——
    /// cancel(byProducingResumeData:) 存 resumeData（base64 入 JSON），恢复走 retry。
    /// 注：resumeData 回写在 main queue 异步落——cancel 的完成闭包可能同步触发，
    /// 直接嵌套 updateState 会因 inout 快照覆盖而丢数据。
    func pause(_ record: DownloadTaskRecord) {
        guard let index = tasks.firstIndex(where: { $0.id == record.id }) else { return }
        var snapshot = tasks[index]
        snapshot.state = .paused
        tasks[index] = snapshot
        persist()
        liveTasks[record.id]?.cancel(byProducingResumeData: { [weak self] data in
            guard let self, let data else { return }
            DispatchQueue.main.async {
                guard let i = self.tasks.firstIndex(where: { $0.id == record.id }) else { return }
                var resumeSnapshot = self.tasks[i]
                resumeSnapshot.resumeDataBase64 = data.base64EncodedString()
                self.tasks[i] = resumeSnapshot
                self.persist()
            }
        })
    }

    /// 恢复 / 重试（返工 #7）：有 resumeData 时续传且**不清零进度**；
    /// 无句柄也无 resumeData 时按现拼 URL 重新发起。
    @MainActor
    func retry(_ record: DownloadTaskRecord) {
        guard var snapshot = tasks.first(where: { $0.id == record.id }) else { return }
        snapshot.state = .waiting
        apply(snapshot)
        if let task = liveTasks[record.id] {
            task.resume()
            return
        }
        if let resumeDataBase64 = snapshot.resumeDataBase64,
           let data = Data(base64Encoded: resumeDataBase64) {
            let task = session.downloadTask(withResumeData: data)
            task.taskDescription = record.id.uuidString
            liveTasks[record.id] = task
            task.resume()
            return
        }
        guard let url = resolveDownloadURL(itemID: record.itemID) else { return }
        startTask(recordID: record.id, url: url)
    }

    /// 取消（进行中的直接 cancel；resumeData 一并丢弃；其余按删除处理）。
    func cancel(_ record: DownloadTaskRecord) {
        if let task = liveTasks[record.id] {
            task.cancel()
            liveTasks[record.id] = nil
        }
        updateState(record.id) { _, snapshot in
            snapshot.state = .paused
            snapshot.progress = 0
            snapshot.resumeDataBase64 = nil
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
            snapshot.resumeDataBase64 = nil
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
        // 返工 #7：暂停（cancel(byProducingResumeData:)）与主动 cancel 都会带
        // NSURLErrorCancelled——保持既有状态，不覆盖为失败。
        if let error = error as NSError?,
           error.domain == NSURLErrorDomain,
           error.code == NSURLErrorCancelled {
            liveTasks[id] = nil
            return
        }
        // didFinishDownloadingTo 已处理成功路径；这里只兜错误。
        if error != nil, tasks.first(where: { $0.id == id })?.state != .completed {
            updateState(id) { _, snapshot in
                snapshot.state = .failed
            }
        }
        liveTasks[id] = nil
    }

    /// 后台会话系统回调收尾（返工 #6）：回调 AppDelegate 保存的 completionHandler。
    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = backgroundCompletionHandler
        backgroundCompletionHandler = nil
        handler?()
    }

    // MARK: 内部

    /// 下载源地址：当前服务器 → EmbyClient.downloadURL（原文件流，带 token / 生效线路）。
    @MainActor
    private func resolveDownloadURL(itemID: String) -> URL? {
        guard let config = ServerManager.shared.currentServer else { return nil }
        return EmbyClient(config: config).downloadURL(itemID: itemID)
    }

    private func startTask(recordID: UUID, url: URL) {
        let task = session.downloadTask(with: url)
        task.taskDescription = recordID.uuidString
        liveTasks[recordID] = task
        task.resume()
    }

    /// 落盘文件名：<itemID>.<扩展名>（URL 记录已去掉，扩展名从下载 URL 取）。
    private static func fileName(itemID: String, url: URL) -> String {
        let ext = url.pathExtension.isEmpty ? "mp4" : url.pathExtension
        return "\(itemID).\(ext)"
    }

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
