import SwiftUI

/// 写入记录页（定制点 4 + batch3 G11）：展示经 EmbyLANWriteBridge 落库的
/// 「最近写入」；iOS 侧支持导出分享表——「导出日志」（全量文本 + JSON）与
/// 「导出播放日志」（进度/停止上报子集；原版「保留最近 %d 次 MPV 播放记录」
/// 语义退化为写入记录上限 200 条，见 EmbyLANWriteBridge.recordsLimit）。
/// iOS 与 tvOS 各自展示本进程写入 + App Group 里的共享记录。
struct WriteLogView: View {
    @ObservedObject private var bridge = EmbyLANWriteBridge.shared
    @State private var showClearConfirm = false

    /// 播放日志子集（G11「导出最近一次播放日志」语义）：进度/停止上报记录。
    private var playbackRecords: [WriteRecord] {
        bridge.writeRecords.filter {
            $0.kind == .playbackProgress || $0.kind == .playbackStop
        }
    }

    var body: some View {
        List {
            if bridge.pendingWrites > 0 {
                HStack {
                    ProgressView()
                    Text("进行中：\(bridge.pendingWrites) 项写入…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            if bridge.writeRecords.isEmpty && bridge.pendingWrites == 0 {
                VStack(spacing: 8) {
                    Image(systemName: "square.and.pencil").font(.largeTitle)
                    Text("还没有写入记录")
                    Text("在详情页试一次「刮削写回 / 编辑元数据 / 上传海报 / 加入播放列表」。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
            } else {
                ForEach(bridge.writeRecords) { record in
                    WriteRecordRow(record: record)
                }
                // G11：保留策略提示（MPV 日志退化为写入 + 播放日志）。
                Text("保留最近 200 次写入与播放记录；导出含文本摘要 + JSON 全文。")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .navigationTitle("写入记录")
        .toolbar {
            #if os(iOS)
            // G11 日志导出（share sheet；tvOS 无分享表语义，隐藏）。
            if !bridge.writeRecords.isEmpty {
                ToolbarItem(placement: .automatic) {
                    ShareLink(item: Self.exportText(from: bridge.writeRecords)) {
                        Label("导出日志", systemImage: "square.and.arrow.up")
                    }
                }
                if !playbackRecords.isEmpty {
                    ToolbarItem(placement: .automatic) {
                        ShareLink(item: Self.exportText(from: playbackRecords)) {
                            Label("导出播放日志", systemImage: "clock.arrow.circlepath")
                        }
                    }
                }
            }
            #endif
            if !bridge.writeRecords.isEmpty {
                ToolbarItem(placement: .automatic) {
                    Button(role: .destructive) {
                        showClearConfirm = true
                    } label: {
                        Image(systemName: "trash")
                    }
                }
            }
        }
        .confirmationDialog("清空全部写入记录？", isPresented: $showClearConfirm) {
            Button("清空", role: .destructive) { bridge.clearWriteRecords() }
        }
    }

    /// 导出文本：时间戳 + 类型 + 条目 + 成败 + 详情，尾附 JSON 全文。
    private static func exportText(from records: [WriteRecord]) -> String {
        let formatter = ISO8601DateFormatter()
        var lines: [String] = ["Afusekt 写入日志（\(records.count) 条）", ""]
        for record in records {
            let name = record.itemName.isEmpty ? record.itemID : record.itemName
            lines.append("[\(formatter.string(from: record.date))] \(record.kind.label) · \(name)"
                + " · \(record.success ? "成功" : "失败") · \(record.detail)")
        }
        if let json = try? JSONEncoder().encode(records),
           let jsonString = String(data: json, encoding: .utf8) {
            lines.append("")
            lines.append("--- JSON ---")
            lines.append(jsonString)
        }
        return lines.joined(separator: "\n")
    }
}

private struct WriteRecordRow: View {
    let record: WriteRecord

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: record.kind.systemImage)
                .foregroundStyle(record.success ? Color.accentColor : .red)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(record.itemName.isEmpty ? record.kind.label : record.itemName)
                    .font(.body)
                Text("\(record.kind.label) · \(record.detail)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Image(systemName: record.success ? "checkmark.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(record.success ? .green : .red)
                Text(Self.relative(record.date))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    private static func relative(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
