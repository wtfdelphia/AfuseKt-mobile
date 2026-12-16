import SwiftUI

/// 写入记录页（定制点 4）：展示经 EmbyLANWriteBridge 落库的「最近写入」。
/// iOS 与 tvOS 各自展示本进程写入 + App Group 里的共享记录。
struct WriteLogView: View {
    @ObservedObject private var bridge = EmbyLANWriteBridge.shared
    @State private var showClearConfirm = false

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
            }
        }
        .navigationTitle("写入记录")
        .toolbar {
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
