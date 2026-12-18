import SwiftUI

// MARK: - 资源库分面 / 布局 / 排序（Phase A §3-4）

/// 媒体库分面（电影 / 电视剧）。
enum LibraryFacet: String, CaseIterable, Identifiable {
    case movie = "电影"
    case series = "电视剧"

    var id: String { rawValue }
}

/// 布局模式：海报网格 / 列表。
enum LibraryLayout {
    case grid
    case list
}

/// 排序选项（名称升/降、年份新/旧）。
enum LibrarySortOption: String, CaseIterable, Identifiable {
    case nameAsc = "名称（A–Z）"
    case nameDesc = "名称（Z–A）"
    case yearDesc = "年份（最新优先）"
    case yearAsc = "年份（最早优先）"

    var id: String { rawValue }

    /// Emby /Items 的 SortBy 参数。
    var querySortBy: String {
        switch self {
        case .yearDesc, .yearAsc: return "ProductionYear"
        default: return "SortName"
        }
    }

    var isDescending: Bool {
        switch self {
        case .nameDesc, .yearDesc: return true
        default: return false
        }
    }
}

/// 资源库（媒体库）：
/// - 电影 / 电视剧分面（分段控件）；
/// - 网格 / 列表布局切换、排序（名称 / 年份）、年份与类型（Genres）筛选；
/// - 海报墙 LazyVGrid + ImageLoader + 占位态；
/// - 电视剧支持季度 / 集数层级下钻（fetchChildren）；点按进 DetailView。
///
/// tvOS 说明：本文件在 Shared 下双端编译，全部使用双端可用 API
/// （segmented Picker / LazyVGrid / sheet 筛选面板在 tvOS 均可编译）。
struct LibraryView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var theme = ThemeStore.shared
    /// G18 库刷新队列（串行 + 上限 10；角标与 toast 展示进度）。
    @ObservedObject private var refreshQueue = LibraryRefreshQueue.shared

    @State private var facet: LibraryFacet = .movie
    @State private var layout: LibraryLayout = .grid
    @State private var sortOption: LibrarySortOption = .nameAsc
    @State private var yearFilter: Int?
    @State private var genreFilter: String?
    @State private var showFilterSheet = false
    /// 观看状态过滤（G3 长按菜单「以播放记录展示」：全部 / 仅未看）。
    @State private var unwatchedOnly = false
    /// G18 刷新模式面板（长按菜单「扫描媒体库文件」触发）。
    @State private var refreshTarget: EmbyItem?
    @State private var refreshInitialMode: LibraryRefreshMode = .rescan
    #if os(iOS)
    /// G7 本地库入口（iOS only——fileImporter 选目录在 iOS 侧；
    /// tvOS 经 App Group 读扫描结果，入口在 TV 首页）。
    @State private var showLocalLibrary = false
    /// G17 共享元素转场（hero）：namespace / 选中条目 / 延迟推送开关。
    @Namespace private var heroNamespace
    @State private var heroItem: EmbyItem?
    @State private var heroNavigate = false
    #endif

    @State private var items: [EmbyItem] = []
    /// 层级下钻路径末端（nil = 库根；Series/Season 点击后入栈）。
    @State private var parentItem: EmbyItem?
    @State private var isLoading = false
    @State private var errorMessage: String?

    /// 默认布局跟随设置（libraryGridLayout：true = 海报网格）。
    init() {
        _layout = State(initialValue: AppSettings.shared.libraryGridLayout ? .grid : .list)
    }

    private var client: EmbyClient? { appState.makeClient() }

    var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                facetBar
                content
            }
            // G18 队列消息 toast（folder_refresh_* 文案；2.5s 自动消失）。
            .overlay(alignment: .bottom) {
                if let message = refreshQueue.lastMessage {
                    Text(message)
                        .font(.footnote)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.thinMaterial, in: Capsule())
                        .padding(.bottom, 12)
                        .task(id: message) {
                            try? await Task.sleep(nanoseconds: 2_500_000_000)
                            if !Task.isCancelled && refreshQueue.lastMessage == message {
                                refreshQueue.lastMessage = nil
                            }
                        }
                }
            }
            .navigationTitle(parentItem?.name ?? "资源库")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { toolbarContent }
            .sheet(isPresented: $showFilterSheet) {
                LibraryFilterSheet(sortOption: $sortOption,
                                   yearFilter: $yearFilter,
                                   genreFilter: $genreFilter,
                                   yearOptions: yearOptions,
                                   genreOptions: genreOptions)
            }
            // G18 刷新模式面板（双端可用；模式选择 + sync_mode_tip 说明）。
            .sheet(item: $refreshTarget) { target in
                LibraryRefreshModeSheet(itemName: target.name,
                                        initialMode: refreshInitialMode) { mode in
                    enqueueRefresh(target, mode: mode)
                }
            }
            #if os(iOS)
            .sheet(isPresented: $showLocalLibrary) {
                LocalLibraryView()
            }
            // G17 共享元素转场：hero overlay + 延迟推送详情 + 返回时还原。
            .overlay { heroOverlay }
            .background {
                NavigationLink(isActive: $heroNavigate) {
                    if let heroItem {
                        DetailView(item: heroItem)
                    }
                } label: {
                    EmptyView()
                }
            }
            .task(id: heroItem?.id) {
                guard heroItem != nil else { return }
                // hero 放大动画（~0.35s）结束后推详情。
                try? await Task.sleep(nanoseconds: 320_000_000)
                guard !Task.isCancelled else { return }
                heroNavigate = true
            }
            .onChange(of: heroNavigate) { navigate in
                guard !navigate else { return }
                // 详情关闭：hero 淡出还原网格态。
                withAnimation(.easeOut(duration: 0.25)) { heroItem = nil }
            }
            #endif
            .onChange(of: sortOption) { _ in
                Task { await reload() }
            }
            .refreshable { await reload() }
            .task {
                if items.isEmpty && !isLoading {
                    await reload()
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(theme.accent)
    }

    // MARK: 分面栏

    private var facetBar: some View {
        Picker("媒体库分面", selection: $facet) {
            ForEach(LibraryFacet.allCases) { option in
                Text(option.rawValue).tag(option)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.horizontal)
        .padding(.vertical, 8)
        .onChange(of: facet) { _ in
            // 切分面：退出下钻、清空筛选后重载。
            parentItem = nil
            yearFilter = nil
            genreFilter = nil
            Task { await reload() }
        }
    }

    // MARK: 工具栏

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        if parentItem != nil {
            ToolbarItem(placement: .cancellationAction) {
                Button {
                    parentItem = nil
                    Task { await reload() }
                } label: {
                    Label("返回上级", systemImage: "chevron.left")
                }
            }
        }
        ToolbarItem(placement: .automatic) {
            Button {
                layout = (layout == .grid) ? .list : .grid
                // 手动切换后同步为默认布局，下次进入沿用（Phase B 设置对齐）。
                AppSettings.shared.libraryGridLayout = (layout == .grid)
            } label: {
                Image(systemName: layout == .grid ? "list.bullet" : "square.grid.2x2")
            }
            .accessibilityLabel(layout == .grid ? "切换为列表" : "切换为网格")
        }
        ToolbarItem(placement: .automatic) {
            Button {
                showFilterSheet = true
            } label: {
                Image(systemName: yearFilter != nil || genreFilter != nil
                      ? "line.3.horizontal.decrease.circle.fill"
                      : "line.3.horizontal.decrease.circle")
            }
            .accessibilityLabel("排序与筛选")
        }
        ToolbarItem(placement: .automatic) {
            Button {
                Task { await reload() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .accessibilityLabel("刷新")
            .disabled(isLoading)
        }
        // G18 队列角标：有排队/执行中的刷新任务时展示进行中数量。
        if refreshQueue.activeCount > 0 {
            ToolbarItem(placement: .automatic) {
                HStack(spacing: 4) {
                    ProgressView()
                    Text("\(refreshQueue.activeCount)")
                        .font(.caption)
                }
                .accessibilityLabel("后台刷新中")
            }
        }
        #if os(iOS)
        // G7「本地」入口：本地库 + NFO（LocalLibraryView）。
        ToolbarItem(placement: .automatic) {
            Button {
                showLocalLibrary = true
            } label: {
                Image(systemName: "folder")
            }
            .accessibilityLabel("本地库")
        }
        #endif
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        if isLoading && items.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载媒体库…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, displayItems.isEmpty {
            EmptyStateView(title: "加载失败",
                           message: errorMessage,
                           systemImage: "exclamationmark.triangle",
                           retryTitle: "重试") {
                Task { await reload() }
            }
        } else if displayItems.isEmpty {
            EmptyStateView(title: parentItem == nil ? "媒体库为空" : "该目录下没有内容",
                           message: parentItem == nil
                           ? "确认 Emby 服务器上已有内容后刷新。"
                           : nil,
                           systemImage: "film",
                           retryTitle: parentItem == nil ? "刷新" : nil,
                           onRetry: parentItem == nil ? { Task { await reload() } } : nil)
        } else if layout == .grid {
            gridContent
        } else {
            listContent
        }
    }

    /// 海报墙：LazyVGrid + ImageLoader（占位/错误态在 CachedPosterImage 内）。
    private var gridContent: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 14)],
                      spacing: 16) {
                ForEach(displayItems) { item in
                    cell(for: item)
                }
            }
            .padding()
        }
    }

    private var listContent: some View {
        List(displayItems) { item in
            cell(for: item)
        }
        .listStyle(.plain)
    }

    /// 单元：Series / Season 点击下钻（fetchChildren），其余进详情；
    /// 长按菜单（G3）：标记已看 / 未看 + 未看过滤。
    @ViewBuilder
    private func cell(for item: EmbyItem) -> some View {
        let posterCell = PosterCell(item: item, client: client, posterWidth: 110)
        let menu = watchedMenuItems(for: item)
        if item.type == "Series" || item.type == "Season" {
            Button {
                parentItem = item
                Task { await reload() }
            } label: {
                posterCell
            }
            .buttonStyle(.plain)
            .contextMenu { menu }
        } else {
            #if os(iOS)
            // G17 共享元素转场：点按 → hero 放大 → 自动推详情
            // （isActive 隐藏链接承载 push；tvOS 走常规 NavigationLink）。
            Button {
                withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) {
                    heroItem = item
                }
            } label: {
                posterCell
                    .opacity(heroItem?.id == item.id ? 0 : 1)
                    .matchedGeometryEffect(id: item.id, in: heroNamespace)
            }
            .buttonStyle(.plain)
            .contextMenu { menu }
            #else
            NavigationLink {
                DetailView(item: item)
            } label: {
                posterCell
            }
            .buttonStyle(.plain)
            .contextMenu { menu }
            #endif
        }
    }

    #if os(iOS)
    /// G17 hero overlay：放大海报（matchedGeometryEffect 自网格单元动画而来）。
    @ViewBuilder
    private var heroOverlay: some View {
        if let heroItem {
            ZStack {
                Color.black.opacity(0.35)
                    .ignoresSafeArea()
                PosterCell(item: heroItem, client: client, posterWidth: 200)
                    .matchedGeometryEffect(id: heroItem.id, in: heroNamespace)
                    .padding(24)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
        }
    }
    #endif

    /// 长按菜单项（G3）：标记已看/未看 + 未看过滤。
    @ViewBuilder
    private func watchedMenuItems(for item: EmbyItem) -> some View {
        let played = item.userData?.played ?? false
        Button {
            setPlayed(item, played: !played)
        } label: {
            Label(played ? "标记未看" : "标记已看",
                  systemImage: played ? "arrow.uturn.backward" : "checkmark.circle")
        }
        Button {
            unwatchedOnly.toggle()
        } label: {
            Label(unwatchedOnly ? "显示全部" : "仅看未观看",
                  systemImage: "line.3.horizontal.decrease.circle")
        }
        // G18 库级刷新：元数据即时入队；扫描打开模式面板（完整/差异删除）。
        Button {
            enqueueRefresh(item, mode: .metadata)
        } label: {
            Label("刷新元数据", systemImage: "arrow.clockwise")
        }
        Button {
            refreshInitialMode = .rescan
            refreshTarget = item
        } label: {
            Label("扫描媒体库文件", systemImage: "doc.text.magnifyingglass")
        }
    }

    /// G18 入队刷新：服务器配置取当前服务（缺失时提示不入队）。
    private func enqueueRefresh(_ item: EmbyItem, mode: LibraryRefreshMode) {
        guard let config = appState.serverManager.currentServer else {
            refreshQueue.lastMessage = "缺少服务器配置"
            return
        }
        refreshQueue.enqueue(name: item.name, itemID: item.id, mode: mode, config: config)
    }

    /// 标记已看 / 未看（G3）：成功后本地更新对应条目（服务端持久化）。
    private func setPlayed(_ item: EmbyItem, played: Bool) {
        guard let client else { return }
        Task {
            do {
                try await client.setPlayed(itemID: item.id, played: played)
                guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
                var updated = items[index]
                var userData = updated.userData ?? EmbyUserData()
                userData.played = played
                if played { userData.playbackPositionTicks = nil }
                updated.userData = userData
                items[index] = updated
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: 筛选（本地推断：Genres 拿不到时列表自然为空选项）

    /// 本地筛选：年份 + 类型（Genres）+ 观看状态（G3）；排序已由服务端完成。
    private var displayItems: [EmbyItem] {
        items.filter { item in
            if let year = yearFilter, item.productionYear != year { return false }
            if let genre = genreFilter, !(item.genres ?? []).contains(genre) { return false }
            if unwatchedOnly, item.userData?.played == true { return false }
            return true
        }
    }

    private var yearOptions: [Int] {
        Array(Set(items.compactMap(\.productionYear))).sorted(by: >)
    }

    private var genreOptions: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in items {
            for genre in item.genres ?? [] where !seen.contains(genre) {
                seen.insert(genre)
                result.append(genre)
            }
        }
        return result.sorted()
    }

    // MARK: 加载

    private func reload() async {
        guard let client else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            if let parent = parentItem {
                // 层级下钻：Series → Seasons → Episodes。
                items = try await client.fetchChildren(of: parent.id)
            } else {
                let types: [String] = (facet == .movie) ? ["Movie"] : ["Series"]
                items = try await client.fetchItems(types: types,
                                                    parentID: nil,
                                                    recursive: false,
                                                    limit: 200,
                                                    sortBy: sortOption.querySortBy,
                                                    descending: sortOption.isDescending)
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - 排序与筛选面板

/// 排序 / 年份 / 类型筛选面板（双端编译安全的 Form + Picker）。
private struct LibraryFilterSheet: View {
    @Binding var sortOption: LibrarySortOption
    @Binding var yearFilter: Int?
    @Binding var genreFilter: String?
    let yearOptions: [Int]
    let genreOptions: [String]

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Form {
                Picker("排序", selection: $sortOption) {
                    ForEach(LibrarySortOption.allCases) { option in
                        Text(option.rawValue).tag(option)
                    }
                }
                Picker("年份", selection: $yearFilter) {
                    Text("全部年份").tag(Int?.none)
                    ForEach(yearOptions, id: \.self) { year in
                        Text(String(year)).tag(Int?.some(year))
                    }
                }
                Picker("类型", selection: $genreFilter) {
                    Text("全部类型").tag(String?.none)
                    ForEach(genreOptions, id: \.self) { genre in
                        Text(genre).tag(String?.some(genre))
                    }
                }
                Button("重置筛选") {
                    sortOption = .nameAsc
                    yearFilter = nil
                    genreFilter = nil
                }
            }
            .navigationTitle("排序与筛选")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 列表行（列表布局 / 搜索结果共用）

/// 列表行：海报 + 名称 + 信息行。
struct LibraryRow: View {
    let item: EmbyItem
    let client: EmbyClient?

    var body: some View {
        HStack(spacing: 12) {
            poster
            VStack(alignment: .leading, spacing: 4) {
                Text(item.name).font(.body)
                Text(item.metaLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var poster: some View {
        if let client, let url = client.itemImageURL(itemID: item.id, maxWidth: 160) {
            CachedPosterImage(url: url, cornerRadius: 6)
                .frame(width: 48, height: 72)
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.gray.opacity(0.25))
                .frame(width: 48, height: 72)
        }
    }
}

// MARK: - 刷新模式面板（batch4 G18）

/// 刷新模式选择面板（LibraryView 长按菜单 / DetailView 操作区共用）。
/// 双端可编译（Form + Picker + toolbar）；差异删除语义 footer 照抄 sync_mode_tip。
struct LibraryRefreshModeSheet: View {
    let itemName: String
    @State private var mode: LibraryRefreshMode
    let onConfirm: (LibraryRefreshMode) -> Void

    @Environment(\.dismiss) private var dismiss

    init(itemName: String,
         initialMode: LibraryRefreshMode,
         onConfirm: @escaping (LibraryRefreshMode) -> Void) {
        self.itemName = itemName
        _mode = State(initialValue: initialMode)
        self.onConfirm = onConfirm
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    Picker("模式", selection: $mode) {
                        ForEach(LibraryRefreshMode.allCases) { option in
                            Text(option.label).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } header: {
                    Text("刷新模式")
                } footer: {
                    // strings.xml: sync_mode_tip（差异删除语义）/ folder_refresh_limit。
                    Text(mode == .diffDelete
                         ? "先通过获取当前刷新资源库的所有数据，然后与本地数据对比，根据差异删除已删除文件。优点快速，缺点可能误删除；此配置只影响手动刷新。"
                         : "同时刷新过多文件夹容易触发网盘风控，每次最多 \(LibraryRefreshQueue.maxBatch) 个。")
                }
                Section {
                    Text("「\(itemName)」将加入后台刷新队列（串行处理，进度见资源库工具栏角标；杀进程后队列丢失）。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("刷新")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("加入队列") {
                        onConfirm(mode)
                        dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
