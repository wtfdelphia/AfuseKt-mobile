import SwiftUI

/// 本地库页（batch3 G7）：fileImporter 选目录 + 扫描进度 + NFO 列表 + 重命名。
/// - 扫描产物经 App Group 共享（tvOS 只读展示同一份列表）；
/// - 点按进 PlayerView 直链播放（directStreamURL = 本地文件 URL）；
/// - 重命名同步写回 Emby（LocalLibraryService.rename，best-effort）。
struct LocalLibraryView: View {
    @ObservedObject private var library = LocalLibraryService.shared
    @ObservedObject private var theme = ThemeStore.shared

    @State private var showImporter = false
    @State private var renamingItem: LocalMediaItem?
    @State private var renameText = ""

    private let columns = [GridItem(.adaptive(minimum: 112), spacing: 14)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                statusHeader
                if library.items.isEmpty && !library.isScanning {
                    EmptyStateView(title: library.rootPath == nil ? "未选择目录" : "没有媒体文件",
                                   message: library.rootPath == nil
                                   ? "点右上「选择目录」挑一个媒体文件夹（结果与 TV 共享）。"
                                   : "支持的格式：mp4 / mkv / avi / mov 等；同名 .nfo 自动解析。",
                                   systemImage: "folder")
                } else {
                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(library.items) { item in
                            localCell(item)
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("本地库")
        .tint(theme.accent)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    showImporter = true
                } label: {
                    Label("选择目录", systemImage: "folder.badge.plus")
                }
            }
            ToolbarItem(placement: .automatic) {
                Button {
                    library.rescan()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .accessibilityLabel("重新扫描")
                .disabled(library.isScanning)
            }
        }
        .fileImporter(isPresented: $showImporter,
                      allowedContentTypes: [.folder],
                      allowsMultipleSelection: false) { result in
            if case .success(let urls) = result, let url = urls.first {
                library.selectDirectory(url)
            }
        }
        .alert("重命名", isPresented: Binding(
            get: { renamingItem != nil },
            set: { if !$0 { renamingItem = nil } })) {
            TextField("新名称", text: $renameText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("重命名") {
                if let item = renamingItem {
                    library.rename(item, to: renameText)
                }
                renamingItem = nil
            }
            Button("取消", role: .cancel) { renamingItem = nil }
        } message: {
            Text("本地文件改名后按名称写回 Emby（失败仅本地生效）。")
        }
    }

    // MARK: 状态头（扫描进度 / 目录 / 错误）

    private var statusHeader: some View {
        VStack(alignment: .leading, spacing: 6) {
            if library.isScanning {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("已扫描 \(library.scannedCount) / \(library.totalCount) 项")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if let rootPath = library.rootPath {
                Text(rootPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let message = library.lastErrorMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
            Text("\(library.items.count) 个媒体文件 · NFO 优先展示，无 NFO 用文件名推断")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 单元

    @ViewBuilder
    private func localCell(_ item: LocalMediaItem) -> some View {
        NavigationLink {
            PlayerView(item: item.embyItem, directStreamURL: item.fileURL)
        } label: {
            LocalMediaCard(item: item)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button {
                renamingItem = item
                renameText = item.name
            } label: {
                Label("重命名", systemImage: "pencil")
            }
        }
    }
}

/// 本地条目卡片：占位图形 + 名称 + 年份 + NFO 徽标 + 简介两行
/// （本地文件无海报——占位方案即取舍，注释即接入点：后续可按 uniqueID 拉 TMDB 海报）。
/// internal：HomeView 本地库形态共用。
struct LocalMediaCard: View {
    let item: LocalMediaItem

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.gray.opacity(0.2))
                Image(systemName: "film")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                if item.hasNFO {
                    VStack {
                        HStack {
                            Text("NFO")
                                .font(.caption2.bold())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.thinMaterial, in: Capsule())
                            Spacer()
                        }
                        Spacer()
                    }
                    .padding(6)
                }
            }
            .frame(width: 110, height: 165)
            Text(item.name)
                .font(.subheadline)
                .lineLimit(1)
            Text([item.year.map { "\($0)" }, item.uniqueID]
                    .compactMap { $0 }
                    .joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if let plot = item.plot, !plot.isEmpty {
                Text(plot)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(2)
            }
        }
    }
}
