import Foundation

enum AssistantDestination: Identifiable, Equatable {
    case task(UUID, String)
    case recording(UUID, String)
    case map(TaskMapLink, preview: AtlasRoute? = nil)

    var id: UUID {
        switch self {
        case .task(let id, _), .recording(let id, _): id
        case .map(let link, _): link.routeID ?? link.placeID
        }
    }

    var title: String {
        switch self {
        case .task(_, let title), .recording(_, let title): title
        case .map(let link, let preview): preview?.title ?? link.name
        }
    }

    var symbol: String {
        switch self {
        case .task: "checkmark.circle"
        case .recording: "waveform"
        case .map: "map"
        }
    }
}

// References such as T1, R1 and P1 exist for one turn only. An LLM cannot
// address a record by guessing a database identifier or supplying coordinates.
@MainActor
final class AssistantTools {
    private let tasks: TaskStore
    private let recordings: RecordingStore
    private let atlas: AtlasStore
    private let searchWeb: (String) async throws -> ModelWebReply
    private(set) var web: ModelWebReply?
    private var taskRefs: [String: ReminderItem] = [:]
    private var audioRefs: [String: UUID] = [:]
    private var places: [String: AtlasPlace] = [:]
    private(set) var links: [AssistantDestination] = []

    init(tasks: TaskStore, recordings: RecordingStore, atlas: AtlasStore,
         searchWeb: @escaping (String) async throws -> ModelWebReply) {
        self.tasks = tasks
        self.recordings = recordings
        self.atlas = atlas
        self.searchWeb = searchWeb
    }

    func confirmation(_ request: AssistantRequest) -> String {
        let query = request["query"]
        let filter = [request["day"], query].filter { !$0.isEmpty }.joined(separator: " · ")
        switch request.action {
        case .clock, .files, .readFile, .mcp: return ""
        case .tasks:
            let status = ["all": "全部", "done": "已完成", "overdue": "逾期"][request["status"]] ?? "待办"
            return "范围：\(status) \(filter)\n将匹配数量及前 15 项的标题、概要、时间、状态、优先级、前置任务数和关联地点发给所选模型。"
        case .create:
            let place = places[request["place"]]?.name
            return [request["title"], request.arguments["time"] ?? "不设提醒", place, request.arguments["notes"]]
                .compactMap { $0 }.joined(separator: "\n")
        case .complete, .reschedule:
            guard let item = taskRefs[request["id"]] else { return "未找到对应的任务，此操作无法执行。" }
            let target = request.action == .complete
                ? (item.schedule.recurrence == .once ? "标记为已完成" : "完成本次并安排下一周期")
                : "改到 " + request["time"]
            return "\(item.title)\n\(item.schedule.label) → \(target)"
        case .recordings:
            return "\(filter.isEmpty ? "最近录音" : filter)\n将前 8 条的标题、时间、时长和转写状态发给所选模型，不含原始音频。"
        case .transcript:
            let name = audioRefs[request["id"]].flatMap(recordings.recording)?.title ?? "未找到录音"
            return "\(name)\n将已有转写的前 4,000 字发给所选模型，不上传音频。"
        case .record:
            return "使用麦克风新建一条拾音录音。关闭助手后仍会录音，可在拾音中停止。"
        case .stop:
            return "结束正在进行的录音并存入拾音。本次不提交云端转写。"
        case .saved:
            return "将四隅中匹配「\(query.isEmpty ? "全部" : query)」的收藏地点、地址和路线摘要发给所选模型。"
        case .search:
            return "向 Apple 地图搜索「\(query)」，将候选地点的名称和地址发给所选模型。"
        case .memory: return "仅查阅本账号的相关记忆。"
        case .web:
            return "通过 Manager 检索公开关键词，并把参考资料交给本轮模型。"
        case .route:
            let start = places[request["from"]]?.name ?? "未知起点"
            let end = places[request["to"]]?.name ?? "未知终点"
            let mode = AtlasTransit(rawValue: request["mode"])?.label ?? ""
            return "\(start) → \(end) · \(mode)\n通过四隅配置的地图服务计算路线，将距离和预计耗时发给所选模型。"
        }
    }

