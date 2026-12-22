import Foundation

// MARK: - 自定义栏目（batch4b G15：TMDB / 内容源栏目 + 下发 TV）

/// 自定义栏目种类。
/// - tmdbTrending / tmdbPopular / tmdbGenre：TMDB 数据源（tmdbGenre 的
///   param = 类型名或 ID）；
/// - contentSource：内容源目录（param = 内容源 UUID；条目为目录内文件名，
///   无海报——tvOS 端占位图降级）。
enum CustomSectionKind: String, Codable, CaseIterable, Identifiable {
    case tmdbTrending
    case tmdbPopular
    case tmdbGenre
    case contentSource

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tmdbTrending: return "TMDB 趋势"
        case .tmdbPopular: return "TMDB 热门"
        case .tmdbGenre: return "TMDB 类型"
        case .contentSource: return "内容源目录"
        }
    }
}

/// 内置 TMDB 类型（4c-1 T3：编辑器「从内置分类添加」入口的数据源）。
/// 名称对齐 TMDB zh-CN genre list——genreDiscover 按名解析 ID 后取
/// /discover/movie 热度降序（名称未命中时原样传，API 容忍或错误降级）。
enum BuiltInGenres {
    /// 电影类型（/genre/movie/list）。
    static let movie: [String] = [
        "动作", "冒险", "动画", "喜剧", "犯罪", "纪录", "剧情", "家庭",
        "奇幻", "历史", "恐怖", "音乐", "悬疑", "爱情", "科幻", "电视电影",
        "惊悚", "战争", "西部",
    ]
    /// 剧集类型（/genre/tv/list）。
    static let tv: [String] = [
        "动作冒险", "动画", "喜剧", "犯罪", "纪录", "剧情", "家庭", "儿童",
        "悬疑", "新闻", "真人秀", "科幻奇幻", "肥皂剧", "脱口秀", "战争政治",
    ]
}

/// 自定义栏目定义（App Group JSON 持久化，数组顺序即展示顺序）。
struct CustomSection: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    /// 栏目名称（strings.xml: tmdb_custom_name）。
    var title: String
    var kind: CustomSectionKind
    /// 参数：tmdbGenre = 类型名 / ID；contentSource = 内容源 UUID。
    var param: String = ""
}

/// 栏目条目（预渲染下发单元——tvOS 直接渲染，不再二次取数）。
struct CustomSectionEntryDTO: Codable, Identifiable, Equatable {
    /// 唯一键：tmdb 条目 "tmdb:{id}"；内容源条目为文件路径。
    var id: String
    var name: String
    /// 海报直链（image.tmdb.org；内容源条目为 nil → 占位图）。
    var artworkURL: String?
    /// TMDB ID / mediaType（iOS 端点按 → 匹配 Emby 进详情用；tvOS 不用）。
    var tmdbID: Int?
    var mediaType: String?
    var year: String?
}

/// 栏目下发 DTO（随 TVControlPayload.customSections 经 G4 通道下发；
/// 可选字段——旧端收新字段不崩、新端收旧 payload nil 降级）。
struct CustomSectionDTO: Codable, Identifiable, Equatable {
    var id: UUID
    var title: String
    /// kind rawValue（宽松解码：未知 kind 仍能展示标题 + 条目）。
    var kind: String
    var param: String = ""
    var items: [CustomSectionEntryDTO]
}

// MARK: - Store（App Group 持久化）

/// CustomSectionStore：自定义栏目列表（App Group JSON，键
/// afusekt.custom.sections）+ 通道下发的 remoteSections（tvOS 渲染源）。
/// iOS 端编辑（CustomSectionsEditorView）；tvOS 端只消费（applyRemote）。
final class CustomSectionStore: ObservableObject {
    static let shared = CustomSectionStore()

    private let defaults: UserDefaults
    private static let storageKey = "afusekt.custom.sections"

