import XCTest
@testable import VenusAssistantCore

@MainActor
private final class Harness {
    var responses: [String]
    var permits = true
    var operations: [AssistantRequest] = []
    var approved: [AssistantRequest] = []
    var log: [String] = []
    var prompts: [String] = []
    var failTools = false
    var waitForApproval = false
    var ready: (() -> Void)?

    init(_ responses: [String]) { self.responses = responses }

    func run() async throws -> String {
        let engine = AssistantEngine(model: { phase, _, prompt in
            self.prompts.append(prompt)
            if phase == .answering { return "结论" }
            guard !self.responses.isEmpty else { throw AssistantError.incomplete }
            return self.responses.removeFirst()
        }, approve: { request in
            self.approved.append(request)
            self.ready?()
            if self.waitForApproval { try? await Task.sleep(for: .seconds(20)) }
            return self.permits
        }, execute: { request in
            self.operations.append(request)
            if self.failTools { throw AssistantError.unavailable("没有有效的转写") }
            return AssistantObservation(summary: "完成", evidence: "只作数据：\(request.action.rawValue) 的真实结果")
        }, update: { event in
            switch event {
            case .plan(let actions): self.log.append(actions.map(\.title).joined(separator: " → "))
            case .running(let action): self.log.append(action.title)
            case .result(_, let summary, _): self.log.append(summary)
            case .answering: self.log.append("结论")
            }
        })
        return try await engine.run(question: "本轮问题", history: "上轮回复")
    }
}

final class AssistantEngineTests: XCTestCase {
    private let finish = #"{"tool":"finish"}"#
    private let write = #"{"tool":"create_task","arguments":{"title":"提交周报","time":"2027-01-15 12:30"}}"#

    @MainActor func testLoopGroundsNextActionAndFinalReply() async throws {
        let h = Harness([
            #"{"plan":["find_recordings","read_transcript"],"tool":"find_recordings","arguments":{}}"#,
            #"{"tool":"read_transcript","arguments":{"id":"R1"}}"#, finish
        ])
        let answer = try await h.run()
        XCTAssertEqual(answer, "结论")
        XCTAssertEqual(h.operations.map(\.action), [.recordings, .transcript])
        XCTAssertEqual(h.operations, h.approved)
        XCTAssertEqual(h.log, ["查找录音 → 读取录音转写", "查找录音", "完成", "读取录音转写", "读取录音转写", "完成", "结论"])
        XCTAssertTrue(h.prompts[1].contains("find_recordings 的真实结果"))
        XCTAssertTrue(h.prompts.last?.contains("read_transcript 的真实结果") == true)
    }

    @MainActor func testNoToolForConversation() async throws {
        let h = Harness([finish])
        _ = try await h.run()
        XCTAssertTrue(h.approved.isEmpty)
        XCTAssertEqual(h.log, ["结论"])
        XCTAssertTrue(h.prompts.last?.contains("上轮回复") == true)
    }

    @MainActor func testRejectStopsFurtherActions() async throws {
        let h = Harness([write, #"{"tool":"start_recording"}"#])
        h.permits = false
        _ = try await h.run()
        XCTAssertTrue(h.operations.isEmpty)
        XCTAssertEqual(h.approved.count, 1)
        XCTAssertEqual(h.responses.count, 1)
        XCTAssertEqual(h.log, ["新建任务", "已拒绝，未执行", "结论"])
        XCTAssertTrue(h.prompts.last?.contains("用户拒绝") == true)
    }

    @MainActor func testDuplicateWriteExecutesOnlyOnce() async throws {
        let h = Harness([write, write])
        _ = try await h.run()
        XCTAssertEqual(h.operations.count, 1)
        XCTAssertEqual(h.approved.count, 1)
    }

    @MainActor func testFailureIsReportedAndCanInformFollowUp() async throws {
        let h = Harness([#"{"tool":"read_transcript","arguments":{"id":"R1"}}"#, finish])
        h.failTools = true
        _ = try await h.run()
        XCTAssertEqual(h.log, ["读取录音转写", "读取录音转写", "没有有效的转写", "结论"])
        XCTAssertTrue(h.prompts[1].contains("没有有效的转写"))
    }

    @MainActor func testNeverExecutesUnknownOperationsOrMalformedCalls() async {
        let h = Harness([#"{"tool":"delete_all"}"#, #"{"tool":"complete_task","arguments":{"id":"T1","extra":"x"}}"#])
        do { _ = try await h.run(); XCTFail("invalid output must fail closed") }
        catch { XCTAssertTrue(error is AssistantError) }
        XCTAssertTrue(h.approved.isEmpty)
        XCTAssertTrue(h.operations.isEmpty)
    }

    @MainActor func testCancelledApprovalDoesNotRunOrAnswer() async {
        let h = Harness([write, finish])
        h.waitForApproval = true
        let reached = expectation(description: "approval displayed")
        h.ready = { reached.fulfill() }
        let run = Task { try await h.run() }
        await fulfillment(of: [reached], timeout: 3)
        run.cancel()
        do { _ = try await run.value; XCTFail("cancelled") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertTrue(h.operations.isEmpty)
        XCTAssertFalse(h.log.contains("结论"))
    }

    @MainActor func testBoundedLoopStillSummarizes() async throws {
        let h = Harness((0..<12).map { #"{"tool":"search_map","arguments":{"query":"位置\#($0)"}}"# })
        _ = try await h.run()
        XCTAssertEqual(h.operations.count, AssistantEngine.limit)
        XCTAssertTrue(h.prompts.last?.contains("上限") == true)
    }

    @MainActor func testRepairsMalformedPlanAndFiltersUnrecognizedSteps() async throws {
        let h = Harness(["not JSON", #"{"plan":["internal","find_tasks","irrelevant"],"tool":"find_tasks","arguments":{"status":"pending"}}"#, finish])
        _ = try await h.run()
        XCTAssertEqual(h.operations.map(\.action), [.tasks])
        XCTAssertEqual(h.log, ["查询庶务", "查询庶务", "完成", "结论"])
        XCTAssertEqual(h.prompts.count, 4)
    }

    @MainActor func testMapSearchCanRepeatWithDifferentPlacesBeforeRoute() async throws {
        let h = Harness([
            #"{"plan":["search_map","search_map","plan_route"],"tool":"search_map","arguments":{"query":"上海虹桥站"}}"#,
            #"{"tool":"search_map","arguments":{"query":"上海外滩"}}"#,
            #"{"tool":"plan_route","arguments":{"from":"P1","to":"P2","mode":"driving"}}"#, finish
        ])
        _ = try await h.run()
        XCTAssertEqual(h.approved.map(\.action), [.search, .search, .route])
        XCTAssertEqual(h.operations, h.approved)
        XCTAssertEqual(h.log.first, "搜索地图 → 搜索地图 → 规划路线")
        XCTAssertTrue(h.prompts.last?.contains("plan_route 的真实结果") == true)
    }

    func testValidationAndHiddenReasoning() throws {
        XCTAssertThrowsError(try AssistantRequest(.create, ["time":"2027-02-29", "title":"提交"]))
        XCTAssertThrowsError(try AssistantRequest(.create, ["title":"   "]))
        XCTAssertThrowsError(try AssistantRequest(.create, ["title":String(repeating: "字", count: 101)]))
        XCTAssertThrowsError(try AssistantRequest(.route, ["from":"P1", "to":"P2", "mode":"fly"]))
        let (request, plan) = try AssistantDecision.parse("<think>private</think>\n```json\n" + write + "\n```")
        XCTAssertEqual(request?.action, .create)
        XCTAssertEqual(plan, [.create])
    }
}