    func execute(_ request: AssistantRequest) async throws -> AssistantObservation {
        try Task.checkCancellation()
        links = []
        switch request.action {
        case .memory, .clock, .files, .readFile, .mcp: throw AssistantError.invalidDecision
        case .tasks: return findTasks(request)
        case .create, .complete, .reschedule: return try saveTask(request)
        case .recordings: return findRecordings(request)
        case .transcript: return try readTranscript(request)
        case .record, .stop: return try await capture(request.action)
        case .saved: return savedPlaces(request["query"])
        case .web:
            let reply = try await searchWeb(request["query"])
            try Task.checkCancellation()
            web = reply
            return .init(summary: "\(reply.citations.count) 条参考资料", evidence: reply.promptContext)
        case .search:
            let matches = try await AtlasMaps.search(request["query"])
            try Task.checkCancellation()
            let rows = matches.prefix(5).map { describe($0) }
            return .init(summary: "「\(request["query"])」找到 \(rows.count) 个候选地点", evidence: rows.joined(separator: "\n"))
        case .route:
            guard let from = places[request["from"]], let to = places[request["to"]], !from.isSamePlace(as: to),
                  let mode = AtlasTransit(rawValue: request["mode"]) else {
                throw AssistantError.unavailable("需要先找到两个不同的地点。")
            }
            let title = "\(from.name) → \(to.name)"
            let route = try await AtlasMaps.route(title: title, mode: mode, stops: [from, to], requireGuidance: true)
            try Task.checkCancellation()
            links = [.map(AtlasTaskTarget(place: to, route: route).link, preview: route)]
            return .init(summary: route.metrics, evidence: "\(title) · \(route.sourceLabel)。未开始导航，未保存路线。")
        }
    }

    private func taskReference(_ item: ReminderItem) -> String {
        let key = taskRefs.first(where: { $0.value.id == item.id })?.key ?? "T\(taskRefs.count + 1)"
        taskRefs[key] = item
        links.append(.task(item.id, item.title))
        return key
    }

    private func findTasks(_ request: AssistantRequest) -> AssistantObservation {
        let now = Date(), query = request["query"], day = request["day"]
        let matches = tasks.reminders.filter { item in
            switch request["status"] {
            case "done": guard item.isDone else { return false }
            case "overdue": guard TaskRules.isOverdue(item, now: now) else { return false }
            case "all": break
            default: guard !item.isDone else { return false }
            }
            if !day.isEmpty, item.schedule.trigger().map({ TaskSchedule.dayString($0) }) != day { return false }
            let fields = [item.title, item.source, item.summary, item.body, item.mapLink?.name ?? ""] + item.tags.map { $0.key + $0.value }
            return query.isEmpty || fields.contains(where: { $0.localizedCaseInsensitiveContains(query) })
        }.sorted(by: TaskRules.importanceOrder)
        let rows = matches.prefix(15).map { item in
            let location = item.mapLink.map { " · " + describe($0.atlasPlace) } ?? ""
            let status = item.isDone ? "已完成" : (TaskRules.isOverdue(item, now: now) ? "逾期" : "待办")
            return "\(taskReference(item)) \(item.title.prefix(120)) · \(status) · \(item.schedule.label) · \(item.priority.title)优先级 · 未完成前置 \(tasks.unfinishedPrerequisites(item)) · \(item.summary.prefix(90))\(location)"
        }
        return .init(summary: "找到 \(matches.count) 项任务" + (matches.count > 15 ? "，列出前 15 项" : ""),
                     evidence: rows.joined(separator: "\n"))
    }

    private func saveTask(_ request: AssistantRequest) throws -> AssistantObservation {
        var draft = TaskDraft()
        if request.action == .create {
            draft.task.title = request["title"]
            draft.task.body = request["notes"]
            if let key = request.arguments["place"] {
                guard let place = places[key] else { throw AssistantError.unavailable("关联地点无效，未保存任务。") }
                draft.task.mapLink = AtlasTaskTarget(place: place).link
            }
        } else {
            guard let original = taskRefs[request["id"]], let item = tasks.item(original.id),
                  item.revision == original.revision, !item.isDone, tasks.loadDraft(item.id.uuidString) == nil else {
                throw AssistantError.unavailable("任务不存在、已变更或有未保存草稿，请核对后再试。")
            }
            if request.action == .reschedule && item.schedule.recurrence != .once {
                throw AssistantError.unavailable("周期任务请在庶务中调整，以免改变后续周期。")
            }
            draft.base = item
            draft.task = item
            if request.action == .complete { draft.task.isDone = true }
        }
        if let text = request.arguments["time"], let date = AssistantRequest.date(text) {
            draft.task.schedule = text.count == 10
                ? TaskSchedule(mode: .day, day: text)
                : TaskSchedule(mode: .instant, instant: date)
        }
        // Unplanned and day-only schedules have an unused instant initialized to Date().
        if request.action == .create, tasks.reminders.contains(where: {
            !$0.isDone && $0.title == draft.task.title && $0.schedule.mode == draft.task.schedule.mode
                && $0.schedule.trigger() == draft.task.schedule.trigger()
        }) { throw AssistantError.unavailable("已有同名、同时间的待办，未重复添加。") }
        try Task.checkCancellation()
        let id = try tasks.save(draft, consumingDraft: false)
        guard let item = tasks.item(id) else { throw AssistantError.unavailable("保存后无法核对任务。") }
        let key = taskReference(item)
        let summary: String
        switch request.action {
        case .create: summary = "已新建「\(item.title)」"
        case .complete: summary = "已完成「\(item.title)」" + (item.isDone ? "" : "本次周期")
        default: summary = "已调整「\(item.title)」的提醒时间"
        }
        return .init(summary: summary, evidence: "\(key) · \(item.schedule.label) · \(item.schedule.recurrenceLabel)")
    }

