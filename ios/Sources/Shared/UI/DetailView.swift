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

    // 写操作
    @State private var showEditSheet = false
    @State private var editName = ""
    @State private var editOverview = ""
    @State private var busyAction: String?
    @State private var actionMessage: String?
    @State private var showDeleteConfirm = false
    @State private var showDanmakuImporter = false

    // Phase C：在线字幕（C3）/ 一键获取详情（C4 TMDB）
    @State private var showSubtitleSearch = false
    @State private var showTmdbFetchConfirm = false
    @State private var tmdbSuggestion: TmdbDetail?
    @State private var isFetchingTmdb = false

    private var flags: FeatureFlags { appState.featureFlags }
    private var bridge: EmbyLANWriteBridge { appState.bridge }

    private var displayedItem: EmbyItem { detail ?? item }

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
                episodeSelectionSection
                childrenSection
                chaptersSection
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
        .confirmationDialog("删除条目", isPresented: $showDeleteConfirm, titleVisibility: .visible) {
            Button("删除「\(displayedItem.name)」", role: .destructive) { deleteItem() }
            Button("取消", role: .cancel) {}
        } message: {
            Text("需要服务器删除权限；删除后不可恢复。")
        }
        .fileImporter(isPresented: $showDanmakuImporter,
                      allowedContentTypes: [.json, .xml, .plainText]) { result in
            importDanmaku(from: result)
        }
        .task { await loadDetail() }
    }

    // MARK: 区块

    private var header: some View {
        Group {
            if let client = appState.makeClient(),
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

    /// 出品国家 / 工作室 / 官方分级（字段缺失即整行隐藏）。
    @ViewBuilder
    private var productionLine: some View {
        let country = displayedItem.productionCountries?.first
        let studio = displayedItem.studios?.first
        let rating = displayedItem.officialRating
        if country != nil || studio != nil || rating != nil {
            var parts: [String] = []
            if let rating, !rating.isEmpty { parts.append(rating) }
            if let country, !country.isEmpty { parts.append(country) }
            if let studio, !studio.isEmpty { parts.append(studio) }
            Text(parts.joined(separator: " · "))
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
                    .pickerStyle(.menu)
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

    // MARK: 相似推荐（失败隐藏）

    @ViewBuilder
    private var similarSection: some View {
        if let client = appState.makeClient(), !similarItems.isEmpty {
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

            // 收藏 / 下载 / 删除
            HStack(spacing: 12) {
                Button {
                    toggleFavorite()
                } label: {
                    Label(displayedItem.userData?.favorite == true ? "取消收藏" : "收藏",
                          systemImage: displayedItem.userData?.favorite == true ? "heart.fill" : "heart")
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

            Button {
                showDanmakuImporter = true
            } label: {
                Label("导入弹幕文件", systemImage: "text.bubble")
            }
            .font(.footnote)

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
        guard let client = appState.makeClient() else { return }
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
    }

    private func loadSeasonEpisodes(_ seasonID: String?) async {
        guard let client = appState.makeClient(), let seasonID else {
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
        guard let client = appState.makeClient() else { return }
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
        guard let client = appState.makeClient(), let suggestion = tmdbSuggestion else { return }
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
        guard let client = appState.makeClient() else { return }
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
        guard let client = appState.makeClient() else { return }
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
        guard let client = appState.makeClient() else { return }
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

    private func toggleFavorite() {
        guard let client = appState.makeClient() else { return }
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
        guard let client = appState.makeClient() else { return }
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

    private func downloadItem() {
        guard let client = appState.makeClient(),
              let url = client.streamingURL(itemID: item.id) else { return }
        DownloadManager.shared.enqueue(itemID: item.id,
                                       name: displayedItem.name,
                                       url: url)
        actionMessage = "已加入下载队列"
    }

    private func importDanmaku(from result: Result<[URL], Error>) {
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
