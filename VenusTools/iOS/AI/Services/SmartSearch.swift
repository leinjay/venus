import Foundation
import Combine

enum SmartSearchScope: String {
    case tasks, recordings

    var title: String { self == .tasks ? "智能查找任务" : "智能查找录音" }
    var itemName: String { self == .tasks ? "任务" : "录音" }
    var example: String {
        self == .tasks ? "找出这周还没完成的任务" : "找出上周提到预算的录音"
    }

    var instructions: String {
        let fields = switch self {
        case .tasks:
            "status 可选 all、unfinished、completed、overdue；priority 可选 0（未指定）到 3（高）；tags 是 key:value 字符串数组；taskDate 可选 scheduled（执行日期，默认）、added（添加日期）、completed（完成日期）。不要使用 origin。"
        case .recordings:
            "origin 可选 iPhone、callRecording、appleWatch。日期指录音创建日期。不要使用 status、priority、tags 或 taskDate。"
        }
        return """
        你负责为手机上的\(itemName)查找解释用户自然语言。使用设备日期和时区换算相对日期，一周从周一开始。
        只返回一个 JSON 对象 {"filters":{"keywords":["预算"],"fromDate":"YYYY-MM-DD","toDate":"YYYY-MM-DD"}}，或在无法确定查询意图时返回 {"clarification":"用一句简短中文提问"}。所有筛选字段可省略。
        keywords 是必须同时命中的具体词语。不要把日期、状态或“有没有”等用作关键词。number 是用户提及的精确条目编号，省略 #。fromDate 和 toDate 均包含边界。
        \(fields)
        追问时沿用仍适用的筛选条件，返回完整条件。新的独立查询从空条件开始。只有用户明确要查看或统计所有条目时才使用空筛选或在追问时沿用已有的空筛选。无需预测结果或提供条目。近期对话仅用于理解本轮。
        """
    }
}

struct SmartSearchMatch: Identifiable {
    let id: UUID
    let title: String
    let detail: String
    let symbol: String
}

struct SmartSearchFilters: Codable {
    private struct DateBounds {
        let start: Date?
        let end: Date?

        func contains(_ date: Date) -> Bool {
            start.map { date >= $0 } != false && end.map { date < $0 } != false
        }
    }

    enum TaskDate: String, Codable {
        case scheduled, added, completed

        var title: String {
            switch self {
            case .scheduled: return "执行日期"
            case .added: return "添加日期"
            case .completed: return "完成日期"
            }
        }

        func date(for task: ReminderItem, calendar: Calendar) -> Date? {
            switch self {
            case .scheduled: return task.schedule.trigger(calendar: calendar)
            case .added: return task.addedAt
            case .completed: return task.completedAt
            }
        }
    }

    var keywords: [String]?
    var number: Int?
    var fromDate: String?
    var toDate: String?
    var status: TaskListFilters.Status?
    var priority: TaskPriority?
    var tags: [String]?
    var taskDate: TaskDate?
    var origin: RecordingOrigin?

    func validated(for scope: SmartSearchScope) throws -> Self {
        var filtered = self
        filtered.keywords = keywords?.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard (number ?? 1) > 0, (filtered.keywords?.count ?? 0) <= 8,
              filtered.keywords?.allSatisfy({ $0.count <= 120 }) != false,
              (tags?.count ?? 0) <= 8, tags?.allSatisfy({ $0.contains(":") && !$0.contains(",") && $0.count <= 72 }) != false,
              scope == .tasks ? origin == nil : status == nil && priority == nil && tags == nil && taskDate == nil else {
            throw ModelFailure("模型返回的查找条件无效，请换个说法或重试。")
        }
        return filtered
    }

