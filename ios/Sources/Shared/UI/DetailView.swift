import SwiftUI
import UIKit

/// 条目详情页（Phase B 增强版）：
/// - 信息：演职员（People）、出品国家/工作室/分级、Imdb/TMDB/TVDB 标识、公众评分；
/// - 选集 UI：电视剧 → 季度 Picker + 集数网格，点集进 PlayerView 并传 episodeQueue；
/// - 章节（Chapters 字段，拿不到隐藏该节）；相似推荐（/Items/{id}/Similar，失败隐藏）；
/// - 收藏（UserData.Played/Favorite 路径）与删除（DeleteItems，需服务器权限）；
/// - 写操作四入口保留（RemoteSearch 写回、元数据编辑、图片上传、加入播放列表）；
/// - 下载入队 + 弹幕文件导入（.json / 简易 .xml）。
struct DetailView: View {
    let item: EmbyItem
    /// G2「其他版本」跳转：指定来源服务器（nil = 当前服务器）。
    var server: EmbyServerConfig? = nil

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var danmakuStore = DanmakuStore.shared
    @ObservedObject private var appSettings = AppSettings.shared

    @State private var detail: EmbyItem?
    @State private var children: [EmbyItem] = []
    @State private var isLoadingChildren = false
    @State private var errorMessage: String?

    // 选集（电视剧）
    @State private var selectedSeasonID: String?
    @State private var seasonEpisodes: [EmbyItem] = []
    @State private var isLoadingEpisodes = false

    // 相似推荐
    @State private var similarItems: [EmbyItem] = []
    // 其他版本（G2 多服务版本：跨服务同名条目，按码率降序）
    @State private var otherVersions: [VersionMatch] = []

    // 写操作
    @State private var showEditSheet = false
    @State private var editName = ""
    @State private var editOverview = ""
    @State private var busyAction: String?
    @State private var actionMessage: String?
    @State private var showDeleteConfirm = false
    @State private var showDanmakuImporter = false
    @State private var danmakuImportMessage: String?

    // batch4b-0 N2：外部平台评分（TMDB + Trakt 两源；两者皆无整行隐藏）
    @State private var tmdbRating: Double?
    @State private var traktRating: Double?
    // batch4 G16：Trakt 推送 / 评分
    @State private var showTraktRating = false
    // batch4 G18：库级刷新模式面板（文件夹类条目）
    @State private var showRefreshSheet = false
    @State private var refreshInitialMode: LibraryRefreshMode = .rescan

    // Phase C：在线字幕（C3）/ 一键获取详情（C4 TMDB）
    @State private var showSubtitleSearch = false
    @State private var showTmdbFetchConfirm = false
    @State private var tmdbSuggestion: TmdbDetail?
    @State private var isFetchingTmdb = false

    private var flags: FeatureFlags { appState.featureFlags }
    private var bridge: EmbyLANWriteBridge { appState.bridge }

    private var displayedItem: EmbyItem { detail ?? item }

    /// 本详情页客户端（G2）：server 非 nil 时构建对应服务器客户端，
    /// 否则维持现状走当前服务器（appState.makeClient）。
    private var embyClient: EmbyClient? {
        // batch4 修复：原实现 `?? embyClient` 自引用（server 为 nil 时无限递归）
        // ——回落改走 appState.makeClient()（当前服务器 + 401 回调注入）。
        server.map { EmbyClient(config: $0) } ?? appState.makeClient()
    }

    /// 电视剧季度列表（children 中的 Season）。
    private var seasons: [EmbyItem] {
        children.filter { $0.type == "Season" }
    }

    /// 当前季度的集数（按集号排序）。
    private var sortedEpisodes: [EmbyItem] {
        seasonEpisodes.sorted { ($0.episodeNumber ?? 0) < ($1.episodeNumber ?? 0) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                metaSection
                if let overview = displayedItem.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.body)
                }
                externalRatingsSection
                episodeSelectionSection
                childrenSection
                chaptersSection
                otherVersionsSection
                similarSection
                actionsSection
                if let actionMessage {
                    Text(actionMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            .padding()
        }
        .navigationTitle(displayedItem.name)
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                NavigationLink {
                    // 电视剧：从第一集起播并带整季队列；其余直接播本体。
                    if displayedItem.type == "Series", let first = sortedEpisodes.first {
                        PlayerView(item: first, episodeQueue: sortedEpisodes)
                    } else {
                        PlayerView(item: displayedItem)
                    }
                } label: {
                    Label("播放", systemImage: "play.fill")
                }
            }
            // 在线字幕（Phase C C3；与 fileImporter 同级字幕文件并入此入口）。
            ToolbarItem(placement: .automatic) {
                Button {
                    showSubtitleSearch = true
                } label: {
                    Label("在线字幕", systemImage: "captions.bubble")
                }
                .disabled(!appSettings.onlineSubtitleEnabled)
            }
        }
        .sheet(isPresented: $showSubtitleSearch) {
            SubtitleSearchView(item: displayedItem)
        }
        .sheet(isPresented: $showTmdbFetchConfirm) { tmdbFetchSheet }
        .sheet(isPresented: $showEditSheet) { editSheet }
        .sheet(isPresented: $showTraktRating) { traktRatingSheet }
        .sheet(isPresented: $showRefreshSheet) {
            LibraryRefreshModeSheet(itemName: displayedItem.name,
                                    initialMode: refreshInitialMode) { mode in
                enqueueRefresh(mode)
            }
        }
        .confirmationDialog("删除条目", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除「\(displayedItem.name)」", role: .destructive) { deleteItem() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("需要服务器删除权限；删除后不可恢复。")
        }
