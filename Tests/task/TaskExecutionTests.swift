import XCTest
@testable import VenusTaskCore

final class TaskExecutionTests: XCTestCase {
    private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }
    private func task() -> ReminderItem {
        var task = ReminderItem(title: "执行记录", dueAt: date("2026-11-01T09:00:00Z"))
        task.schedule.recurrence = .daily
        task.schedule.timeZone = "UTC"
        return task
    }
    private var interval: DateInterval {
        DateInterval(start: date("2026-11-01T00:00:00Z"), end: date("2026-11-05T00:00:00Z"))
    }

    func testCalendarStatusesGroupExecutionStatesByLocalPlannedDate() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 8 * 3600))
        let now = date("2026-11-02T02:00:00Z")
        let start = calendar.startOfDay(for: now)
        let end = try XCTUnwrap(calendar.date(byAdding: .day, value: 2, to: start))
        let interval = DateInterval(start: start, end: end)
        let finished = date("2026-11-02T00:00:00Z")
        var completed = ReminderItem(title: "已完成", dueAt: date("2026-11-01T23:00:00Z"), isDone: true)
        completed.completedAt = finished
        var completions: [TaskExecutionRecord] = []
        TaskExecutionHistory.record(completed, status: .completed, at: finished, source: "iPhone", into: &completions)
        let pending = ReminderItem(title: "待执行", dueAt: date("2026-11-02T03:00:00Z"))
        let overdue = ReminderItem(title: "逾期", dueAt: date("2026-11-02T01:00:00Z"))
        let future = ReminderItem(title: "未来计划", dueAt: date("2026-11-03T03:00:00Z"))
        var deleted = ReminderItem(title: "已删除", dueAt: pending.schedule.instant)
        deleted.deletedAt = now
        let original = ReminderItem(title: "改期", dueAt: date("2026-11-02T04:00:00Z"))
        var moved = original
        moved.schedule.instant = date("2026-11-04T03:00:00Z")
        var changes: [TaskExecutionRecord] = []
        TaskExecutionHistory.capture(previous: original, current: moved, completedCycle: nil,
                                     at: now, source: "iPhone", into: &changes)

        let statuses = TaskExecutionHistory.calendarStatuses(
            tasks: [completed, pending, overdue, future, deleted, moved],
            history: [completed.id.uuidString: completions, moved.id.uuidString: changes],
            in: interval, now: now, calendar: calendar
        )

        XCTAssertEqual(statuses, [
            start: [.completed: 1, .pending: 1, .overdue: 1, .rescheduled: 1],
            calendar.startOfDay(for: future.schedule.instant): [.pending: 1],
        ])
    }

    func testTimelineGroupsSelectedResultsByPlannedMinuteAndInsertsNowOnlyToday() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let now = date("2026-11-02T12:15:00Z")

        func result(_ title: String, plannedAt time: String, mode: TaskSchedule.Mode = .instant) -> TaskExecutionResult {
            let task = ReminderItem(title: title, dueAt: date("2026-12-03T09:00:00Z"))
            let entry = TaskExecutionEntry(scheduledAt: date(time), status: .pending, scheduleMode: mode)
            return TaskExecutionResult(task: task, entry: entry)
        }

        let first = result("第一项早间任务", plannedAt: "2026-11-02T08:10:05Z")
        let second = result("第二项早间任务", plannedAt: "2026-11-02T08:10:40Z")
        let allDay = result("全天任务", plannedAt: "2026-11-02T09:00:00Z", mode: .day)
        let evening = result("晚间任务", plannedAt: "2026-11-02T19:30:00Z")
        let results = [evening, second, first, allDay]
        let slots = TaskExecutionHistory.timelineSlots(for: results, day: now, now: now, calendar: calendar)

        XCTAssertEqual(slots.map(\.id), [.allDay(calendar.startOfDay(for: now)), .time(date("2026-11-02T08:10:00Z")),
                                        .now, .time(evening.entry.scheduledAt)])
        XCTAssertEqual(slots.map { $0.results.map(\.id) }, [[allDay.id], [first.id, second.id], [], [evening.id]])
        let nextDay = date("2026-11-03T12:15:00Z")
        let historical = TaskExecutionHistory.timelineSlots(for: results, day: now, now: nextDay, calendar: calendar)
        XCTAssertEqual(historical.map(\.id), slots.map(\.id).filter { $0 != .now })
    }

    func testTimelineKeepsHistoricalAllDayScheduleAfterMovingTaskToSpecificTime() throws {
        let calendar = Calendar.current
        let day = date("2026-11-02T12:00:00Z")
        let interval = try XCTUnwrap(calendar.dateInterval(of: .day, for: day))
        let nextDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
        var original = ReminderItem(title: "改期任务", dueAt: day)
        original.schedule = TaskSchedule(mode: .day, day: TaskSchedule.dayString(day, calendar: calendar))
        var moved = original
        moved.schedule = TaskSchedule(mode: .instant, instant: nextDay)
        var records: [TaskExecutionRecord] = []
        TaskExecutionHistory.capture(previous: original, current: moved, completedCycle: nil,
                                     at: day, source: "iPhone", into: &records)

        let entries = TaskExecutionHistory.entries(task: moved, records: records, in: interval, now: day, calendar: calendar)
        let entry = try XCTUnwrap(entries.first)
        XCTAssertEqual(entry.status, .rescheduled)
        let slots = TaskExecutionHistory.timelineSlots(for: [TaskExecutionResult(task: moved, entry: entry)],
                                                       day: day, now: day, calendar: calendar)
        XCTAssertEqual(slots.map(\.id), [.allDay(calendar.startOfDay(for: day))])
    }

    func testTaskTimelineDefaultRangeStartsYesterdayAtEightAcrossDaylightSavingTime() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = date("2026-03-08T19:00:00Z")
        let range = try XCTUnwrap(TaskTimelineRange().interval(now: now, calendar: calendar))
        XCTAssertEqual(range.start, date("2026-03-07T16:00:00Z"))
        XCTAssertEqual(range.end, date("2026-03-14T15:00:00Z"))

        let customStart = date("2026-03-08T21:30:00Z")
        let custom = try XCTUnwrap(TaskTimelineRange(customStart: customStart, days: 3).interval(now: now, calendar: calendar))
        XCTAssertEqual(custom.start, customStart)
        XCTAssertEqual(custom.end, date("2026-03-11T21:30:00Z"))
    }

    func testTaskTimelineIncludesRecurringOccurrencesAndAllDayTasksOnPartialDays() throws {
        let calendar = Calendar.current
        let startDay = calendar.startOfDay(for: date("2026-11-04T12:00:00Z"))
        let start = try XCTUnwrap(calendar.date(bySettingHour: 12, minute: 0, second: 0, of: startDay))
        let firstOccurrence = try XCTUnwrap(calendar.date(byAdding: .hour, value: 1, to: start))
        let secondOccurrence = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: firstOccurrence))
        let now = try XCTUnwrap(calendar.date(byAdding: .hour, value: 2, to: start))
        let interval = try XCTUnwrap(TaskTimelineRange(customStart: start, days: 2).interval(now: now, calendar: calendar))
        let endDay = calendar.startOfDay(for: interval.end)
        var repeating = ReminderItem(title: "每日任务", dueAt: firstOccurrence)
        repeating.schedule.recurrence = .daily
        repeating.schedule.timeZone = calendar.timeZone.identifier

        func allDayTask(_ day: Date) -> ReminderItem {
            var task = ReminderItem(title: "全天", dueAt: day)
            task.schedule = TaskSchedule(mode: .day, day: TaskSchedule.dayString(day, calendar: calendar))
            return task
        }
        let firstAllDay = allDayTask(startDay)
        let lastAllDay = allDayTask(endDay)
        let atStart = ReminderItem(title: "正好开始", dueAt: start)
        let atEnd = ReminderItem(title: "正好结束", dueAt: interval.end)
        let tasks = [repeating, firstAllDay, lastAllDay, atStart, atEnd]
        let results = TaskExecutionHistory.timelineResults(tasks: tasks, history: [:], in: interval,
                                                           statuses: Set(TaskExecutionEntry.Status.allCases), now: now, calendar: calendar)

        let repeats = results.filter { $0.task.id == repeating.id }
        XCTAssertEqual(repeats.map(\.entry.scheduledAt), [firstOccurrence, secondOccurrence])
        XCTAssertEqual(Set(repeats.map(\.id)).count, 2)
        XCTAssertTrue(results.contains { $0.task.id == atStart.id })
        XCTAssertFalse(results.contains { $0.task.id == atEnd.id })
        let slots = TaskExecutionHistory.timelineSlots(for: results, in: interval, now: now, calendar: calendar)
        XCTAssertEqual(slots.first?.id, .day(startDay))
        XCTAssertEqual(slots.filter { $0.id == .now }.count, 1)
        XCTAssertEqual(slots.first { $0.id == .allDay(startDay) }?.results.map(\.task.id), [firstAllDay.id])
        XCTAssertEqual(slots.first { $0.id == .allDay(endDay) }?.results.map(\.task.id), [lastAllDay.id])

        let overdue = TaskExecutionHistory.timelineResults(tasks: tasks, history: [:], in: interval,
                                                          statuses: [.overdue], now: now, calendar: calendar)
        XCTAssertEqual(Set(overdue.map(\.task.id)), Set([repeating.id, atStart.id]))
    }

    func testCompletionPreservesActualTimeAndAllMissedOccurrences() throws {
        let before = task()
        let finished = date("2026-11-03T10:00:00Z")
        var completed = before
        completed.isDone = true
        completed.completedAt = finished
        let next = try TaskRules.nextCycle(afterCompleting: completed, now: finished)
        var records: [TaskExecutionRecord] = []
        TaskExecutionHistory.capture(previous: before, current: next, completedCycle: completed,
                                     at: finished, source: "Apple Watch", into: &records)
        let entries = TaskExecutionHistory.entries(task: next, records: records, in: interval, now: finished)
        XCTAssertEqual(entries.map(\.scheduledAt), (1...4).map { date("2026-11-0\($0)T09:00:00Z") })
        XCTAssertEqual(entries.map(\.status), [.completed, .overdue, .overdue, .planned])
        XCTAssertEqual(entries.first?.completedAt, finished)
        XCTAssertEqual(entries.first?.source, "Apple Watch")
    }

    func testReopeningKeepsCompletionAlongsideCurrentUnfinishedOccurrence() throws {
        var pending = task()
        pending.schedule.recurrence = .once
        var completed = pending
        completed.isDone = true
        completed.completedAt = date("2026-11-01T10:00:00Z")
        var records: [TaskExecutionRecord] = []
        TaskExecutionHistory.capture(previous: pending, current: completed, completedCycle: nil,
                                     at: completed.completedAt!, source: "iPhone", into: &records)
        let id = records.first?.id
        TaskExecutionHistory.capture(previous: completed, current: pending, completedCycle: nil,
                                     at: date("2026-11-01T11:00:00Z"), source: "iPhone", into: &records)
        XCTAssertEqual(records.count, 1)
        XCTAssertEqual(records.first?.id, id)
        XCTAssertEqual(records.first?.status, .completed)
        XCTAssertEqual(records.first?.completedAt, completed.completedAt)
        XCTAssertFalse(TaskExecutionHistory.showsCalendar(records))
        let entries = TaskExecutionHistory.entries(task: pending, records: records, in: interval, now: date("2026-11-02T00:00:00Z"))
        XCTAssertEqual(entries.map(\.status), [.overdue, .completed])
        XCTAssertNotEqual(try XCTUnwrap(entries.first).id, try XCTUnwrap(entries.last).id)
    }

    func testTwoCompletionsOfTheSamePlannedOccurrenceHaveSeparateCalendarRows() throws {
        var pending = task()
        pending.schedule.recurrence = .once
        var records: [TaskExecutionRecord] = []
        for time in ["2026-11-01T10:00:00Z", "2026-11-01T11:00:00Z"] {
            var completed = pending
            completed.isDone = true
            completed.completedAt = date(time)
            TaskExecutionHistory.capture(previous: pending, current: completed, completedCycle: nil,
                                         at: date(time), source: "iPhone", into: &records)
            TaskExecutionHistory.capture(previous: completed, current: pending, completedCycle: nil,
                                         at: date(time).addingTimeInterval(60), source: "Apple Watch", into: &records)
        }
        XCTAssertEqual(records.count, 2)
        XCTAssertTrue(TaskExecutionHistory.showsCalendar(records))
        let entries = TaskExecutionHistory.entries(task: pending, records: records, in: interval, now: date("2026-11-02T00:00:00Z"))
        XCTAssertEqual(entries.map(\.status), [.overdue, .completed, .completed])
        XCTAssertEqual(entries.compactMap(\.completedAt), [date("2026-11-01T10:00:00Z"), date("2026-11-01T11:00:00Z")])
        XCTAssertEqual(Set(entries.map(\.id)).count, 3)
    }

    func testReopeningWithANewDateBackfillsThePreviousCompletion() {
        var completed = task()
        completed.schedule.recurrence = .once
        completed.isDone = true
        completed.completedAt = date("2026-11-01T10:00:00Z")
        var reopened = completed
        reopened.isDone = false
        reopened.completedAt = nil
        reopened.schedule.instant = date("2026-11-03T09:00:00Z")
        let now = date("2026-11-01T11:00:00Z")
        var records: [TaskExecutionRecord] = []

        TaskExecutionHistory.capture(previous: completed, current: reopened, completedCycle: nil,
                                     at: now, source: "iPhone", into: &records)
        let entries = TaskExecutionHistory.entries(task: reopened, records: records, in: interval, now: now)
        XCTAssertEqual(entries.map(\.status), [.completed, .planned])
        XCTAssertEqual(entries.map(\.scheduledAt), [completed.schedule.instant, reopened.schedule.instant])
        XCTAssertEqual(entries.first?.completedAt, completed.completedAt)
    }

    func testDatabaseRestoresOverwrittenCompletionFromRetainedVersionsOnce() throws {
        var pending = task()
        pending.schedule.recurrence = .once
        let completionTime = date("2026-11-01T10:00:00Z")
        let reopenedAt = date("2026-11-01T11:00:00Z")
        var completed = pending
        completed.isDone = true
        completed.completedAt = completionTime
        let key = pending.id.uuidString
        var database = TaskDatabase(tasks: [pending])
        database.history[key] = [
            TaskVersion(savedAt: reopenedAt, source: "iPhone 保存", task: pending),
            TaskVersion(savedAt: completionTime, source: "Apple Watch", task: completed),
        ]
        database.executionHistory[key] = [
            TaskExecutionRecord(scheduledAt: pending.schedule.instant, schedule: pending.schedule, status: .reopened,
                                completedAt: nil, recordedAt: reopenedAt, source: "iPhone")
        ]
        let first = try JSONDecoder().decode(TaskDatabase.self, from: JSONEncoder().encode(database))
        let second = try JSONDecoder().decode(TaskDatabase.self, from: JSONEncoder().encode(first))
        let completedRecords = try XCTUnwrap(second.executionHistory[key]).filter { $0.status == .completed }
        XCTAssertEqual(completedRecords.map(\.completedAt), [completionTime])
        XCTAssertEqual(completedRecords.map(\.source), ["Apple Watch"])
        XCTAssertEqual(first.executionHistory, second.executionHistory)
    }

    func testRecordsSurviveVersionRetentionAndDatabaseRoundTrip() throws {
        var database = TaskDatabase()
        let original = task()
        database.tasks = [original]
        var records: [TaskExecutionRecord] = []
        for offset in 0..<40 {
            var completed = original
            completed.schedule.instant = original.schedule.instant.addingTimeInterval(Double(offset) * 86_400)
            completed.isDone = true
            completed.completedAt = completed.schedule.instant.addingTimeInterval(300)
            TaskExecutionHistory.record(completed, status: .completed, at: completed.completedAt!, source: "iPhone", into: &records)
        }
        database.executionHistory[original.id.uuidString] = records
        database.history = [:]
        let restored = try JSONDecoder().decode(TaskDatabase.self, from: JSONEncoder().encode(database))
        XCTAssertEqual(restored.executionHistory[original.id.uuidString], records)
        XCTAssertEqual(records.count, 40)
    }

    func testLegacyDatabaseRecoversCompletionWithoutTreatingNextCycleAsReopened() throws {
        var completed = task()
        completed.isDone = true
        completed.completedAt = date("2026-11-01T10:00:00Z")
        let next = try TaskRules.nextCycle(afterCompleting: completed, now: completed.completedAt!)
        var database = TaskDatabase()
        database.tasks = [next]
        database.history[next.id.uuidString] = [
            TaskVersion(savedAt: date("2026-11-01T10:00:01Z"), source: "自动安排下一次", task: next),
            TaskVersion(savedAt: completed.completedAt!, source: "完成本次", task: completed)
        ]
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(database)) as? [String: Any])
        old.removeValue(forKey: "executionHistory")
        let migrated = try JSONDecoder().decode(TaskDatabase.self, from: JSONSerialization.data(withJSONObject: old))
        XCTAssertEqual(migrated.executionHistory[next.id.uuidString]?.count, 1)
        XCTAssertEqual(migrated.executionHistory[next.id.uuidString]?.first?.status, .completed)
    }

    func testReschedulingPreservesPastMissesAndCancelledSchedule() {
        let previous = task()
        var updated = previous
        updated.schedule.instant = date("2026-11-10T09:00:00Z")
        var records: [TaskExecutionRecord] = []
        let changed = date("2026-11-03T10:00:00Z")
        TaskExecutionHistory.capture(previous: previous, current: updated, completedCycle: nil,
                                     at: changed, source: "iPhone", into: &records)
        let entries = TaskExecutionHistory.entries(task: updated, records: records, in: interval, now: changed)
        XCTAssertEqual(entries.map(\.status), [.rescheduled, .overdue, .overdue])
        XCTAssertEqual(entries.count, 3)
    }

    func testMonthIntervalExcludesTheNextMonthsFirstDay() {
        let current = task()
        let november = DateInterval(start: date("2026-11-01T00:00:00Z"), end: date("2026-12-01T00:00:00Z"))
        let entries = TaskExecutionHistory.entries(task: current, records: [], in: november, now: november.start)
        XCTAssertEqual(entries.count, 30)
        XCTAssertTrue(entries.allSatisfy { $0.scheduledAt < november.end })
    }
}
