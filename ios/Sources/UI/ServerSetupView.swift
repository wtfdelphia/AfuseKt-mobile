import SwiftUI

/// iOS 首启配置页：局域网 mDNS 发现（NetService 封装）+ 手动 IP 兜底 + 账号认证。
struct ServerSetupView: View {
    @EnvironmentObject private var appState: AppState
    @StateObject private var discovery = LANDiscovery()

    @State private var serverName = "我的 Emby"
    @State private var host = ""
    @State private var port = "8096"
    @State private var useHTTPS = false
    @State private var username = ""
    @State private var password = ""
    @State private var isConnecting = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationView {
            Form {
                discoveredSection
                manualSection
                accountSection
                connectSection
            }
            .navigationTitle("连接 Emby 服务器")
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
                    Text(isConnecting ? "连接中…" : "连接")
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
            Text("连接成功后写入 App Group，tvOS 端免登录直接使用同一台服务器。")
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
                var config = EmbyServerConfig(name: name,
                                              host: trimmedHost,
                                              port: portNumber,
                                              useHTTPS: useHTTPS,
                                              username: username)
                let client = EmbyClient(config: config)
                if !username.isEmpty || !password.isEmpty {
                    _ = try await client.authenticate(username: username, password: password)
                }
                config = client.config
                appState.configure(config)
                // 顺手同步一次资源库缓存，供 tvOS 读取。
                _ = try? await LibrarySyncService(bridge: appState.bridge).syncFromEmby()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
