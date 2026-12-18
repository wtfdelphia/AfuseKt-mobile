import SwiftUI

/// 下载页（Phase B §5，iOS「下载」tab）：
/// 状态（等待/进行中/完成/失败/暂停）+ 进度 + 取消/重试/删除；
/// 完成文件在 App Group 的 Application Support/downloads，ShareLink 导出到下载文件夹。
struct DownloadView: View {
    @ObservedObject private var manager = DownloadManager.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            Group {
                if manager.tasks.isEmpty {
                    EmptyStateView(title: "下载列表",
                                   message: "在详情页或播放器点「下载」入队，文件会保存在本机。",
                                   systemImage: "arrow.down.circle")
                } else {
                    List(manager.tasks) { task in
                        taskRow(task)
                    }
                    .listStyle(.plain)
                }
            }
            .navigationTitle("下载")
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button {
                        // 清理所有已完成记录（文件保留在磁盘）。
                        for task in manager.tasks where task.state == .completed {
                            manager.remove(task)
                        }
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(!manager.tasks.contains { $0.state == .completed })
                    .accessibilityLabel("清除已完成")
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    private func taskRow(_ task: DownloadTaskRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.name)
                        .font(.body)
                        .lineLimit(1)
                    Text(task.state.displayName)
                        .font(.caption)
                        .foregroundStyle(task.state == .failed ? .red : .secondary)
                }
                Spacer()
                if task.state == .completed, let path = task.savedPath {
                    ShareLink(item: URL(fileURLWithPath: path)) {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .buttonStyle(.bordered)
                }
            }
            if task.state == .running || task.state == .waiting {
                ProgressView(value: task.progress)
            }
            HStack(spacing: 12) {
                if task.state == .running {
                    Button("暂停") { manager.pause(task) }
                        .font(.footnote)
                }
                if task.state == .paused || task.state == .failed {
                    Button("重试") { manager.retry(task) }
                        .font(.footnote)
                }
                Button("取消") { manager.cancel(task) }
                    .font(.footnote)
                    .disabled(task.state == .completed)
                Button(role: .destructive) { manager.remove(task) } label: {
                    Text("删除").font(.footnote)
                }
            }
        }
        .padding(.vertical, 4)
    }
}
