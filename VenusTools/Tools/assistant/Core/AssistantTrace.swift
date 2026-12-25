import Foundation

/// Extra tools available to the planner. Each screen still owns its native operation,
/// e.g. resolving route stops, merging a task draft or matching a local search.
enum AssistantScope: Sendable, Equatable {
    case assistant, taskDraft(batch: Bool), daily, recording, meeting, document, atlas, lookup

    var tools: [AssistantAction] {
        switch self {
        case .assistant: return AssistantAction.allCases
        case .taskDraft(let batch):
            return AssistantAction.allCases.filter { !$0.writes && (!batch || $0 != .tasks) }
        case .daily, .meeting, .document:
            return AssistantAction.allCases.filter { !$0.writes }
        case .recording:
            return AssistantAction.allCases.filter { $0 != .record && $0 != .stop }
        case .atlas: return [.tasks, .recordings, .transcript, .saved]
        case .lookup: return [] // The filter planner keeps matching records on the device.
        }
    }

    var instructions: String {
        let context: String
        switch self {
        case .assistant: return ""
        case .taskDraft(let batch):
            context = "任务编辑器会根据当前草稿起草或修改任务，用户手动保存。" + (batch ? "编辑器自带已保存任务查询。" : "")
        case .daily: context = "今日概览已有今天和逾期的任务统计及清单，只读。"
        case .recording: context = "当前录音分析自带本段转写和备注。仅在明确要求实际写入庶务时才可修改任务。"
        case .meeting: context = "会议成果已有当前转写，生成议题和行动项草稿，用户自行应用。"
        case .document: context = "文档生成已有用户勾选的录音资料，用户自行保存草稿。"
        case .atlas: context = "地图助手自行检索地点、使用用户附加的位置并计算多站路线。"
        case .lookup: return ""
        }
        return context + "只为本轮明确需要的额外资料使用所列工具。仅需本页已有资料或功能时立即返回 finish。"
    }
}

/// Safe, display-only history. Raw tool arguments, observations, approval handles,
/// in-flight plans and device identifiers never enter a persisted message.
struct AssistantTrace: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case planning, waiting, working, answering, complete, stopped, failed, local
    }
    struct Step: Codable, Equatable, Sendable {
        let title: String
        let summary: String
        let failed: Bool
    }

    let model: String
    private(set) var state = State.planning
    private(set) var steps: [Step] = []
    private(set) var elapsed = 0
    private(set) var basis = ""
    private(set) var plan: [String] = []
    private(set) var activity = ""
    private(set) var started = Date()

    private enum CodingKeys: String, CodingKey { case model, state, steps, elapsed, basis }

    init(model: String, started: Date = .now) {
        self.model = model
        self.started = started
    }

    var active: Bool { [.planning, .waiting, .working, .answering].contains(state) }

    func summary(at now: Date) -> String {
        let seconds = active ? max(0, Int(now.timeIntervalSince(started))) : elapsed
        var parts = ["已用时 \(seconds) 秒"]
        if !steps.isEmpty { parts.append("\(steps.count) 项操作") }
        switch state {
        case .failed: parts.append("未完成")
        case .stopped: parts.append("已停止")
        case .waiting: parts.append("等待确认")
        case .complete where steps.contains(where: \.failed): parts.append("有操作未完成")
        default: break
        }
        return parts.joined(separator: " · ")
    }

    var progress: String? {
        switch state {
        case .planning: return steps.isEmpty ? "正在规划" : "正在核对资料"
        case .working: return activity.isEmpty ? "正在处理" : "正在\(activity)"
        case .answering: return activity.isEmpty ? "正在回复" : activity
        default: return nil
        }
    }

    mutating func move(to value: State, activity: String = "", plan: [String] = []) {
        guard active, [.planning, .waiting, .working, .answering].contains(value) else { return }
        state = value
        self.activity = activity
        self.plan = plan
    }

    mutating func record(_ title: String, _ summary: String, failed: Bool = false) {
        guard active else { return }
        steps.append(Step(title: title, summary: String(summary.prefix(220)), failed: failed))
        if plan.first == title { plan.removeFirst() }
        state = .planning
        activity = ""
    }

    mutating func finish(_ value: State, basis: String = "", now: Date = .now) {
        guard active, [.complete, .stopped, .failed, .local].contains(value) else { return }
        if (value == .failed || value == .stopped), (state == .working || state == .waiting), let title = plan.first {
            record(title, state == .waiting ? "已取消确认，未执行" : "操作中断，请核对结果", failed: true)
        }
        state = value
        self.basis = value == .complete || value == .local ? String(basis.prefix(120)) : ""
        elapsed = max(1, Int(now.timeIntervalSince(started)))
        plan = []
        activity = ""
    }

    var archived: Data? { active ? nil : try? JSONEncoder().encode(self) }

    static func restore(_ data: Data?) -> Self? {
        guard let data, let value = try? JSONDecoder().decode(Self.self, from: data), !value.active else { return nil }
        return value
    }
}
