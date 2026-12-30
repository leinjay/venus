import Foundation
import CoreGraphics

enum TaskDetailSwipe {
    enum Action: Equatable { case none, exit, tab(Int) }
    static func action(tab: Int, translation: CGSize) -> Action {
        guard abs(translation.width) >= 80, abs(translation.width) > abs(translation.height) * 1.5 else { return .none }
        if translation.width < 0 { return tab == 0 ? .tab(1) : .none }
        return tab == 0 ? .exit : .tab(0)
    }
}

enum TaskCreationSwipe {
    enum Action: Equatable { case none, exit, tab(Int) }
    static func action(tab: Int, translation: CGSize) -> Action {
        guard abs(translation.width) >= 80, abs(translation.width) > abs(translation.height) * 1.5 else { return .none }
        if translation.width < 0 { return tab == 0 ? .tab(1) : .none }
        return tab == 0 ? .exit : .tab(0)
    }
}

/// A release can only request transcription; sending a chat message is a separate action.
struct TaskVoiceHold {
    enum Phase: Equatable { case idle, holding, cancelling, released, cancelled }
    private(set) var phase: Phase = .idle
    private(set) var id = UUID()
    var isActive: Bool { phase == .holding || phase == .cancelling }
    var cancelsOnRelease: Bool { phase == .cancelling }

    mutating func begin() -> UUID {
        id = UUID(); phase = .holding; return id
    }
    mutating func move(to point: CGPoint, cancelRegion: CGRect) {
        updateCancellation(!cancelRegion.isEmpty && cancelRegion.contains(point))
    }
    mutating func updateCancellation(_ isCancelling: Bool) {
        guard isActive else { return }
        phase = isCancelling ? .cancelling : .holding
    }
    @discardableResult mutating func release() -> Bool {
        guard isActive else { return false }
        let convert = !cancelsOnRelease
        phase = convert ? .released : .cancelled
        return convert
    }
    mutating func cancel() { phase = .cancelled; id = UUID() }
    func accepts(_ token: UUID) -> Bool { token == id && (isActive || phase == .released) }
    static func cancelRegion(above button: CGRect) -> CGRect {
        guard !button.isEmpty else { return .zero }
        return CGRect(x: button.midX - 44, y: max(60, button.minY - 86) - 44, width: 88, height: 88)
    }
}

struct TaskFailure: LocalizedError {
    var message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

struct TaskNotificationOccurrence {
    var task: ReminderItem
    var date: Date
    var identifier: String { "task.\(task.id).\(date.timeIntervalSince1970)" }
}

struct TaskDependencyConnector {
    let start: CGPoint
    let end: CGPoint
    let startControl: CGPoint
    let endControl: CGPoint
    let detour: (exit: CGPoint, entry: CGPoint)?

    init(from prerequisite: CGRect, to dependent: CGRect, detour: (y: CGFloat, columnGap: CGFloat)? = nil) {
        if prerequisite.maxX <= dependent.minX || dependent.maxX <= prerequisite.minX {
            let direction: CGFloat = prerequisite.midX < dependent.midX ? 1 : -1
            let anchor: CGFloat = detour == nil ? 0.5 : 0.75
            start = CGPoint(x: direction > 0 ? prerequisite.maxX : prerequisite.minX,
                            y: prerequisite.minY + prerequisite.height * anchor)
            end = CGPoint(x: direction > 0 ? dependent.minX : dependent.maxX,
                          y: dependent.minY + dependent.height * anchor)
            let reach: CGFloat
            if let detour {
                reach = detour.columnGap / 4
                self.detour = (CGPoint(x: start.x + direction * reach * 2, y: detour.y),
                               CGPoint(x: end.x - direction * reach * 2, y: detour.y))
            } else {
                reach = min(70, abs(end.x - start.x) / 2)
                self.detour = nil
            }
            startControl = CGPoint(x: start.x + direction * reach, y: start.y)
            endControl = CGPoint(x: end.x - direction * reach, y: end.y)
        } else {
            self.detour = nil
            let direction: CGFloat = prerequisite.midY < dependent.midY ? 1 : -1
            start = CGPoint(x: prerequisite.midX, y: direction > 0 ? prerequisite.maxY : prerequisite.minY)
            end = CGPoint(x: dependent.midX, y: direction > 0 ? dependent.minY : dependent.maxY)
            let reach = min(70, abs(end.y - start.y) / 2)
            startControl = CGPoint(x: start.x, y: start.y + direction * reach)
            endControl = CGPoint(x: end.x, y: end.y - direction * reach)
        }
    }

