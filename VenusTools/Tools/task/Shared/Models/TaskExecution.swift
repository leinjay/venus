import Foundation

struct TaskExecutionRecord: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case completed, reopened, rescheduled }
    var id = UUID()
    var scheduledAt: Date
    var schedule: TaskSchedule
    var status: Status
    var completedAt: Date?
    var recordedAt: Date
    var source: String
}

struct TaskExecutionEntry: Identifiable {
    enum ID: Hashable {
        case completion(UUID)
        case occurrence(Date)
    }

    enum Status: String, CaseIterable {
        case completed, overdue, pending, planned, rescheduled
        var title: String {
            switch self {
            case .completed: return "已完成"
            case .overdue: return "逾期未完成"
            case .pending: return "待执行"
            case .planned: return "计划执行"
            case .rescheduled: return "计划已调整"
            }
        }
    }
    var id: ID { completionID.map(ID.completion) ?? .occurrence(scheduledAt) }
    var scheduledAt: Date
    var status: Status
    var completedAt: Date?
    var source: String?
    var completionID: UUID? = nil
    var scheduleMode: TaskSchedule.Mode = .instant
}

struct TaskExecutionResult: Identifiable {
    struct ID: Hashable {
        let task: UUID
        let entry: TaskExecutionEntry.ID
    }

    let task: ReminderItem
    let entry: TaskExecutionEntry
    var id: ID { ID(task: task.id, entry: entry.id) }
}

struct TaskTimelineRange: Equatable {
    static let defaultDays = 7
    static let allowedDays = 1...90

    let customStart: Date?
    let days: Int

    init(customStart: Date? = nil, days: Int = Self.defaultDays) {
        self.customStart = customStart
        self.days = min(Self.allowedDays.upperBound, max(Self.allowedDays.lowerBound, days))
    }

    func interval(now: Date, calendar: Calendar) -> DateInterval? {
        let start: Date
        if let customStart {
            start = customStart
        } else {
            guard let yesterday = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: now)),
                  let morning = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: yesterday) else { return nil }
            start = morning
        }
        guard let end = calendar.date(byAdding: .day, value: days, to: start), end > start else { return nil }
        return DateInterval(start: start, end: end)
    }
}

struct TaskTimelineSlot: Identifiable {
    enum ID: Hashable {
        case day(Date)
        case allDay(Date)
        case time(Date)
        case now
    }

    let id: ID
    let results: [TaskExecutionResult]
}

enum TaskCalendarDayStatus: String, CaseIterable {
    case completed = "已完成"
    case pending = "待执行"
    case overdue = "逾期"
    case rescheduled = "改期"

    init(_ status: TaskExecutionEntry.Status) {
        switch status {
        case .completed: self = .completed
        case .pending, .planned: self = .pending
        case .overdue: self = .overdue
        case .rescheduled: self = .rescheduled
        }
    }
}
