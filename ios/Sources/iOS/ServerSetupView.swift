import SwiftUI
import UniformTypeIdentifiers

/// iOS 首启配置页（Phase A §3-2 多服务器版）：
/// 「服务列表 + 添加（mDNS 发现沿用 LANDiscovery + 手动输入）/ 编辑 / 删除 / 切换当前」。
/// 配置存 ServerManager（App Group 多份 JSON），当前服务器同步写回 WriteBridge 单份配置。
struct ServerSetupView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var manager = ServerManager.shared
    @ObservedObject private var theme = ThemeStore.shared

    @State private var showingAddSheet = false
    @State private var editingConfig: EmbyServerConfig?

    var body: some View {
        NavigationView {
            List {
                // 三轮返工 #1：Keychain 写失败提示条（tokenSaveWarning）。
                if manager.tokenSaveWarning {
                    Section {
                        Label("Token 未安全保存，重启后可能需重新登录。",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                }
                serverListSection
                addSection
            }
            .navigationTitle("连接 Emby 服务器")
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button {
                        showingAddSheet = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .accessibilityLabel("添加服务器")
                }
            }
            .sheet(isPresented: $showingAddSheet) {
                ServerEditorView()
            }
            .sheet(item: $editingConfig) { config in
                ServerEditorView(existing: config)
            }
        }
        .navigationViewStyle(.stack)
        .tint(theme.accent)
    }

    // MARK: 服务列表

    private var serverListSection: some View {
        Section {
            if manager.servers.isEmpty {
                Text("还没有服务器，点右上角 + 添加一台。")
                    .foregroundStyle(.secondary)
            }
            ForEach(manager.servers) { config in
                Button {
                    // 点按 = 切换当前服务器。
                    manager.setCurrent(id: config.id)
                    appState.telemetry.logEvent("server_switched", parameters: ["host": config.host])
                } label: {
                    serverRow(config)
                }
                .buttonStyle(.plain)
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        manager.remove(config)
                    } label: {
                        Label("删除", systemImage: "trash")
                    }
                    Button {
                        editingConfig = config
                    } label: {
                        Label("编辑", systemImage: "pencil")
                    }
                    .tint(.blue)
                }
            }
        } header: {
            Text("我的服务器")
        } footer: {
            Text("连接成功后写入 App Group，tvOS 端免登录直接使用同一台服务器。")
        }
    }

    private func serverRow(_ config: EmbyServerConfig) -> some View {
        HStack {
            Image(systemName: config.kind == .jellyfin ? "j" : "network")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(config.name)
                        .foregroundStyle(.primary)
                    // Jellyfin / Emby 类型徽标（Phase C C2 探测结果）。
                    if config.kind != .emby {
                        Text(config.kind.displayName)
                            .font(.caption2)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.gray.opacity(0.25)))
                    }
                }
                Text("\(config.useHTTPS ? "https" : "http")://\(config.host):\(config.port)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if manager.currentServer?.id == config.id {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(theme.accent)
            }
        }
    }

    private var addSection: some View {
        Section {
            Button {
                showingAddSheet = true
            } label: {
                Label("添加服务器", systemImage: "plus.circle")
            }
        }
    }
}

// MARK: - 服务器编辑页（添加 / 编辑共用）

