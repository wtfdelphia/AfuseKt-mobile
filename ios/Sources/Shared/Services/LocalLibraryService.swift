import Foundation

// MARK: - 本地库 + NFO（batch3 G7）

/// 一条本地媒体条目（扫描产物；NFO 字段优先，无 NFO 用文件名推断）。
/// App Group 持久化：tvOS 端读同一份列表只读展示——filePath 是设备本地路径，
/// 同设备（iPad + Apple TV 共享容器场景）直连可播，跨设备仅展示（注释即约定）。
struct LocalMediaItem: Codable, Identifiable, Equatable {
    var filePath: String
    var name: String
    var year: Int?
    var plot: String?
    /// NFO uniqueid（优先 tmdb，退 imdb）。
    var uniqueID: String?
    var hasNFO: Bool
    var modifiedAt: Date?

    var id: String { filePath }

    var fileURL: URL { URL(fileURLWithPath: filePath) }

    /// 最小 EmbyItem（PlayerView 直链播放 / PosterCell 展示复用）。
    var embyItem: EmbyItem {
        EmbyItem(id: filePath, name: name, type: "Movie", productionYear: year)
    }
}

// MARK: - NFO 解析（XMLParser SAX）

/// movieinfo.nfo 解析：title / year / plot(outline) / uniqueid。
/// 用 XMLParser（SAX，双端可用，参照 WebDAVProvider 写法）——
/// XMLDocument/XMLElement 是 macOS-only，Shared 下禁用了。
final class NFOParser: NSObject, XMLParserDelegate {
    private var text = ""
    private var currentElement = ""
    private var uniqueType = ""

    private(set) var title: String?
    private(set) var year: Int?
    private(set) var plot: String?
    private(set) var uniqueID: String?

    func parse(data: Data) {
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.parse()
    }

