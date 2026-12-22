import SwiftUI

// MARK: - 弹幕 API 编辑器（batch4 G14）

/// 弹幕 API 管理页（strings.xml: danmaku_api_tip「点击添加自定义弹幕API来实现
/// 自己的弹幕库，注意需要包涵http(s)://,优先级为第一个，可长按修改排序」）。
/// tvOS 适配：排序用上下按钮而非拖拽（tvOS 16 无 drag 惯用交互），双端可编译。
/// 数据存 AppSettings.danmakuAPIs（App Group JSON）。
struct DanmakuAPIEditorView: View {
    @ObservedObject private var settings = AppSettings.shared
    @Environment(\.dismiss) private var dismiss

    @State private var newName = ""
    @State private var newTemplate = ""

    var body: some View {
        NavigationView {
            Form {
                Section {
                    if settings.danmakuAPIs.isEmpty {
                        Text("暂无弹幕 API。添加 URL 模板（占位符 {name} / {episode} / {id}），播放时按顺序请求，第一个成功即生效。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(settings.danmakuAPIs.enumerated()), id: \.element.id) { index, source in
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(source.name.isEmpty ? "未命名" : source.name)
                                    .font(.body)
                                Text(source.urlTemplate)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                            Spacer()
                            Button {
                                move(index, delta: -1)
                            } label: {
                                Image(systemName: "chevron.up")
                            }
                            .disabled(index == 0)
                            .accessibilityLabel("上移")
                            Button {
                                move(index, delta: 1)
                            } label: {
                                Image(systemName: "chevron.down")
                            }
                            .disabled(index == settings.danmakuAPIs.count - 1)
                            .accessibilityLabel("下移")
                            Button(role: .destructive) {
                                remove(at: index)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .accessibilityLabel("删除")
                        }
                    }
                } header: {
                    Text("弹幕API")
                } footer: {
                    Text("点击添加自定义弹幕API来实现自己的弹幕库，注意需要包涵http(s)://，优先级为第一个，可用上下按钮修改排序。解析兼容 JSON 与 Bilibili 风格 XML。")
                }

                Section("添加") {
                    TextField("名称（如：Bilibili）", text: $newName)
                    TextField("URL 模板（{name} / {episode} / {id}）", text: $newTemplate)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("添加") {
                        add()
                    }
                    .disabled(newTemplate.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .navigationTitle("弹幕API")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
            }
        }
    }

    private func add() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        let template = newTemplate.trimmingCharacters(in: .whitespaces)
        settings.danmakuAPIs.append(DanmakuAPISource(
            name: name.isEmpty ? "API \(settings.danmakuAPIs.count + 1)" : name,
            urlTemplate: template))
        newName = ""
        newTemplate = ""
    }

    private func remove(at index: Int) {
        guard settings.danmakuAPIs.indices.contains(index) else { return }
        settings.danmakuAPIs.remove(at: index)
    }

    private func move(_ index: Int, delta: Int) {
        let target = index + delta
        guard settings.danmakuAPIs.indices.contains(target) else { return }
        settings.danmakuAPIs.swapAt(index, target)
    }
}