#if os(iOS)
        // fileImporter 是 iOS-only（tvOS 无文件选择 UI）；TV 端弹幕走在线 API。
        .fileImporter(isPresented: $showDanmakuImporter,
                      allowedContentTypes: [.json, .xml, .plainText]) { result in
            importDanmaku(from: result)
        }
#endif
        .task { await loadDetail() }
    }

    // MARK: 区块

    private var header: some View {
        Group {
            if let client = embyClient,
               let url = client.itemImageURL(itemID: displayedItem.id, type: "Primary", maxWidth: 480) {
                AsyncImage(url: url) { image in
                    image.resizable().aspectRatio(contentMode: .fit)
                } placeholder: {
                    RoundedRectangle(cornerRadius: 12).fill(Color.gray.opacity(0.2))
                }
            } else {
                RoundedRectangle(cornerRadius: 12)
                    .fill(Color.gray.opacity(0.2))
                    .frame(height: 200)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(maxHeight: 320)
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private var metaSection: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(displayedItem.name).font(.title2.bold())
            Text(displayedItem.metaLine)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            // 已看徽标（G3：strings.xml already_see「已观看」）。
            if displayedItem.userData?.played == true {
                Label("已观看", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            }
            if let series = displayedItem.seriesName, !series.isEmpty {
                Text("所属剧集：\(series)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // 演职员（strings.xml 详情页语义：导演/演员）
            if !displayedItem.directorNames.isEmpty {
                Text("导演：\(displayedItem.directorNames.prefix(3).joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if !displayedItem.actorNames.isEmpty {
                Text("演员：\(displayedItem.actorNames.prefix(5).joined(separator: "、"))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // 出品信息：国家 / 工作室 / 分级
            productionLine
            // Imdb / TMDB / TVDB 标识
            if let ids = displayedItem.providerIds?.displayLine {
                Text(ids)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    /// N2 外部平台评分行（strings.xml: detail_show_external_ratings「详情页展示平台
    /// 评分」。零依赖约束下只做 TMDB + Trakt 两源——IMDb/烂番茄/爆米花无免费无键
    /// 端点，不为凑四源引爬虫（GAP-ROUND2 §5.1）；两源皆无时整行隐藏。
    @ViewBuilder
    private var externalRatingsSection: some View {
        if appSettings.showExternalRatings, tmdbRating != nil || traktRating != nil {
            HStack(spacing: 14) {
                if let tmdbRating {
                    Label(String(format: "TMDB %.1f", tmdbRating), systemImage: "star.fill")
                        .foregroundStyle(.yellow)
                }
                if let traktRating {
                    Label(String(format: "Trakt %.1f", traktRating), systemImage: "star.fill")
                        .foregroundStyle(.orange)
                }
            }
            .font(.caption)
            .accessibilityElement(children: .combine)
        }
    }

    /// 出品信息文本（分级 · 国家 · 工作室；全空返回 nil）。
    private var productionText: String? {
        var parts: [String] = []
        if let rating = displayedItem.officialRating, !rating.isEmpty { parts.append(rating) }
        if let country = displayedItem.productionCountries?.first, !country.isEmpty { parts.append(country) }
        if let studio = displayedItem.studios?.first, !studio.isEmpty { parts.append(studio) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// 出品国家 / 工作室 / 官方分级（字段缺失即整行隐藏）。
    @ViewBuilder
    private var productionLine: some View {
        if let text = productionText {
            Text(text)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: 选集 UI（电视剧）

    @ViewBuilder
    private var episodeSelectionSection: some View {
        if displayedItem.type == "Series" {
            VStack(alignment: .leading, spacing: 10) {
                Text("选集").font(.headline)
                if !seasons.isEmpty {
                    Picker("季度", selection: $selectedSeasonID) {
                        ForEach(seasons) { season in
                            Text(seasonLabel(season)).tag(Optional(season.id))
                        }
                    }
                    #if !os(tvOS)
                    .pickerStyle(.menu)
                    #endif
                    .onChange(of: selectedSeasonID) { id in
                        Task { await loadSeasonEpisodes(id) }
                    }
                }
                if isLoadingEpisodes {
                    ProgressView("加载剧集…")
                } else if sortedEpisodes.isEmpty {
                    Text("该季度暂无剧集").font(.footnote).foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 10)],
                              spacing: 10) {
                        ForEach(sortedEpisodes) { episode in
                            NavigationLink {
                                PlayerView(item: episode, episodeQueue: sortedEpisodes)
                            } label: {
                                episodeRow(episode)
                            }
                        }
                    }
                }
            }
        }
    }

    private func seasonLabel(_ season: EmbyItem) -> String {
        if let number = season.seasonNumber {
            return "第 \(number) 季"
        }
        return season.name
    }

    private func episodeRow(_ episode: EmbyItem) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "play.rectangle")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(episode.name)
                    .font(.footnote)
                    .lineLimit(1)
                if let number = episode.episodeNumber {
                    Text("第 \(number) 集")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(Color.gray.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: 子条目（非电视剧分面）

    @ViewBuilder
    private var childrenSection: some View {
        if displayedItem.type != "Series" {
            if isLoadingChildren {
                ProgressView("加载子条目…")
            } else if !children.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("子条目（\(children.count)）").font(.headline)
                    ForEach(children) { child in
                        NavigationLink {
                            DetailView(item: child)
                        } label: {
                            HStack {
                                Image(systemName: child.type == "Season" ? "square.stack" : "play.rectangle")
                                VStack(alignment: .leading) {
                                    Text(child.name)
                                    Text(child.metaLine)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: 章节（拿不到隐藏；接入点 = BaseItemDto.Chapters）

    @ViewBuilder
    private var chaptersSection: some View {
        if let chapters = displayedItem.chapters, !chapters.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("章节（\(chapters.count)）").font(.headline)
                ForEach(chapters) { chapter in
                    HStack {
                        Image(systemName: "list.number")
                            .foregroundStyle(.secondary)
                        Text(chapter.displayTitle)
                            .font(.footnote)
                        Spacer()
                    }
                }
            }
        }
    }

    // MARK: 其他版本（G2；开关关或单服务器隐藏）

    /// 「其他版本」候选（跨服务同名条目）。
    private struct VersionMatch: Identifiable {
        var server: EmbyServerConfig
        var item: EmbyItem

        var id: String { "\(server.id.uuidString)|\(item.id)" }
        var bitrate: Int? { item.bitrate }
    }

    @ViewBuilder
    private var otherVersionsSection: some View {
        if flags.multiServiceVersions, !otherVersions.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("其他版本（\(otherVersions.count)）").font(.headline)
                ForEach(otherVersions) { match in
                    NavigationLink {
                        DetailView(item: match.item, server: match.server)
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "film.stack")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(match.item.name)
                                    .font(.footnote)
                                    .lineLimit(1)
                                // 服务名 · 码率 · 容器（strings.xml:
                                // multiple_server_version_tip「在详情展示其他服务相关资源，按码率大小排序」）。
                                Text("\(match.server.name) · \(match.item.versionMetaLine)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                        }
                    }
                }
            }
        }
    }

    /// 跨服务同名搜索：TaskGroup 并行，同名（忽略大小写）条目按码率降序。
    private func loadOtherVersions() async {
        guard flags.multiServiceVersions else { otherVersions = []; return }
        let servers = appState.serverManager.servers
        guard servers.count >= 2 else { otherVersions = []; return }
        let currentServerID = server?.id ?? appState.serverManager.currentServer?.id
        let name = displayedItem.name
        let selfID = displayedItem.id
        var collected: [VersionMatch] = []
        await withTaskGroup(of: [VersionMatch].self) { group in
            for candidate in servers {
                group.addTask {
                    let searchClient = EmbyClient(config: candidate)
                    let found = (try? await searchClient.fetchSearchResults(term: name)) ?? []
                    return found.compactMap { item in
                        guard item.name.compare(name, options: .caseInsensitive)
                                == .orderedSame else { return nil }
                        // 排除当前服务器上的本条目。
                        if item.id == selfID, candidate.id == currentServerID { return nil }
                        return VersionMatch(server: candidate, item: item)
                    }
                }
            }
            for await partial in group { collected.append(contentsOf: partial) }
        }
        guard !Task.isCancelled else { return }
        otherVersions = collected.sorted { ($0.bitrate ?? 0) > ($1.bitrate ?? 0) }
    }

    // MARK: 相似推荐（失败隐藏）

    @ViewBuilder
    private var similarSection: some View {
        if let client = embyClient, !similarItems.isEmpty {
            HorizontalPosterRow(title: "相似推荐",
                                items: Array(similarItems.prefix(20)),
                                client: client) { similar in
                DetailView(item: similar)
            }
        }
    }

    // MARK: 操作区

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("操作").font(.headline)

            // 收藏 / 观看状态 / 下载 / 删除
            HStack(spacing: 12) {
                Button {
                    toggleFavorite()
                } label: {
                    Label(displayedItem.userData?.favorite == true ? "取消收藏" : "收藏",
                          systemImage: displayedItem.userData?.favorite == true ? "heart.fill" : "heart")
                }
                .disabled(busyAction != nil)

                // 标记已看 / 未看（G3：PlayedItems POST/DELETE）。
                Button {
                    togglePlayed()
                } label: {
                    Label(displayedItem.userData?.played == true ? "标记未看" : "标记已看",
                          systemImage: displayedItem.userData?.played == true
                          ? "arrow.uturn.backward.circle"
                          : "checkmark.circle")
                }
                .disabled(busyAction != nil)

                Button {
                    downloadItem()
                } label: {
                    Label("下载", systemImage: "arrow.down.circle")
                }

                Button(role: .destructive) {
                    showDeleteConfirm = true
                } label: {
                    Label("删除", systemImage: "trash")
                }
                .disabled(busyAction != nil)
            }
            .font(.footnote)

            #if os(iOS)
            Button {
                showDanmakuImporter = true
            } label: {
                Label("导入弹幕文件", systemImage: "text.bubble")
            }
            .font(.footnote)
            #endif

            // G18 库级刷新（文件夹类条目：剧集/季/合集/目录）。
            if isFolderLike {
                Button {
                    refreshInitialMode = .metadata
                    showRefreshSheet = true
                } label: {
                    Label("刷新元数据", systemImage: "arrow.clockwise")
                }
                .font(.footnote)
                .disabled(busyAction != nil)

                Button {
                    refreshInitialMode = .rescan
                    showRefreshSheet = true
                } label: {
                    Label("扫描媒体库文件", systemImage: "doc.text.magnifyingglass")
                }
                .font(.footnote)
                .disabled(busyAction != nil)
            }

            // 发送到 TV（G4：LAN 通道优先，兜底播放列表「来自 iPhone」）。
            Button {
                sendToTV()
            } label: {
                HStack {
                    if busyAction == "正在发送到 TV…" { ProgressView() }
                    Label("发送到 TV", systemImage: "tv")
                }
            }
            .font(.footnote)
            .disabled(busyAction != nil)

            // Trakt 同步（G16；strings.xml: vip_feature_sync_trakt
            // 「Trakt 同步：同步观看历史与播放进度。」）。未登录时给引导提示。
            if !appSettings.traktAccessToken.isEmpty {
                Button {
                    pushTraktHistory()
                } label: {
                    HStack {
                        if busyAction == "正在推送到 Trakt…" { ProgressView() }
                        Label("推送到 Trakt", systemImage: "arrow.up.forward.app")
                    }
                }
                .font(.footnote)
                .disabled(busyAction != nil)

                Button {
                    showTraktRating = true
                } label: {
                    Label("Trakt 评分", systemImage: "star")
                }
                .font(.footnote)
                .disabled(busyAction != nil || !appSettings.traktRatingSyncEnabled)
            } else {
                Text("未检测到有效的 Trakt 登录。请先在设置页 Trakt 分节登录（设备码激活）。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            // 一键获取详情（Phase C C4：TMDB 匹配 → 回填建议 → 确认后写回 Emby）。
            Button {
                Task { await fetchTmdbSuggestion() }
            } label: {
                HStack {
                    if isFetchingTmdb { ProgressView() }
                    Label("一键获取详情（TMDB）", systemImage: "arrow.triangle.2.circlepath")
                }
            }
            .font(.footnote)
            .disabled(busyAction != nil || isFetchingTmdb)

            if let danmakuMessage = danmakuImportMessage {
                Text(danmakuMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Text("写入 Emby（定制点 4）").font(.headline)
            FlowButtonsLayout {
                Button {
                    applyRemoteSearch()
                } label: {
                    Label("刮削写回 RemoteSearch", systemImage: "sparkles")
                }
                .disabled(busyAction != nil)

                Button {
                    openEditSheet()
                } label: {
                    Label("编辑元数据", systemImage: "pencil")
                }
                .disabled(busyAction != nil)

                Button {
                    uploadPoster()
                } label: {
                    Label("上传海报", systemImage: "photo")
                }
                .disabled(busyAction != nil)

                Button {
                    addToPlaylist()
                } label: {
                    Label("加入播放列表", systemImage: "list.bullet")
                }
                .disabled(busyAction != nil)
            }
            if let busyAction {
                HStack { ProgressView(); Text(busyAction) }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            NavigationLink {
                WriteLogView()
            } label: {
                Label("查看写入记录", systemImage: "clock.arrow.circlepath")
            }
            .font(.footnote)
        }
    }

    private var editSheet: some View {
        NavigationView {
            Form {
                TextField("名称", text: $editName)
                TextField("简介", text: $editOverview)
            }
            .navigationTitle("编辑元数据")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showEditSheet = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        showEditSheet = false
                        updateMetadata()
                    }
                    .disabled(editName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    // MARK: 行为

    private func loadDetail() async {
        guard let client = embyClient else { return }
        isLoadingChildren = true
        do {
            async let detailTask = client.fetchItem(id: item.id)
            async let childrenTask = client.fetchChildren(of: item.id)
            detail = try await detailTask
            children = (try? await childrenTask) ?? []
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoadingChildren = false

        // 电视剧：默认选中第一季并加载集数。
        if displayedItem.type == "Series", let firstSeason = seasons.first {
            selectedSeasonID = firstSeason.id
            await loadSeasonEpisodes(firstSeason.id)
        }

        // 相似推荐：失败隐藏该节。
        similarItems = (try? await client.fetchSimilar(itemID: item.id)) ?? []

        // 其他版本（G2）：跨服务同名搜索（开关关/单服务器直接隐藏）。
        await loadOtherVersions()

        // N2 外部平台评分（TMDB + Trakt；失败静默隐藏）。
        await loadExternalRatings()
    }

    /// N2 外部评分加载：TMDB 走 detail vote_average（需 key + ProviderIds.Tmdb）；
    /// Trakt 走 /movies|shows/{id}（未登录降级为仅 api-key）。两者皆不可查直接返回。
    private func loadExternalRatings() async {
        guard appSettings.showExternalRatings else { return }
        let item = displayedItem
        let settings = AppSettings.shared
        let tmdbID = item.providerIds?.tmdb.flatMap(Int.init)
        let hasTmdbSource = !settings.tmdbApiKey.isEmpty && tmdbID != nil
        let hasTraktSource = !settings.traktAccessToken.isEmpty
            || item.providerIds?.tmdb != nil
            || item.providerIds?.imdb != nil
        guard hasTmdbSource || hasTraktSource else { return }

        if hasTmdbSource, let id = tmdbID {
            let mediaType = (item.type == "Series" || item.type == "Episode") ? "tv" : "movie"
            let client = TmdbClient(apiKey: settings.tmdbApiKey)
            tmdbRating = try? await client.detail(id: id, mediaType: mediaType).rating
        }
        if hasTraktSource {
            let trakt = TraktClient(accessToken: settings.traktAccessToken)
            let ids = await resolveTraktIDs()
            if !ids.isEmpty {
                let contentType = (item.type == "Episode" || item.type == "Series") ? "shows" : "movies"
                traktRating = try? await trakt.fetchRating(contentType: contentType, ids: ids)
            }
        }
    }

    private func loadSeasonEpisodes(_ seasonID: String?) async {
        guard let client = embyClient, let seasonID else {
            seasonEpisodes = []
            return
        }
        isLoadingEpisodes = true
        seasonEpisodes = (try? await client.fetchChildren(of: seasonID))?
            .filter { $0.type == "Episode" } ?? []
        isLoadingEpisodes = false
    }

    private func openEditSheet() {
        editName = displayedItem.name
        editOverview = displayedItem.overview ?? ""
        showEditSheet = true
    }

    private func applyRemoteSearch() {
        guard let client = embyClient else { return }
        busyAction = "正在写回刮削结果…"
        Task {
            let ok = await bridge.perform(.remoteSearchApply,
                                          itemID: item.id,
                                          itemName: item.name) {
                // 用条目自身 ID 作为远端搜索结果做演示性写回；
                // 正式版可先调 RemoteSearch 查询接口再 Apply。
                let result = try await client.applyRemoteSearch(itemID: item.id,
                                                                remoteItemID: item.id,
                                                                remoteName: item.name)
                return "已写回：\(result.name)"
            }
            busyAction = nil
            actionMessage = ok ? "RemoteSearch/Apply 成功" : "RemoteSearch/Apply 失败"
        }
    }

    // MARK: 一键获取详情（Phase C C4：TMDB 匹配 → 建议 → 写回）

    /// TMDB 匹配：ProviderIds.Tmdb 已知直接走 detail；否则按名称（+年份）search。
    /// 「填写 ID 时按电视剧 ID 匹配…」——Emby 已有 TMDB id 时最优先。
    private func fetchTmdbSuggestion() async {
        let settings = AppSettings.shared
        guard !settings.tmdbApiKey.isEmpty else {
            actionMessage = "TMDB 未配置：请在设置「TMDB」填 API key。"
            return
        }
        isFetchingTmdb = true
        defer { isFetchingTmdb = false }
        let client = TmdbClient(settings: settings)
        let year = displayedItem.productionYear.map(String.init)
        do {
            let suggestion = try await client.match(name: displayedItem.name,
                                                    year: year,
                                                    tmdbID: displayedItem.providerIds?.tmdb)
            guard let suggestion, !suggestion.name.isEmpty else {
                actionMessage = "TMDB 未匹配到「\(displayedItem.name)」"
                return
            }
            tmdbSuggestion = suggestion
            showTmdbFetchConfirm = true
        } catch {
            actionMessage = "TMDB 获取失败：\(error.localizedDescription)"
        }
    }

    /// TMDB 回填建议：用户确认后走既有 updateMetadata 写回 Emby。
    private var tmdbFetchSheet: some View {
        NavigationView {
            Form {
                if let suggestion = tmdbSuggestion {
                    LabeledContent("名称", value: suggestion.name)
                    if let year = suggestion.year, !year.isEmpty {
                        LabeledContent("年份", value: year)
                    }
                    if let runtime = suggestion.runtimeMinutes, runtime > 0 {
                        LabeledContent("时长", value: "\(runtime) 分钟")
                    }
                    if let overview = suggestion.overview, !overview.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("剧情").font(.caption).foregroundStyle(.secondary)
                            Text(overview)
                        }
                    }
                }
            }
            .navigationTitle("一键获取详情")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showTmdbFetchConfirm = false }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("写回 Emby") {
                        showTmdbFetchConfirm = false
                        applyTmdbSuggestion()
                    }
                }
            }
        }
    }

    private func applyTmdbSuggestion() {
        guard let client = embyClient, let suggestion = tmdbSuggestion else { return }
        busyAction = "正在写回 TMDB 详情…"
        let year = suggestion.year.flatMap(Int.init)
        Task {
            let ok = await bridge.perform(.metadataUpdate,
                                          itemID: displayedItem.id,
                                          itemName: suggestion.name) {
                try await client.updateMetadata(itemID: displayedItem.id,
                                                name: suggestion.name,
                                                overview: suggestion.overview,
                                                productionYear: year ?? displayedItem.productionYear)
                return "TMDB 详情已写回"
            }
            busyAction = nil
            actionMessage = ok ? "TMDB 详情已写回" : "TMDB 详情写回失败"
            if ok {
                detail?.name = suggestion.name
                detail?.overview = suggestion.overview
                if let year { detail?.productionYear = year }
            }
        }
    }

    private func updateMetadata() {
        guard let client = embyClient else { return }
        busyAction = "正在更新元数据…"
        Task {
            let ok = await bridge.perform(.metadataUpdate,
                                          itemID: item.id,
                                          itemName: editName) {
                try await client.updateMetadata(itemID: item.id,
                                                name: editName,
                                                overview: editOverview,
                                                productionYear: displayedItem.productionYear)
                return "名称/简介已更新"
            }
            busyAction = nil
            actionMessage = ok ? "MetadataEditor 更新成功" : "MetadataEditor 更新失败"
            if ok { detail?.name = editName; detail?.overview = editOverview }
        }
    }

    private func uploadPoster() {
        guard let client = embyClient else { return }
        busyAction = "正在上传海报…"
        let png = Self.renderPosterPNG(title: displayedItem.name)
        Task {
            let ok = await bridge.perform(.imageUpload,
                                          itemID: item.id,
                                          itemName: item.name) {
                try await client.uploadImage(itemID: item.id,
                                             imageType: "Primary",
                                             data: png,
                                             mimeType: "image/png")
                return "海报 \(png.count) 字节已上传"
            }
            busyAction = nil
            actionMessage = ok ? "图片上传成功" : "图片上传失败"
        }
    }

    private func addToPlaylist() {
        guard let client = embyClient else { return }
        busyAction = "正在写入播放列表…"
        Task {
            let ok = await bridge.perform(.playlistWrite,
                                          itemID: item.id,
                                          itemName: item.name) {
                let playlistID = try await client.savePlaylist(name: EmbyClient.defaultPlaylistName,
                                                               itemIDs: [item.id])
                return "已加入「\(EmbyClient.defaultPlaylistName)」（\(playlistID.prefix(8))）"
            }
            busyAction = nil
            actionMessage = ok ? "播放列表写入成功" : "播放列表写入失败"
        }
    }

    /// 发送到 TV（G4 / 4c-0S）：优先 LAN 通道（SendToTVHost 向已配对 TV POST，
    /// async 应答驱动）；未送达（未发现 / 401 / 400）走兜底——写 Emby 播放列表
    /// 「来自 iPhone」+ 提示原因（lastDeliveryError）；两路都记 WriteBridge。
    /// 4c-0T 🟡：在途任务被更新一次发送 cancel（lastDeliveryCancelled）→
    /// 不走播放列表兜底——后一次全量载荷已含前一次，免重复写入。
    private func sendToTV() {
        guard let client = embyClient else { return }
        let payload = SendPayload(itemID: displayedItem.id,
                                  name: displayedItem.name,
                                  artworkURL: client.itemImageURL(itemID: displayedItem.id,
                                                                  type: "Primary",
                                                                  maxWidth: 480)?.absoluteString,
                                  sentAt: Date())
        busyAction = "正在发送到 TV…"
        Task {
            let host = SendToTVHost.shared
            let delivered = await host.send(payload)
            let cancelled = host.lastDeliveryCancelled
            let failureReason = delivered ? nil : host.lastDeliveryError
            let ok = await bridge.perform(.sendToTV,
                                          itemID: displayedItem.id,
                                          itemName: displayedItem.name) {
                if delivered {
                    return "LAN 通道已发送（pending \(host.pendingCount)）"
                }
                if cancelled {
                    return "被更新发送取代，免兜底写入"
                }
                // 兜底：LAN 未送达写播放列表（strings.xml: tmdb_send_to_tv_failed 语义）。
                _ = try await client.savePlaylist(name: SendToTVService.fallbackPlaylistName,
                                                  itemIDs: [displayedItem.id])
                return "LAN 未送达，已写入播放列表「来自 iPhone」"
            }
            busyAction = nil
            // 成功文案三态（delivered / cancelled / 兜底）——hoist 出嵌套三元：
            // 三元分支里塞带闭包的字符串插值，深层嵌套处解析器括号失配。
            let successMessage: String
            if delivered {
                successMessage = "已发送到 TV"
            } else if cancelled {
                successMessage = "已被更新发送取代（载荷已含本条目）"
            } else {
                successMessage = "已写入播放列表「来自 iPhone」\(failureReason.map { "（\($0)）" } ?? "（发送失败。请确认手机和 TV 在同一局域网）")"
            }
            actionMessage = ok ? successMessage : "发送失败。请确认手机和 TV 在同一局域网，并重试。"
            if ok {
                // P-f：成功触觉反馈（iOS only）。
                #if os(iOS)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                #endif
            }
        }
    }

    /// 标记已看 / 未看（G3：PlayedItems POST/DELETE；WriteBridge 记一次写入）。
    private func togglePlayed() {
        guard let client = embyClient else { return }
        let target = !(displayedItem.userData?.played ?? false)
        busyAction = target ? "正在标记已看…" : "正在标记未看…"
        Task {
            let ok = await bridge.perform(.playedToggle,
                                          itemID: displayedItem.id,
                                          itemName: displayedItem.name) {
                try await client.setPlayed(itemID: displayedItem.id, played: target)
                return target ? "已标记已看" : "已标记未看"
            }
            busyAction = nil
            actionMessage = ok ? (target ? "已标记已看" : "已标记未看") : "观看状态写入失败"
            if ok {
                // P-f（GAP-ROUND2 §3）：成功触觉反馈（iOS only）。
                #if os(iOS)
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                #endif
                // 本地即时更新（服务端 UserData 持久化，杀进程重进仍在）。
                var userData = detail?.userData ?? EmbyUserData()
                userData.played = target
                if target { userData.playbackPositionTicks = nil }
                detail?.userData = userData
            }
        }
    }

    private func toggleFavorite() {
        guard let client = embyClient else { return }
        let target = !(displayedItem.userData?.favorite ?? false)
        busyAction = target ? "正在收藏…" : "正在取消收藏…"
        Task {
            let ok = await bridge.perform(.favoriteToggle,
                                          itemID: item.id,
                                          itemName: displayedItem.name) {
                try await client.setFavorite(itemID: item.id, favorite: target)
                return target ? "已收藏" : "已取消收藏"
            }
            busyAction = nil
            actionMessage = ok ? (target ? "收藏成功" : "已取消收藏") : "收藏操作失败"
            if ok {
                var userData = detail?.userData ?? EmbyUserData()
                userData.favorite = target
                detail?.userData = userData
            }
        }
    }

    private func deleteItem() {
        guard let client = embyClient else { return }
        busyAction = "正在删除…"
        Task {
            let ok = await bridge.perform(.deleteItem,
                                          itemID: item.id,
                                          itemName: item.name) {
                try await client.deleteItem(id: item.id)
                return "条目已删除"
            }
            busyAction = nil
            if ok {
                dismiss()
            } else {
                actionMessage = "删除失败（可能需要服务器删除权限）"
            }
        }
    }

    // MARK: Trakt 推送 / 评分（batch4 G16）

    /// Trakt /sync body 键（Episode→episodes / Series→shows / 其余→movies）。
    private var traktSyncKey: String {
        switch displayedItem.type {
        case "Episode": return "episodes"
        case "Series": return "shows"
        default: return "movies"
        }
    }

    /// 搜索用 Trakt 类型（episodes 无独立搜索——按剧集名搜 show）。
    private var traktSearchType: String {
        switch displayedItem.type {
        case "Episode", "Series": return "show"
        default: return "movie"
        }
    }

    /// 判定文件夹类条目（G18 刷新入口可见性）。
    private var isFolderLike: Bool {
        ["Series", "Season", "BoxSet", "Collection", "Folder", "MusicAlbum",
         "MovieSet", "Playlist"].contains(displayedItem.type ?? "")
    }

    /// 解析 Trakt ids：ProviderIds 优先；缺失时按标题（Episode 用 SeriesName 兜底）搜索。
    private func resolveTraktIDs() async -> TraktItemIDs {
        let own = TraktItemIDs(providerIds: displayedItem.providerIds)
        if !own.isEmpty { return own }
        let trakt = TraktClient(accessToken: appSettings.traktAccessToken)
        let query = (displayedItem.type == "Episode")
            ? (displayedItem.seriesName ?? displayedItem.name)
            : displayedItem.name
        let found = try? await trakt.searchIDs(type: traktSearchType,
                                               query: query,
                                               year: displayedItem.productionYear)
        return found ?? own
    }

    private func pushTraktHistory() {
        guard let _ = embyClient else { return }
        let trakt = TraktClient(accessToken: appSettings.traktAccessToken)
        let item = displayedItem
        busyAction = "正在推送到 Trakt…"
        Task {
            let ids = await resolveTraktIDs()
            let ok = await bridge.perform(.traktSync,
                                          itemID: item.id,
                                          itemName: item.name) {
                guard !ids.isEmpty else {
                    throw EmbyError.transport("无可用 ID（ProviderIds 缺失且搜索未命中）")
                }
                _ = try await trakt.pushHistory(item: item)
                return "观看历史已推送到 Trakt"
            }
            busyAction = nil
            actionMessage = ok ? "Trakt 推送成功" : "Trakt 推送失败"
        }
    }

    private func pushTraktRating(_ rating: Int) {
        showTraktRating = false
        let trakt = TraktClient(accessToken: appSettings.traktAccessToken)
        let item = displayedItem
        let key = traktSyncKey
        busyAction = "正在推送 Trakt 评分…"
        Task {
            let ids = await resolveTraktIDs()
            let ok = await bridge.perform(.traktSync,
                                          itemID: item.id,
                                          itemName: item.name) {
                guard !ids.isEmpty else { throw EmbyError.transport("无可用 ID") }
                _ = try await trakt.pushRating(contentType: key, ids: ids, rating: rating)
                return "评分 \(rating) 已推送到 Trakt"
            }
            busyAction = nil
            actionMessage = ok ? "Trakt 评分已推送" : "Trakt 评分推送失败"
        }
    }

    /// Trakt 评分面板（1–10；写入 /sync/ratings）。
    private var traktRatingSheet: some View {
        NavigationView {
            Form {
                Section {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 5),
                              spacing: 10) {
                        ForEach(1...10, id: \.self) { value in
                            Button {
                                pushTraktRating(value)
                            } label: {
                                Text("\(value)")
                                    .font(.body.bold())
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(Color.accentColor.opacity(0.15),
                                                in: RoundedRectangle(cornerRadius: 8))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Trakt 评分（1–10）")
                } footer: {
                    Text("推送到 Trakt /sync/ratings；剧集条目按 show 维度评分。重复推送由 Trakt 服务端去重。")
                }
            }
            .navigationTitle("Trakt 评分")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { showTraktRating = false }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    /// G18 入队刷新（当前条目；服务器优先取跳转来源 server，否则当前服务）。
    private func enqueueRefresh(_ mode: LibraryRefreshMode) {
        guard let config = server ?? appState.serverManager.currentServer else {
            actionMessage = "缺少服务器配置"
            return
        }
        LibraryRefreshQueue.shared.enqueue(name: displayedItem.name,
                                           itemID: displayedItem.id,
                                           mode: mode,
                                           config: config)
        actionMessage = "已加入后台刷新队列"
    }

    private func downloadItem() {
        // 返工 #4：下载 URL 由 DownloadManager 现拼（Emby 原文件流）。
        guard DownloadManager.shared.enqueue(itemID: item.id,
                                             name: displayedItem.name) != nil else {
            actionMessage = "缺少服务器配置"
            return
        }
        actionMessage = "已加入下载队列"
    }

    private func importDanmaku(from result: Result<URL, Error>) {
        guard case .success(let url) = result else { return }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url),
              let comments = DanmakuStore.parse(data: data) else {
            danmakuImportMessage = "文件中没有可用的弹幕。"
            return
        }
        let truncated = Array(comments.prefix(DanmakuStore.renderLimit))
        danmakuStore.save(truncated, for: item.id)
        // strings.xml: danmaku_import_summary「已导入 %1$d 条弹幕，另有 %2$d 条未导入。」
        if comments.count > DanmakuStore.renderLimit {
            danmakuImportMessage = "已导入 \(truncated.count) 条弹幕，另有 \(comments.count - truncated.count) 条未导入（上限 \(DanmakuStore.renderLimit)）。"
        } else {
            danmakuImportMessage = "已导入 \(truncated.count) 条弹幕。"
        }
    }

    /// 生成一张占位海报 PNG（避免依赖资产目录）。
    private static func renderPosterPNG(title: String) -> Data {
        let size = CGSize(width: 300, height: 450)
        let renderer = UIGraphicsImageRenderer(size: size)
        let image = renderer.image { context in
            UIColor.systemTeal.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let attributes: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 24, weight: .bold),
                .foregroundColor: UIColor.white,
            ]
            let attributed = NSAttributedString(string: title, attributes: attributes)
            attributed.draw(in: CGRect(x: 20, y: size.height / 2 - 40, width: size.width - 40, height: 200))
        }
        return image.pngData() ?? Data()
    }
}

/// 简单的按钮流式布局（无换行测量需求，够用即可）。
struct FlowButtonsLayout<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) { content }
    }
}