    func parser(_ parser: XMLParser,
                didStartElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attributeDict: [String: String] = [:]) {
        currentElement = elementName.lowercased()
        text = ""
        if currentElement == "uniqueid" {
            uniqueType = (attributeDict["type"] ?? "").lowercased()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    func parser(_ parser: XMLParser,
                didEndElement elementName: String,
                namespaceURI: String?,
                qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch elementName.lowercased() {
        case "title":
            if title == nil, !value.isEmpty { title = value }
        case "year":
            if year == nil { year = Int(value) }
        case "plot", "outline":
            if (plot == nil || plot?.isEmpty == true), !value.isEmpty { plot = value }
        case "uniqueid":
            // tmdb 优先，其次 imdb；无 type 属性也收（best-effort）。
            if uniqueID == nil, !value.isEmpty,
               uniqueType.isEmpty || uniqueType == "tmdb" || uniqueType == "imdb" {
                uniqueID = value
            }
        default:
            break
        }
        text = ""
        currentElement = ""
    }
}

// MARK: - 本地库服务

/// LocalLibraryService：iOS 端 fileImporter 选目录 → security-scoped bookmark
/// 存 App Group（杀进程可恢复）→ 扫描视频文件 + 同名 .nfo → 结果 JSON 落
/// App Group（tvOS 只读展示）。
/// - 扫描分批 yield（每 20 项），100+ 文件不卡主线程；
/// - 进度状态：「已扫描 %d / %d 项」文案（PLAN G7 后台刷新队列退化形态——
///   单次全量扫描任务，无排队队列，注释即取舍）；
/// - 重命名同步：本地文件 rename + 按名称匹配 Emby 条目 updateMetadata 写回
///   （best-effort，失败仅本地）。
@MainActor
final class LocalLibraryService: ObservableObject {
    static let shared = LocalLibraryService()

    private let defaults: UserDefaults

    private static let bookmarkKey = "afusekt.local.bookmark"
    private static let itemsKey = "afusekt.local.items"
    private static let rootKey = "afusekt.local.root"

    /// 扫描白名单扩展名。
    static let videoExtensions: Set<String> = [
        "mp4", "mkv", "avi", "mov", "m4v", "ts", "webm",
        "flv", "wmv", "mpg", "mpeg", "rm", "rmvb",
    ]

    /// 扫描结果（名称升序；App Group 共享，tvOS 只读）。
    @Published private(set) var items: [LocalMediaItem] = []
    /// 已选目录路径（展示 + 无书签时兜底重扫）。
    @Published private(set) var rootPath: String?
    @Published private(set) var isScanning = false
    @Published private(set) var scannedCount = 0
    @Published private(set) var totalCount = 0
    @Published private(set) var lastErrorMessage: String?

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        self.rootPath = store.string(forKey: Self.rootKey)
        if let data = store.data(forKey: Self.itemsKey),
           let decoded = try? JSONDecoder().decode([LocalMediaItem].self, from: data) {
            self.items = decoded.sorted {
                $0.name.localizedStandardCompare($1.name) == .orderedAscending
            }
        }
    }

    // MARK: 目录选择（iOS fileImporter 调用）

    /// 选择目录：security-scoped bookmark 存 App Group（杀进程重进可恢复），
    /// 随即扫描。
    func selectDirectory(_ url: URL) {
        // .withSecurityScope 是 macOS-only；iOS 用默认 []——fileImporter
        // 拿到的 URL 做成普通书签依然带安全范围。
        if let data = try? url.bookmarkData(options: [],
                                            includingResourceValuesForKeys: nil,
                                            relativeTo: nil) {
            defaults.set(data, forKey: Self.bookmarkKey)
        }
        rootPath = url.path
        defaults.set(url.path, forKey: Self.rootKey)
        let directory = url
        Task { await scanAsync(directory: directory) }
    }

    /// 书签恢复 + 扫描（进入本地库首页时调用；已有扫描结果则跳过）。
    func restoreIfNeeded() {
        guard items.isEmpty, !isScanning else { return }
        var stale = false // bookmarkDataIsStale 是 inout Bool，nil 不合法
        guard let bookmark = defaults.data(forKey: Self.bookmarkKey),
              let url = try? URL(resolvingBookmarkData: bookmark,
                                 options: [],
                                 relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return }
        Task { await scanAsync(directory: url) }
    }

    /// 手动重扫（用已存路径；无书签时退化为普通路径访问）。
    func rescan() {
        guard let rootPath else {
            restoreIfNeeded()
            return
        }
        Task { await scanAsync(directory: URL(fileURLWithPath: rootPath)) }
    }

    // MARK: 扫描

    private func scanAsync(directory: URL) async {
        // start/stop 必须随扫描任务：旧写法在调用方函数返回时就释放访问权，
        // 而 Task { scanAsync } 还没开始跑（defer 早于扫描完成）。
        let scoped = directory.startAccessingSecurityScopedResource()
        defer {
            if scoped { directory.stopAccessingSecurityScopedResource() }
        }
        isScanning = true
        lastErrorMessage = nil

        let extensions = Self.videoExtensions
        let urls: [URL]
        do {
            let contents = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
                options: [.skipsHiddenFiles])
            urls = contents
                .filter { extensions.contains($0.pathExtension.lowercased()) }
                .sorted {
                    $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
                }
        } catch {
            isScanning = false
            lastErrorMessage = error.localizedDescription
            return
        }

        totalCount = urls.count
        scannedCount = 0
        var results: [LocalMediaItem] = []
        results.reserveCapacity(urls.count)
        for (index, url) in urls.enumerated() {
            results.append(makeItem(for: url))
            scannedCount = index + 1
            // 分批让出主线程：100+ 文件不卡 UI（PLAN G7 验收）。
            if index % 20 == 19 {
                await Task.yield()
            }
        }

        items = results
        persist()
        isScanning = false
    }

