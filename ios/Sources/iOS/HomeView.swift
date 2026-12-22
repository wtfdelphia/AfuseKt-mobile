import SwiftUI

/// iOS 首页（Phase A §3-3）：
/// ① 顶部轮播 —— 当前服务 Top 推荐（CommunityRating 降序），点击进详情；
/// ② 继续观看 —— 本地播放记录 + 服务端 Resume 合并：按最近观看排序、
///    相同 ID 去重、最多 30 条（strings.xml: media_server_history_flat_tip）；
/// ③ 最近添加 —— fetchHomeItems（DateCreated 降序，strings.xml: new_add）。
/// 加载失败 / 为空有空状态与重试。
///
/// Phase C 增量：
/// - 轮播数据源 = TMDB 时改用 TmdbClient.trending（点击 → Emby 名称匹配，
///   有则进 Emby 详情，无则展示 TMDB 详情 + 「在 Emby 中查找」）；
/// - 「内容源」分节（Alist / WebDAV 浏览入口）；
/// - 「Trakt 追剧日历」分节（登录后按日期分组；与聚合历史互斥语义见设置）。
///
/// batch2 G8 增量：首页形态切换（AppSettings.homeMode）——
/// 推荐轮播（现状）/ 媒体库首页（电影、电视剧分面横排）/
/// 本地库首页（本地播放记录展示，G7 未做的退化实现）；
/// 轮播细配：简介显隐 / 首栏目标题隐藏 / 轮播降质。
struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var watchHistory = WatchHistoryStore.shared
    @ObservedObject private var settings = AppSettings.shared
    @ObservedObject private var contentManager = ContentSourceManager.shared
    /// G7 本地库（App Group 共享扫描结果；本地库形态数据源）。
    @ObservedObject private var localLibrary = LocalLibraryService.shared
    /// G15 自定义栏目（App Group；iOS 端编辑，条目在 reload 时预取）。
    @ObservedObject private var customStore = CustomSectionStore.shared
    /// 4c-1 T2：首页栏目显隐 + 排序（App Group；配置页 HomeSectionConfigView）。
    @ObservedObject private var homeSections = HomeSectionStore.shared
    @State private var showSectionConfig = false

    @State private var carouselItems: [EmbyItem] = []
    @State private var resumeItems: [EmbyItem] = []
    @State private var recentItems: [EmbyItem] = []
    /// G8 媒体库首页分面数据（电影 / 电视剧）。
    @State private var movieItems: [EmbyItem] = []
    @State private var seriesItems: [EmbyItem] = []
    @State private var tmdbItems: [TmdbItem] = []
    @State private var traktCalendar: [TraktCalendarEpisode] = []
    /// G15 自定义栏目预取数据（空栏目列表 = 不加载不渲染——默认空时现状不变）。
    @State private var customSectionData: [CustomSectionDTO] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    /// TMDB 卡片点击结果：匹配到 Emby → 进详情；否则弹 TMDB 只读详情。
    @State private var tmdbNavTarget: EmbyItem?
    @State private var tmdbUnmatched: TmdbItem?

    private var client: EmbyClient? { appState.makeClient() }

    var body: some View {
        // G17 主题视频背景（settings.themeVideoURL；空 = 无背景，静态深色）。
        ZStack {
            if !settings.themeVideoURL.isEmpty {
                ThemeVideoBackground(urlString: settings.themeVideoURL)
                    .opacity(0.3)
                    .ignoresSafeArea()
            }
            navigationContent
        }
    }

    private var navigationContent: some View {
        NavigationView {
            content
                .navigationTitle("首页")
                .refreshable { await reload() }
                .task {
                    if carouselItems.isEmpty && !isLoading {
                        adoptLegacyWatchRecords()
                        await reload()
                    }
                    // G7：本地库书签恢复扫描（有书签且结果为空时）。
                    localLibrary.restoreIfNeeded()
                }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        if isLoading && carouselItems.isEmpty && recentItems.isEmpty {
            // P-c（GAP-ROUND2 §3）：骨架屏占位替代裸 ProgressView。
            HomeSkeletonView()
        } else if let errorMessage, carouselItems.isEmpty, recentItems.isEmpty {
            EmptyStateView(title: "加载失败",
                           message: errorMessage,
                           systemImage: "exclamationmark.triangle",
                           retryTitle: "重试") {
                Task { await reload() }
            }
        } else if carouselItems.isEmpty, recentItems.isEmpty, continueItems.isEmpty,
                  tmdbItems.isEmpty, contentManager.sources.isEmpty, traktCalendar.isEmpty,
                  customSectionData.isEmpty,
                  movieItems.isEmpty, seriesItems.isEmpty,
                  // 本地库首页自管空态（播放记录），不走整页空状态。
                  settings.homeMode != .localLibrary {
            EmptyStateView(title: "暂无内容",
                           message: "确认 Emby 服务器上已有内容后下拉刷新。",
                           systemImage: "film",
                           retryTitle: "刷新") {
                Task { await reload() }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if settings.homeMode == .localLibrary {
                        // G8 本地库首页（退化实现）：本地播放记录。
                        localLibraryHome
                    } else {
                        // 轮播：TMDB 数据源（useTmdbHome + key）或媒体库 Top 推荐。
                        if usesTmdbHome, !tmdbItems.isEmpty {
                            tmdbCarousel
                        } else if let client {
                            if settings.homeMode == .mediaLibrary {
                                // G8 媒体库首页：电影 / 电视剧分面横排。
                                mediaLibraryHome(client: client)
                            }
                            if settings.homeMode != .mediaLibrary, !carouselItems.isEmpty {
                                carousel(client: client)
                            }
                        }
                        // 4c-1 T2：下方栏目按 HomeSectionStore 顺序 + 显隐渲染。
                        ForEach(homeSections.orderedVisibleSections) { section in
                            homeSectionContent(key: section.key, client: client)
                        }
                    }
                }
                .padding(.vertical, 16)
            }
            // TMDB 匹配到 Emby 条目 → 进 Emby 详情（navigationDestination(item:) 是
            // iOS 17+，TmdbDetailDestination 内已包 #available；iOS 16 命中不跳转）。
            .modifier(TmdbDetailDestination(target: $tmdbNavTarget))
            .sheet(item: $tmdbUnmatched) { item in
                TmdbUnmatchedSheet(item: item) { matched in
                    tmdbUnmatched = nil
                    tmdbNavTarget = matched
                }
            }
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button {
                        showSectionConfig = true
                    } label: {
                        Label("首页栏目配置", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .sheet(isPresented: $showSectionConfig) {
                HomeSectionConfigView()
            }
        }
    }

    // MARK: TMDB 轮播（Phase C C4）

    /// 是否走 TMDB 轮播：开关 + 数据源 + key 三者齐备。
    private var usesTmdbHome: Bool {
        settings.useTmdbHome
            && (settings.homeCarouselSource == .tmdb || settings.homeCarouselSource == .tmdbWeek)
            && !settings.tmdbApiKey.isEmpty
    }

    /// TMDB 轮播：横向 Paging 卡片；点击 → search 匹配 Emby（名称 + 年份），
    /// 命中进 Emby 详情，未命中弹 TMDB 只读详情（「在 Emby 中查找」按钮再搜一次）。
    private var tmdbCarousel: some View {
        TabView {
            ForEach(tmdbItems) { item in
                Button {
                    Task { await matchTmdb(item) }
                } label: {
                    TmdbCarouselCard(item: item)
                }
                .buttonStyle(.plain)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .automatic))
        .indexViewStyle(.page(backgroundDisplayMode: .always))
        .frame(height: 260)
        .padding(.horizontal)
    }

    /// TMDB → Emby 匹配：search(name) 里找同名条目（年份一致优先）。
    private func matchTmdb(_ item: TmdbItem) async {
        guard let client else {
            tmdbUnmatched = item
            return
        }
        let results = (try? await client.fetchSearchResults(term: item.name)) ?? []
        let targetYear = Int(item.year ?? "")
        // 匹配策略：同名同年 → 同名 → 第一条结果。
        let matched = results.first { $0.name == item.name && targetYear != nil && $0.productionYear == targetYear }
            ?? results.first { $0.name == item.name }
            ?? results.first
        if let matched {
            tmdbNavTarget = matched
        } else {
            tmdbUnmatched = item
        }
    }

    /// 顶部轮播：横向 Paging，标题 + 简介 + 评分，点击进入详情。
    private func carousel(client: EmbyClient) -> some View {
        TabView {
            ForEach(carouselItems) { item in
                NavigationLink {
                    DetailView(item: item)
                } label: {
                    HomeCarouselCard(item: item, client: client)
                }
                .buttonStyle(.plain)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .automatic))
        .indexViewStyle(.page(backgroundDisplayMode: .always))
        .frame(height: 260)
        .padding(.horizontal)
    }

    // MARK: 继续观看合并（本地记录 + 服务端 Resume）

    /// 合并规则：本地记录带最近观看时间在前；服务端 Resume 补位；
    /// 相同 ID 去重；总数 ≤30（对齐 strings.xml「合并所有服务的记录…」）。
    /// 本地记录按当前服务器过滤（serverID 字段，审核返工）。
    private var continueItems: [EmbyItem] {
        var seen = Set<String>()
        var result: [EmbyItem] = []

        for record in watchHistory.records(forServerID: currentServerIDString) {
            guard result.count < 30, !seen.contains(record.itemID) else { continue }
            seen.insert(record.itemID)
            result.append(EmbyItem(id: record.itemID,
                                   name: record.itemName,
                                   type: record.type,
                                   productionYear: record.productionYear))
        }
        for item in resumeItems {
            guard result.count < 30, !seen.contains(item.id) else { continue }
            seen.insert(item.id)
            result.append(item)
        }
        return result
    }

    /// 当前服务器 ID 字符串（播放记录 / 归属过滤用）。
    private var currentServerIDString: String? {
        appState.serverConfig?.id.uuidString
    }

    /// 旧播放记录（无 serverID）一次性归入当前服务器（见 WatchHistoryStore 注释）。
    private func adoptLegacyWatchRecords() {
        guard let serverID = currentServerIDString else { return }
        watchHistory.adoptLegacyRecords(serverID: serverID)
    }

    // MARK: 加载

    private func reload() async {
        isLoading = true
        defer { isLoading = false }

        // TMDB 轮播（Phase C C4）：失败不阻塞整页。
        if usesTmdbHome {
            let tmdb = TmdbClient(settings: settings)
            if settings.homeCarouselSource == .tmdbWeek {
                tmdbItems = (try? await tmdb.trendingWeek()) ?? []
            } else {
                tmdbItems = (try? await tmdb.trending()) ?? []
            }
        }
        // Trakt 追剧日历（Phase C C5）：登录 + 开关才拉取；失败静默。
        if settings.traktCalendarEnabled, !settings.traktAccessToken.isEmpty {
            let client = TraktClient(accessToken: settings.traktAccessToken)
            traktCalendar = (try? await client.calendar()) ?? []
        } else {
            traktCalendar = []
        }
        // G15 自定义栏目：有栏目才预取（TMDB / 内容源；失败静默——分节隐藏）。
        if !customStore.sections.isEmpty {
            customSectionData = await CustomSectionResolver.resolve(customStore.sections)
        } else {
            customSectionData = []
        }

        guard let client else { return }

        // G8 媒体库首页：电影 / 电视剧分行拉取（DateCreated 降序）。
        if settings.homeMode == .mediaLibrary {
            movieItems = (try? await client.fetchItems(types: ["Movie"],
                                                       parentID: nil,
                                                       recursive: true,
                                                       limit: 30,
                                                       sortBy: "DateCreated",
                                                       descending: true)) ?? []
            seriesItems = (try? await client.fetchItems(types: ["Series"],
                                                        parentID: nil,
                                                        recursive: true,
                                                        limit: 30,
                                                        sortBy: "DateCreated",
                                                        descending: true)) ?? []
        }
        do {
            async let carouselRequest = client.fetchItems(types: ["Movie", "Series"],
                                                          parentID: nil,
                                                          recursive: true,
                                                          limit: 10,
                                                          sortBy: "CommunityRating",
                                                          descending: true)
            async let recentRequest = client.fetchHomeItems(limit: 20)
            async let resumeRequest = client.fetchResumeItems(limit: 30)

            carouselItems = try await carouselRequest
            recentItems = try await recentRequest
            // Resume 失败不阻塞整页（匿名访问 / 老版本 Emby 可能无该端点）。
            resumeItems = (try? await resumeRequest) ?? []
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: G8 首页形态分支

    /// G8 媒体库首页：电影 / 电视剧分面横排（fetchItems 分面数据，
    /// reload() 拉取；单面为空则不渲染该行）。
    private func mediaLibraryHome(client: EmbyClient) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            if !movieItems.isEmpty {
                HorizontalPosterRow(title: "电影",
                                    items: movieItems,
                                    client: client) { item in
                    DetailView(item: item)
                }
            }
            if !seriesItems.isEmpty {
                HorizontalPosterRow(title: "电视剧",
                                    items: seriesItems,
                                    client: client) { item in
                    DetailView(item: item)
                }
            }
        }
    }

    /// G7：本地库首页——切换到 LocalLibraryService 扫描产物
    /// （替换 batch2 的播放记录退化实现）；未配置时引导进 LocalLibraryView。
    private var localLibraryHome: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "本地库")
            if localLibrary.isScanning {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("已扫描 \(localLibrary.scannedCount) / \(localLibrary.totalCount) 项")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal)
            } else if localLibrary.items.isEmpty {
                EmptyStateView(title: localLibrary.rootPath == nil ? "未配置本地库" : "没有媒体文件",
                               message: "选择媒体文件夹扫描后可在此浏览（结果与 TV 共享）。",
                               systemImage: "folder")
                NavigationLink {
                    LocalLibraryView()
                } label: {
                    Label("打开本地库", systemImage: "folder.badge.plus")
                }
                .buttonStyle(.borderedProminent)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 14)],
                          spacing: 16) {
                    ForEach(localLibrary.items) { item in
                        NavigationLink {
                            PlayerView(item: item.embyItem, directStreamURL: item.fileURL)
                        } label: {
                            LocalMediaCard(item: item)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    // MARK: 自定义栏目分节（batch4b G15）

    /// 自定义栏目横排（iOS 端预取数据渲染；单栏目条目为空则隐藏该栏目）。
    /// 点击 TMDB 条目 → 复用轮播匹配流（matchTmdb：命中进 Emby 详情，
    /// 未命中弹 TMDB 只读详情）；内容源条目仅展示。
    private var customSectionsHome: some View {
        ForEach(customSectionData) { dto in
            if !dto.items.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    SectionHeader(title: dto.title)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 12) {
                            ForEach(dto.items) { entry in
                                Button {
                                    if let tmdbID = entry.tmdbID {
                                        let item = TmdbItem(id: tmdbID,
                                                            mediaType: entry.mediaType ?? "movie",
                                                            name: entry.name,
                                                            overview: nil,
                                                            year: entry.year,
                                                            posterPath: nil,
                                                            voteAverage: nil)
                                        Task { await matchTmdb(item) }
                                    }
                                } label: {
                                    CustomEntryCell(entry: entry)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
            }
        }
    }

    // MARK: 首页栏目分派（4c-1 T2）

    /// 按 HomeSectionStore 的 key 渲染单个首页栏目（client 为空时继续观看 /
    /// 最近添加不渲染；其余分节自管空态）。
    @ViewBuilder
    private func homeSectionContent(key: String, client: EmbyClient?) -> some View {
        switch key {
        case "continueWatching":
            if let client, !continueItems.isEmpty {
                HorizontalPosterRow(title: "继续观看",
                                    items: continueItems,
                                    client: client,
                                    showsTitle: !settings.carouselHideFirstRowTitle) { item in
                    DetailView(item: item)
                }
            }
        case "recentlyAdded":
            if let client, !recentItems.isEmpty {
                HorizontalPosterRow(title: "最近添加",
                                    items: recentItems,
                                    client: client,
                                    showsTitle: continueItems.isEmpty
                                        ? !settings.carouselHideFirstRowTitle
                                        : true) { item in
                    DetailView(item: item)
                }
            }
        case "customSections":
            customSectionsHome
        case "contentSource":
            contentSourceSection
        case "traktCalendar":
            traktCalendarSection
        default:
            EmptyView()
        }
    }

    // MARK: 内容源分节（Phase C C2）

    /// 「内容源」入口：Alist / WebDAV 目录浏览（点按进 ContentSourceBrowserView）。
    @ViewBuilder
    private var contentSourceSection: some View {
        if !contentManager.sources.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "内容源")
                ForEach(contentManager.sources) { source in
                    NavigationLink {
                        ContentSourceBrowserView(source: source)
                    } label: {
                        HStack {
                            Label(source.name, systemImage: "externaldrive.connected.to.line.below")
                            Spacer()
                            Text(source.kind.displayName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.15)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal)
        }
    }

    // MARK: Trakt 追剧日历分节（Phase C C5）

    /// 按日期分组的追剧日历（strings.xml: trakt_calendar_empty「该日期暂无更新」）。
    @ViewBuilder
    private var traktCalendarSection: some View {
        if settings.traktCalendarEnabled, !settings.traktAccessToken.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Trakt 追剧日历")
                if traktCalendar.isEmpty {
                    Text("该日期暂无更新")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(groupedTraktCalendar, id: \.date) { group in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(group.date)
                                .font(.caption.bold())
                                .foregroundStyle(.secondary)
                            ForEach(group.episodes) { episode in
                                HStack(spacing: 6) {
                                    Text(episode.showTitle)
                                    if let season = episode.season, let number = episode.number {
                                        Text("S\(season)E\(number)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    if !episode.episodeTitle.isEmpty && episode.episodeTitle != "-" {
                                        Text(episode.episodeTitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                }
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.15)))
                    }
                }
            }
            .padding(.horizontal)
        }
    }

    /// 日历按首播日期分组（TraktCalendarEpisode.date 升序组）。
    private var groupedTraktCalendar: [(date: String, episodes: [TraktCalendarEpisode])] {
        var groups: [(date: String, episodes: [TraktCalendarEpisode])] = []
        for episode in traktCalendar {
            if let last = groups.indices.last, groups[last].date == episode.date {
                groups[last].episodes.append(episode)
            } else {
                groups.append((date: episode.date.isEmpty ? "待定" : episode.date,
                               episodes: [episode]))
            }
        }
        return groups
    }
}

// MARK: - 轮播卡片

/// 轮播卡片：背景图 + 毛玻璃信息条（标题 / 信息行 / 简介两行）。
private struct HomeCarouselCard: View {
    let item: EmbyItem
    let client: EmbyClient
    @ObservedObject private var settings = AppSettings.shared

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // G8 轮播降质：360 宽背景图（strings.xml: banner_lower_quality_tip）。
            CachedPosterImage(url: client.itemImageURL(itemID: item.id,
                                                       type: "Backdrop",
                                                       maxWidth: settings.carouselLowerQuality ? 360 : 720),
                              cornerRadius: 16)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.title3.bold())
                    .lineLimit(1)
                Text(item.metaLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                // G8：banner_show_overview 关闭后不展示影视简介。
                if settings.carouselShowOverview,
                   let overview = item.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial)
        }
        .frame(height: 240)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

// MARK: - TMDB 卡片与未匹配详情（Phase C C4）

/// TMDB 轮播卡片：海报 + 名称 + 年份 + 评分。
private struct TmdbCarouselCard: View {
    let item: TmdbItem

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CachedPosterImage(url: item.posterURL, cornerRadius: 16)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.title3.bold())
                    .lineLimit(1)
                HStack(spacing: 8) {
                    if let year = item.year, !year.isEmpty {
                        Text(year)
                    }
                    if let vote = item.voteAverage, vote > 0 {
                        Text(String(format: "★ %.1f", vote))
                            .foregroundStyle(.yellow)
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.ultraThinMaterial)
        }
        .frame(height: 240)
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }
}

