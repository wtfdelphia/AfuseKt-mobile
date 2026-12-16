import SwiftUI

/// iOS 搜索页（Phase A §3-5）：
/// - 关键词搜索（防抖 ~300ms，复用 EmbyClient.fetchSearchResults）；
/// - 结果按类型分组（电影 / 剧集 / 单集）；
/// - 搜索历史（App Group 存储，可清除）；空态 / 加载态。
struct SearchView: View {
    @EnvironmentObject private var appState: AppState
    @ObservedObject private var history = SearchHistoryStore.shared

    @State private var searchText = ""
    @State private var results: [EmbyItem] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var errorMessage: String?
    @State private var searchTask: Task<Void, Never>?

    private var client: EmbyClient? { appState.makeClient() }

    var body: some View {
        NavigationView {
            content
                .navigationTitle("搜索")
                .searchable(text: $searchText, prompt: "搜索电影、剧集…")
                .onSubmit(of: .search) { commitSearch() }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: 内容

    @ViewBuilder
    private var content: some View {
        if isSearching && results.isEmpty {
            VStack(spacing: 12) {
                ProgressView()
                Text("正在搜索…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, results.isEmpty {
            EmptyStateView(title: "搜索失败",
                           message: errorMessage,
                           systemImage: "exclamationmark.triangle",
                           retryTitle: "重试") {
                runSearch(searchText.trimmingCharacters(in: .whitespaces))
            }
        } else if results.isEmpty {
            historyOrEmptyState
        } else {
            resultList
        }
    }

    /// 结果列表：按类型分组展示。
    private var resultList: some View {
        List {
            ForEach(groupedResults, id: \.title) { group in
                Section("\(group.title)（\(group.items.count)）") {
                    ForEach(group.items) { item in
                        NavigationLink {
                            DetailView(item: item)
                        } label: {
                            LibraryRow(item: item, client: client)
                        }
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    /// 空态：有历史 → 历史列表（可清除）；无历史 → 引导空态。
    private var historyOrEmptyState: some View {
        List {
            if history.terms.isEmpty {
                Section {
                    EmptyStateView(title: "搜索",
                                   message: "输入关键词，在全媒体库中搜索电影与剧集。")
                        .listRowSeparator(.hidden)
                }
            } else {
                Section {
                    ForEach(history.terms, id: \.self) { term in
                        Button {
                            searchText = term
                            commitSearch()
                        } label: {
                            HStack {
                                Image(systemName: "clock.arrow.circlepath")
                                    .foregroundStyle(.secondary)
                                Text(term)
                                    .foregroundStyle(.primary)
                                Spacer()
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text("搜索历史")
                        Spacer()
                        Button("清除历史") {
                            history.clear()
                        }
                        .font(.footnote)
                    }
                }
            }
        }
        .listStyle(.plain)
    }

    // MARK: 分组

    private struct SearchGroup {
        var title: String
        var items: [EmbyItem]
    }

    private var groupedResults: [SearchGroup] {
        var groups: [SearchGroup] = []
        let movies = results.filter { $0.type == "Movie" }
        let series = results.filter { $0.type == "Series" }
        let episodes = results.filter { $0.type != "Movie" && $0.type != "Series" }
        if !movies.isEmpty { groups.append(SearchGroup(title: "电影", items: movies)) }
        if !series.isEmpty { groups.append(SearchGroup(title: "剧集", items: series)) }
        if !episodes.isEmpty { groups.append(SearchGroup(title: "单集与其他", items: episodes)) }
        return groups
    }

    // MARK: 搜索（防抖 ~300ms）

    private func commitSearch() {
        let term = searchText.trimmingCharacters(in: .whitespaces)
        guard !term.isEmpty else { return }
        history.add(term)
        searchTask?.cancel()
        runSearch(term)
    }

    private func runSearch(_ term: String) {
        searchTask?.cancel()
        guard term.count >= 1 else {
            results = []
            hasSearched = false
            errorMessage = nil
            return
        }
        searchTask = Task {
            // 防抖：输入停顿 300ms 后才真正请求。
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled, let client else { return }
            isSearching = true
            defer {
                isSearching = false
                hasSearched = true
            }
            do {
                results = try await client.fetchSearchResults(term: term)
                errorMessage = nil
                appState.telemetry.logEvent("search", parameters: ["term": term])
            } catch {
                if !Task.isCancelled {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - 搜索历史存储（App Group）

/// 搜索历史：App Group UserDefaults（与 WriteBridge/LibrarySync 约定一致），最多 20 条。
final class SearchHistoryStore: ObservableObject {
    static let shared = SearchHistoryStore()

    private let defaults: UserDefaults
    private static let key = "afusekt.search.history"
    private static let limit = 20

    @Published private(set) var terms: [String] = []

    init(defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: EmbyLANWriteBridge.appGroupID) ?? .standard
        self.defaults = store
        self.terms = (store.array(forKey: Self.key) as? [String]) ?? []
    }

    func add(_ term: String) {
        let trimmed = term.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        var updated = terms.filter { $0 != trimmed }
        updated.insert(trimmed, at: 0)
        if updated.count > Self.limit {
            updated = Array(updated.prefix(Self.limit))
        }
        terms = updated
        defaults.set(updated, forKey: Self.key)
    }

    func clear() {
        terms = []
        defaults.removeObject(forKey: Self.key)
    }
}
