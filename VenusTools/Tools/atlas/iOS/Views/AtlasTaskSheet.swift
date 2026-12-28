import SwiftUI

struct AtlasTaskSheet: View {
    let target: AtlasTaskTarget
    @ObservedObject var store: AtlasStore
    @ObservedObject var tasks: TaskStore
    let onOpenTask: (UUID) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var scheduled = false
    @State private var date = Date().addingTimeInterval(3600)
    @State private var creating = true
    @State private var search = ""
    @State private var replace: ReminderItem?
    @State private var error: String?

    private var linkedTasks: [ReminderItem] { tasks.reminders.filter { target.matches($0.mapLink) }.sorted(by: TaskRules.executionOrder) }
    private var candidates: [ReminderItem] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return tasks.reminders.filter {
            !target.matches($0.mapLink) && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))
        }.sorted(by: TaskRules.executionOrder)
    }
    private var taskTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    AtlasListRow(title: target.title, subtitle: target.route?.metrics ?? target.place.subtitle,
                                 symbol: target.symbol, showsChevron: false)
                    if !linkedTasks.isEmpty {
                        ForEach(linkedTasks) { task in
                            Button { onOpenTask(task.id) } label: {
                                AtlasListRow(title: task.title, subtitle: task.schedule.label, symbol: "link")
                            }
                        }
                    }
                    Picker("关联方式", selection: $creating) {
                        Text("新建任务").tag(true)
                        Text("关联已有任务").tag(false)
                    }.pickerStyle(.segmented)
                }
                if creating {
                    Section {
                        TextField("任务标题", text: $title)
                        Toggle("安排提醒", isOn: $scheduled)
                        if scheduled { DatePicker("提醒时间", selection: $date, in: Date()...) }
                    }
                } else {
                    Section {
                        TextField("搜索任务标题", text: $search)
                        if candidates.isEmpty { Text("没有可关联的任务").foregroundStyle(.secondary) }
                        ForEach(candidates) { task in
                            Button {
                                if task.mapLink != nil { replace = task }
                                else { save(existing: task) }
                            } label: {
                                AtlasListRow(title: task.title, subtitle: task.schedule.label,
                                             symbol: task.isDone ? "checkmark.circle" : "circle", showsChevron: false)
                            }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle("关联任务")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if creating {
                        Button("创建") { save(existing: nil) }.disabled(taskTitle.isEmpty || taskTitle.count > 100)
                    }
                }
            }
            .onAppear {
                if title.isEmpty { title = String((target.route?.title ?? "前往\(target.place.name)").prefix(100)) }
                if !linkedTasks.isEmpty { creating = false }
            }
            .alert("替换这项任务的地图关联？", isPresented: Binding(get: { replace != nil }, set: { if !$0 { replace = nil } }),
                   presenting: replace) { task in
                Button("替换") { save(existing: task) }
                Button("取消", role: .cancel) {}
            } message: { task in Text(task.title) }
            .alert("无法关联任务", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好") { error = nil }
            } message: { Text(error ?? "") }
        }
    }

    private func save(existing: ReminderItem?) {
        if let route = target.route, !store.save(route) {
            error = store.error ?? "请先保存这条路线。"
            store.error = nil
            return
        }
        var draft = TaskDraft()
        if let existing {
            draft.base = existing
            draft.task = existing
        } else {
            draft.task.title = taskTitle
            draft.task.source = "四隅"
            draft.task.summary = target.route.map { route in
                String(route.stops.map(\.name).joined(separator: " → ").prefix(300))
            } ?? String("到访\(target.place.name)".prefix(300))
            if scheduled { draft.task.schedule = TaskSchedule(mode: .instant, instant: date) }
        }
        draft.task.mapLink = target.link
        do { onOpenTask(try tasks.save(draft, consumingDraft: false)) }
        catch { self.error = error.localizedDescription }
    }
}
