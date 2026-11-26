import SwiftUI

struct TaskRecycleView: View {
    @ObservedObject var store: TaskStore
    @Environment(\.dismiss) private var dismiss
    @State private var permanent: ReminderItem?
    var body: some View {
        NavigationStack { List {
            Section { Text("任务在删除 30 天后自动清理。恢复保留任务身份与属性，原依赖关系不重连。").font(.caption) }
            ForEach(store.deleted) { task in VStack(alignment: .leading, spacing: 8) { Text(task.title); Text("删除于 \(task.deletedAt?.formatted() ?? "")").font(.caption); HStack { Button("恢复") { store.restore(task) }; Spacer(); Button("永久删除", role: .destructive) { permanent = task } }.buttonStyle(.bordered) } }
        }.navigationTitle("回收站").toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } } }
        .alert("永久删除任务及其历史？", isPresented: Binding(get: { permanent != nil }, set: { if !$0 { permanent = nil } })) {
            Button("永久删除", role: .destructive) { if let permanent { store.permanentlyDelete(permanent) }; permanent = nil }
            Button("取消", role: .cancel) { permanent = nil }
        } message: { Text("此操作不可恢复。") }
        }
    }
}