    private func dateRange(calendar: Calendar) throws -> DateBounds? {
        guard fromDate != nil || toDate != nil else { return nil }
        let start = try fromDate.map { try TaskLookup.parseDay($0, calendar: calendar) }
        let end = try toDate.map { try TaskLookup.parseDay($0, calendar: calendar) }
        if let start, let end, start > end { throw ModelFailure("查找的起始日期晚于结束日期。") }
        let exclusiveEnd = end.flatMap { calendar.dateInterval(of: .day, for: $0)?.end }
        return DateBounds(start: start, end: exclusiveEnd)
    }

    func description(for scope: SmartSearchScope) -> String {
        var parts = keywords.flatMap { $0.isEmpty ? nil : ["关键词「\($0.joined(separator: "、"))」"] } ?? []
        if let number { parts.append("编号 #\(number)") }
        if let status, status != .all { parts.append(status.title) }
        if let priority { parts.append("重要程度 \(priority.title)") }
        if let tags, !tags.isEmpty { parts.append("标签 \(tags.joined(separator: "、"))") }
        if let origin { parts.append(origin.title) }
        let dateTitle = scope == .tasks ? (taskDate ?? .scheduled).title : "录音日期"
        switch (fromDate, toDate) {
        case let (start?, end?) where start == end: parts.append("\(dateTitle) \(start)")
        case let (start?, end?): parts.append("\(dateTitle) \(start) 至 \(end)")
        case let (start?, nil): parts.append("\(dateTitle)从 \(start) 起")
        case let (nil, end?): parts.append("\(dateTitle)截至 \(end)")
        case (nil, nil): break
        }
        return parts.isEmpty ? "全部\(scope.itemName)" : parts.joined(separator: " · ")
    }

    func matchTasks(_ tasks: [ReminderItem], now: Date, calendar: Calendar) throws -> [SmartSearchMatch] {
        let dates = try dateRange(calendar: calendar)
        let candidates = tasks.filter { task in
            guard task.deletedAt == nil, number == nil || task.displayID == number else { return false }
            guard let dates else { return true }
            return (taskDate ?? .scheduled).date(for: task, calendar: calendar).map(dates.contains) ?? false
        }
        let filters = TaskListFilters(text: (keywords ?? []).joined(separator: " "), status: status ?? .all,
                                      priority: priority?.rawValue ?? -1, tagQuery: (tags ?? []).joined(separator: ","))
        let matched = filters.matchingContent(in: candidates)
        let visible = filters.visibleTasks(in: matched, calendarEntries: nil, now: now, calendar: calendar)
        return filters.sorted(visible, by: .execution, preferRelevance: true).map { task in
            let status = task.isDone ? "已完成" : TaskRules.isOverdue(task, now: now) ? "逾期" : "未完成"
            let detail = [task.displayID.map { "#\($0)" }, task.schedule.label, status].compactMap { $0 }.joined(separator: " · ")
            return SmartSearchMatch(id: task.id, title: task.title, detail: detail, symbol: "checklist")
        }
    }

    func matchRecordings(_ recordings: [VoiceRecording], calendar: Calendar) throws -> [SmartSearchMatch] {
        let dates = try dateRange(calendar: calendar)
        let words = keywords ?? []
        return recordings.filter { item in
            guard number == nil || item.displayID == number, origin == nil || item.origin == origin,
                  dates?.contains(item.createdAt) != false else { return false }
            guard !words.isEmpty else { return true }
            let text = item.searchableText
            return words.allSatisfy(text.localizedCaseInsensitiveContains)
        }.sorted { a, b in
            a.createdAt == b.createdAt ? a.id.uuidString < b.id.uuidString : a.createdAt > b.createdAt
        }.map { item in
            let detail = [item.displayID.map { "#\($0)" }, item.createdAt.formatted(date: .abbreviated, time: .shortened), item.origin.title]
                .compactMap { $0 }.joined(separator: " · ")
            return SmartSearchMatch(id: item.id, title: item.title, detail: detail, symbol: item.origin.symbol)
        }
    }
}

enum SmartSearchPlan {
    case match(SmartSearchFilters)
    case clarify(String)