    @Published private(set) var sections: [CustomSection] = []
    /// G4 通道下发的栏目（tvOS 渲染；空 = 分节隐藏，nil/空数组降级守卫在 TVHomeView）。
    @Published private(set) var remoteSections: [CustomSectionDTO] = []

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        if let data = store.data(forKey: Self.storageKey),
           let decoded = try? JSONDecoder().decode([CustomSection].self, from: data) {
            self.sections = decoded
        }
    }

    func add(_ section: CustomSection) {
        sections.append(section)
        persist()
    }

    func update(_ section: CustomSection) {
        guard let index = sections.firstIndex(where: { $0.id == section.id }) else {
            sections.append(section)
            persist()
            return
        }
        sections[index] = section
        persist()
    }

    func remove(_ section: CustomSection) {
        sections.removeAll { $0.id == section.id }
        persist()
    }

    /// 排序（编辑器 onMove 用）。
    func move(from source: IndexSet, to destination: Int) {
        sections.move(fromOffsets: source, toOffset: destination)
        persist()
    }

    /// 应用通道下发的栏目（tvOS 端幂等覆盖；空数组 = 清空并隐藏分节）。
    func applyRemote(_ dtos: [CustomSectionDTO]) {
        remoteSections = dtos
    }

    /// 导出 JSON（fileExporter / 导入导回同源格式）。
    func exportJSON() -> Data? {
        try? JSONEncoder().encode(sections)
    }

    /// 导入 JSON：整体解码失败抛错（编辑器逐条提示「导入失败：…」）；
    /// 成功返回导入条数（重复 title 允许——按 id 区分）。
    @discardableResult
    func importJSON(_ data: Data) throws -> Int {
        let decoded = try JSONDecoder().decode([CustomSection].self, from: data)
        sections = decoded
        persist()
        return decoded.count
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(sections) {
            defaults.set(data, forKey: Self.storageKey)
        }
    }
}

// MARK: - 条目预取（发送到 TV / 首页渲染共用）

/// 栏目条目解析：TMDB 栏目走 TmdbClient（无 key → 空条目，TV 端隐藏）；
/// 内容源栏目走 ContentSourceProvider（源被删 → 空条目）。
/// 单栏目失败不影响其余栏目（各自 try? 降级）。
@MainActor
enum CustomSectionResolver {
    /// 单栏目条目上限（发送载荷与首页渲染共用；PLAN 未钉死，取 30 保守值）。
    static let itemLimit = 30

    static func resolve(_ sections: [CustomSection]) async -> [CustomSectionDTO] {
        var result: [CustomSectionDTO] = []
        result.reserveCapacity(sections.count)
        for section in sections {
            let items: [CustomSectionEntryDTO]
            switch section.kind {
            case .tmdbTrending:
                items = await resolveTMDB { try await TmdbClient(settings: AppSettings.shared).trending() }
            case .tmdbPopular:
                items = await resolveTMDB { try await TmdbClient(settings: AppSettings.shared).popular() }
            case .tmdbGenre:
                items = await resolveTMDB { try await TmdbClient(settings: AppSettings.shared).genreDiscover(genre: section.param) }
            case .contentSource:
                items = await resolveContentSource(section.param)
            }
            result.append(CustomSectionDTO(id: section.id,
                                           title: section.title,
                                           kind: section.kind.rawValue,
                                           param: section.param,
                                           items: items))
        }
        return result
    }

    // MARK: 各源实现

    private static func resolveTMDB(_ fetch: () async throws -> [TmdbItem]) async -> [CustomSectionEntryDTO] {
        guard !AppSettings.shared.tmdbApiKey.isEmpty else { return [] }
        let items = (try? await fetch()) ?? []
        return items.prefix(itemLimit).map { item in
            CustomSectionEntryDTO(id: "tmdb:\(item.id)",
                                  name: item.name,
                                  artworkURL: item.posterURL?.absoluteString,
                                  tmdbID: item.id,
                                  mediaType: item.mediaType,
                                  year: item.year)
        }
    }

    private static func resolveContentSource(_ sourceID: String) async -> [CustomSectionEntryDTO] {
        guard let uuid = UUID(uuidString: sourceID),
              let source = ContentSourceManager.shared.sources.first(where: { $0.id == uuid }) else {
            return []
        }
        let provider = ContentSourceManager.shared.provider(for: source)
        let files = (try? await provider.listChildren(path: "")) ?? []
        return files.prefix(itemLimit).map { file in
            CustomSectionEntryDTO(id: "cs:\(sourceID):\(file.path)",
                                  name: file.name,
                                  artworkURL: nil,
                                  tmdbID: nil,
                                  mediaType: nil,
                                  year: nil)
        }
    }
}
