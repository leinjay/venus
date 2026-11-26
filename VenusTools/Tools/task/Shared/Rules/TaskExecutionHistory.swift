import Foundation

enum TaskExecutionHistory {
    private enum CompletionKey: Hashable {
        case actualTime(Date)
        case legacyCompletion

        init?(record: TaskExecutionRecord) {
            guard record.status == .completed else { return nil }
            self = record.completedAt.map(Self.actualTime) ?? .legacyCompletion
        }
    }

    static func record(_ task: ReminderItem, status: TaskExecutionRecord.Status, at date: Date, source: String, into records: inout [TaskExecutionRecord]) {
        guard let scheduled = task.schedule.trigger() ?? task.completedAt else { return }
        var record = TaskExecutionRecord(
            scheduledAt: scheduled, schedule: task.schedule, status: status, completedAt: status == .completed ? task.completedAt : nil,
            recordedAt: date, source: source
        )
        if let key = CompletionKey(record: record) {
            guard !records.contains(where: { CompletionKey(record: $0) == key }) else { return }
        } else if let index = records.firstIndex(where: { $0.scheduledAt == scheduled && $0.status != .completed }) {
            record.id = records[index].id
            records[index] = record
            return
        }
        records.append(record)
    }

    static func capture(previous: ReminderItem?, current: ReminderItem, completedCycle: ReminderItem?, at date: Date, source: String, into records: inout [TaskExecutionRecord]) {
        if let completedCycle {
            record(completedCycle, status: .completed, at: date, source: source, into: &records)
            return
        }
        if current.isDone && previous?.isDone != true {
            record(current, status: .completed, at: date, source: source, into: &records)
        }
        if let previous {
            if previous.isDone && !current.isDone {
                record(previous, status: .completed, at: previous.completedAt ?? previous.addedAt, source: "旧任务记录", into: &records)
            }
            if previous.schedule != current.schedule && !previous.isDone {
                record(previous, status: .rescheduled, at: date, source: source, into: &records)
            }
        }
    }

    static func migrate(task: ReminderItem, versions: [TaskVersion]) -> [TaskExecutionRecord] {
        var records: [TaskExecutionRecord] = []
        var previous: ReminderItem?
        for version in versions.reversed().sorted(by: { $0.savedAt < $1.savedAt }) {
            capture(previous: previous, current: version.task, completedCycle: nil,
                    at: version.task.completedAt ?? version.savedAt, source: version.source, into: &records)
            previous = version.task
        }
        if task.isDone, previous?.isDone != true {
            record(task, status: .completed, at: task.completedAt ?? task.addedAt, source: "旧任务记录", into: &records)
        }
        return records
    }

    static func restoringCompletions(task: ReminderItem, versions: [TaskVersion], records: [TaskExecutionRecord]) -> [TaskExecutionRecord] {
        var existing = Set(records.compactMap(CompletionKey.init))
        let missing = migrate(task: task, versions: versions).filter { record in
            guard let key = CompletionKey(record: record) else { return false }
            return existing.insert(key).inserted
        }
        return records + missing
    }

    static func showsCalendar(_ records: [TaskExecutionRecord]) -> Bool {
        records.lazy.filter { $0.status == .completed }.dropFirst().first != nil
    }

    static func calendarStatuses(tasks: [ReminderItem], history: [String: [TaskExecutionRecord]],
                                 in interval: DateInterval, now: Date, calendar: Calendar) -> [Date: [TaskCalendarDayStatus: Int]] {
        var days: [Date: [TaskCalendarDayStatus: Int]] = [:]
        for task in tasks where task.deletedAt == nil {
            if Task.isCancelled { break }
            let taskHistory = history[task.id.uuidString] ?? []
            for entry in entries(task: task, records: taskHistory, in: interval, now: now, calendar: calendar) {
                let day = calendar.startOfDay(for: entry.scheduledAt)
                days[day, default: [:]][TaskCalendarDayStatus(entry.status), default: 0] += 1
            }
        }
        return days
    }

    static func timelineResults(tasks: [ReminderItem], history: [String: [TaskExecutionRecord]], in interval: DateInterval,
                                statuses: Set<TaskExecutionEntry.Status>, now: Date, calendar: Calendar) -> [TaskExecutionResult] {
        guard interval.duration > 0 else { return [] }
        // Date-only tasks belong to any visible portion of their day.
        let firstDay = calendar.startOfDay(for: interval.start)
        let lastDay = calendar.dateInterval(of: .day, for: interval.end)
        let dayEnd = lastDay?.start == interval.end ? interval.end : (lastDay?.end ?? interval.end)
        let days = DateInterval(start: firstDay, end: dayEnd)
        var results: [TaskExecutionResult] = []
        for task in tasks where task.deletedAt == nil {
            if Task.isCancelled { break }
            let records = history[task.id.uuidString] ?? []
            for entry in entries(task: task, records: records, in: days, now: now, calendar: calendar) where statuses.contains(entry.status) {
                if entry.scheduleMode == .day || (entry.scheduledAt >= interval.start && entry.scheduledAt < interval.end) {
                    results.append(TaskExecutionResult(task: task, entry: entry))
                }
            }
        }
        return results
    }

