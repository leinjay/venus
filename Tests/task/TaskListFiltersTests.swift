import XCTest
@testable import VenusTaskCore

final class TaskListFiltersTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    func testCompletedCalendarFilterUsesSelectedExecutionAndItsDate() throws {
        let historyDay = Date(timeIntervalSince1970: 1_800_000_000)
        let currentDay = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: historyDay))
        let currentTask = ReminderItem(title: "复查", dueAt: currentDay)
        let previousExecution = TaskExecutionRecord(scheduledAt: historyDay, schedule: TaskSchedule(mode: .instant, instant: historyDay),
                                                    status: .completed, completedAt: historyDay, recordedAt: historyDay, source: "iPhone")
        let filters = TaskListFilters(status: .completed, fromDate: historyDay, toDate: historyDay)
        let tasks = [currentTask]
        let entries = filters.calendarEntries(for: tasks, history: [currentTask.id.uuidString: [previousExecution]],
                                              day: historyDay, now: currentDay, calendar: calendar)

        XCTAssertEqual(entries[currentTask.id]?.status, .completed)
        XCTAssertEqual(filters.visibleTasks(in: tasks, calendarEntries: entries, now: currentDay, calendar: calendar), tasks)
        XCTAssertTrue(filters.visibleTasks(in: tasks, calendarEntries: nil, now: currentDay, calendar: calendar).isEmpty)
        XCTAssertTrue(filters.visibleTasks(in: tasks, calendarEntries: [:], now: currentDay, calendar: calendar).isEmpty)
    }

    func testTagMatchingAndRelevanceComposeWithExplicitSorting() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        var titleMatch = ReminderItem(title: "alpha", dueAt: now)
        titleMatch.addedAt = now
        titleMatch.priority = .high
        titleMatch.tags = [TaskTag(key: "Area", value: "Work"), TaskTag(key: "Phase", value: "Open")]
        var bodyMatch = ReminderItem(title: "检查", dueAt: now)
        bodyMatch.addedAt = now.addingTimeInterval(60)
        bodyMatch.priority = .high
        bodyMatch.body = "alpha"
        bodyMatch.tags = [TaskTag(key: "Area", value: "Work")]

        var filters = TaskListFilters(text: "alpha", priority: TaskPriority.high.rawValue, tagQuery: "area:work, PHASE:OPEN")
        XCTAssertEqual(filters.matchingContent(in: [bodyMatch, titleMatch]), [titleMatch])
        filters.tagsMatchAny = true
        let results = filters.matchingContent(in: [bodyMatch, titleMatch])
        XCTAssertEqual(results, [bodyMatch, titleMatch])
        XCTAssertEqual(filters.sorted(results, by: .added, preferRelevance: true), [titleMatch, bodyMatch])
        XCTAssertEqual(filters.sorted(results, by: .added, preferRelevance: false), [bodyMatch, titleMatch])
    }

    func testTimelineClipsToWholeFilterDaysAndRejectsDisjointIntervals() throws {
        let current = Date(timeIntervalSince1970: 1_800_000_000)
        let day = try XCTUnwrap(calendar.dateInterval(of: .day, for: current))
        let filters = TaskListFilters(fromDate: current, toDate: current)
        let surroundingDays = DateInterval(start: day.start.addingTimeInterval(-3600), end: day.end.addingTimeInterval(3600))
        let followingDay = DateInterval(start: day.end, duration: 86_400)

        XCTAssertEqual(filters.timelineInterval(in: surroundingDays, calendar: calendar), day)
        XCTAssertNil(filters.timelineInterval(in: followingDay, calendar: calendar))
    }
}