    var arrowBase: (CGPoint, CGPoint)? {
        let dx = end.x - endControl.x
        let dy = end.y - endControl.y
        let length = hypot(dx, dy)
        guard length > 0 else { return nil }
        let backwards = min(11, length)
        let base = CGPoint(x: end.x - dx / length * backwards, y: end.y - dy / length * backwards)
        let wingX = -dy / length * 4.5
        let wingY = dx / length * 4.5
        return (CGPoint(x: base.x + wingX, y: base.y + wingY), CGPoint(x: base.x - wingX, y: base.y - wingY))
    }
}

enum TaskRules {
    static func shouldReopenCompletedTask(_ task: ReminderItem, request: String, schedule: TaskSchedule, now: Date) -> Bool {
        guard task.isDone,
              !["不要", "不用", "无需", "不必", "不需要", "别再", "为什么", "怎么", "如何"].contains(where: request.contains) else { return false }
        let command = request.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters))
        if ["重新打开", "重新启用"].contains(command) { return true }
        let reopening = ["重新打开这个任务", "重新打开任务", "重新启用这条提醒", "重新启用这个任务",
                         "恢复为未完成", "标记为未完成", "改为未完成", "取消完成"]
        if reopening.contains(where: request.contains) { return true }
        let reminders = ["再提醒", "重新提醒", "再安排一次", "再执行一次"]
        return reminders.contains(where: request.contains) && schedule.nextOccurrence(after: now) != nil
    }

    private static func tasksByID(_ tasks: [ReminderItem]) -> [UUID: ReminderItem] {
        Dictionary(tasks.map { ($0.id, $0) }, uniquingKeysWith: { first, second in
            second.revision > first.revision ? second : first
        })
    }

    static func latestTasks(_ tasks: [ReminderItem]) -> [ReminderItem] {
        let byID = tasksByID(tasks)
        var seen = Set<UUID>()
        return tasks.compactMap { seen.insert($0.id).inserted ? byID[$0.id] : nil }
    }

    static func nextCycle(afterCompleting task: ReminderItem, now: Date) throws -> ReminderItem {
        guard let due = task.schedule.trigger(),
              let next = task.schedule.nextOccurrence(after: max(now, due)), task.schedule.recurrence != .once else {
            throw TaskFailure("无法计算下一次执行时间，请检查执行周期")
        }
        var result = task
        result.schedule.recurrenceAnchor = task.schedule.recurrenceAnchor ?? due
        result.schedule.mode = .instant
        result.schedule.instant = next
        result.isDone = false
        result.completedAt = nil
        result.notificationVersion = UUID()
        return result
    }

    /// Keep the earliest future occurrences across all tasks within iOS's shared notification capacity.
    static func notificationPlan(_ tasks: [ReminderItem], after now: Date, limit: Int, ledger: [String: Date]) -> [TaskNotificationOccurrence] {
        var candidates = tasks.compactMap { task -> TaskNotificationOccurrence? in
            guard !task.isDone, task.deletedAt == nil else { return nil }
            if task.schedule.recurrence == .once, let delivered = ledger[task.notificationVersion.uuidString], delivered <= now { return nil }
            guard let date = task.schedule.nextOccurrence(after: now) else { return nil }
            return TaskNotificationOccurrence(task: task, date: date)
        }
        var result: [TaskNotificationOccurrence] = []
        for _ in 0..<max(0, limit) {
            candidates.sort {
                if $0.date != $1.date { return $0.date < $1.date }
                return $0.task.id.uuidString < $1.task.id.uuidString
            }
            guard !candidates.isEmpty else { break }
            let occurrence = candidates.removeFirst()
            result.append(occurrence)
            if occurrence.task.schedule.recurrence != .once,
               let date = occurrence.task.schedule.nextOccurrence(after: occurrence.date) {
                candidates.append(TaskNotificationOccurrence(task: occurrence.task, date: date))
            }
        }
        return result
    }

    static func completedNotificationIDs(_ identifiers: [String], tasks: [ReminderItem],
                                         history: [String: [TaskExecutionRecord]]) -> [String] {
        let tasksByID = tasksByID(tasks)
        return identifiers.filter { identifier in
            let parts = identifier.split(separator: ".", maxSplits: 2)
            guard parts.count == 3, parts[0] == "task",
                  let id = UUID(uuidString: String(parts[1])), let task = tasksByID[id],
                  let seconds = Double(parts[2]), seconds.isFinite else { return false }
            if task.isDone { return true }
            guard task.schedule.recurrence != .once, task.schedule.trigger()?.timeIntervalSince1970 != seconds else { return false }
            return history[id.uuidString]?.contains {
                $0.status == .completed && $0.scheduledAt.timeIntervalSince1970 == seconds
            } == true
        }
    }

    static func isOverdue(_ task: ReminderItem, now: Date, calendar: Calendar = .current) -> Bool {
        guard !task.isDone, task.deletedAt == nil, let date = task.schedule.trigger(calendar: calendar) else { return false }
        let cutoff = task.schedule.mode == .day ? calendar.startOfDay(for: now) : now
        return date < cutoff
    }

    static func notificationText(_ task: ReminderItem, hideDetails: Bool) -> (title: String, body: String) {
        guard !hideDetails else { return ("你有一项任务待处理", "打开 Venus 查看任务详情") }
        let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let summary = task.summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let details = task.body.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = !summary.isEmpty ? summary : !details.isEmpty ? details : "点击查看任务详情"
        let body = text.count > 280 ? String(text.prefix(280)) + "…" : text
        return (title.isEmpty ? "任务提醒" : title, body)
    }

    static func normalizedTags(_ tags: [TaskTag]) -> [TaskTag] {
        var result: [TaskTag] = []
        for tag in tags {
            let clean = TaskTag(key: tag.key.trimmingCharacters(in: .whitespacesAndNewlines), value: tag.value.trimmingCharacters(in: .whitespacesAndNewlines))
            result.removeAll { $0.key.lowercased() == clean.key.lowercased() }
            result.append(clean)
        }
        return result
    }

    static func activationReminder(expiration: Date, timeZone: TimeZone = .current) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let previous = calendar.date(byAdding: .day, value: -1, to: calendar.startOfDay(for: expiration)) else {
            return nil
        }
        return calendar.date(bySettingHour: 20, minute: 0, second: 0, of: previous)
    }

    static func validate(_ task: ReminderItem, among tasks: [ReminderItem], previous: ReminderItem? = nil) throws {
        let title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard previous?.title == task.title || (!title.isEmpty && title.count <= 100) else { throw TaskFailure("标题需要 1～100 个字符") }
        guard !task.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw TaskFailure("缺少任务创建应用") }
        guard previous?.summary == task.summary || task.summary.count <= 300 else { throw TaskFailure("概要最多 300 个字符") }
        guard previous?.body == task.body || task.body.count <= 20_000 else { throw TaskFailure("具体内容最多 20,000 个字符") }
        guard task.tags.count <= 20, task.tags.allSatisfy({ (1...20).contains($0.key.count) && (1...50).contains($0.value.count) }) else {
            throw TaskFailure("最多 20 个标签；名称 1～20 字，值 1～50 字")
        }
        guard task.schedule.mode != .day || task.schedule.trigger() != nil else { throw TaskFailure("执行日期无效") }
        if task.schedule.recurrence != .once {
            guard task.schedule.mode == .instant, TimeZone(identifier: task.schedule.timeZone) != nil else { throw TaskFailure("周期任务需要精确执行时间和有效时区") }
            guard task.schedule.recurrence != .hourly || (1...8760).contains(task.schedule.intervalHours) else { throw TaskFailure("间隔小时数需要在 1～8760 之间") }
            guard task.schedule.recurrenceAnchor.map({ $0 <= task.schedule.instant }) ?? true else { throw TaskFailure("周期起点不能晚于执行时间") }
        }
        let active = tasks.filter { $0.deletedAt == nil && $0.id != task.id } + [task]
        let ids = Set(active.map(\.id))
        guard Set(task.prerequisiteIDs).count == task.prerequisiteIDs.count, task.prerequisiteIDs.allSatisfy({ ids.contains($0) && $0 != task.id }) else {
            throw TaskFailure("前置任务不存在、重复或引用了当前任务")
        }
        let byID = tasksByID(active)
        var visiting = Set<UUID>(), visited = Set<UUID>()
        var stack = [(id: task.id, finished: false)]
        while let (id, finished) = stack.popLast() {
            if finished {
                visiting.remove(id)
                visited.insert(id)
                continue
            }
            if visited.contains(id) { continue }
            guard !visiting.contains(id) else { throw TaskFailure("这些前置任务会形成循环，请调整依赖") }
            visiting.insert(id)
            stack.append((id, true))
            for dependency in byID[id]?.prerequisiteIDs ?? [] { stack.append((dependency, false)) }
        }
    }

    /// Return conflicts; untouched fields always adopt the latest authoritative value.
    static func merge(base: ReminderItem, draft: ReminderItem, latest: ReminderItem) -> (ReminderItem, [TaskField]) {
        var result = latest
        var conflicts: [TaskField] = []
        for field in TaskField.allCases where field.value(base) != field.value(draft) {
            if field == .isDone, latest.schedule.recurrence != .once, base.schedule != latest.schedule {
                conflicts.append(field)
                continue
            }
            if field.value(latest) != field.value(base), field.value(latest) != field.value(draft) {
                conflicts.append(field)
            } else { field.copy(from: draft, to: &result) }
        }
        return (result, conflicts)
    }

    static func accepts(_ operation: CompletionOperation, for task: ReminderItem) -> Bool {
        task.deletedAt == nil && operation.taskID == task.id && operation.lifecycle == task.lifecycle
            && operation.baseRevision == (task.fieldVersions[TaskField.isDone.rawValue] ?? 0)
    }

    static func canContinue(after ack: CompletionAck, task: ReminderItem) -> Bool {
        task.schedule.recurrence == .once && ack.accepted && ack.completionRevision == task.fieldVersions[TaskField.isDone.rawValue]
            && ack.completionRevision != nil && task.deletedAt == nil
    }

    static func mergeSnapshot(_ incoming: TaskSnapshot, into current: TaskSnapshot) -> TaskSnapshot {
        guard incoming.revision >= current.revision else { return current }
        let latest = tasksByID(current.tasks)
        var result = latestTasks(incoming.tasks).map { task in
            if let newer = latest[task.id], newer.revision > task.revision { return newer }
            return task
        }
        let included = Set(result.map(\.id))
        // A live acknowledgement can precede an older, slower background file.
        result += latestTasks(current.tasks).filter { !included.contains($0.id) && $0.revision > incoming.revision }
        return TaskSnapshot(revision: incoming.revision, tasks: result)
    }

    static func dependencyIDs(for id: UUID, tasks: [ReminderItem]) -> Set<UUID> {
        let active = latestTasks(tasks).filter { $0.deletedAt == nil }
        let byID = tasksByID(active)
        var children: [UUID: [UUID]] = [:]
        for task in active {
            for parent in task.prerequisiteIDs { children[parent, default: []].append(task.id) }
        }
        var result: Set<UUID> = [id]
        var stack = [id]
        while let current = stack.popLast() {
            for child in children[current] ?? [] where result.insert(child).inserted { stack.append(child) }
        }
        stack = Array(result)
        while let current = stack.popLast() {
            for parent in byID[current]?.prerequisiteIDs ?? [] where result.insert(parent).inserted {
                stack.append(parent)
            }
        }
        return result
    }

    static func dependencyDepths(_ tasks: [ReminderItem]) -> [UUID: Int] {
        let byID = tasksByID(tasks)
        var children: [UUID: [UUID]] = [:]
        var remaining: [UUID: Int] = [:]
        var depths: [UUID: Int] = [:]
        var ready: [UUID] = []
        for task in byID.values {
            let parents = Set(task.prerequisiteIDs.filter { byID[$0] != nil })
            remaining[task.id] = parents.count
            if parents.isEmpty { ready.append(task.id) }
            for parent in parents { children[parent, default: []].append(task.id) }
        }
        while let id = ready.popLast() {
            let nextDepth = depths[id, default: 0] + 1
            for child in children[id] ?? [] {
                depths[child] = max(depths[child, default: 0], nextDepth)
                remaining[child, default: 0] -= 1
                if remaining[child] == 0 { ready.append(child) }
            }
        }
        // Preserve the display of tasks recovered from a database with cyclic dependencies.
        return depths.filter { remaining[$0.key] == 0 }
    }

    /// The phone owns the data; Watch gets a compact, read-only projection.
    static func watchSnapshot(_ tasks: [ReminderItem], revision: Int, now: Date = Date(), calendar: Calendar = .current) -> TaskSnapshot {
        let start = calendar.startOfDay(for: now)
        let cutoff = calendar.date(byAdding: .day, value: -6, to: start) ?? start
        let active = tasks.filter { $0.deletedAt == nil }
        let unfinished = Set(active.filter { !$0.isDone }.map(\.id))
        let visible = active.filter {
            !$0.isDone || $0.completedAt.map { $0 >= cutoff } == true
        }.map { task -> ReminderItem in
            var value = task
            value.body = ""; value.tags = []
            value.prerequisiteIDs = task.prerequisiteIDs.filter { unfinished.contains($0) }
            return value
        }
        return TaskSnapshot(revision: revision, tasks: visible)
    }

    static func matches(_ task: ReminderItem, query: String) -> Bool {
        let text = ([task.title, task.source, task.summary, task.body] + task.tags.map { "\($0.key):\($0.value)" }).joined(separator: " ").folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { term in
            let word = String(term).folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            if text.contains(word) { return true }
            guard (2...10).contains(word.count) else { return false }
            let title = Array(task.title.lowercased()), needle = Array(word)
            guard !title.isEmpty else { return false }
            for length in max(1, needle.count - 1)...(needle.count + 1) where length <= title.count {
                for start in 0...(title.count - length) {
                    if editDistance(Array(title[start..<(start + length)]), needle) <= 1 { return true }
                }
            }
            return false
        }
    }

    static func relevance(_ task: ReminderItem, query: String) -> Int {
        query.split(whereSeparator: \.isWhitespace).reduce(0) { score, word in
            let term = String(word)
            if task.title.localizedCaseInsensitiveContains(term) { return score + 100 }
            if task.summary.localizedCaseInsensitiveContains(term) { return score + 40 }
            if task.source.localizedCaseInsensitiveContains(term) { return score + 30 }
            if task.tags.contains(where: { "\($0.key):\($0.value)".localizedCaseInsensitiveContains(term) }) { return score + 30 }
            if task.body.localizedCaseInsensitiveContains(term) { return score + 10 }
            return score + 1
        }
    }

    private static func editDistance(_ a: [Character], _ b: [Character]) -> Int {
        var row = Array(0...b.count)
        for (i, char) in a.enumerated() {
            var next = [i + 1]
            for (j, other) in b.enumerated() { next.append(min(next[j] + 1, row[j + 1] + 1, row[j] + (char == other ? 0 : 1))) }
            row = next
        }
        return row[b.count]
    }

    static func today(_ tasks: [ReminderItem], now: Date = Date(), calendar: Calendar = .current) -> [ReminderItem] {
        tasks.filter { $0.deletedAt == nil && !$0.isDone && $0.schedule.trigger(calendar: calendar).map { calendar.isDate($0, inSameDayAs: now) } == true }
            .sorted(by: importanceOrder)
    }
    static func importanceOrder(_ a: ReminderItem, _ b: ReminderItem) -> Bool {
        if a.priority != b.priority { return a.priority.rawValue > b.priority.rawValue }
        return executionOrder(a, b)
    }
    static func executionOrder(_ a: ReminderItem, _ b: ReminderItem) -> Bool {
        let left = a.schedule.trigger() ?? .distantFuture, right = b.schedule.trigger() ?? .distantFuture
        if left != right { return left < right }
        if a.addedAt != b.addedAt { return a.addedAt > b.addedAt }
        return a.id.uuidString < b.id.uuidString
    }
}