    private func findRecordings(_ request: AssistantRequest) -> AssistantObservation {
        let day = request["day"], query = request["query"]
        let found = recordings.recordings.filter {
            (day.isEmpty || TaskSchedule.dayString($0.createdAt) == day)
                && (query.isEmpty || $0.searchableText.localizedCaseInsensitiveContains(query))
        }.sorted { $0.createdAt > $1.createdAt }
        let rows = found.prefix(8).map { item in
            let key = audioRefs.first(where: { $0.value == item.id })?.key ?? "R\(audioRefs.count + 1)"
            audioRefs[key] = item.id
            links.append(.recording(item.id, item.title))
            let state = recordings.canUseTranscription(for: item) ? "已有转写" : "转写暂不可用"
            return "\(key) · \(item.title.prefix(120)) · \(item.createdAt.formatted()) · \(item.duration.formatted()) 秒 · \(state)"
        }
        return .init(summary: "查到 \(found.count) 条录音" + (found.count > 8 ? "，列出最近 8 条" : ""),
                     evidence: rows.joined(separator: "\n"))
    }

    private func readTranscript(_ request: AssistantRequest) throws -> AssistantObservation {
        guard let id = audioRefs[request["id"]], let item = recordings.recording(id), recordings.canUseTranscription(for: item),
              !item.transcriptForAnalysis.isEmpty else { throw AssistantError.unavailable("当前没有可读取的转写，请先在拾音里检查。") }
        let text = item.transcriptForAnalysis
        links = [.recording(id, item.title)]
        return .init(summary: "读取「\(item.title.prefix(100))」" + (text.count > 4000 ? "前 4,000 字" : "的转写"),
                     evidence: String(text.prefix(4000)))
    }

    private func capture(_ action: AssistantAction) async throws -> AssistantObservation {
        if action == .record {
            guard !recordings.isStarting, !recordings.isRecording,
                  recordings.pendingSupplementForID == nil, recordings.interruptedRecordingID == nil,
                  recordings.captureSource == .microphone else {
                throw AssistantError.unavailable("请先在拾音确认录音已结束、没有补录并选中麦克风。")
            }
            await recordings.startRecording()
            guard recordings.isRecording else {
                throw AssistantError.unavailable(recordings.errorMessage ?? "录音未启动。")
            }
            return .init(summary: "拾音正在录音", evidence: "录音不会随对话结束而停止。")
        }
        guard recordings.isRecording, !recordings.isStarting else {
            throw AssistantError.unavailable("当前没有正在进行的录音。")
        }
        let existing = Set(recordings.recordings.map(\.id)), target = recordings.activeRecordingTargetID
        let originalDuration = target.flatMap(recordings.recording)?.duration
        recordings.stopRecording(submit: false)
        let item = target.flatMap(recordings.recording) ?? recordings.recordings.first { !existing.contains($0.id) }
        guard let item, item.duration != originalDuration, recordings.errorMessage == nil else {
            throw AssistantError.unavailable("已停止，未能确认保存结果，请在拾音中核对。")
        }
        links = [.recording(item.id, item.title)]
        return .init(summary: "录音已保存至拾音", evidence: "未提交转写。")
    }

    private func describe(_ place: AtlasPlace) -> String {
        let key = places.first(where: { $0.value.isSamePlace(as: place) })?.key ?? "P\(places.count + 1)"
        places[key] = place
        links.append(.map(AtlasTaskTarget(place: place).link))
        return "\(key) \(place.name.prefix(80)) \(place.address.prefix(100))"
    }

    private func savedPlaces(_ query: String) -> AssistantObservation {
        let favorites = atlas.favorites.filter { query.isEmpty || $0.searchQuery.localizedCaseInsensitiveContains(query) }
        let routes = atlas.routes.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
        var rows = favorites.prefix(10).map { describe($0) }
        for route in routes.prefix(5) {
            if let end = route.stops.last { links.append(.map(AtlasTaskTarget(place: end, route: route).link)) }
            rows.append("已保存路线 \(route.title.prefix(100)) · \(route.metrics)")
        }
        return .init(summary: "匹配 \(favorites.count) 个收藏地点和 \(routes.count) 条路线",
                     evidence: "最多列出 10 个地点、5 条路线。\n" + rows.joined(separator: "\n"))
    }
}