    private func makeItem(for url: URL) -> LocalMediaItem {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
        let nfoURL = url.deletingPathExtension().appendingPathExtension("nfo")
        if let data = try? Data(contentsOf: nfoURL) {
            let parser = NFOParser()
            parser.parse(data: data)
            let inferred = Self.inferName(from: url.lastPathComponent)
            let nfoTitle = parser.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return LocalMediaItem(filePath: url.path,
                                  name: nfoTitle.isEmpty ? inferred.name : nfoTitle,
                                  year: parser.year ?? inferred.year,
                                  plot: parser.plot,
                                  uniqueID: parser.uniqueID,
                                  hasNFO: true,
                                  modifiedAt: modified)
        }
        let inferred = Self.inferName(from: url.lastPathComponent)
        return LocalMediaItem(filePath: url.path,
                              name: inferred.name,
                              year: inferred.year,
                              plot: nil,
                              uniqueID: nil,
                              hasNFO: false,
                              modifiedAt: modified)
    }

    /// 文件名推断：去扩展名；「名称 (2019)」→ 名称 + 年份；「2019.名称」同理。
    static func inferName(from fileName: String) -> (name: String, year: Int?) {
        let base = (fileName as NSString).deletingPathExtension
            .trimmingCharacters(in: .whitespaces)
        // 「名称 (2019)」形态。
        if let open = base.range(of: " ("), base.hasSuffix(")") {
            let yearText = String(base[base.index(after: open.lowerBound)...].dropLast())
            if let year = Int(yearText.trimmingCharacters(in: .whitespaces)) {
                let name = String(base[..<open.lowerBound])
                    .trimmingCharacters(in: .whitespaces)
                return (name.isEmpty ? base : name, year)
            }
        }
        // 「2019.名称」/「2019 - 名称」形态。
        let characters = Array(base)
        if characters.count > 6,
           characters.prefix(4).allSatisfy({ $0.isNumber }),
           characters[4] == "." || characters[4] == " " || characters[4] == "-" {
            let year = Int(String(characters.prefix(4)))
            let name = String(characters.dropFirst(5))
                .trimmingCharacters(in: .whitespaces)
            return (name.isEmpty ? base : name, year)
        }
        return (base, nil)
    }

    // MARK: 重命名同步

    /// 重命名：本地文件 rename；随后按名称匹配 Emby 条目 updateMetadata 写回
    /// （best-effort——PLAN G7「重命名同步」；失败仅本地生效）。
    func rename(_ item: LocalMediaItem, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed != item.name else { return }
        let oldURL = item.fileURL
        let newURL = oldURL.deletingLastPathComponent()
            .appendingPathComponent(trimmed)
            .appendingPathExtension(oldURL.pathExtension)
        do {
            try FileManager.default.moveItem(at: oldURL, to: newURL)
        } catch {
            lastErrorMessage = "重命名失败：\(error.localizedDescription)"
            return
        }
        var updated = item
        updated.name = trimmed
        updated.filePath = newURL.path
        if let index = items.firstIndex(where: { $0.id == item.id }) {
            items[index] = updated
        }
        persist()

        // Emby 写回（best-effort）：按新名称搜索匹配条目后更新元数据。
        let targetName = trimmed
        let plot = item.plot
        let year = item.year
        Task {
            guard let config = EmbyLANWriteBridge.shared.loadServerConfig(),
                  config.hasCredentials else { return }
            let client = EmbyClient(config: config)
            let results = (try? await client.fetchSearchResults(term: targetName)) ?? []
            guard let match = results.first(where: { $0.name == targetName }) ?? results.first else {
                return
            }
            _ = try? await client.updateMetadata(itemID: match.id,
                                                 name: targetName,
                                                 overview: plot,
                                                 productionYear: year)
        }
    }

    // MARK: 持久化

    private func persist() {
        if let data = try? JSONEncoder().encode(items) {
            defaults.set(data, forKey: Self.itemsKey)
        }
    }
}
