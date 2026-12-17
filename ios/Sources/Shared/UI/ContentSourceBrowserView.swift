import SwiftUI

// MARK: - 内容源浏览（Phase C C2：Alist / WebDAV / Strm 直链播放）

/// 内容源目录浏览器：列表逐级下钻；目录点击 push，文件点击进播放器
/// （Alist /d 直链 / WebDAV GET / .strm 内容 URL）。
/// 双端编译安全：List + Button + sheet，无 iOS-only 修饰符。
struct ContentSourceBrowserView: View {
    let source: ContentSourceConfig

    @ObservedObject private var manager = ContentSourceManager.shared

    /// 下钻路径（根 = []，元素为目录名）。
    @State private var pathStack: [String] = []
    @State private var files: [ContentFile] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    /// 当前播放目标（sheet 承载，tvOS/iOS 通用）。
    @State private var playing: PlaybackTarget?
    @State private var isResolving = false

    /// sheet 播放目标：合成 EmbyItem + 直链 URL + 播放请求头
    /// （返工 #11：WebDAV Basic 认证头不再拼 URL）。
    struct PlaybackTarget: Identifiable {
        var id: String { itemID }
        var itemID: String
        var item: EmbyItem
        var url: URL
        var headers: [String: String]
    }

    private var provider: ContentSourceProvider { manager.provider(for: source) }
    private var currentPath: String { pathStack.joined(separator: "/") }

    var body: some View {
        List {
            if pathStack.count > 1 {
                Section {
                    Button {
                        pathStack.removeLast()
                        Task { await load() }
                    } label: {
                        Label("返回上级", systemImage: "chevron.left")
                    }
                }
            }
            if isLoading && files.isEmpty {
                HStack { ProgressView(); Text("加载中…").foregroundStyle(.secondary) }
            } else if let errorMessage, files.isEmpty {
                EmptyStateView(title: "加载失败",
                               message: errorMessage,
                               systemImage: "exclamationmark.triangle",
                               retryTitle: "重试") {
                    Task { await load() }
                }
            } else if files.isEmpty {
                EmptyStateView(title: "目录为空", systemImage: "tray")
            } else {
                ForEach(files) { file in
                    row(for: file)
                }
            }
        }
        .navigationTitle(source.name)
        .toolbar {
            if isResolving {
                ToolbarItem(placement: .automatic) { ProgressView() }
            }
        }
        .sheet(item: $playing) { target in
            PlayerView(item: target.item,
                       directStreamURL: target.url,
                       directStreamHeaders: target.headers)
        }
        .task { await load() }
    }

    // MARK: 行

    @ViewBuilder
    private func row(for file: ContentFile) -> some View {
        if file.isDirectory {
            Button {
                pathStack.append(file.name)
                Task { await load() }
            } label: {
                Label(file.name, systemImage: "folder")
            }
        } else {
            Button {
                Task { await play(file) }
            } label: {
                HStack {
                    Label(file.name, systemImage: file.isStrm ? "play.rectangle" : "film")
                    Spacer()
                    if let size = file.size, size > 0 {
                        Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: 动作

    private func load() async {
        guard !isLoading else { return }
        isLoading = true
        errorMessage = nil
        defer { isLoading = false }
        do {
            files = try await provider.listChildren(path: currentPath)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// 播放：.strm 文件先取内容作 URL（内容即地址）；其余走 provider 直链。
    private func play(_ file: ContentFile) async {
        isResolving = true
        defer { isResolving = false }
        do {
            let directURL: URL
            if file.isStrm {
                let fileURL = try await provider.fileURL(for: file)
                let (data, _) = try await URLSession.shared.data(from: fileURL)
                let text = String(data: data, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard let url = URL(string: text), text.hasPrefix("http") else {
                    errorMessage = "Strm 内容不是有效 URL"
                    return
                }
                directURL = url
            } else {
                directURL = try await provider.fileURL(for: file)
            }
            let displayItem = EmbyItem(id: source.id.uuidString + ":" + file.path,
                                       name: file.name.replacingOccurrences(of: ".strm", with: ""),
                                       type: "Movie")
            playing = PlaybackTarget(itemID: file.path,
                                     item: displayItem,
                                     url: directURL,
                                     headers: provider.playbackHeaders)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
