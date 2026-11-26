import XCTest
@testable import VenusTaskCore

final class TaskLookupTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testAllTasksCanBePagedAndCountedWithoutDeletedTasks() throws {
        let tasks = (0..<25).map { index in
            ReminderItem(title: "任务 \(index)", dueAt: now.addingTimeInterval(Double(index)), isDone: index == 0)
        }
        var deleted = ReminderItem(title: "已删除任务", dueAt: now)
        deleted.deletedAt = now
        let saved = [deleted] + Array(tasks.reversed())
        let first = try TaskLookup(limit: 20).run(in: saved, now: now)
        let nextOffset = try XCTUnwrap(first.nextOffset)
        let second = try TaskLookup(offset: nextOffset, limit: 20).run(in: saved, now: now)
        let count = try TaskLookup(limit: 0).run(in: saved, now: now)

        XCTAssertEqual(first.total, 25)
        XCTAssertEqual(nextOffset, 20)
        XCTAssertEqual((first.tasks + second.tasks).map(\.id), tasks.map(\.id))
        XCTAssertTrue(first.tasks.first?.isDone == true)
        XCTAssertNil(second.nextOffset)
        XCTAssertEqual(count.total, 25)
        XCTAssertTrue(count.tasks.isEmpty)
        XCTAssertNil(count.nextOffset)
    }

    func testLookupCombinesFiltersAndOnlyReturnsBodyForAnExactID() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let day = TaskSchedule.dayString(now, calendar: calendar)
        var match = ReminderItem(title: "对接", dueAt: now)
        match.body = "核对项目 alpha 的合同"
        var completed = ReminderItem(title: "alpha", dueAt: now, isDone: true)
        completed.completedAt = now
        let later = ReminderItem(title: "alpha", dueAt: try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: now)))
        let tasks = [match, completed, later]
        let filtered = try TaskLookup(keyword: "alpha", status: .unfinished, fromDate: day, toDate: day)
            .run(in: tasks, now: now, calendar: calendar)
        let detail = try TaskLookup(id: match.id).run(in: tasks, now: now, calendar: calendar)

        XCTAssertEqual(filtered.tasks.map(\.id), [match.id])
        XCTAssertNil(filtered.tasks.first?.body)
        XCTAssertEqual(detail.tasks.first?.body, match.body)
        XCTAssertThrowsError(try TaskLookup(fromDate: "2026-02-30").run(in: tasks, now: now, calendar: calendar))
    }
}
