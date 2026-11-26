import Foundation

struct TaskListFilters {
    enum Status: String, CaseIterable, Codable {
        case all, overdue, unfinished, completed

        var title: String {
            switch self {
            case .all: return "全部"
            case .overdue: return "逾期"
            case .unfinished: return "未完成"
            case .completed: return "已完成"
            }
        }

        var executionStatuses: Set<TaskExecutionEntry.Status> {
            switch self {
            case .all: return Set(TaskExecutionEntry.Status.allCases)
            case .overdue: return [.overdue]
            case .unfinished: return [.pending, .planned, .overdue]
            case .completed: return [.completed]
            }
        }

        func matches(_ task: ReminderItem, now: Date) -> Bool {
            switch self {
            case .all: return true
            case .overdue: return TaskRules.isOverdue(task, now: now)
            case .unfinished: return !task.isDone
            case .completed: return task.isDone
            }
        }
    }

    enum SortOrder: Int, CaseIterable {
        case execution = 0, added = 1, priority = 2

        var label: String {
            switch self {
            case .execution: return "执行时间"
            case .added: return "添加时间"
            case .priority: return "重要排序"
            }
        }

        var menuTitle: String {
            switch self {
            case .execution: return "执行时间：早到晚"
            case .added: return "添加时间：新到旧"
            case .priority: return "重要程度：高到低"
            }
        }
    }

    var text = ""
    var status: Status = .overdue
    var priority = -1
    var tagQuery = ""
    var tagsMatchAny = false
    var fromDate: Date?
    var toDate: Date?

    func matchingContent(in tasks: [ReminderItem]) -> [ReminderItem] {
        let tags = tagQuery.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        return tasks.filter { task in
            guard priority < 0 || task.priority.rawValue == priority,
                  TaskRules.matches(task, query: text) else { return false }
            guard !tags.isEmpty else { return true }
            let values = task.tags.map { "\($0.key):\($0.value)".lowercased() }
            return tagsMatchAny ? tags.contains(where: values.contains) : tags.allSatisfy(values.contains)
        }
    }

    func calendarEntries(for tasks: [ReminderItem], history: [String: [TaskExecutionRecord]],
                         day: Date, now: Date, calendar: Calendar) -> [UUID: TaskExecutionEntry] {
        guard let interval = calendar.dateInterval(of: .day, for: day) else { return [:] }
        let statuses = status.executionStatuses
        var selected: [UUID: TaskExecutionEntry] = [:]
        for task in tasks {
            let entries = TaskExecutionHistory.entries(task: task, records: history[task.id.uuidString] ?? [],
                                                       in: interval, now: now, calendar: calendar)
            selected[task.id] = entries.first { statuses.contains($0.status) }
        }
        return selected
    }

    /// Calendar results are filtered by the selected execution. A global list filters the task itself.
    func visibleTasks(in tasks: [ReminderItem], calendarEntries: [UUID: TaskExecutionEntry]?,
                      now: Date, calendar: Calendar) -> [ReminderItem] {
        let dates = dateBounds(in: calendar)
        return tasks.filter { task in
            let entry = calendarEntries?[task.id]
            guard calendarEntries == nil ? status.matches(task, now: now) : entry != nil else { return false }
            guard dates.start != nil || dates.end != nil else { return true }
            guard let date = entry?.scheduledAt ?? task.schedule.trigger(calendar: calendar) else { return false }
            if let start = dates.start, date < start { return false }
            if let end = dates.end, date >= end { return false }
            return true
        }
    }

    func sorted(_ tasks: [ReminderItem], by order: SortOrder, preferRelevance: Bool) -> [ReminderItem] {
        tasks.sorted { a, b in
            if !text.isEmpty && preferRelevance {
                let left = TaskRules.relevance(a, query: text)
                let right = TaskRules.relevance(b, query: text)
                if left != right { return left > right }
            }
            if order == .added, a.addedAt != b.addedAt { return a.addedAt > b.addedAt }
            if order == .priority { return TaskRules.importanceOrder(a, b) }
            return TaskRules.executionOrder(a, b)
        }
    }

    func timelineInterval(in interval: DateInterval, calendar: Calendar) -> DateInterval? {
        let dates = dateBounds(in: calendar)
        let start = max(interval.start, dates.start ?? interval.start)
        let end = min(interval.end, dates.end ?? interval.end)
        return start < end ? DateInterval(start: start, end: end) : nil
    }

    private func dateBounds(in calendar: Calendar) -> (start: Date?, end: Date?) {
        (fromDate.map { calendar.startOfDay(for: $0) },
         toDate.flatMap { calendar.dateInterval(of: .day, for: $0)?.end })
    }
}
