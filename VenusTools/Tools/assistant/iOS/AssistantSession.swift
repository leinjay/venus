import Foundation
import Combine

@MainActor
struct AssistantTurn: Identifiable {
    let id = UUID()
    let question: String
    var image: Data?
    let hadImage: Bool
    let run: ConversationRun
    var answer = ""
    var failure: String?
}

@MainActor
final class AssistantSession: ObservableObject {
    @Published var input = ""
    @Published var image: Data?
    @Published private(set) var turns: [AssistantTurn] = []
    private var active: Task<Void, Never>?
    var busy: Bool { turns.last?.run.trace.active == true }
    var canSend: Bool {
        !busy && input.count <= ChatInput.limit && (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || image != nil)
    }

    func send(tasks: TaskStore, recordings: RecordingStore, atlas: AtlasStore) {
        guard canSend else { return }
        let question = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let run = ConversationRun(.dialogue, .assistant)
        let turn = AssistantTurn(question: question.isEmpty ? "请分析这张图片。" : question,
                                 image: image, hadImage: image != nil, run: run)
        let history = turns.filter { $0.run.trace.state == .complete && $0.run.fingerprint == run.fingerprint }.suffix(4)
            .map { "用户：\($0.question.prefix(450))\n助手：\($0.answer.prefix(900))" }.joined(separator: "\n")
        input = ""
        image = nil
        turns.append(turn)
        if turns.count > 24 { turns.removeFirst() }
        if turns.count > 2 { turns[turns.count - 3].image = nil }
        let workspace = AssistantWorkspace(tasks: tasks, recordings: recordings, atlas: atlas)
        active = Task { [weak self] in
            do {
                let answer = try await run.answer(turn.question, history: history, image: turn.image, workspace: workspace)
                try Task.checkCancellation()
                guard let self, self.turns.last?.id == turn.id, self.busy else { return }
                self.turns[self.turns.count - 1].answer = answer
                run.finish(.complete)
                self.active = nil
            } catch {
                guard let self, self.turns.last?.id == turn.id, self.busy else { return }
                self.stop(error: error)
            }
        }
    }

    func stop(error: Error? = nil) {
        guard busy, let run = turns.last?.run else { return }
        active?.cancel()
        active = nil
        let index = turns.count - 1
        turns[index].answer = run.preview
        if let error, !(error is CancellationError) {
            turns[index].failure = error.localizedDescription
            run.finish(.failed)
        } else {
            run.finish(.stopped)
        }
    }

    func clear() {
        stop()
        turns = []
        input = ""
        image = nil
    }
}
