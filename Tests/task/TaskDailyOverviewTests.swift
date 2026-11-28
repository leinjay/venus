import XCTest
@testable import VenusTaskCore

final class TaskDailyOverviewTests: XCTestCase {
    func testFailedFollowupsKeepTheirQuestionInsteadOfRepeatingFixedOverview() {
        let overview = TaskDailyOverview(tasks: [], history: [:], now: now, calendar: calendar)
        let first = TaskOverviewReply.failure(question: "先做什么？", reason: "模型尚未配置", overview: overview)
        let second = TaskOverviewReply.failure(question: "我有点累了", reason: "模型尚未配置", overview: overview)
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(first.contains("先做什么？"))
        XCTAssertTrue(first.contains("模型尚未配置"))
        XCTAssertFalse(first.contains(overview.fallbackDetail))
        XCTAssertEqual(TaskOverviewReply.failure(question: "", reason: "离线", overview: overview), overview.fallbackDetail)
        XCTAssertTrue(TaskOverviewReply.instructions.contains("优先直接回答用户当前的问题"))
    }

    func testInstructionsAvoidFixedGreetingsAndPersonalAddress() {
        XCTAssertTrue(TaskCompanionTone.instructions.contains("不要使用亲昵称呼"))
        XCTAssertFalse(TaskOverviewReply.instructions.contains("浩浩"))
        XCTAssertFalse(TaskOverviewReply.instructions.contains("今天辛苦了"))
    }
    private let now = ISO8601DateFormatter().date(from: "2026-11-08T12:00:00+08:00")!
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    func testOverviewCountsRecurringCompletionsAndDoesNotDuplicateOverdueTasks() {
        var pending = ReminderItem(title: "今天要做", dueAt: now.addingTimeInterval(3600))
        pending.schedule.timeZone = "Asia/Shanghai"
        let lateToday = ReminderItem(title: "今天已过时", dueAt: now.addingTimeInterval(-3600))
        let yesterday = ReminderItem(title: "昨天未做", dueAt: now.addingTimeInterval(-86_400))
        var done = pending
        done.id = UUID()
        done.title = "已完成的单次任务"
        done.isDone = true
        done.completedAt = now
        var recurring = pending
        recurring.id = UUID()
        recurring.schedule.recurrence = .daily
        recurring.schedule.instant = now.addingTimeInterval(86_400)
        var completedCycle = recurring
        completedCycle.schedule.instant = now.addingTimeInterval(-3600)
        completedCycle.isDone = true
        completedCycle.completedAt = now
        var records: [TaskExecutionRecord] = []
        TaskExecutionHistory.record(completedCycle, status: .completed, at: now, source: "iPhone", into: &records)
        var deleted = yesterday
        deleted.id = UUID()
        deleted.deletedAt = now
        let overview = TaskDailyOverview(
            tasks: [pending, lateToday, yesterday, done, recurring, deleted],
            history: [recurring.id.uuidString: records + records], now: now, calendar: calendar
        )
        XCTAssertEqual(overview.pending.count, 2)
        XCTAssertEqual(overview.overdue.count, 2)
        XCTAssertEqual(overview.completed.count, 2)
        XCTAssertEqual(Set(overview.selected.map(\.id)), Set([pending.id, lateToday.id, yesterday.id]))
        XCTAssertEqual(overview.selected.count, 3)
        XCTAssertTrue(overview.compactCounts.contains("待办 2"))
        XCTAssertTrue(overview.compactCounts.contains("完成 2"))
        XCTAssertTrue(overview.context.contains("已完成的单次任务"))
        XCTAssertTrue(overview.context.contains("未完成前置=0"))
    }

    func testEmptyOverviewAndMidnightHaveDeterministicFallbacks() {
        let empty = TaskDailyOverview(tasks: [], history: [:], now: now, calendar: calendar)
        XCTAssertTrue(empty.fallbackDetail.contains("今天暂时没有待办"))
        XCTAssertFalse(empty.fallbackAdvice.isEmpty)
        let today = ReminderItem(title: "跨天任务", dueAt: now)
        let nextDay = TaskDailyOverview(tasks: [today], history: [:], now: now.addingTimeInterval(86_400), calendar: calendar)
        XCTAssertTrue(nextDay.pending.isEmpty)
        XCTAssertEqual(nextDay.overdue.count, 1)
    }

    func testSummaryDeliveryUsesThreeLocalTimesAndRespectsHiddenContent() {
        let deliveries = TaskSummaryDelivery.allCases
        XCTAssertEqual(deliveries.map { $0.time.hour }, [8, 12, 17])
        XCTAssertEqual(deliveries.map { $0.time.minute }, [30, 0, 30])

        let task = ReminderItem(title: "处理审批", dueAt: now.addingTimeInterval(-3600))
        let evening = TaskSummaryDelivery.evening.body(tasks: [task], history: [:], after: now, hideDetails: false, calendar: calendar)
        XCTAssertTrue(evening.contains("2026-11-08"))
        XCTAssertTrue(evening.contains("逾期 1"))
        XCTAssertTrue(evening.contains(task.title))

        let morning = TaskSummaryDelivery.morning.body(tasks: [task], history: [:], after: now, hideDetails: false, calendar: calendar)
        XCTAssertTrue(morning.contains("2026-11-09"))
        let hidden = TaskSummaryDelivery.evening.body(tasks: [task], history: [:], after: now, hideDetails: true, calendar: calendar)
        XCTAssertFalse(hidden.contains(task.title))
        XCTAssertFalse(hidden.contains("逾期 1"))
    }

    func testTaskSwipesRequireDeliberateHorizontalMovement() {
        XCTAssertEqual(TaskDetailSwipe.action(tab: 0, translation: CGSize(width: -100, height: 5)), .tab(1))
        XCTAssertEqual(TaskDetailSwipe.action(tab: 0, translation: CGSize(width: 100, height: 5)), .exit)
        XCTAssertEqual(TaskDetailSwipe.action(tab: 1, translation: CGSize(width: -100, height: 5)), .none)
        XCTAssertEqual(TaskDetailSwipe.action(tab: 1, translation: CGSize(width: 100, height: 5)), .tab(0))
        XCTAssertEqual(TaskDetailSwipe.action(tab: 0, translation: CGSize(width: -20, height: 5)), .none)
        XCTAssertEqual(TaskDetailSwipe.action(tab: 0, translation: CGSize(width: 90, height: 100)), .none)
    }
}