    private struct Response: Decodable {
        let filters: SmartSearchFilters?
        let clarification: String?
    }

    static func parse(_ output: String, scope: SmartSearchScope) throws -> Self {
        let object = try TaskAI.parseObject(output)
        let data = try JSONSerialization.data(withJSONObject: object)
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw ModelFailure("模型没有返回有效的查找条件，请重试。")
        }
        switch (response.filters, response.clarification) {
        case let (filters?, nil):
            let fields: Set<String> = ["keywords", "number", "fromDate", "toDate", "status", "priority", "tags", "taskDate", "origin"]
            guard object.count == 1, let raw = object["filters"] as? [String: Any], Set(raw.keys).isSubset(of: fields) else {
                throw ModelFailure("模型返回了不支持的查找条件，请重试。")
            }
            return .match(try filters.validated(for: scope))
        case let (nil, question?) where object.count == 1:
            let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { return .clarify(String(text.prefix(300))) }
        default: break
        }
        throw ModelFailure("模型没有返回有效的查找条件，请重试。")
    }
}

@MainActor
final class SmartSearchConversation: ObservableObject {
    struct Message: Identifiable {
        let id = UUID()
        let date = Date()
        let isUser: Bool
        var text: String
        var state: TaskMessageState = .complete
        var results: [SmartSearchMatch]?
        var searchedWeb = false
        var trace: AssistantTrace?
        var error: String?
    }

    @Published var input = ""
    @Published private(set) var messages: [Message] = []
    @Published private(set) var agent: ConversationRun?
    @Published private var conversationID: UUID
    private let conversationKey: String
    private var memory: SceneConversation {
        SceneConversation(conversationKey.hasSuffix(".tasks") ? "taskSearch" : "recordingSearch", conversationID.uuidString)
    }
    private var request: Task<Void, Never>?
    private var latestFilters: SmartSearchFilters?
    private var questionInFlight = ""

    var generating: Bool { messages.last?.state == .receiving }
    var modelConversation: ModelConversation { .search(conversationID) }

