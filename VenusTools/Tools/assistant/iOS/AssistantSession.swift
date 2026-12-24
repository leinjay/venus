import Foundation
import Combine

struct AssistantTurn: Identifiable {
    enum State { case planning, waiting, working, answering, complete, stopped, failed }
    struct Step: Identifiable {
        let id = UUID()
        let action: AssistantAction
        let summary: String
        let failed: Bool
        let links: [AssistantDestination]
    }
    let id = UUID()
    let question: String
    var image: Data?
    let hadImage: Bool
    let model: String
    let fingerprint: String
    let started = Date()
    var state = State.planning
    var steps: [Step] = []
    var plan: [AssistantAction] = []
    var answer = ""
    var basis = ""
    var failure: String?
    var elapsed = 0

    var inProgress: Bool { [.planning, .waiting, .working, .answering].contains(state) }
    var committed: Bool { steps.contains { !$0.failed && $0.action.writes } }
    var status: String {
        switch state {
        case .planning: return steps.isEmpty ? "正在规划" : "正在核对结果"
        case .waiting: return "等待确认"
        case .working: return plan.first?.title ?? "正在处理"
        case .answering: return "正在整理结论"
        case .complete:
            if steps.contains(where: \.failed) { return "有操作未完成 · \(elapsed) 秒" }
            return steps.isEmpty ? "用时 \(elapsed) 秒" : "\(steps.count) 步 · \(elapsed) 秒"
        case .failed: return "未完成"
        case .stopped: return "已停止"
        }
    }
}

@MainActor
final class AssistantSession: ObservableObject {
    struct Approval: Identifiable {
        let id = UUID()
        let action: AssistantAction
        let detail: String
    }

    @Published var input = ""
    @Published var image: Data?
    @Published private(set) var turns: [AssistantTurn] = []
    @Published private(set) var approval: Approval?
    private var decision: AsyncStream<Bool>.Continuation?
    private var active: Task<Void, Never>?
    var busy: Bool { turns.last?.inProgress == true }
    var canSend: Bool {
        !busy && input.count <= 2000 && (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || image != nil)
    }

    func send(tasks: TaskStore, recordings: RecordingStore, atlas: AtlasStore) {
        guard canSend else { return }
        let question = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let day = AliyunModelRotation.localDay()
        let registry = ModelRegistry.shared
        let config = registry.selected(.dialogue, on: day, conversation: .assistant)
        let turn = AssistantTurn(question: question.isEmpty ? "请分析这张图片。" : question, image: image, hadImage: image != nil,
                                 model: config?.modelID ?? "未配置", fingerprint: config?.fingerprint ?? "")
        // Only the previous final exchanges for this same destination travel with a follow-up.
        let history = turns.suffix(4).filter { $0.state == .complete && $0.fingerprint == turn.fingerprint }
            .map { "用户：\($0.question.prefix(450))\n助手：\($0.answer.prefix(900))" }.joined(separator: "\n")
        input = ""
        image = nil
        turns.append(turn)
        if turns.count > 24 { turns.removeFirst() }
        if turns.count > 2 { turns[turns.count - 3].image = nil }
        let tools = AssistantTools(tasks: tasks, recordings: recordings, atlas: atlas)
        let epoch = registry.callEpoch
        let engine = AssistantEngine(model: { [weak self] phase, system, prompt in
            guard let self, self.isActive(turn.id), epoch == registry.callEpoch else { throw CancellationError() }
            let value = try await ConfiguredModelService.shared.respond(
                purpose: .dialogue, system: system, prompt: prompt,
                imageJPEGs: turn.image.map { [$0] } ?? [], modelDay: day, conversation: .assistant,
                expectedFingerprint: turn.fingerprint,
                onProgress: { [weak self] partial in
                    guard phase == .answering, let self, self.isActive(turn.id) else { return }
                    let message = ModelReplyPreview.message(in: partial)
                    if !message.isEmpty { self.turns[self.turns.count - 1].answer = String(message.prefix(2000)) }
                })
            guard phase == .answering else { return value }
            let answer = try ModelReplyPreview.finishedSummary(in: value)
            guard self.isActive(turn.id) else { throw CancellationError() }
            let basis = ModelReplyPreview.message(in: value, field: "basis")
            self.turns[self.turns.count - 1].basis = String(basis.prefix(120))
            return answer
        }, approve: { [weak self] request in
            guard let self, self.isActive(turn.id), epoch == registry.callEpoch else { return false }
            return await self.ask(request, tools: tools)
        }, execute: { [weak self] request in
            guard let self, self.isActive(turn.id), epoch == registry.callEpoch else { throw CancellationError() }
            return try await tools.execute(request)
        }, update: { [weak self] event in
            guard let self, self.isActive(turn.id) else { return }
            self.apply(event, tools: tools)
        })
        active = Task { [weak self] in
            do {
                let answer = try await engine.run(question: turn.question, history: history)
                guard let self, self.isActive(turn.id) else { return }
                self.turns[self.turns.count - 1].answer = answer
                self.finish(.complete)
            } catch {
                guard let self, self.isActive(turn.id) else { return }
                if error is CancellationError { self.finish(.stopped) }
                else { self.finish(.failed, error: error.localizedDescription) }
            }
        }
    }

    private func isActive(_ id: UUID) -> Bool { !Task.isCancelled && turns.last?.id == id && busy }

    private func apply(_ event: AssistantEvent, tools: AssistantTools) {
        let index = turns.count - 1
        switch event {
        case .plan(let plan):
            turns[index].plan = plan
        case .running:
            turns[index].state = .working
        case .result(let action, let summary, let failed):
            let step = AssistantTurn.Step(action: action, summary: summary, failed: failed, links: failed ? [] : tools.links)
            turns[index].steps.append(step)
            if turns[index].plan.first == action { turns[index].plan.removeFirst() }
            turns[index].state = .planning
        case .answering:
            turns[index].state = .answering
            turns[index].plan = []
        }
    }

    private func ask(_ request: AssistantRequest, tools: AssistantTools) async -> Bool {
        let stream = AsyncStream<Bool>.makeStream(bufferingPolicy: .bufferingNewest(1))
        decision = stream.continuation
        approval = Approval(action: request.action, detail: tools.confirmation(request))
        turns[turns.count - 1].state = .waiting
        for await answer in stream.stream { return answer && !Task.isCancelled }
        return false
    }

    func resolve(_ value: Bool, id: UUID) {
        guard approval?.id == id else { return }
        approval = nil
        decision?.yield(value)
        decision?.finish()
        decision = nil
    }

    func stop() {
        guard busy else { return }
        active?.cancel()
        finish(.stopped)
    }

    private func finish(_ state: AssistantTurn.State, error: String? = nil) {
        decision?.finish()
        decision = nil
        approval = nil
        active = nil
        let index = turns.count - 1
        turns[index].state = state
        turns[index].plan = []
        turns[index].failure = error
        turns[index].elapsed = max(1, Int(Date().timeIntervalSince(turns[index].started)))
    }

    func clear() {
        stop()
        turns = []
        input = ""
        image = nil
    }
}
