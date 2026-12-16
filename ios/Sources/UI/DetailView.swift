import SwiftUI
import UIKit

/// 条目详情页：信息展示 + 子条目（季/集） + 四项写操作入口
/// （RemoteSearch 写回、元数据编辑、图片上传、加入播放列表）。
struct DetailView: View {
    let item: EmbyItem

    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var detail: EmbyItem?
    @State private var children: [EmbyItem] = []
    @State private var isLoadingChildren = false
    @State private var errorMessage: String?

    @State private var showEditSheet = false
    @State private var editName = ""
    @State private var editOverview = ""

    @State private var busyAction: String?
    @State private var actionMessage: String?

    private var flags: FeatureFlags { appState.featureFlags }
    private var bridge: EmbyLANWriteBridge { appState.bridge }

    private var displayedItem: EmbyItem { detail ?? item }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                metaSection
                if let overview = displayedItem.overview, !overview.isEmpty {
                    Text(overview)
                        .font(.body)
                }
                childrenSection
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
            if displayedItem.isPlayable {
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink {
                        PlayerView(item: displayedItem)
                    } label: {
                        Label("播放", systemImage: "play.fill")
                    }
                }
            }
        }
        .sheet(isPresented: $showEditSheet) { editSheet }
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
        }
    }

    @ViewBuilder
    private var childrenSection: some View {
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

    private var actionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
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