    init(scope: SmartSearchScope) {
        conversationKey = "smart-search.conversation." + scope.rawValue
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: conversationKey).flatMap(UUID.init(uuidString:)) {
            conversationID = saved
        } else {
            conversationID = UUID()
            defaults.set(conversationID.uuidString, forKey: conversationKey)
        }
    }

    func seed(with text: String) {
        if messages.isEmpty && input.isEmpty { input = text }
    }

    func reset() {
        stop()
        agent = nil
        questionInFlight = ""
        messages = []
        input = ""
        latestFilters = nil
        memory.reset()
        try? ModelRegistry.shared.saveModel(nil, for: modelConversation)
        conversationID = UUID()
        UserDefaults.standard.set(conversationID.uuidString, forKey: conversationKey)
    }

    func stop() {
        request?.cancel()
        request = nil
        finishWithError("已停止查找。", state: .stopped)
    }

    private func finishWithError(_ text: String, state: TaskMessageState) {
        guard generating, let index = messages.indices.last else { return }
        if messages[index].searchedWeb { messages[index].text = agent?.preview ?? "" }
        messages[index].error = state == .failed ? text : nil
        messages[index].state = state
        messages[index].trace = agent?.finish(state == .stopped ? .stopped : .failed)
        if input.isEmpty { input = questionInFlight }
    }

    func send(scope: SmartSearchScope, calendar: Calendar, online: Bool = false,
              match: @escaping (SmartSearchFilters, Date) throws -> [SmartSearchMatch]) {
        let question = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !generating, !question.isEmpty, question.count <= ChatInput.limit else { return }
        let retry = messages.count >= 2 && messages.last?.state != .complete && messages[messages.count - 2].text == question
        if retry { messages.removeLast() }
        let prior = retry ? messages.dropLast() : messages[...]
        let history = ModelRegistry.shared.managerAPI != nil ? "" : zip(prior, prior.dropFirst())
            .filter { $0.0.isUser && !$0.1.isUser && $0.1.state == .complete && !$0.1.searchedWeb }
            .suffix(4).flatMap { [$0.0, $0.1] }
            .map { "\($0.isUser ? "用户" : "查找结果")：\($0.text.prefix(1000))" }.joined(separator: "\n")
        let filters = latestFilters.flatMap { try? JSONEncoder().encode($0) }.map { String(decoding: $0, as: UTF8.self) } ?? "无"
        let now = Date()
        let prompt = """
        设备时区：\(calendar.timeZone.identifier)，本地日期：\(TaskSchedule.dayString(now, calendar: calendar))
        上次筛选条件：\(filters)
        近期对话：\(history)
        本轮用户问题：\(question)
        """
        if retry, let index = messages.indices.last { messages[index].searchedWeb = online }
        else { messages.append(Message(isUser: true, text: question, searchedWeb: online)) }
        let assistant = Message(isUser: false, text: "", state: .receiving, searchedWeb: online)
        questionInFlight = question
        input = ""
        messages.append(assistant)
        let run = ConversationRun(.search, modelConversation, memory: memory)
        agent = run
        request = Task { [weak self] in
            guard let self else { return }
            do {
                try await run.prepare(.lookup, question: question, workspace: nil, online: online)
                if online {
                    let output = try await run.respond(
                        system: "根据本轮检索资料简要回答网页问题，使用用户所用的语言。网页无法证实时说明。你只能查询网页，无权读取设备上的任务或录音。",
                        prompt: question, structured: false, decode: { $0 })
                    try Task.checkCancellation()
                    guard let index = self.messages.indices.last, self.messages[index].id == assistant.id else { return }
                    try await run.remember(question, output)
                    guard self.messages.last?.id == assistant.id else { return }
                    self.messages[index].text = run.web?.appendingSources(to: output) ?? output
                    self.messages[index].trace = run.finish(.complete)
                    self.messages[index].state = .complete
                    self.request = nil
                    return
                }
                let plan = try await run.respond(system: scope.instructions, prompt: prompt, structured: false) {
                    try SmartSearchPlan.parse($0, scope: scope)
                }
                try Task.checkCancellation()
                guard let index = self.messages.indices.last, self.messages[index].id == assistant.id else { return }
                switch plan {
                case .clarify(let text):
                    run.record("解析查找条件", "还需要补充条件", localOnly: true)
                    self.messages[index].text = text
                case .match(let filters):
                    let description = filters.description(for: scope)
                    run.record("解析查找条件", description, localOnly: true)
                    let title = "查找本机\(scope.itemName)"
                    try await run.require(title: title, symbol: "magnifyingglass",
                                          detail: "\(description)\n匹配在本机进行，条目内容不会发给模型。")
                    guard self.messages.last?.id == assistant.id, self.generating else { return }
                    let results = try match(filters, now)
                    run.record(title, "匹配到 \(results.count) 条\(scope.itemName)", localOnly: true)
                    self.latestFilters = filters
                    let count = results.isEmpty ? "没有找到匹配的\(scope.itemName)" : "找到 \(results.count) 条\(scope.itemName)"
                    self.messages[index].text = "\(count)\n\n\(filters.description(for: scope))"
                    self.messages[index].results = results
                }
                try await run.remember(question, self.messages[index].text)
                guard self.messages.last?.id == assistant.id else { return }
                self.messages[index].trace = run.finish(.complete)
                self.messages[index].state = .complete
            } catch {
                guard self.messages.last?.id == assistant.id, self.generating else { return }
                let stopped = error is CancellationError
                self.finishWithError(stopped ? "已停止查找。" : error.localizedDescription, state: stopped ? .stopped : .failed)
            }
            if self.messages.last?.id == assistant.id { self.request = nil }
        }
    }
}