/// TMDB 未匹配详情（只读 + 「在 Emby 中查找」）：
/// Emby 搜不到该条目时展示 TMDB 数据；按钮再搜一次，命中则关闭弹层进 Emby 详情。
private struct TmdbUnmatchedSheet: View {
    let item: TmdbItem
    let onFound: (EmbyItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var appState: AppState
    @State private var isSearching = false
    @State private var message: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    CachedPosterImage(url: item.posterURL, cornerRadius: 12)
                        .frame(width: 140, height: 210)
                    Text(item.name).font(.title2.bold())
                    Text([item.year, item.mediaType == "tv" ? "电视剧" : "电影"]
                            .compactMap { $0 }
                            .joined(separator: " · "))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    if let overview = item.overview, !overview.isEmpty {
                        Text(overview)
                            .font(.body)
                    }
                    if let message {
                        Text(message).font(.footnote).foregroundStyle(.secondary)
                    }
                    Button {
                        Task { await searchInEmby() }
                    } label: {
                        HStack {
                            if isSearching { ProgressView() }
                            Text("在 Emby 中查找")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .disabled(isSearching)
                }
                .padding()
            }
            .navigationTitle("TMDB")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func searchInEmby() async {
        guard let client = appState.makeClient() else { return }
        isSearching = true
        defer { isSearching = false }
        let results = (try? await client.fetchSearchResults(term: item.name)) ?? []
        if let matched = results.first {
            onFound(matched)
        } else {
            message = "Emby 中未找到「\(item.name)」"
        }
    }
}

// MARK: - 骨架屏（batch4b-0 P-c）

/// P-c 骨架屏（GAP-ROUND2 §3）：静态灰色占位（轮播区 + 两行海报），
/// 不引入 shimmer/新框架（零依赖约束）；加载完成后被真实分节替换。
private struct HomeSkeletonView: View {
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.gray.opacity(0.18))
                    .frame(height: 190)
                ForEach(0..<2, id: \.self) { _ in
                    VStack(alignment: .leading, spacing: 10) {
                        RoundedRectangle(cornerRadius: 4)
                            .fill(Color.gray.opacity(0.18))
                            .frame(width: 120, height: 14)
                        HStack(spacing: 14) {
                            ForEach(0..<4, id: \.self) { _ in
                                RoundedRectangle(cornerRadius: 10)
                                    .fill(Color.gray.opacity(0.14))
                                    .frame(width: 92, height: 138)
                            }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal)
        }
        .accessibilityLabel("正在加载首页")
    }
}

// MARK: - G15 自定义栏目单元

/// 自定义栏目海报单元：AsyncImage 加载预取海报（nil → 占位图）；
/// 名称 + 年份副标（内容源条目无海报/年份即降级）。
private struct CustomEntryCell: View {
    let entry: CustomSectionEntryDTO

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let urlText = entry.artworkURL, let url = URL(string: urlText) {
                    AsyncImage(url: url) { image in
                        image.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: {
                        Rectangle().fill(Color.gray.opacity(0.18))
                    }
                } else {
                    Rectangle().fill(Color.gray.opacity(0.18))
                }
            }
            .frame(width: 92, height: 138)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(entry.name)
                .font(.caption)
                .lineLimit(1)
                .frame(width: 92, alignment: .leading)
            if let year = entry.year, !year.isEmpty {
                Text(year)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

/// navigationDestination(item:) 是 iOS 17+；部署目标 16 → 包一层 #available。
/// iOS 16 上 TMDB 匹配命中不跳转（target 置位但无目的地）。
private struct TmdbDetailDestination: ViewModifier {
    @Binding var target: EmbyItem?

    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.navigationDestination(item: $target) { item in
                DetailView(item: item)
            }
        } else {
            content
        }
    }
}
