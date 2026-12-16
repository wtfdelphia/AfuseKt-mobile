import SwiftUI

/// iOS 媒体库首页：最近加入的电影/剧集 + 聚合搜索（PRO）。
struct LibraryView: View {
    @EnvironmentObject private var appState: AppState

    @State private var items: [EmbyItem] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var searchText = ""
    @State private var showSettings = false

    private var flags: FeatureFlags { appState.featureFlags }

    var body: some View {
        NavigationView {
            content
                .navigationTitle(searchText.isEmpty ? "媒体库" : "搜索：\(searchText)")
                .toolbar { toolbarContent }
        }
        .navigationViewStyle(.stack)
        .sheet(isPresented: $showSettings) {
            SettingsView()
        }
        .searchable(text: $searchText, prompt: "聚合搜索（PRO）")
        .onSubmit(of: .search) { load() }
        .refreshable { await reload() }
        .task { if items.isEmpty { await reload() } }
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .automatic) {
            Button {
                Task { await reload() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(isLoading)
        }
        ToolbarItem(placement: .automatic) {
            Button {
                showSettings = true
            } label: {
                Image(systemName: "gearshape")
            }
        }
        ToolbarItem(placement: .automatic) {
            NavigationLink {
                WriteLogView()
            } label: {
                Image(systemName: "square.and.pencil")
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        if isLoading && items.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在加载媒体库…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, items.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle").font(.largeTitle)
                Text(errorMessage).multilineTextAlignment(.center)
                Button("重试") { Task { await reload() } }
                    .buttonStyle(.borderedProminent)
            }
            .padding()
        } else if items.isEmpty {
            VStack(spacing: 8) {
                Text("媒体库为空").font(.title3)
                Text("确认 Emby 服务器上已有内容后下拉刷新。")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } else {
            List(items) { item in
                NavigationLink {
                    DetailView(item: item)
                } label: {
                    LibraryRow(item: item, client: client)
                }
            }
            .listStyle(.plain)
        }
    }

    private var client: EmbyClient? { appState.makeClient() }

    private func reload() async {
        guard let client else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let term = searchText.trimmingCharacters(in: .whitespaces)
            if !term.isEmpty && flags.aggregatedSearch {
                items = try await client.fetchSearchResults(term: term)
                appState.telemetry.logEvent("aggregated_search", parameters: ["term": term])
            } else {
                items = try await client.fetchHomeItems()
            }
            errorMessage = nil
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func load() {
        Task { await reload() }
    }
}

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
            AsyncImage(url: url) { image in
                image.resizable().aspectRatio(contentMode: .fill)
            } placeholder: {
                RoundedRectangle(cornerRadius: 6).fill(Color.gray.opacity(0.25))
            }
            .frame(width: 48, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        } else {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.gray.opacity(0.25))
                .frame(width: 48, height: 72)
        }
    }
}