/// 添加 / 编辑单台服务器：局域网 mDNS 发现（LANDiscovery）+ 手动输入 + 账号认证。
private struct ServerEditorView: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var manager = ServerManager.shared
    @StateObject private var discovery = LANDiscovery()

    /// nil = 添加；非 nil = 编辑该配置。
    let existing: EmbyServerConfig?

    @State private var serverName: String
    @State private var host: String
    @State private var port: String
    @State private var useHTTPS: Bool
    @State private var username: String
    @State private var password = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?
    /// 服务类型（Phase C C2；连接成功后按 /System/Info 探测结果修正）。
    @State private var kind: ServerKind = .emby

    // 多线路（Phase C C1）
    @State private var showingAddLine = false
    @State private var newLineName = ""
    @State private var newLineURL = ""
    @State private var newLineIsBackup = false
    @State private var linesMessage: String?
    @State private var showLineExporter = false
    @State private var showLineImporter = false

    /// 当前服务器（编辑态）的线路列表。
    private var serverLines: [ServerLine] {
        existing.flatMap { manager.lines(of: $0.id) } ?? []
    }

    init(existing: EmbyServerConfig? = nil) {
        self.existing = existing
        _kind = State(initialValue: existing?.kind ?? .emby)
        _serverName = State(initialValue: existing?.name ?? "我的 Emby")
        _host = State(initialValue: existing?.host ?? "")
        _port = State(initialValue: existing.map { String($0.port) } ?? "8096")
        _useHTTPS = State(initialValue: existing?.useHTTPS ?? false)
        _username = State(initialValue: existing?.username ?? "")
    }

    var body: some View {
        NavigationView {
            Form {
                discoveredSection
                manualSection
                accountSection
                connectSection
                linesSection
            }
            .navigationTitle(existing == nil ? "添加服务器" : "编辑服务器")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear { discovery.start() }
        .onDisappear { discovery.stop() }
    }

    private var discoveredSection: some View {
        Section {
            if discovery.servers.isEmpty {
                HStack {
                    if discovery.isSearching {
                        ProgressView()
                        Text("正在局域网内寻找 Emby 服务器…")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("未发现服务器，可在下方手动输入 IP。")
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                ForEach(discovery.servers) { server in
                    Button {
                        apply(discovered: server)
                    } label: {
                        HStack {
                            Image(systemName: "network")
                            VStack(alignment: .leading) {
                                Text(server.name)
                                Text(server.host)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text("\(server.port)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("局域网发现")
        }
    }

    private var manualSection: some View {
        Section("手动输入") {
            // 服务类型（Phase C C2）：Jellyfin 与 Emby API 基本兼容，仅作徽标与探测记录；
            // 连接成功后以 /System/Info 的 ProductName 自动修正。Plex 独立 REST 留 Phase D。
            Picker("类型", selection: $kind) {
                ForEach([ServerKind.emby, .jellyfin]) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            TextField("服务器名称", text: $serverName)
            TextField("主机 / IP", text: $host)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled()
            TextField("端口", text: $port)
                .keyboardType(.numberPad)
            Toggle("使用 HTTPS", isOn: $useHTTPS)
        }
    }

    private var accountSection: some View {
        Section("账号（可留空使用匿名访问）") {
            TextField("用户名", text: $username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("密码", text: $password)
        }
    }

    private var connectSection: some View {
        Section {
            Button {
                connect()
            } label: {
                HStack {
                    if isConnecting { ProgressView() }
                    Text(isConnecting ? "连接中…" : (existing == nil ? "添加并连接" : "保存"))
                        .frame(maxWidth: .infinity)
                }
            }
            .disabled(host.trimmingCharacters(in: .whitespaces).isEmpty || isConnecting)

            if let errorMessage {
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        } footer: {
            Text("保存后设为当前服务器；当前服务器同步写回 App Group，tvOS 端行为不变。")
        }
    }

    private func apply(discovered server: DiscoveredServer) {
        serverName = server.name
        host = server.host
        port = "\(server.port)"
    }

    private func connect() {
        isConnecting = true
        errorMessage = nil
        let trimmedHost = host.trimmingCharacters(in: .whitespaces)
        let portNumber = Int(port) ?? 8096
        let name = serverName.isEmpty ? "我的 Emby" : serverName

        Task {
            defer { isConnecting = false }
            do {
                var config = existing ?? EmbyServerConfig(name: name,
                                                          host: trimmedHost,
                                                          port: portNumber,
                                                          useHTTPS: useHTTPS,
                                                          username: username)
                config.name = name
                config.host = trimmedHost
                config.port = portNumber
                config.useHTTPS = useHTTPS
                config.username = username
                config.kind = kind
                let client = EmbyClient(config: config)
                if !username.isEmpty || !password.isEmpty {
                    _ = try await client.authenticate(username: username, password: password)
                }
                config = client.config
                // Jellyfin 探测（Phase C C2）：ProductName 含 jellyfin → 记录 .jellyfin；
                // API 路径差异处见 EmbyClient 注释（当前基本兼容）。
                if let info = try? await client.fetchSystemInfo() {
                    config.kind = info.detectedKind
                }

                if existing != nil {
                    manager.update(config)
                } else {
                    manager.add(config)
                }
                appState.telemetry.screenView("library")
                // 顺手同步一次资源库缓存，供 tvOS 读取。
                _ = try? await LibrarySyncService(bridge: appState.bridge).syncFromEmby()
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    // MARK: 多线路管理（Phase C C1）

    /// 多线路管理分节（仅编辑态）：线路列表（点按 = 设为当前）+ 增删 +
    /// 局域网优先标记 + 「从服务获取线路」+ 导出/导入。
    @ViewBuilder
    private var linesSection: some View {
        if let existing {
            Section {
                if serverLines.isEmpty && !showingAddLine {
                    Text("还没有附属线路；可手动添加，或向当前服务请求。")
                        .foregroundStyle(.secondary)
                }
                ForEach(serverLines) { line in
                    lineRow(line)
                }
                if showingAddLine {
                    addLineForm
                }
                Button {
                    showingAddLine.toggle()
                } label: {
                    Label(showingAddLine ? "收起" : "添加线路", systemImage: "plus.circle")
                               }
                Button {
                    Task { await fetchLinesFromService() }
                } label: {
                    Label("从服务获取线路", systemImage: "arrow.triangle.2.circlepath")
                }
                #if os(iOS)
                HStack {
                    Button {
                        showLineExporter = true
                    } label: {
                        Label("导出线路", systemImage: "square.and.arrow.up")
                    }
                    .disabled(serverLines.isEmpty)
                    Button {
                        showLineImporter = true
                    } label: {
                        Label("导入线路", systemImage: "square.and.arrow.down")
                    }
                }
                #endif
                if let linesMessage {
                    Text(linesMessage).font(.footnote).foregroundStyle(.secondary)
                }
            } header: {
                Text("多线路管理")
            } footer: {
                Text("生效顺序：当前线路 → 局域网优先 → 主线路 → 备用线路 → 原始线路；导出后可用于快捷配置其他APP。")
            }
            #if os(iOS)
            .fileExporter(isPresented: $showLineExporter,
                          document: LineJSONDocument(data: manager.exportLinesJSON(for: existing.id) ?? Data()),
                          contentType: .json,
                          defaultFilename: "\(existing.name)-线路.json") { _ in }
            .fileImporter(isPresented: $showLineImporter,
                          allowedContentTypes: [.json]) { result in
                if let url = try? result.get(),
                   url.startAccessingSecurityScopedResource() {
                    defer { url.stopAccessingSecurityScopedResource() }
                    if let data = try? Data(contentsOf: url) {
                        let added = manager.importLinesJSON(data, into: existing.id)
                        linesMessage = added > 0 ? "已导入 \(added) 条线路" : "没有新线路可导入"
                    }
                }
            }
            #endif
        }
    }

    /// 线路行：点按设为当前；星标切换局域网优先；侧滑删除。
    private func lineRow(_ line: ServerLine) -> some View {
        Button {
            guard let existing else { return }
            manager.setCurrentLine(line, on: existing.id)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(line.name.isEmpty ? "线路" : line.name)
                            .foregroundStyle(.primary)
                        if line.isBackup {
                            Text("备用")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.orange.opacity(0.25)))
                        }
                        if line.lanPriority {
                            Text("局域网优先")
                                .font(.caption2)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Capsule().fill(Color.green.opacity(0.25)))
                        }
                    }
                    Text(line.urlString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if existing?.currentLineID == line.id {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.blue)
                }
            }
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) {
                guard let existing else { return }
                manager.removeLine(line, from: existing.id)
            } label: {
                Label("删除", systemImage: "trash")
            }
            Button {
                guard let existing else { return }
                manager.setLANPriority(line, on: existing.id, enabled: !line.lanPriority)
            } label: {
                Label(line.lanPriority ? "取消局域网" : "局域网优先", systemImage: "wifi")
            }
            .tint(.green)
        }
    }

    /// 添加线路表单（线路名称可为空——strings.xml: line_name_optional）。
    private var addLineForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("线路名称（可为空）", text: $newLineName)
            TextField("线路地址（http(s)://…）", text: $newLineURL)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                .autocorrectionDisabled()
            Toggle("备用线路", isOn: $newLineIsBackup)
            Button {
                guard let existing else { return }
                let trimmed = newLineURL.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("http") else {
                    linesMessage = "线路地址需以 http(s):// 开头"
                    return
                }
                manager.addLine(ServerLine(name: newLineName,
                                           urlString: trimmed,
                                           isBackup: newLineIsBackup),
                                to: existing.id)
                newLineName = ""
                newLineURL = ""
                newLineIsBackup = false
                showingAddLine = false
                linesMessage = nil
            } label: {
                Text("保存线路").frame(maxWidth: .infinity)
            }
        }
    }

    /// 向当前服务请求可用线路（SystemInfo.LocalAddresses；
    /// 拿不到 → 「服务未返回可用线路，请手动添加」，strings.xml: server_lines_empty）。
    private func fetchLinesFromService() async {
        guard let existing, let client = appState.makeClient() else { return }
        do {
            let candidates = try await client.fetchLineCandidates()
            guard !candidates.isEmpty else {
                linesMessage = "服务未返回可用线路，请手动添加"
                return
            }
            for candidate in candidates {
                let host = URL(string: candidate)?.host ?? candidate
                manager.addLine(ServerLine(name: "线路 \(host)", urlString: candidate),
                                to: existing.id)
            }
            linesMessage = "已获取 \(candidates.count) 条候选线路"
        } catch {
            linesMessage = "服务未返回可用线路，请手动添加"
        }
    }
}

// MARK: - 线路导出文档（fileExporter 用）

/// 线路 JSON 导出文档：「导出后可用于快捷配置其他APP」（strings.xml: config_export_tip）。
struct LineJSONDocument: FileDocument {
    var data: Data

    init(data: Data) {
        self.data = data
    }

    static var readableContentTypes: [UTType] { [.json] }

    init(configuration: ReadConfiguration) throws {
        data = configuration.file.regularFileContents ?? Data()
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