    static func timelineSlots(for results: [TaskExecutionResult], in interval: DateInterval, now: Date, calendar: Calendar) -> [TaskTimelineSlot] {
        guard !results.isEmpty else { return [] }
        var days = Dictionary(grouping: results) { calendar.startOfDay(for: $0.entry.scheduledAt) }
        let today = calendar.startOfDay(for: now)
        let includesNow = now >= interval.start && now < interval.end
        if includesNow, days[today] == nil { days[today] = [] }
        return days.keys.sorted().flatMap { day in
            [TaskTimelineSlot(id: .day(day), results: [])] + timelineSlots(
                for: days[day, default: []], day: day, nowMarker: includesNow && day == today ? now : nil, calendar: calendar
            )
        }
    }

    static func timelineSlots(for results: [TaskExecutionResult], day: Date, now: Date, calendar: Calendar) -> [TaskTimelineSlot] {
        let includesNow = calendar.isDate(day, inSameDayAs: now) && results.contains { $0.entry.scheduleMode != .day }
        return timelineSlots(for: results, day: calendar.startOfDay(for: day), nowMarker: includesNow ? now : nil, calendar: calendar)
    }

    private static func timelineSlots(for results: [TaskExecutionResult], day: Date, nowMarker: Date?, calendar: Calendar) -> [TaskTimelineSlot] {
        let ordered = results.sorted { left, right in
            if left.entry.scheduledAt != right.entry.scheduledAt { return left.entry.scheduledAt < right.entry.scheduledAt }
            return TaskRules.importanceOrder(left.task, right.task)
        }
        let allDay = ordered.filter { $0.entry.scheduleMode == .day }
        let timed = Dictionary(grouping: ordered.filter { $0.entry.scheduleMode != .day }) { result in
            let date = result.entry.scheduledAt
            return calendar.dateInterval(of: .minute, for: date)?.start ?? date
        }
        let dates = timed.keys.sorted()
        var slots = dates.map { TaskTimelineSlot(id: .time($0), results: timed[$0, default: []]) }
        if let nowMarker {
            let index = dates.firstIndex { $0 > nowMarker } ?? dates.endIndex
            slots.insert(TaskTimelineSlot(id: .now, results: []), at: index)
        }
        if !allDay.isEmpty { slots.insert(TaskTimelineSlot(id: .allDay(day), results: allDay), at: 0) }
        return slots
    }

    private static func dates(_ schedule: TaskSchedule, in interval: DateInterval, through end: Date) -> [Date] {
        var result: [Date] = []
        var next = schedule.nextOccurrence(after: interval.start.addingTimeInterval(-0.001))
        while let date = next, date < interval.end, date <= end {
            result.append(date)
            guard schedule.recurrence != .once,
                  let following = schedule.nextOccurrence(after: date), following > date else { break }
            next = following
        }
        return result
    }

    static func entries(task: ReminderItem, records: [TaskExecutionRecord], in interval: DateInterval, now: Date, calendar: Calendar = .current) -> [TaskExecutionEntry] {
        var scheduled: [Date: TaskExecutionEntry] = [:]
        var completed: [TaskExecutionEntry] = []
        if !task.isDone {
            for date in dates(task.schedule, in: interval, through: interval.end) {
                let cutoff = task.schedule.mode == .day ? calendar.startOfDay(for: now) : now
                let status: TaskExecutionEntry.Status = date < cutoff ? .overdue : calendar.isDate(date, inSameDayAs: now) ? .pending : .planned
                scheduled[date] = TaskExecutionEntry(scheduledAt: date, status: status, scheduleMode: task.schedule.mode)
            }
        }
        let currentDates = Set(scheduled.keys)
        // Persisted schedule snapshots also describe periods missed before completion or rescheduling.
        for record in records.sorted(by: { $0.recordedAt < $1.recordedAt }) where record.status != .reopened {
            for date in dates(record.schedule, in: interval, through: record.recordedAt)
            where scheduled[date] == nil {
                scheduled[date] = TaskExecutionEntry(scheduledAt: date, status: .overdue, scheduleMode: record.schedule.mode)
            }
            let date = record.scheduledAt
            guard date >= interval.start, date < interval.end else { continue }
            if record.status == .completed {
                completed.append(TaskExecutionEntry(scheduledAt: date, status: .completed, completedAt: record.completedAt,
                                                    source: record.source, completionID: record.id, scheduleMode: record.schedule.mode))
            } else if !currentDates.contains(date) {
                scheduled[date] = TaskExecutionEntry(scheduledAt: date, status: .rescheduled,
                                                     source: record.source, scheduleMode: record.schedule.mode)
            }
        }
        let completedDates = Set(completed.map(\.scheduledAt))
        let remaining = scheduled.values.filter { currentDates.contains($0.scheduledAt) || !completedDates.contains($0.scheduledAt) }
        return (Array(remaining) + completed).sorted { $0.scheduledAt < $1.scheduledAt }
    }
}
