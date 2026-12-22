import SwiftUI

// MARK: - 在线字幕搜索页（Phase C C3）

/// 在线字幕：provider 切换（assrt.net 免 key / OpenSubtitles key / 射手网 key）
/// + 关键词搜索 + 结果下载（App Group subtitles/{itemID}/）。
/// 无 key 的 provider 显示「去配置」（指向设置页「在线字幕」分节）。
/// 双端编译安全：List + TextField + Button，无 iOS-only 修饰符。
struct SubtitleSearchView: View {
    let item: EmbyItem

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var settings = AppSettings.shared

    @State private var query = ""
    @State private var selectedProviderID = "assrt"
    @State private var results: [SubtitleResult] = []
    @State private var isSearching = false
    @State private var downloadingID: String?
    @State private var message: String?
    @State private var errorMessage: String?
    @State private var downloadedFiles: [URL] = []

    /// 三个 provider（按 strings.xml 语义排序：assrt.net → OpenSubtitles → 射手网）。
    private var providers: [(id: String, provider: SubtitleProvider)] {
        [
            ("assrt", AssrtSubtitleProvider(token: settings.assrtToken)),
            ("opensubtitles", OpenSubtitlesProvider(apiKey: settings.openSubtitlesApiKey)),
            ("shooter", ShooterSubtitleProvider(token: settings.shooterToken)),
        ]
    }

    private var activeProvider: SubtitleProvider? {
        providers.first { $0.id == selectedProviderID }?.provider
    }

    var body: some View {
        NavigationView {
            List {
                searchSection
                resultsSection
                downloadedSection
            }
            .navigationTitle("在线字幕")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
            .onAppear { refreshDownloaded() }
            .navigationTitle("在线字幕 · \(item.name)")
        }
    }

    // MARK: 搜索

    private var searchSection: some View {
        Section {
            Picker("字幕来源", selection: $selectedProviderID) {
                ForEach(providers, id: \.id) { entry in
                    Text(entry.provider.displayName).tag(entry.id)
                }
            }
            .pickerStyle(.segmented)

            TextField("影片名称或自定义关键词", text: $query)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif

            HStack {
                Button {
                    Task { await search() }
                } label: {
                    HStack {
                        if isSearching { ProgressView() }
                        Text("搜索")
                    }
                }
                .disabled(query.trimmingCharacters(in: .whitespaces).isEmpty || isSearching)
                Spacer()
                if let activeProvider, !activeProvider.isConfigured {
                    Text("去配置").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if let errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(.red)
            }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.green)
            }
        } footer: {
            Text("字幕服务由assrt.net提供；OpenSubtitles / 射手网需在设置「在线字幕」填 key。")
        }
    }

    private var resultsSection: some View {
        Section("搜索结果") {
            if isSearching && results.isEmpty {
                HStack { ProgressView(); Text("搜索中…").foregroundStyle(.secondary) }
            } else if results.isEmpty {
                Text("没有找到匹配字幕，可切换来源、语言或修改搜索关键词。")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(results) { result in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(result.title)
                                .lineLimit(2)
                            Text("\(result.provider) · \(result.language)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button {
                            Task { await download(result) }
                        } label: {
                            if downloadingID == result.id {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.down.circle")
                            }
                        }
                        .disabled(downloadingID != nil)
                        .accessibilityLabel("下载")
                    }
                }
            }
        }
    }

    private var downloadedSection: some View {
        Section("已下载字幕") {
            if downloadedFiles.isEmpty {
                // AVPlayer 文本轨注入复杂：先做「字幕文件已下载」状态 + 接入点注释
                // （见 PlayerView.selectSubtitle）。
                Text("尚无已下载字幕。").foregroundStyle(.secondary)
            } else {
                ForEach(downloadedFiles, id: \.path) { url in
                    Label(url.lastPathComponent, systemImage: "captions.bubble")
                }
            }
        }
    }

    // MARK: 动作

    private func search() async {
        guard let provider = activeProvider else { return }
        isSearching = true
        errorMessage = nil
        message = nil
        defer { isSearching = false }
        do {
            if !provider.isConfigured {
                errorMessage = provider.requiresKey
                    ? "\(provider.displayName) 需要 key——请到设置「在线字幕」填写，或切换到 assrt.net。"
                    : nil
            }
            results = try await provider.search(query: query.trimmingCharacters(in: .whitespaces))
            // N3：首选字幕语言加权——匹配语言的结果排前（稳定分区，组内保持原序）。
            results = Self.prioritizePreferredLanguage(results)
            if results.isEmpty {
                message = nil
            }
        } catch {
            errorMessage = error.localizedDescription
            results = []
        }
    }

    /// N3 结果排序：首选语言命中在前（空偏好 = 原序）。
    private static func prioritizePreferredLanguage(_ results: [SubtitleResult]) -> [SubtitleResult] {
        let language = AppSettings.shared.defaultSubtitleLanguage
        guard !language.isEmpty else { return results }
        let preferred = results.filter { SubtitleLanguageMatcher.matches($0.language, language: language) }
        let rest = results.filter { !SubtitleLanguageMatcher.matches($0.language, language: language) }
        return preferred + rest
    }

    private func download(_ result: SubtitleResult) async {
        guard let provider = activeProvider else { return }
        downloadingID = result.id
        defer { downloadingID = nil }
        do {
            _ = try await SubtitleDownloadStore.shared.download(result,
                                                                itemID: item.id,
                                                                provider: provider)
            message = "字幕文件已下载"
            refreshDownloaded()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func refreshDownloaded() {
        downloadedFiles = SubtitleDownloadStore.shared.downloadedFiles(itemID: item.id)
    }
}
