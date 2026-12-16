import SwiftUI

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
        Section("我的服务器") {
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
        } footer: {
            Text("连接成功后写入 App Group，tvOS 端免登录直接使用同一台服务器。")
        }
    }

    private func serverRow(_ config: EmbyServerConfig) -> some View {
        HStack {
            Image(systemName: "network")
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(config.name)
                    .foregroundStyle(.primary)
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

    init(existing: EmbyServerConfig? = nil) {
        self.existing = existing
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
        let existingID = existing?.id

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
                let client = EmbyClient(config: config)
                if !username.isEmpty || !password.isEmpty {
                    _ = try await client.authenticate(username: username, password: password)
                }
                config = client.config

                if let existingID {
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
}
