import SwiftUI
import UIKit

enum TaskRoute: Hashable {
    case detail(UUID), new, restore(UUID, UUID), models
    var isEditing: Bool { switch self { case .detail, .models: return false; default: return true } }
}

struct TaskListView: View {
    @ObservedObject var store: TaskStore
    @EnvironmentObject private var navigation: AppNavigation
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.calendar) private var calendar
    @State private var path: [TaskRoute] = []
    @State private var detailEditing = false
    @State private var revealedTaskID: UUID?
    @State private var taskToDelete: ReminderItem?
    @StateObject private var overviewSummary = TaskOverviewSummary()
    @State private var filters = TaskListFilters()
    @FocusState private var searchFocused: Bool
    @State private var now = Date()
    @State private var calendarView = false
    @State private var selectedDate = Date()
    @State private var rangeTimelineSnapshot: RangeTimelineSnapshot?
    @State private var showFilters = false
    @State private var recycle = false
    @State private var today = false
    @State private var showsSmartSearch = false
    @State private var smartSearchSelection: UUID?
    @State private var smartSearch = SmartSearchConversation(scope: .tasks)
    @State private var manageAfterToday = false
    @State private var notificationError: String?
    @AppStorage("tasks.grid") private var listTimeline = false
    @AppStorage("tasks.calendarTimeline") private var calendarTimeline = true
    @AppStorage("tasks.timelineStart") private var timelineStart: Double?
    @AppStorage("tasks.timelineDays") private var timelineDays = TaskTimelineRange.defaultDays
    @AppStorage("tasks.sort") private var sort: TaskListFilters.SortOrder = .execution
    @AppStorage("tasks.sortExplicit") private var sortExplicit = false
    @AppStorage("tasks.hideNotificationTitle") private var hideTitle = false

    private struct RangeTimelineQuery: Equatable {
        let interval: DateInterval
        let filteredInterval: DateInterval?
        let revision: Int
        let taskIDs: [UUID]
        let statuses: Set<TaskExecutionEntry.Status>
        let calendar: Calendar
    }

    private struct RangeTimelineRequest: Equatable {
        let query: RangeTimelineQuery
        let now: Date
    }

    private struct RangeTimelineSnapshot {
        let query: RangeTimelineQuery
        let slots: [TaskTimelineSlot]
        let count: Int
    }

    private var showsTimeline: Bool { calendarView ? calendarTimeline : listTimeline }
    private var showsRangeTimeline: Bool { !calendarView && listTimeline }

    private var timelineRange: Binding<TaskTimelineRange> {
        Binding {
            let start = timelineStart.flatMap { $0.isFinite ? Date(timeIntervalSinceReferenceDate: $0) : nil }
            return TaskTimelineRange(customStart: start, days: timelineDays)
        } set: { range in
            timelineStart = range.customStart?.timeIntervalSinceReferenceDate
            timelineDays = range.days
        }
    }

    private func rangeTimelineQuery(for tasks: [ReminderItem]) -> RangeTimelineQuery? {
        guard showsRangeTimeline, let interval = timelineRange.wrappedValue.interval(now: now, calendar: calendar) else { return nil }
        return RangeTimelineQuery(interval: interval, filteredInterval: filters.timelineInterval(in: interval, calendar: calendar),
                                  revision: store.revision, taskIDs: tasks.map(\.id),
                                  statuses: filters.status.executionStatuses, calendar: calendar)
    }

    private func loadRangeTimeline(_ request: RangeTimelineRequest, tasks: [ReminderItem], history: [String: [TaskExecutionRecord]]) async {
        let query = request.query
        guard let interval = query.filteredInterval else {
            rangeTimelineSnapshot = RangeTimelineSnapshot(query: query, slots: [], count: 0)
            return
        }
        let calculation = Task.detached(priority: .userInitiated) {
            let results = TaskExecutionHistory.timelineResults(tasks: tasks, history: history, in: interval,
                                                                statuses: query.statuses, now: request.now, calendar: query.calendar)
            let slots = TaskExecutionHistory.timelineSlots(for: results, in: interval, now: request.now, calendar: query.calendar)
            return RangeTimelineSnapshot(query: query, slots: slots, count: results.count)
        }
        let snapshot = await withTaskCancellationHandler { await calculation.value } onCancel: { calculation.cancel() }
        guard !Task.isCancelled else { return }
        rangeTimelineSnapshot = snapshot
    }

    private func calendarTimelineSlots(for tasks: [ReminderItem], entries: [UUID: TaskExecutionEntry]?) -> [TaskTimelineSlot] {
        guard calendarTimeline, let entries else { return [] }
        let results = tasks.compactMap { task in
            entries[task.id].map { TaskExecutionResult(task: task, entry: $0) }
        }
        return TaskExecutionHistory.timelineSlots(for: results, day: selectedDate, now: now, calendar: calendar)
    }

    var body: some View {
        let tasks = store.reminders
        let matching = filters.matchingContent(in: tasks)
        let entries = calendarView
            ? filters.calendarEntries(for: matching, history: store.database.executionHistory,
                                      day: selectedDate, now: now, calendar: calendar)
            : nil
        let visible = showsRangeTimeline ? [] : filters.visibleTasks(in: matching, calendarEntries: entries, now: now, calendar: calendar)
        let results = showsTimeline ? visible : filters.sorted(visible, by: sort, preferRelevance: !sortExplicit)
        let rangeQuery = rangeTimelineQuery(for: matching)
        let request = rangeQuery.map { RangeTimelineRequest(query: $0, now: now) }
        let rangeSnapshot = rangeTimelineSnapshot?.query == rangeQuery ? rangeTimelineSnapshot : nil
        let rangeLoading = rangeQuery != nil && rangeSnapshot == nil
        let timeline = showsRangeTimeline ? rangeSnapshot?.slots ?? [] : calendarTimelineSlots(for: results, entries: entries)
        let resultCount = showsRangeTimeline ? rangeSnapshot?.count ?? 0 : results.count
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    overviewCard
                    Picker("任务视角", selection: $calendarView) {
                        Text("任务清单").tag(false)
                        Text("日历").tag(true)
                    }.pickerStyle(.segmented)
                    if calendarView {
                        TaskCalendarView(selection: $selectedDate, database: store.database, now: now)
                            .surfaceCard(padding: 12)
                        Text(selectedDayTitle)
                            .font(.headline)
                            .foregroundStyle(AppTheme.ink)
                            .accessibilityAddTraits(.isHeader)
                    }
                    SmartSearchBar(placeholder: "标题、内容或标签", text: $filters.text, focused: $searchFocused) {
                        smartSearch.seed(with: filters.text)
                        showsSmartSearch = true
                    }
                    Picker("完成状态", selection: $filters.status) {
                        ForEach(TaskListFilters.Status.allCases, id: \.self) { status in
                            Text(status.title).tag(status)
                        }
                    }
                    .pickerStyle(.segmented)
                    filterBar
                    HStack {
                        if !rangeLoading { Text("\(resultCount) 项结果").font(.caption).foregroundStyle(.secondary) }
                        Spacer()
                        resultViewPicker.frame(width: 154)
                    }
                    resultContent(results, entries: entries ?? [:], timeline: timeline,
                                  rangeLoading: rangeLoading, hasTasks: !tasks.isEmpty)
                    Text(store.notificationMessage).font(.caption).foregroundStyle(.secondary)
                    Text(store.syncMessage).font(.caption).foregroundStyle(.secondary)
                }.padding(20).padding(.bottom, 76)
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle("庶务").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { navigation.showsAssistant = true } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                            Text("助手").font(.subheadline.weight(.medium))
                        }
                    }.accessibilityLabel("打开 Venus 助手")
                }
                ToolbarItem(placement: .topBarTrailing) { Button { path.append(.new) } label: { Image(systemName: "plus") }.accessibilityLabel("新建任务") }
                ToolbarItem(placement: .topBarTrailing) { Menu {
                    Button("回收站（\(store.deleted.count)）") { recycle = true }
                    Button("重试通知与同步") { store.retryDelivery() }
                    Toggle("通知隐藏标题与内容", isOn: $hideTitle)
                } label: { Image(systemName: "ellipsis.circle") }.accessibilityLabel("庶务选项") }
            }
            .navigationDestination(for: TaskRoute.self) { route in
                switch route {
                case .models:
                    List {
                        Section { ModelBindingPanel(purpose: .dialogue) }
                        Section { ModelBindingPanel(purpose: .summary) }
                    }.navigationTitle("任务使用的模型")
                        .navigationBarTitleDisplayMode(.inline)
                case .detail(let id): TaskDetailView(store: store, taskID: id, onEditingChanged: { detailEditing = $0 }, onOpen: { path.append(.detail($0)) }, onRestore: { path.append(.restore(id, $0)) })
                case .new:
                    TaskEditorView(store: store, onSaved: { id in
                        if !path.isEmpty { path.removeLast() }
                        path.append(.detail(id))
                    }, onBatchSaved: {
                        calendarView = false
                        filters.status = .all
                        if !path.isEmpty { path.removeLast() }
                    }, onClose: { if !path.isEmpty { path.removeLast() } })
                case .restore(let id, let versionID):
                    if let item = store.item(id), let version = store.versions(id).first(where: { $0.id == versionID }) {
                        TaskEditorView(store: store, task: item, restoredVersion: version.task, onSaved: { _ in if !path.isEmpty { path.removeLast() } }, onClose: { if !path.isEmpty { path.removeLast() } })
                    }
                }
            }
        }
        .task(id: request) {
            guard let request else { return }
            await loadRangeTimeline(request, tasks: matching, history: store.database.executionHistory)
        }
        .onChange(of: navigation.requestedTaskID, initial: true) { _, id in
            guard id != nil, let taskID = navigation.consumeTaskRequest(), store.item(taskID) != nil else { return }
            if path.last != .detail(taskID) { path.append(.detail(taskID)) }
        }
        .sheet(isPresented: $showFilters) { filterSheet }
        .sheet(isPresented: $recycle) { TaskRecycleView(store: store) }
        .sheet(isPresented: $today, onDismiss: {
            if manageAfterToday { manageAfterToday = false; navigation.openModels(onReturn: { today = true }) }
        }) {
            TaskTodayView(store: store, onManageModels: { manageAfterToday = true; today = false }) { id in today = false; path.append(.detail(id)) }
                .chatDrawerPresentation()
        }
        .sheet(isPresented: $showsSmartSearch, onDismiss: openSmartSearchSelection) {
            SmartSearchSheet(scope: .tasks, conversation: smartSearch, match: { filters, now in
                try filters.matchTasks(store.reminders, now: now, calendar: calendar)
            }, onOpen: { id in
                smartSearchSelection = id
                showsSmartSearch = false
            })
        }
        .onChange(of: calendarView) { _, value in if value { filters.status = .all } }
        .onChange(of: hideTitle) { _, _ in store.refreshNotifications() }
        .onAppear { now = Date() }
        .task(id: overviewRefreshID) {
            guard overviewIsVisible else { overviewSummary.cancel(); return }
            await overviewSummary.refresh(TaskDailyOverview(tasks: store.reminders, history: store.database.executionHistory, now: Date()))
        }
        .onReceive(Timer.publish(every: 60, on: .main, in: .common).autoconnect()) { now = $0 }
        .onChange(of: scenePhase) { _, phase in if phase == .active { now = Date(); store.refreshNotifications() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in store.refreshNotifications() }
        .onChange(of: store.notificationTaskID) { _, id in if let id { if store.item(id) != nil { path = [.detail(id)] } else { notificationError = "该任务已删除或不存在" }; store.notificationTaskID = nil } }
        .onChange(of: store.notificationSummaryRequested, initial: true) { _, requested in
            guard requested else { return }
            navigation.selectedTab = 0
            path = []
            today = true
            store.notificationSummaryRequested = false
        }
        .alert("移到回收站？", isPresented: Binding(
            get: { taskToDelete != nil },
            set: { if !$0 { taskToDelete = nil } }
        )) {
            if let task = taskToDelete {
            Button("删除", role: .destructive) { store.remove(task) }
            }
            Button("取消", role: .cancel) { taskToDelete = nil }
        } message: {
            if let task = taskToDelete {
            Text("30 天内可恢复。\(store.reminders.filter { $0.prerequisiteIDs.contains(task.id) }.count) 项后续任务会解除此依赖。")
            }
        }
        .alert("请检查", isPresented: Binding(get: { store.errorMessage != nil || notificationError != nil }, set: { if !$0 { store.errorMessage = nil; notificationError = nil } })) { Button("知道了") { store.errorMessage = nil; notificationError = nil } } message: { Text(notificationError ?? store.errorMessage ?? "") }
    }

    private func openSmartSearchSelection() {
        guard let id = smartSearchSelection else { return }
        smartSearchSelection = nil
        if store.item(id) != nil { path.append(.detail(id)) }
        else { notificationError = "该任务已删除或不存在" }
    }

    private var selectedDayTitle: String {
        let format = Date.FormatStyle(locale: Locale(identifier: "zh_CN"), calendar: calendar, timeZone: calendar.timeZone)
        let sameYear = calendar.isDate(selectedDate, equalTo: now, toGranularity: .year)
        let date = selectedDate.formatted(sameYear ? format.month().day() : format.year().month().day())
        return calendar.isDate(selectedDate, inSameDayAs: now) ? "今天 · \(date)" : date
    }

    private var resultViewPicker: some View {
        Picker("结果视图", selection: calendarView ? $calendarTimeline : $listTimeline) {
            Text("列表").tag(false)
            Text("时间线").tag(true)
        }
        .pickerStyle(.segmented)
    }

    @ViewBuilder private func resultContent(_ results: [ReminderItem], entries: [UUID: TaskExecutionEntry],
                                            timeline: [TaskTimelineSlot], rangeLoading: Bool, hasTasks: Bool) -> some View {
        if showsRangeTimeline || (showsTimeline && !results.isEmpty) {
            TaskTimelineView(slots: timeline, now: now, title: showsRangeTimeline ? "任务时间线" : selectedDayTitle,
                             range: showsRangeTimeline ? timelineRange : nil, isLoading: rangeLoading,
                             onEnterFullScreen: { searchFocused = false }) { id in
                if store.item(id) != nil { path.append(.detail(id)) }
            }
        } else if results.isEmpty {
            ContentUnavailableView(
                hasTasks ? "没有匹配任务" : "从一件小事开始", systemImage: "tray",
                description: Text(hasTasks ? "试试其他关键词或清除过滤条件。" : "点击右上角添加任务，用对话或表单记录。")
            )
        } else {
            LazyVStack(spacing: 12) {
                ForEach(results) { task in
                    TaskCard(
                        task: task, blocked: store.unfinishedPrerequisites(task), now: now,
                        execution: entries[task.id],
                        revealedTaskID: $revealedTaskID,
                        onOpen: { path.append(.detail(task.id)) },
                        onToggle: { store.toggle(task) },
                        onDelete: { taskToDelete = task }
                    )
                }
            }
        }
    }

    private var overviewIsVisible: Bool { navigation.selectedTab == 0 && path.isEmpty && !today && scenePhase == .active }
    private var overviewRefreshID: String { "\(overviewIsVisible)-\(store.revision)-\(TaskSchedule.dayString(now))" }

    private var overviewCard: some View {
        HStack(spacing: 12) {
            AIActivityOrb(active: overviewSummary.generating, size: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text("今日概览 · \(overviewSummary.source)").font(.caption2.weight(.semibold)).foregroundStyle(AppTheme.secondary)
                    .accessibilityHint(overviewSummary.failureReason ?? "")
                AIReplyText(text: overviewSummary.text, generating: overviewSummary.generating, animate: !overviewSummary.generating, replayID: overviewSummary.replayID.uuidString)
                    .font(.system(size: 13)).lineLimit(2).foregroundStyle(AppTheme.ink)
                    .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
            }
            Button { today = true } label: {
                HStack(spacing: 3) { Text("查看详情"); Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)) }
                    .font(.caption).fixedSize().frame(minHeight: 44)
            }.buttonStyle(.plain).foregroundStyle(AppTheme.pine)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
        .background(LinearGradient(colors: [AppTheme.surface, AppTheme.sage.opacity(0.65)], startPoint: .leading, endPoint: .trailing), in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).stroke(AppTheme.line.opacity(0.8)) }
        .overlay { AIResponseHalo(active: overviewSummary.generating) }
    }

    private func filterLabel(_ title: String) -> some View {
        HStack(spacing: 4) {
            Text(title).lineLimit(1).minimumScaleFactor(0.8)
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
        }
        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            if !showsTimeline {
                Menu {
                    Picker("排序方式", selection: Binding(get: { sort }, set: { sort = $0; sortExplicit = true })) {
                        ForEach(TaskListFilters.SortOrder.allCases, id: \.self) { order in
                            Text(order.menuTitle).tag(order)
                        }
                    }
                    if sortExplicit { Button("查找时优先相关性") { sortExplicit = false } }
                } label: {
                    filterLabel(sort.label)
                }
                .accessibilityLabel("排序方式")
            }
            Menu {
                Picker("重要程度", selection: $filters.priority) {
                    Text("全部重要程度").tag(-1)
                    ForEach(TaskPriority.allCases) { Text($0.title).tag($0.rawValue) }
                }
            } label: {
                filterLabel(TaskPriority(rawValue: filters.priority).map { "\($0.title)优先级" } ?? "重要程度")
            }.accessibilityLabel("重要程度筛选")
            Button { showFilters = true } label: { filterLabel("筛选") }
                .foregroundStyle(!filters.tagQuery.isEmpty || filters.fromDate != nil || filters.toDate != nil ? AppTheme.pine : AppTheme.ink)
                .accessibilityLabel("更多筛选")
            Spacer(minLength: 0)
            Button {
                filters = TaskListFilters(status: calendarView ? .all : .overdue)
                sort = .execution
                sortExplicit = false
            } label: {
                Text("重置")
                    .fixedSize()
                    .frame(minWidth: 44, minHeight: 44, alignment: .trailing)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(AppTheme.pine)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(AppTheme.ink)
        .buttonStyle(.plain)
    }

    private var filterSheet: some View {
        NavigationStack {
            Form {
                Section("标签") {
                    TextField("例如 领域:生活,地点:家", text: $filters.tagQuery)
                    Toggle("多个标签匹配任意一个", isOn: $filters.tagsMatchAny)
                }
                Section("执行日期") {
                    dateFilter("限定开始日期", pickerTitle: "从", date: $filters.fromDate)
                    dateFilter("限定结束日期", pickerTitle: "到", date: $filters.toDate)
                }
            }
            .navigationTitle("筛选")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showFilters = false } } }
        }
    }

    @ViewBuilder private func dateFilter(_ title: String, pickerTitle: String, date: Binding<Date?>) -> some View {
        Toggle(title, isOn: Binding(get: { date.wrappedValue != nil }, set: { date.wrappedValue = $0 ? Date() : nil }))
        if date.wrappedValue != nil {
            DatePicker(pickerTitle, selection: Binding(get: { date.wrappedValue ?? Date() }, set: { date.wrappedValue = $0 }),
                       displayedComponents: .date)
        }
    }
}
