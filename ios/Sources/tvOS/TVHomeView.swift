import SwiftUI

/// 定制点 3：tvOS 首页。
/// - 启动即进媒体库：不要求 Afusekt 官方账号（OfficialAccountService 用 NoLoginAccountService）。
/// - Emby 配置来自 App Group 共享（iOS 端 ServerSetupView 写入）；
///   若共享配置为空，这里提供「免登录快速连接」：手动 IP 即可，无需注册/登录。
struct TVHomeView: View {
    @ObservedObject private var bridge = EmbyLANWriteBridge.shared
    /// 4c-0T：待确认配对（TV 弹层数据源——「「XX 的 iPhone」请求配对」）。
    @ObservedObject private var sendReceiver = SendToTVReceiver.shared
    /// 4c-0T：配对窗口状态（码只在窗口里显示，不常驻首页）。
    @ObservedObject private var pairing = PairingStore.shared

    var body: some View {
        Group {
            if bridge.serverConfig != nil {
                TVLibraryScreen()
            } else {
                TVQuickConnectScreen()
            }
        }
        // 4c-0T 🔴 4：指纹确认弹层盖在首页/快速连接之上——遥控器「允许」才存钥。
        .overlay {
            if sendReceiver.pendingPairing != nil {
                TVPairingConfirmOverlay()
            }
        }
    }
}

// MARK: - 媒体库主屏（tvOS）

private struct TVLibraryScreen: View {
    @ObservedObject private var bridge = EmbyLANWriteBridge.shared
    /// 发送到 TV 接收端（G4 / 4c-0：TV 开 listener，手机主动 POST 载荷）。
    @ObservedObject private var sendReceiver = SendToTVReceiver.shared
    /// G10：TV 栏目配置（iPhone 端配置，App Group 直读 + 通道下发）。
    @ObservedObject private var sectionStore = TVSectionStore.shared
    /// G7/G10：本地库分节（App Group 共享扫描结果，只读展示）。
    @ObservedObject private var localLibrary = LocalLibraryService.shared
    /// G10：字幕字体清单（TV 端下载成功后计数展示）。
    @ObservedObject private var fontStore = TVFontStore.shared
    /// G15：自定义栏目（iOS 端编辑后经 G4 通道下发 remoteSections；tvOS 只消费）。
    @ObservedObject private var customSections = CustomSectionStore.shared
    /// G10（4c-0S）：配对码（headerRow 展示——手机手动配对的唯一码来源）。
    @ObservedObject private var pairing = PairingStore.shared
    @StateObject private var appState = AppState()

