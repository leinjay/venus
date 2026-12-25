import Foundation
import Combine

@MainActor
final class TaskOverviewSummary: ObservableObject {
    @Published var text = ""
    @Published var generating = false
    @Published var replayID = UUID()
    @Published var source = "准备生成"
    @Published var failureReason: String?

    func refresh(_ overview: TaskDailyOverview) async {
        let token = UUID()
        replayID = token
        generating = true
        source = "生成中"
        failureReason = nil
        text = overview.compactCounts
        defer { if replayID == token { generating = false } }
        do {
            let registry = ModelRegistry.shared
            let day = AliyunModelRotation.localDay()
            let epoch = registry.callEpoch
            let fingerprint = try registry.resolve(.summary, on: day).fingerprint
            let retry = AssistantRetry(check: { [weak self] in
                guard self?.replayID == token, registry.callEpoch == epoch else { throw CancellationError() }
                _ = try registry.resolve(.summary, on: day, expectedFingerprint: fingerprint)
            }, onAttempt: { [weak self] attempt in
                guard let self, self.replayID == token, let attempt else { return }
                self.source = "自动重试 \(attempt)/\(AssistantRetry.limit)"
            })
            let message = try await retry.run { _ in
                let output = try await ConfiguredModelService.shared.respond(
                    purpose: .summary,
                    system: TaskCompanionTone.instructions + "\n这是列表上的极简概览，不添加称呼或开场问候。只归纳给出的任务，返回 JSON：{\"message\":\"一句不超过18字的今日安排建议\"}。不重复数量，不增加任务，不输出推理或额外字段。message放在最前。",
                    prompt: overview.context, modelDay: day, expectedFingerprint: fingerprint,
                    onProgress: { [weak self] partial in
                        guard let self, self.replayID == token, self.generating else { return }
                        let message = ModelReplyPreview.summaryText(in: partial)
                        self.text = overview.compactCounts + (message.isEmpty ? "" : "\n" + String(message.prefix(18)))
                    }
                )
                return try ModelReplyPreview.finishedSummary(in: output)
            }
            try Task.checkCancellation()
            guard replayID == token else { return }
            text = overview.compactCounts + "\n" + String(message.prefix(18))
            source = "AI"
        } catch {
            guard !(error is CancellationError), !Task.isCancelled, replayID == token else { return }
            text = overview.compactCounts + "\n" + overview.fallbackAdvice
            source = "固定摘要"
            failureReason = error.localizedDescription
        }
    }

    func cancel() { replayID = UUID(); generating = false }
}
