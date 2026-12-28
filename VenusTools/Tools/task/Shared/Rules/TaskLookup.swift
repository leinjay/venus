import Foundation

struct TaskLookup: Decodable {
    var id: UUID?
    var keyword: String?
    var status: TaskListFilters.Status?
    var fromDate: String?
    var toDate: String?
    var offset: Int?
    var limit: Int?

    struct Page: Encodable {
        let total: Int
        let tasks: [Entry]
        let nextOffset: Int?
    }

    struct Entry: Encodable {
        let id: UUID
        let displayID: Int?
        let title: String
        let source: String
        let summary: String
        let addedAt: Date
        let isDone: Bool
        let completedAt: Date?
        let priority: TaskPriority
        let scheduledAt: Date?
        let scheduledDay: String?
        let recurrence: TaskSchedule.Recurrence
        let intervalHours: Int?
        let tags: [TaskTag]
        let body: String?
        let bodyTruncated: Bool?
        let prerequisiteIDs: [UUID]?

        init(_ task: ReminderItem, includeBody: Bool) {
            id = task.id
            displayID = task.displayID
            title = task.title
            source = task.source
            summary = task.summary
            addedAt = task.addedAt
            isDone = task.isDone
            completedAt = task.completedAt
            priority = task.priority
            scheduledAt = task.schedule.mode == .instant ? task.schedule.instant : nil
            scheduledDay = task.schedule.mode == .day ? task.schedule.day : nil
            recurrence = task.schedule.recurrence
            intervalHours = recurrence == .hourly ? task.schedule.intervalHours : nil
            tags = task.tags
            body = includeBody ? String(task.body.prefix(2000)) : nil
            bodyTruncated = includeBody ? task.body.count > 2000 : nil
            prerequisiteIDs = includeBody ? task.prerequisiteIDs : nil
        }
    }

    func run(in tasks: [ReminderItem], now: Date, calendar: Calendar = .current) throws -> Page {
        let offset = offset ?? 0
        let limit = limit ?? 10
        guard offset >= 0, (0...20).contains(limit), (keyword?.count ?? 0) <= 200 else {
            throw TaskFailure("任务查询的关键词或分页参数无效")
        }
        let start = try fromDate.map { try Self.parseDay($0, calendar: calendar) }
        let end = try toDate.map { try Self.parseDay($0, calendar: calendar) }
        if let start, let end, start > end { throw TaskFailure("任务查询的开始日期晚于结束日期") }
        let filters = TaskListFilters(text: keyword?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                                      status: status ?? .all, fromDate: start, toDate: end)
        let available = tasks.filter { $0.deletedAt == nil && (id == nil || $0.id == id) }
        let visible = filters.visibleTasks(in: available, calendarEntries: nil, now: now, calendar: calendar)
        let matches = filters.text.isEmpty ? visible : filters.matchingContent(in: visible)
        guard limit > 0, offset < matches.count else { return Page(total: matches.count, tasks: [], nextOffset: nil) }
        let sorted = filters.sorted(matches, by: .execution, preferRelevance: true)
        let page = sorted.dropFirst(offset).prefix(limit).map { Entry($0, includeBody: id != nil) }
        let endOffset = offset + page.count
        return Page(total: matches.count, tasks: page, nextOffset: endOffset < matches.count ? endOffset : nil)
    }

    static func parseDay(_ value: String, calendar: Calendar) throws -> Date {
        let parts = value.split(separator: "-").compactMap { Int($0) }
        guard value.utf8.count == 10, parts.count == 3,
              let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
              TaskSchedule.dayString(day, calendar: calendar) == value else {
            throw TaskFailure("查找日期需要使用有效的 YYYY-MM-DD 格式")
        }
        return day
    }
}