    @State private var items: [EmbyItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    private let columns = [
        GridItem(.adaptive(minimum: 150), spacing: 16),
    ]

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    headerRow
                    // 「来自手机」横排（G4：接收即显示，点按进详情）。
                    if sectionStore.isVisible("phone"), !sendReceiver.received.isEmpty {
                        sentFromPhoneRow
                    }
                    // G10：本地库分节（栏目可见且有扫描结果时）。
                    if sectionStore.isVisible("local"), !localLibrary.items.isEmpty {
                        localLibrarySection
                    }
                    // G15：自定义栏目（iOS 下发 DTO；nil/空数组整体隐藏——降级守卫）。
                    if !customSections.remoteSections.isEmpty {
                        customSectionsHome
                    }
                    if sectionStore.isVisible("library") {
                        libraryGrid
                    }
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 24)
            }
        }
        .navigationTitle("Afusekt TV")
        .tint(ThemeStore.shared.accent)
        .task {
            SendToTVReceiver.shared.start()
            await loadLibrary()
        }
    }

    /// G10 本地库分节：App Group 共享扫描结果，点按直链播放
    /// （filePath 为同设备容器路径；跨设备仅展示——LocalLibraryService 注释）。
    private var localLibrarySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "本地库")
            LazyVGrid(columns: columns, spacing: 16) {
                ForEach(localLibrary.items) { item in
                    NavigationLink {
                        TVPlayerWrapper(item: item)
                    } label: {
                        TVLocalCell(item: item)
                    }
                }
            }
        }
    }

    /// G15 自定义栏目分节：iOS 预取的 DTO 直接渲染（tvOS 不二次取数——
    /// 无 TmdbClient key 也能显示海报）；单栏目条目为空则隐藏该栏目。
    /// 条目仅展示不进详情（点击匹配 Emby 的交互留在 iOS 端 HomeView）。
    private var customSectionsHome: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(customSections.remoteSections) { dto in
                if !dto.items.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionHeader(title: dto.title)
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(dto.items) { entry in
                                TVCustomPosterCell(entry: entry)
                            }
                        }
                    }
                }
            }
        }
    }

    /// 「来自手机」横排（G4）：载荷合成最小 EmbyItem（type=Video），
    /// 海报走 Emby 同 ID 图片接口（拿不到即占位图）。
    private var sentFromPhoneRow: some View {
        let client = bridge.serverConfig.map { EmbyClient(config: $0) }
        let items = sendReceiver.received.map { payload in
            EmbyItem(id: payload.itemID, name: payload.name, type: "Video")
        }
        return HorizontalPosterRow(title: "来自手机", items: items, client: client) { item in
            TVDetailWrapper(item: item, appState: appState)
        }
    }

    private var headerRow: some View {
        HStack(spacing: 16) {
            Text("媒体库")
                .font(.largeTitle.bold())
            if let config = bridge.serverConfig {
                Text("· \(config.name)")
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            // 4c-0T 🔴 1：配对码只在「配对新手机」窗口（2 分钟）里显示，
            // 不常驻 TV 首页；窗口外 /pair.json 一律拒绝。
            if pairing.pairingWindowOpen, let code = pairing.code {
                Text("· 配对码 \(code)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            // G10：字体清单指示（TVFontStore 下载成功后计数）。
            if !fontStore.fonts.isEmpty {
                Text("· \(fontStore.fonts.count) 个字幕字体")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            // 4c-0T：已配对手机列表 + 解除配对入口（🟡——phone 密钥不再只增不减）。
            NavigationLink {
                TVPairedPhonesScreen()
            } label: {
                Label("已配对手机", systemImage: "person.2")
            }
            // 4c-0T 🔴 1：配对窗口入口——开 2 分钟窗口并显示新码。
            Button {
                pairing.openPairingWindow()
            } label: {
                Label("配对新手机", systemImage: "plus.viewfinder")
            }
            .disabled(pairing.pairingWindowOpen)
            NavigationLink {
                WriteLogView()
            } label: {
                Label("写入记录", systemImage: "square.and.pencil")
            }
            Button {
                Task { await loadLibrary(force: true) }
            } label: {
                Label("重新同步", systemImage: "arrow.clockwise")
            }
            .disabled(isLoading)
        }
    }

    @ViewBuilder
    private var libraryGrid: some View {
        if isLoading {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载媒体库…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 80)
        } else if let errorMessage, items.isEmpty {
            VStack(spacing: 12) {
                Text(errorMessage).foregroundStyle(.secondary)
                Button("重试") { Task { await loadLibrary(force: true) } }
                    .buttonStyle(.borderedProminent)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 80)
        } else {
            LazyVGrid(columns: columns, spacing: 20) {
                ForEach(items) { item in
                    NavigationLink {
                        TVDetailWrapper(item: item, appState: appState)
                    } label: {
                        TVPosterCell(item: item)
                    }
                }
            }
        }
    }

    private func loadLibrary(force: Bool = false) async {
        guard let config = bridge.serverConfig else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            // 优先用 App Group 缓存（模拟「TV 端资源库由移动端同步」），为空或强制时直连 Emby。
            let cached = bridge.loadLibraryCache()
            if !force && !cached.isEmpty {
                items = cached
                errorMessage = nil
                return
            }
            let client = EmbyClient(config: config)
            items = try await client.fetchHomeItems()
            bridge.saveLibraryCache(items)
            errorMessage = nil
        } catch {
            // 直连失败但有缓存时，退回缓存展示。
            let cached = bridge.loadLibraryCache()
            if !cached.isEmpty {
                items = cached
            } else {
                errorMessage = error.localizedDescription
            }
        }
    }
}

/// tvOS 详情页包装：注入 AppState（tvOS 上用 NoLoginAccountService）。
private struct TVDetailWrapper: View {
    let item: EmbyItem
    let appState: AppState

    var body: some View {
        DetailView(item: item)
            .environmentObject(appState)
    }
}

/// G10 本地库播放包装：注入 AppState（PlayerView 的 @EnvironmentObject 依赖）。
private struct TVPlayerWrapper: View {
    let item: LocalMediaItem
    @StateObject private var appState = AppState()

    var body: some View {
        PlayerView(item: item.embyItem, directStreamURL: item.fileURL)
            .environmentObject(appState)
    }
}

/// G10 本地库单元：占位海报 + 名称/年份/NFO 徽标（无海报资源，占位即取舍）。
private struct TVLocalCell: View {
    let item: LocalMediaItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.gray.opacity(0.25))
                Image(systemName: "film")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
            }
            .frame(width: 150, height: 225)
            Text(item.name)
                .font(.subheadline)
                .lineLimit(1)
            HStack(spacing: 6) {
                if let year = item.year {
                    Text(String(year))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                if item.hasNFO {
                    Text("NFO")
                        .font(.caption2.bold())
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.thinMaterial, in: Capsule())
                }
            }
        }
    }
}

