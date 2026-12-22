import SwiftUI

// MARK: - 首页栏目配置（4c-1 T2，iOS）

/// 「首页栏目配置」弹层：展示中栏目拖拽排序 + 开关显隐，已隐藏栏目开关恢复。
/// strings.xml: home_view_pj_set_title「首页栏目配置」/ tmdb_order_tip
/// 「长按拖动项目以调整顺序，点击开关控制显示/隐藏」。排序模式抄
/// CustomSectionsEditorView.onMove（EditButton + .onMove + store.move）。
struct HomeSectionConfigView: View {
    @ObservedObject private var store = HomeSectionStore.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            List {
                Section {
                    ForEach(store.orderedVisibleSections) { section in
                        Toggle(isOn: Binding(
                            get: { store.isVisible(section.key) },
                            set: { store.setVisible(section.key, $0) })) {
                            Label(section.title, systemImage: section.systemImage)
                        }
                    }
                    .onMove { source, destination in
                        store.move(from: source, to: destination)
                    }
                } header: {
                    Text("展示中的栏目")
                } footer: {
                    Text("长按拖动调整顺序，关闭开关隐藏栏目；隐藏后可在下方恢复。")
                }

                if !store.hiddenSections.isEmpty {
                    Section("已隐藏") {
                        ForEach(store.hiddenSections) { section in
                            Toggle(isOn: Binding(
                                get: { store.isVisible(section.key) },
                                set: { store.setVisible(section.key, $0) })) {
                                Label(section.title, systemImage: section.systemImage)
                            }
                        }
                    }
                }
            }
            .navigationTitle("首页栏目配置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("完成") { dismiss() }
                }
                ToolbarItem(placement: .automatic) {
                    EditButton()
                }
            }
        }
    }
}