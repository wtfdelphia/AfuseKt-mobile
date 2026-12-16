import SwiftUI

/// 定制点 3：tvOS 首页。
/// - 启动即进媒体库：不要求 Afusekt 官方账号（OfficialAccountService 用 NoLoginAccountService）。
/// - Emby 配置来自 App Group 共享（iOS 端 ServerSetupView 写入）；
///   若共享配置为空，这里提供「免登录快速连接」：手动 IP 即可，无需注册/登录。
struct TVHomeView: View {
    @ObservedObject private var bridge = EmbyLANWriteBridge.shared

    var body: some View {
        Group {
            if bridge.serverConfig != nil {
                TVLibraryScreen()
            } else {
                TVQuickConnectScreen()
            }
        }
    }
}

// MARK: - 媒体库主屏（tvOS）

private struct TVLibraryScreen: View {
    @ObservedObject private var bridge = EmbyLANWriteBridge.shared
    /// 发送到 TV 接收端（G4：发现手机 NWListener 后拉取载荷）。
    @ObservedObject private var sendReceiver = SendToTVReceiver.shared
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
                    if !sendReceiver.received.isEmpty {
                        sentFromPhoneRow
                    }
                    libraryGrid
                }
                .padding(.horizontal, 40)
                .padding(.vertical, 24)
            }
        }
        .navigationTitle("Afusekt TV")
        .task {
            SendToTVReceiver.shared.start()
            await loadLibrary()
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
            TVDetailWrapper(item: item)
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
            Spacer()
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
