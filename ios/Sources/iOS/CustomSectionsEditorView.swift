import SwiftUI
import UniformTypeIdentifiers

// MARK: - 自定义栏目管理（batch4b G15，iOS）

/// 栏目管理页：列表（增删 / 排序 / 编辑）+ 导入导出 JSON + 「发送到 TV」。
/// - 数据：CustomSectionStore（App Group；iOS 编辑，tvOS 只消费）；
/// - 发送：iOS 端预取条目（CustomSectionResolver）随 G4 通道下发——
///   tvOS 无 TmdbClient key 也能渲染；
/// - 文案：strings.xml tmdb_custom_* / tmdb_send_to_tv_* 系列。
struct CustomSectionsEditorView: View {
    @ObservedObject private var store = CustomSectionStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var editing: CustomSection?
    @State private var showingAdd = false
    @State private var sectionToDelete: CustomSection?
    @State private var isSending = false
    @State private var message: String?
    @State private var showImporter = false
    @State private var showExporter = false
    /// 4c-1 T3：「从内置分类添加」弹层。
    @State private var showBuiltInGenre = false

    var body: some View {
        List {
            Section {
                if store.sections.isEmpty {
                    Text("还没有自定义栏目，点右上角 + 新增（TMDB 趋势 / 热门 / 类型、内容源目录）。")
                        .foregroundStyle(.secondary)
                }
                ForEach(store.sections) { section in
                    Button {
                        editing = section
                    } label: {
                        HStack {
                            Image(systemName: "rectangle.stack")
                                .foregroundStyle(.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(section.title)
                                    .foregroundStyle(.primary)
                                Text(section.kind.displayName
                                     + (section.param.isEmpty ? "" : "（\(section.param)）"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "line.3.horizontal")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) {
                            sectionToDelete = section
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        Button {
                            editing = section
                        } label: {
                            Label("编辑", systemImage: "pencil")
                        }
                        .tint(.blue)
                    }
                }
                .onMove { source, destination in
                    store.move(from: source, to: destination)
                }
            } header: {
                Text("自定义栏目")
            } footer: {
                Text("栏目按列表顺序展示；发送到 TV 后 TV 首页按栏目渲染（栏目数据由手机预取下发，TV 端不二次取数）。")
            }

            Section {
                Button {
                    showBuiltInGenre = true
                } label: {
                    Label("从内置分类添加", systemImage: "square.grid.2x2")
                }
            } header: {
                Text("内置分类")
            } footer: {
                Text("从 TMDB 内置电影 / 剧集类型快速添加栏目（按类型热度发现）。")
            }

            Section("传输") {
                Button {
                    sendToTV()
                } label: {
                    HStack {
                        if isSending { ProgressView() }
                        Text(isSending ? "正在发送自定义栏目…" : "发送到 TV")
                    }
                }
                .disabled(store.sections.isEmpty || isSending)

                Button {
                    showExporter = true
                } label: {
                    Label("导出自定义配置", systemImage: "square.and.arrow.up")
                }
                .disabled(store.sections.isEmpty)

                Button {
                    showImporter = true
                } label: {
                    Label("导入自定义栏目", systemImage: "square.and.arrow.down")
                }

                if let message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("栏目管理")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("关闭") { dismiss() }
            }
            ToolbarItem(placement: .automatic) {
                EditButton()
            }
            ToolbarItem(placement: .confirmationAction) {
                Button {
                    showingAdd = true
                } label: {
                    Image(systemName: "plus")
                }
            }
        }
        // strings.xml: tmdb_custom_delete_confirm。
        .alert("删除自定义栏目", isPresented: .init(get: { sectionToDelete != nil },
                                                    set: { if !$0 { sectionToDelete = nil } })) {
            Button("删除", role: .destructive) {
                if let section = sectionToDelete {
                    store.remove(section)
                }
                sectionToDelete = nil
            }
            Button("取消", role: .cancel) {}
        } message: {
            if let section = sectionToDelete {
                Text(String(format: "确定删除“%@”吗？保存首页配置后无法恢复。", section.title))
            }
        }
        .sheet(isPresented: $showingAdd) {
            CustomSectionFormView()
        }
        .sheet(item: $editing) { section in
            CustomSectionFormView(existing: section)
        }
        .sheet(isPresented: $showBuiltInGenre) {
            BuiltInGenrePickerView()
        }
        .fileExporter(isPresented: $showExporter,
                      document: CustomSectionsJSONDocument(data: store.exportJSON() ?? Data()),
                      contentType: .json,
                      defaultFilename: "自定义栏目.json") { _ in
            message = "已导出到下载文件夹：自定义栏目.json"
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.json]) { result in
            guard let url = try? result.get(),
                  url.startAccessingSecurityScopedResource() else { return }
            defer { url.stopAccessingSecurityScopedResource() }
            if let data = try? Data(contentsOf: url) {
                do {
                    let count = try store.importJSON(data)
                    // strings.xml: tmdb_custom_import_success。
                    message = "已导入 \(count) 个自定义栏目"
                } catch {
                    // strings.xml: tmdb_custom_import_failed。
                    message = "导入失败：\(error.localizedDescription)"
                }
            } else {
                message = "导入失败：文件读取失败"
            }
        }
    }

    // MARK: 发送到 TV

    private func sendToTV() {
        guard !store.sections.isEmpty else {
            // strings.xml: tmdb_send_to_tv_empty。
            message = "请先添加自定义栏目，再发送到 TV。"
            return
        }
        isSending = true
        message = nil
        Task {
            // iOS 端预取条目（TMDB key 缺失 / 源被删 → 空条目，TV 端隐藏该栏目）。
            let dtos = await CustomSectionResolver.resolve(store.sections)
            // 4c-0S：async 应答驱动——TV 401/400 时提示原因（lastDeliveryError）。
            let sent = await SendToTVHost.shared.sendControl(TVControlPayload(kind: .customSections,
                                                                              customSections: dtos))
            isSending = false
            if sent {
                // strings.xml: tmdb_send_to_tv_success。
                message = "已发送 \(dtos.count) 个自定义栏目到 TV"
            } else {
                message = SendToTVHost.shared.lastDeliveryError
                    ?? "发送失败。请确认手机和 TV 在同一局域网，并重新打开 TV 的导入二维码。"
            }
        }
    }
}

// MARK: - 栏目表单（新增 / 编辑）

/// 栏目表单：名称 + 种类 + 参数（类型名或内容源选择）。
private struct CustomSectionFormView: View {
    @ObservedObject private var store = CustomSectionStore.shared
    @ObservedObject private var contentManager = ContentSourceManager.shared
    @Environment(\.dismiss) private var dismiss

    let existing: CustomSection?

    @State private var title: String
    @State private var kind: CustomSectionKind
    @State private var param: String

    init(existing: CustomSection? = nil) {
        self.existing = existing
        _title = State(initialValue: existing?.title ?? "")
        _kind = State(initialValue: existing?.kind ?? .tmdbTrending)
        _param = State(initialValue: existing?.param ?? "")
    }

    var body: some View {
        NavigationView {
            Form {
                Section {
                    TextField("栏目名称", text: $title)
                } header: {
                    Text("栏目")
                }

                Section {
                    Picker("栏目种类", selection: $kind) {
                        ForEach(CustomSectionKind.allCases) { option in
                            Text(option.displayName).tag(option)
                        }
                    }
                    .pickerStyle(.menu)

                    if kind == .tmdbGenre {
                        TextField("类型名或 ID（如 喜剧 / 35）", text: $param)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    } else if kind == .contentSource {
                        if contentManager.sources.isEmpty {
                            Text("还没有内容源——请先在设置「内容源」添加。")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("内容源", selection: $param) {
                                Text("请选择").tag("")
                                ForEach(contentManager.sources) { source in
                                    Text(source.name).tag(source.id.uuidString)
                                }
                            }
                        }
                    }
                } header: {
                    Text("数据来源")
                } footer: {
                    Text("TMDB 栏目需要设置里的 TMDB API key；内容源栏目展示目录内文件名（无海报）。")
                }

                Section {
                    Button {
                        save()
                    } label: {
                        Text(existing == nil ? "添加" : "保存")
                            .frame(maxWidth: .infinity)
                    }
                    .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty
                              || (kind == .contentSource && param.isEmpty))
                }
            }
            // strings.xml: tmdb_custom_add_title / tmdb_custom_edit_title。
            .navigationTitle(existing == nil ? "新增自定义栏目" : "编辑自定义栏目")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }

    private func save() {
        var section = existing ?? CustomSection(title: "", kind: kind)
        section.title = title.trimmingCharacters(in: .whitespaces)
        section.kind = kind
        section.param = param.trimmingCharacters(in: .whitespaces)
        if existing == nil {
            store.add(section)
        } else {
            store.update(section)
        }
        dismiss()
    }
}

// MARK: - 导出文档（fileExporter 用）

/// 栏目 JSON 导出文档（与「导出自定义配置」语义对应）。
struct CustomSectionsJSONDocument: FileDocument {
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

// MARK: - 内置分类选择（4c-1 T3）

/// 「从内置分类添加」：TMDB 内置电影 / 剧集类型两组，点选即生成 tmdbGenre
/// 栏目（param = 类型名，genreDiscover 按名解析 ID + 热度降序）。
private struct BuiltInGenrePickerView: View {
    @ObservedObject private var store = CustomSectionStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                Section("电影类型") {
                    ForEach(BuiltInGenres.movie, id: \.self) { genre in
                        genreButton(genre)
                    }
                }
                Section("剧集类型") {
                    ForEach(BuiltInGenres.tv, id: \.self) { genre in
                        genreButton(genre)
                    }
                }
            }
            .navigationTitle("从内置分类添加")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func genreButton(_ genre: String) -> some View {
        Button {
            store.add(CustomSection(title: genre, kind: .tmdbGenre, param: genre))
            dismiss()
        } label: {
            HStack {
                Text(genre)
                Spacer()
                Image(systemName: "plus.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .buttonStyle(.plain)
    }
}