private struct TVPosterCell: View {
    let item: EmbyItem
    @ObservedObject private var bridge = EmbyLANWriteBridge.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            poster
            Text(item.name)
                .font(.subheadline)
                .lineLimit(1)
            Text(item.metaLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var poster: some View {
        if let config = bridge.serverConfig,
           let url = EmbyClient(config: config).itemImageURL(itemID: item.id, maxWidth: 300) {
            AsyncImage(url: url) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                Rectangle().fill(Color.gray.opacity(0.25))
            }
            .frame(width: 150, height: 225)
            .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            Rectangle()
                .fill(Color.gray.opacity(0.25))
                .frame(width: 150, height: 225)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
    }
}

// MARK: - G15 自定义栏目单元

/// 自定义栏目单元：AsyncImage 加载下发海报 URL（nil / 失败 → 占位图）。
private struct TVCustomPosterCell: View {
    let entry: CustomSectionEntryDTO

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let urlText = entry.artworkURL, let url = URL(string: urlText) {
                    AsyncImage(url: url) { image in
                        image.resizable().aspectRatio(contentMode: .fill)
                    } placeholder: {
                        Rectangle().fill(Color.gray.opacity(0.25))
                    }
                } else {
                    Rectangle().fill(Color.gray.opacity(0.25))
                }
            }
            .frame(width: 150, height: 225)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            Text(entry.name)
                .font(.subheadline)
                .lineLimit(1)
            if let year = entry.year, !year.isEmpty {
                Text(year)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - 免登录快速连接（tvOS 兜底）

private struct TVQuickConnectScreen: View {
    @ObservedObject private var bridge = EmbyLANWriteBridge.shared

    @State private var host = ""
    @State private var port = "8096"
    @State private var username = ""
    @State private var password = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationView {
            Form {
                Section("Emby 服务器（免登录直连）") {
                    TextField("主机 / IP", text: $host)
                    TextField("端口", text: $port)
                }
                Section("账号（可选）") {
                    TextField("用户名", text: $username)
                    SecureField("密码", text: $password)
                }
                Section {
                    Button {
                        connect()
                    } label: {
                        HStack {
                            if isConnecting { ProgressView() }
                            Text(isConnecting ? "连接中…" : "进入媒体库")
                        }
                    }
                    .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || isConnecting)
                    if let errorMessage {
                        Text(errorMessage).font(.footnote).foregroundStyle(.red)
                    }
                } footer: {
                    Text("tvOS 版不需要 Afusekt 官方账号：直接连同一台 Emby 服务器即可。")
                }
            }
            .navigationTitle("连接服务器")
        }
    }

    private func connect() {
        isConnecting = true
        errorMessage = nil
        let trimmedHost = host.trimmingCharacters(in: .whitespaces)
        let portNumber = Int(port) ?? 8096

        Task {
            defer { isConnecting = false }
            var config = EmbyServerConfig(name: "Emby (\(trimmedHost))",
                                          host: trimmedHost,
                                          port: portNumber,
                                          username: username)
            do {
                let client = EmbyClient(config: config)
                if !username.isEmpty || !password.isEmpty {
                    _ = try await client.authenticate(username: username, password: password)
                }
                config = client.config
                bridge.saveServerConfig(config)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
