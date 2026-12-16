import SwiftUI

/// iOS 首页（Phase A §3-3）：
/// ① 顶部轮播 —— 当前服务 Top 推荐（CommunityRating 降序），点击进详情；
/// ② 继续观看 —— 本地播放记录 + 服务端 Resume 合并：按最近观看排序、
///    相同 ID 去重、最多 30 条（strings.xml: media_server_history_flat_tip）；
/// ③ 最近添加 —— fetchHomeItems（DateCreated 降序，strings.xml: new_add）。
/// 加载失败 / 为空有空状态与重试。
struct HomeView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var watchHistory = WatchHistoryStore.shared

    @State private var carouselItems: [EmbyItem] = []
    @State private var resumeItems: [EmbyItem] = []
    @State private var recentItems: [EmbyItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var client: EmbyClient? { appState.makeClient() }

    var body: some View {
        NavigationView {
            content
                .navigationTitle("首页")
                .refreshable { await reload() }
                .task {
                    if carouselItems.isEmpty && !isLoading {
                        adoptLegacyWatchRecords()
                        await reload()
                    }
                }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        if isLoading && carouselItems.isEmpty && recentItems.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载首页…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, carouselItems.isEmpty, recentItems.isEmpty {
            EmptyStateView(title: "加载失败",
                           message: errorMessage,
                           systemImage: "exclamationmark.triangle",
                           retryTitle: "重试") {
                Task { await reload() }
            }
        } else if carouselItems.isEmpty, recentItems.isEmpty, continueItems.isEmpty {
            EmptyStateView(title: "暂无内容",
                           message: "确认 Emby 服务器上已有内容后下拉刷新。",
                           systemImage: "film",
                           retryTitle: "刷新") {
                Task { await reload() }
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let client {
                        if !carouselItems.isEmpty {
                            carousel(client: client)
                        }
                        if !continueItems.isEmpty {
                            HorizontalPosterRow(title: "继续观看",
                                                items: continueItems,
                                                client: client) { item in
                                DetailView(item: item)
                            }
                        }
                        if !recentItems.isEmpty {
                            HorizontalPosterRow(title: "最近添加",
                                                items: recentItems,
                                                client: client) { item in
                                DetailView(item: item)
                            }
                        }
                    }
                }
                .padding(.vertical, 16)
            }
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
        guard let client else { return }
        isLoading = true
        defer { isLoading = false }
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
}

// MARK: - 轮播卡片

/// 轮播卡片：背景图 + 毛玻璃信息条（标题 / 信息行 / 简介两行）。
private struct HomeCarouselCard: View {
    let item: EmbyItem
    let client: EmbyClient

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CachedPosterImage(url: client.itemImageURL(itemID: item.id,
                                                       type: "Backdrop",
                                                       maxWidth: 720),
                              cornerRadius: 16)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name)
                    .font(.title3.bold())
                    .lineLimit(1)
                Text(item.metaLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let overview = item.overview, !overview.isEmpty {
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
