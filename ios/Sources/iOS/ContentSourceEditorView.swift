import SwiftUI

// MARK: - 内容源编辑（iOS，Phase C C2）

/// 内容源管理页：列表（Alist / WebDAV）+ 添加 / 编辑 / 删除。
/// 存 ContentSourceManager（App Group）；首页「内容源」入口浏览、设置页分节进入本页。
/// Alist 提示语义：strings.xml alist_dialog_tips「如果是115资源推荐使用Alist中的webdav服务…」
struct ContentSourceEditorView: View {
    @ObservedObject private var manager = ContentSourceManager.shared
    @Environment(\.dismiss) private var dismiss

    @State private var editing: ContentSourceConfig?
    @State private var showingAdd = false

    var body: some View {
        List {
            Section {
                if manager.sources.isEmpty {
                    Text("还没有内容源，点右上角 + 添加 Alist / WebDAV / 115 / 123。")
                        .foregroundStyle(.secondary)
                }
                ForEach(manager.sources) { source in
                    Button {
                        editing = source
                    } label: {
                        HStack {
                            Image(systemName: contentSourceKindIcon(source.kind))
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.name)
                                    .foregroundStyle(.primary)
                                Text(source.url)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(source.kind.displayName)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            manager.remove(source)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        Button {
                            editing = source
                        } label: {
                            Label("编辑", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                }
            } header: {
                Text("内容源")
            } footer: {
                Text("115 资源推荐用 Alist 中的 WebDAV 服务；Strm 为内容源内的 .strm 文件形态（内容即播放地址）。")
            }

            Section {
                Button {
                    showingAdd = true
                } label: {
                    Label("添加内容源", systemImage: "plus.circle")
                }
            }
        }
        .navigationTitle("内容源")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
            }
        }
        .sheet(isPresented: $showingAdd) {
            ContentSourceFormView()
        }
        .sheet(item: $editing) { source in
            ContentSourceFormView(existing: source)
        }
    }
}

// MARK: - 内容源表单

/// 添加 / 编辑单个内容源：类型 + 地址 + 凭据。
private struct ContentSourceFormView: View {
    @ObservedObject private var manager = ContentSourceManager.shared
    @Environment(\.dismiss) private var dismiss

    let existing: ContentSourceConfig?

    @State private var name: String
    @State private var kind: ContentSourceKind
    @State private var url: String
    @State private var token: String
    @State private var username: String
    @State private var password: String

    init(existing: ContentSourceConfig? = nil) {
        self.existing = existing
        _name = State(initialValue: existing?.name ?? "")
        _kind = State(initialValue: existing?.kind ?? .alist)
        _url = State(initialValue: existing?.url ?? "")
        _token = State(initialValue: existing?.token ?? "")
        _username = State(initialValue: existing?.username ?? "")
        _password = State(initialValue: existing?.password ?? "")
    }

    var body: some View {
        NavigationView {
            Form {
                Section("类型") {
                    Picker("内容源类型", selection: $kind) {
                        ForEach(ContentSourceKind.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
                Section("连接") {
                    TextField("名称", text: $name)
                    TextField(urlPlaceholder, text: $url)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                    if kind == .alist {
                        SecureField("Token（可留空匿名）", text: $token)
                    } else if kind == .webdav {
                        TextField("用户名", text: $username)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("密码", text: $password)
                    } else if kind == .pan115 {
                        // G12：115 登录 Cookie（浏览器登录后整段粘贴；SecretStore 通道）。
                        SecureField("Cookie（粘贴 115 登录 Cookie）", text: $token)
                    } else {
                        // G12：123 开放 API token（Bearer；SecretStore 通道）。
                        SecureField("API Token（Bearer）", text: $token)
                    }
                }
                Section {
                    Button {
                        save()
                    } label: {
                        Text(existing == nil ? "添加" : "保存")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(url.trimmingCharacters(in: .whitespaces).isEmpty && urlRequired)
                } footer: {
                    // strings.xml: alist_dialog_tips。
                    Text("如果是115资源推荐使用Alist中的webdav服务，如果非要使用Alist链接，可能会遇到无法播放的问题；115/123 网盘地址可留空（用默认开放 API 基址）。")
                }
            }
            .navigationTitle(existing == nil ? "添加内容源" : "编辑内容源")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    /// Alist / WebDAV 必须填地址；115 / 123 用默认开放 API 基址，可留空覆盖。
    private var urlRequired: Bool {
        kind == .alist || kind == .webdav
    }

    private var urlPlaceholder: String {
        switch kind {
        case .alist: return "Alist 地址（如 https://alist.example.com）"
        case .webdav: return "WebDAV 地址（如 http://nas:8080/dav）"
        case .pan115: return "API 地址（可留空，默认 proapi.115.com）"
        case .pan123: return "API 地址（可留空，默认 open-api.123pan.com）"
        }
    }

    private func save() {
        var config = existing ?? ContentSourceConfig(name: "", kind: kind, url: "")
        config.name = name.isEmpty ? kind.displayName : name
        config.kind = kind
        config.url = url.trimmingCharacters(in: .whitespaces)
        config.token = token
        config.username = username
        config.password = password
        if existing == nil {
            manager.add(config)
        } else {
            manager.update(config)
        }
        dismiss()
    }
}

/// 列表行图标（AList 外接徽标 / WebDAV 连线 / 网盘云）。
private func contentSourceKindIcon(_ kind: ContentSourceKind) -> String {
    switch kind {
    case .alist: return "externalbadge"
    case .webdav: return "externaldrive.connected.to.line.below"
    case .pan115, .pan123: return "cloud.fill"
    }
}
