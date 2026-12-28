import SwiftUI

struct TaskPageSwipeExclusions: PreferenceKey {
    static var defaultValue: [CGRect] { [] }
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) { value += nextValue() }
}

struct TaskDetailView: View {
    @ObservedObject var store: TaskStore
    let taskID: UUID
    var onEditingChanged: (Bool) -> Void = { _ in }
    var onOpen: (UUID) -> Void
    var onRestore: (UUID) -> Void
    @State private var tab = 0
    @State private var editorSession: UUID?
    @State private var history = false
    @State private var executionCalendar = false
    @State private var modelSettingsRequest = 0
    @State private var delete = false
    @State private var removeMapLink = false
    @State private var swipeExclusions: [CGRect] = []
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var navigation: AppNavigation
    var body: some View {
        Group {
            if let task = store.item(taskID) {
                let executions = store.executions(taskID)
                VStack(spacing: 0) {
                    Picker("详情页签", selection: Binding(get: { tab }, set: selectTab)) {
                        Text("任务信息").tag(0); Text("任务编辑").tag(1)
                    }.pickerStyle(.segmented).padding()
                        .accessibilityHint("左滑进入任务编辑，右滑回到任务信息或返回列表")
                    ZStack {
                        if tab == 0 { information(task, executions: executions) }
                        if let session = editorSession {
                            TaskEditorView(
                                store: store, task: task, isEmbedded: true, isActive: tab == 1,
                                modelSettingsRequest: modelSettingsRequest,
                                onSaved: { _ in
                                    tab = 0
                                    editorSession = nil
                                },
                                onClose: { tab = 0 }
                            )
                            .id(session)
                            .opacity(tab == 1 ? 1 : 0)
                            .allowsHitTesting(tab == 1)
                            .accessibilityHidden(tab != 1)
                        }
                    }
                }
                .onPreferenceChange(TaskPageSwipeExclusions.self) { swipeExclusions = $0 }
                .simultaneousGesture(DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded { value in
                    guard value.startLocation.x > 28, !swipeExclusions.contains(where: { $0.contains(value.startLocation) }) else { return }
                    switch TaskDetailSwipe.action(tab: tab, translation: value.translation) {
                    case .none: break
                    case .exit: dismiss()
                    case .tab(let next): withAnimation(.easeOut(duration: 0.2)) { selectTab(next) }
                    }
                })
                .navigationTitle("任务详情").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    if TaskExecutionHistory.showsCalendar(executions) {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { executionCalendar = true } label: { Image(systemName: "calendar") }
                                .accessibilityLabel("执行日历")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button("修改记录") { history = true }
                            Button("移到回收站", role: .destructive) { delete = true }
                        } label: { Image(systemName: "ellipsis.circle") }
                        .accessibilityLabel("任务更多操作")
                    }
                }
                .alert("移到回收站？", isPresented: $delete) {
                    Button("移到回收站", role: .destructive) { store.remove(task); if store.item(taskID) == nil { dismiss() } }
                    Button("取消", role: .cancel) {}
                } message: {
                    Text("30 天内可恢复。\(store.reminders.filter { $0.prerequisiteIDs.contains(taskID) }.count) 项后续任务会解除此依赖，恢复时不自动重连。")
                }
                .alert("移除地图关联？", isPresented: $removeMapLink) {
                    Button("移除", role: .destructive) {
                        var draft = TaskDraft()
                        draft.base = task
                        draft.task = task
                        draft.task.mapLink = nil
                        do { _ = try store.save(draft, consumingDraft: false) }
                        catch { store.errorMessage = error.localizedDescription }
                    }
                    Button("取消", role: .cancel) {}
                }
                .sheet(isPresented: $executionCalendar) { TaskExecutionCalendarView(store: store, taskID: taskID) }
                .sheet(isPresented: $history) {
                    NavigationStack { List(store.versions(taskID)) { version in
                        VStack(alignment: .leading, spacing: 8) { Text(version.savedAt.formatted()); Text("\(version.source) · \(version.task.title)").font(.caption).foregroundStyle(.secondary); Button("进入表单预览与恢复") { history = false; onRestore(version.id) } }
                    }.navigationTitle("最近 20 个版本").toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { history = false } } } }
                }
            } else { ContentUnavailableView("任务已移除", systemImage: "trash", description: Text("可返回列表，在回收站查看。")) }
        }.background(AppTheme.canvas.ignoresSafeArea())
        .onAppear { onEditingChanged(tab == 1) }
        .onChange(of: tab) { _, value in onEditingChanged(value == 1) }
        .onDisappear { onEditingChanged(false) }
    }
    private func selectTab(_ selection: Int) {
        if selection == 1 && editorSession == nil { editorSession = UUID() }
        tab = selection
    }
    private func information(_ task: ReminderItem, executions: [TaskExecutionRecord]) -> some View {
        let completed = executions.filter { $0.status == .completed }
        let lastCompletion = completed.compactMap(\.completedAt).max()
        return ScrollView { VStack(alignment: .leading, spacing: 18) {
            Text(task.title).font(.system(size: 28, weight: .semibold, design: .serif)).textSelection(.enabled)
            Button { store.toggle(task) } label: { Label(task.isDone ? "已完成 · 点击恢复" : task.schedule.recurrence == .once ? "标记为已完成" : "完成本次，安排下一次", systemImage: task.isDone ? "checkmark.circle.fill" : "circle") }.buttonStyle(.bordered)
            if !task.summary.isEmpty { Text(task.summary).font(.body).foregroundStyle(AppTheme.secondary).textSelection(.enabled) }
            if let link = task.mapLink {
                Button { navigation.openAtlas(link) } label: {
                    AtlasListRow(title: "在四隅中查看",
                                 subtitle: link.name,
                                 symbol: link.routeID == nil ? "mappin.circle" : "point.topleft.down.to.point.bottomright.curvepath")
                        .surfaceCard(padding: 10)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    Button("移除地图关联", systemImage: "link.badge.minus", role: .destructive) { removeMapLink = true }
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("当前状态", value: task.isDone ? "已完成" : "未完成")
                LabeledContent("来源", value: task.source)
                LabeledContent("执行时间", value: task.schedule.label)
                LabeledContent("执行周期", value: task.schedule.recurrenceLabel)
                LabeledContent("添加时间", value: task.addedAt.formatted())
                if task.addedAtInferred { Text("添加时间由旧数据迁移补齐").font(.caption).foregroundStyle(.secondary) }
                LabeledContent("重要程度", value: task.priority.title)
                if task.isDone { LabeledContent("完成时间", value: task.completedAt?.formatted() ?? "历史完成时间未知") }
                else if let lastCompletion { LabeledContent("上次完成", value: lastCompletion.formatted()) }
                if !completed.isEmpty { LabeledContent("已执行", value: "\(completed.count) 次") }
                if !task.tags.isEmpty { Text(task.tags.map { "\($0.key):\($0.value)" }.joined(separator: " · ")) }
            }.font(.subheadline).surfaceCard()
            if !task.body.isEmpty { VStack(alignment: .leading, spacing: 12) { Text("具体内容").font(.headline); Text(.init(task.body)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.surfaceCard() }
            dependencySection(task)
        }.padding(20).padding(.bottom, 70) }
    }

    private func dependencySection(_ task: ReminderItem) -> some View {
        let prerequisites = store.reminders.filter { task.prerequisiteIDs.contains($0.id) }.sorted(by: TaskRules.executionOrder)
        let dependents = store.reminders.filter { $0.prerequisiteIDs.contains(task.id) }.sorted(by: TaskRules.executionOrder)
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("任务依赖", systemImage: "link").font(.headline)
                Spacer()
                Text("前置 \(prerequisites.count) · 后续 \(dependents.count)")
                    .font(.caption).foregroundStyle(AppTheme.secondary)
            }
            if prerequisites.isEmpty && dependents.isEmpty {
                Text("暂无前置或后续任务").font(.subheadline).foregroundStyle(AppTheme.secondary)
            } else {
                dependencyRows("前置任务", tasks: prerequisites)
                dependencyRows("后续任务", tasks: dependents)
                DisclosureGroup("查看完整依赖图") {
                    TaskDependencyView(tasks: store.reminders, current: taskID, onOpen: onOpen)
                        .padding(.top, 12)
                        .background { GeometryReader { geometry in Color.clear.preference(key: TaskPageSwipeExclusions.self, value: [geometry.frame(in: .global)]) } }
                }.font(.subheadline)
            }
        }.frame(maxWidth: .infinity, alignment: .leading).surfaceCard()
    }

    @ViewBuilder private func dependencyRows(_ title: String, tasks: [ReminderItem]) -> some View {
        if !tasks.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.caption).foregroundStyle(AppTheme.secondary).accessibilityAddTraits(.isHeader)
                ForEach(tasks) { task in
                    Button { onOpen(task.id) } label: {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle.dotted")
                            Text(task.title).multilineTextAlignment(.leading).lineLimit(2)
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right").font(.caption)
                        }.font(.subheadline).foregroundStyle(AppTheme.pine)
                            .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
        }
    }
}
