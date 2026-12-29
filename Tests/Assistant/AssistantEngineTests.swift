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
    var answerFailures = 0
    var answerCalls = 0
    var attempts: [Int?] = []
    var delays: [Int] = []
    var failTools = false
    var waitForApproval = false
    var ready: (() -> Void)?

    init(_ responses: [String]) { self.responses = responses }

    var engine: AssistantEngine {
        AssistantEngine(model: { phase, _, prompt in
            self.prompts.append(prompt)
            if phase == .answering {
                self.answerCalls += 1
                if self.answerCalls <= self.answerFailures { throw URLError(.timedOut) }
                return "结论"
            }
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
            case .plan(let actions, _): self.log.append(actions.map(\.title).joined(separator: " → "))
            case .running(let action): self.log.append(action.title)
            case .result(_, let summary, _): self.log.append(summary)
            case .answering: self.log.append("结论")
            }
        }, retry: AssistantRetry(onAttempt: { self.attempts.append($0) }, sleep: { self.delays.append($0) }))
    }

    func run() async throws -> String {
        try await engine.run(question: "本轮问题", history: "上轮回复")
    }
}

final class AssistantEngineTests: XCTestCase {
    private let finish = #"{"tool":"finish"}"#

    func testModelTimeExcludesApprovalAndSurvivesRestoration() throws {
        let start = Date()
        var trace = AssistantTrace(model: "hy4", provider: "腾讯云", started: start)
        trace.addModelTime(.milliseconds(750))
        trace.move(to: .waiting, now: start.addingTimeInterval(1))
        trace.move(to: .answering, now: start.addingTimeInterval(22))
        trace.addModelTime(.milliseconds(1250))
        trace.finish(.complete, now: start.addingTimeInterval(24))
        let restored = try XCTUnwrap(AssistantTrace.restore(trace.archived))
        XCTAssertEqual(restored.elapsed, 24)
        XCTAssertEqual(restored.modelTimeMs, 2000)
        XCTAssertEqual(restored.provider, "腾讯云")
        XCTAssertEqual(AssistantTrace.modelTimeLabel(61_000), "模型用时 1 分 1 秒")
        XCTAssertNil(AssistantTrace.modelTimeLabel(nil))
    }

    func testWorkspaceAndMCPPermissionsAreScopedToTheConversation() throws {
        var settings = AssistantToolSettings()
        XCTAssertFalse(settings.available.contains(.readFile))
        XCTAssertFalse(settings.available.contains(.mcp))
        settings.folder = .init(name: "demo", bookmark: Data([1]))
        XCTAssertTrue(settings.requiresApproval(.readFile))
        XCTAssertTrue(settings.available.contains(.readFile))
        settings.permission = .read
        XCTAssertFalse(settings.requiresApproval(.readFile))
        settings.permission = .deny
        XCTAssertFalse(settings.available.contains(.files))
        XCTAssertNil(AssistantToolSettings.Server.url("https://example.invalid/mcp?token=test"))
        let url = try XCTUnwrap(AssistantToolSettings.Server.url("https://example.invalid/mcp"))
        settings.servers = [.init(id: UUID(), name: "test", endpoint: url, hasToken: false, tools: ["lookup"])]
        let request = try AssistantRequest(.mcp, ["server":"S1", "name":"lookup"])
        XCTAssertNil(settings.server(for: request))
        settings.servers[0].enabled = true
        XCTAssertTrue(settings.requiresApproval(.mcp))
        XCTAssertNotNil(settings.server(for: request))
        settings.servers[0].disabled.insert("lookup")
        XCTAssertNil(settings.server(for: request))
        XCTAssertFalse(AssistantScope.daily.tools.contains(.mcp))
        XCTAssertFalse(AssistantScope.recording.tools.contains(.readFile))
        XCTAssertEqual(try JSONDecoder().decode(AssistantToolSettings.self, from: JSONEncoder().encode(settings)), settings)
    }

    @MainActor func testToolSelectionRestrictsCatalogPlanAndExecution() async throws {
        let chat = Harness([#"{"tool":"find_tasks","plan":["find_tasks","create_task"]}"#, write])
        var engine = chat.engine
        engine.disabledTools = [.create]
        do {
            _ = try await engine.run(question: "查看待办并创建任务", history: "")
            XCTFail("Disabled tool was accepted")
        } catch AssistantError.invalidDecision {}
        XCTAssertEqual(chat.approved.map(\.action), [.tasks])
        XCTAssertEqual(chat.operations.map(\.action), [.tasks])
        XCTAssertEqual(chat.log.first, AssistantAction.tasks.title)
        XCTAssertFalse(chat.prompts[0].contains("create_task"))

        let native = Harness([write])
        var limited = native.engine
        limited.disabledTools = Set(AssistantScope.daily.tools)
        let context = try await limited.prepare(question: "汇总任务", history: "", scope: .daily)
        XCTAssertTrue(context.evidence.isEmpty)
        XCTAssertTrue(native.prompts.isEmpty)
    }

    @MainActor func testDirectAnswerSkipsSecondRequestOnlyForOrdinaryChat() async throws {
        let direct = #"{"tool":"finish","message":"你好！"}"#
        let chat = Harness([direct])
        let reply = try await chat.run()
        XCTAssertEqual(reply, "你好！")
        XCTAssertEqual(chat.prompts.count, 1)
        XCTAssertTrue(chat.operations.isEmpty)

        let native = Harness([direct])
        let context = try await native.engine.prepare(question: "任务", history: "", scope: .daily)
        XCTAssertNil(context.directAnswer)
        let withTools = Harness([#"{"tool":"find_tasks"}"#, "今天有两项待办。"])
        let answer = try await withTools.run()
        XCTAssertEqual(answer, "今天有两项待办。")
        XCTAssertEqual(withTools.operations.map(\.action), [.tasks])
        XCTAssertEqual(withTools.answerCalls, 0)
    }

    @MainActor func testPlainChatStreamsWithoutJSONRetry() async throws {
        let text = "能否运行取决于设备系统和可用的终端。"
        let chat = Harness([text])
        let reply = try await chat.engine.run(question: "本机是否能运行linux指令", history: "")
        XCTAssertEqual(reply, text)
        XCTAssertEqual(chat.prompts.count, 1)
        XCTAssertTrue(chat.delays.isEmpty)
        XCTAssertEqual(AssistantDecision.plainPreview("能否运行"), "能否运行")
        XCTAssertEqual(AssistantDecision.plainPreview("{"), "")
        XCTAssertEqual(AssistantDecision.plainPreview(String(write.prefix(31))), "")
        XCTAssertEqual(AssistantDecision.plainPreview("```json\n" + write), "")
        XCTAssertEqual(AssistantDecision.plainPreview("<think>private"), "")
        XCTAssertEqual(AssistantDecision.plainPreview("```bash\nuname -s"), "```bash\nuname -s")
        XCTAssertThrowsError(try AssistantDecision.parse("普通回答"))
        XCTAssertThrowsError(try AssistantDecision.parse(#"{"tool":"create_task","arguments":{} }"#, allowPlainAnswer: true))
    }

    @MainActor func testInvalidDirectAnswerIsRetriedBeforeExecutingAnything() async throws {
        let chat = Harness([#"{"tool":"finish","message":"<think>private</think>"}"#,
                            #"{"tool":"find_tasks","message":"完成"}"#,
                            #"{"tool":"finish","message":"请补充日期"}"#])
        let reply = try await chat.run()
        XCTAssertEqual(reply, "请补充日期")
        XCTAssertEqual(chat.delays, [1, 2])
        XCTAssertTrue(chat.operations.isEmpty)
    }

    private let write = #"{"tool":"create_task","arguments":{"title":"提交周报","time":"2027-01-15 12:30"}}"#

    @MainActor func testFifthAnswerSucceedsWithoutReplayingApprovalOrWrite() async throws {
        let h = Harness([write, finish])
        h.answerFailures = 4
        let answer = try await h.run()
        XCTAssertEqual(answer, "结论")
        XCTAssertEqual(h.answerCalls, 5)
        XCTAssertEqual(h.delays, [1, 2, 4, 8])
        XCTAssertEqual(h.attempts, [2, 3, 4, 5, nil])
        XCTAssertEqual(h.operations.map(\.action), [.create])
        XCTAssertEqual(h.approved, h.operations)
        XCTAssertEqual(Set(h.prompts.suffix(5)).count, 1)
    }

    @MainActor func testPermanentFailureStopsAfterFirstAttempt() async {
        let retry = AssistantRetry(shouldRetry: { _ in false }, sleep: { _ in XCTFail("unexpected retry") })
        var attempts = 0
        do {
            try await retry.run { _ -> Void in
                attempts += 1
                throw URLError(.userAuthenticationRequired)
            }
            XCTFail("expected error")
        } catch { XCTAssertEqual((error as? URLError)?.code, .userAuthenticationRequired) }
        XCTAssertEqual(attempts, 1)
    }

    @MainActor func testFifthFailureReportsLastErrorAndStops() async {
        let h = Harness([finish])
        h.answerFailures = 6
        do {
            _ = try await h.run()
            XCTFail("must not try a sixth time")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("已尝试 5 次"))
            XCTAssertTrue(error.localizedDescription.contains(URLError(.timedOut).localizedDescription))
        }
        XCTAssertEqual(h.answerCalls, 5)
        XCTAssertEqual(h.delays, [1, 2, 4, 8])
        XCTAssertEqual(h.attempts, [2, 3, 4, 5, nil])
    }

    @MainActor func testPlanRepairSharesOneLimitAndCannotExecuteSixthResponse() async {
        let h = Harness(Array(repeating: #"{"tool":"create_task","arguments":{}}"#, count: 5) + [write])
        do { _ = try await h.run(); XCTFail("expected invalid plan") }
        catch { XCTAssertTrue(error.localizedDescription.contains("已尝试 5 次")) }
        XCTAssertEqual(h.prompts.count, 5)
        XCTAssertEqual(h.responses, [write])
        XCTAssertTrue(h.approved.isEmpty)
        XCTAssertTrue(h.operations.isEmpty)
    }

    @MainActor func testCancellationDuringBackoffDoesNotIssueAnotherRequest() async {
        let waiting = expectation(description: "waiting before the second request")
        let h = Harness([])
        let retry = AssistantRetry(onAttempt: { h.attempts.append($0) }, sleep: { _ in
            waiting.fulfill()
            try await Task.sleep(for: .seconds(30))
        })
        let request = Task {
            try await retry.run { _ -> String in
                h.answerCalls += 1
                throw URLError(.networkConnectionLost)
            }
        }
        await fulfillment(of: [waiting], timeout: 3)
        request.cancel()
        do { _ = try await request.value; XCTFail("expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(h.answerCalls, 1)
        XCTAssertEqual(h.attempts, [2, nil])
    }

    @MainActor func testChangedConfigurationDuringWaitInvalidatesRetry() async {
        let h = Harness([])
        let retry = AssistantRetry(check: {
            if !h.delays.isEmpty { throw CancellationError() }
        }, sleep: { h.delays.append($0) })
        do {
            _ = try await retry.run { _ -> String in
                h.answerCalls += 1
                throw AssistantError.incomplete
            }
            XCTFail("expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(h.answerCalls, 1)
    }

    func testRetryStatusDoesNotCountAsAnotherToolOrEnterHistory() throws {
        let start = Date(timeIntervalSince1970: 120)
        var trace = AssistantTrace(model: "model", started: start)
        trace.record("读取任务草稿", "1 条草稿")
        trace.move(to: .answering)
        trace.showRetry(3)
        XCTAssertEqual(trace.summary(at: start.addingTimeInterval(7)), "正在回复 · 自动重试 3/5 · 7 秒 · 1 项操作")
        trace.finish(.stopped)
        trace.showRetry(4)
        XCTAssertNil(trace.retryAttempt)
        let saved = try XCTUnwrap(AssistantTrace.restore(trace.archived))
        XCTAssertNil(saved.retryAttempt)
        XCTAssertEqual(saved.steps.count, 1)
    }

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

    @MainActor func testWebSearchIsTerminalAndIsNotReplayedOnAnswerRetry() async throws {
        let h = Harness([#"{"tool":"web_search","arguments":{"query":"上海 最新新闻"}}"#, write])
        h.answerFailures = 1
        _ = try await h.engine.run(question: "上海最新新闻怎么样", history: "历史")
        XCTAssertEqual(h.operations.map(\.action), [.web])
        XCTAssertEqual(h.answerCalls, 2)
        XCTAssertEqual(h.responses, [write])
        XCTAssertTrue(h.prompts.last?.contains("web_search 的真实结果") == true)
        for scope in [AssistantScope.taskDraft(batch: false), .daily, .recording, .document, .meeting, .atlas, .lookup] {
            XCTAssertFalse(scope.tools.contains(.web))
        }
        var trace = AssistantTrace(model: "model")
        trace.move(to: .working, activity: AssistantAction.web.title)
        XCTAssertTrue(trace.summary(at: .now).hasPrefix("正在联网搜索"))
    }

    @MainActor func testModelDecidesWhetherWeatherNeedsSearch() async throws {
        let offline = Harness([finish])
        _ = try await offline.engine.run(question: "西安的天气", history: "")
        XCTAssertTrue(offline.operations.isEmpty)
        XCTAssertEqual(offline.answerCalls, 1)

        let online = Harness([#"{"tool":"web_search","arguments":{"query":"西安 天气"}}"#, finish])
        _ = try await online.engine.run(question: "西安的天气", history: "")
        XCTAssertEqual(online.operations.map(\.action), [.web])
        XCTAssertEqual(online.operations.first?["query"], "西安 天气")
        XCTAssertTrue(online.prompts.last?.contains("web_search 的真实结果") == true)
    }

    @MainActor func testCityWeatherSearchFailureDoesNotGuessForecast() async {
        let h = Harness([#"{"tool":"web_search","arguments":{"query":"西安 天气"}}"#, finish])
        h.failTools = true
        do {
            _ = try await h.engine.run(question: "西安的天气", history: "")
            XCTFail("Search should fail")
        } catch {
            XCTAssertEqual(error.localizedDescription, "没有有效的转写")
            XCTAssertEqual(h.answerCalls, 0)
            XCTAssertEqual(h.responses, [finish])
        }
    }

    @MainActor func testFailedSearchDoesNotGenerateAnUnverifiedAnswer() async {
        let h = Harness([#"{"tool":"web_search","arguments":{"query":"天气"}}"#, finish])
        h.failTools = true
        do {
            _ = try await h.run()
            XCTFail("Search failed")
        } catch {
            XCTAssertEqual(error.localizedDescription, "没有有效的转写")
            XCTAssertEqual(h.answerCalls, 0)
            XCTAssertEqual(h.operations.count, 1)
            XCTAssertEqual(h.responses, [finish])
        }
    }

    func testSearchTermsOnlyComeFromCurrentPublicQuestion() throws {
        XCTAssertEqual(try AssistantWebQuery.keywords(" 上海  天气 ", question: "查询上海最新天气"), "上海 天气")
        for word in ["138 1234 5678", "api-key 123", "https://example.com", "姓名@example.com", "sk-test", "我的任务", " "] {
            XCTAssertThrowsError(try AssistantWebQuery.keywords(word, question: "请联网查 \(word)"))
        }
        XCTAssertThrowsError(try AssistantWebQuery.keywords("项目代号", question: "查今天的天气"))
        XCTAssertThrowsError(try AssistantWebQuery.keywords("天气", question: "不要联网查天气"))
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
        let h = Harness([#"{"tool":"find_tasks","arguments":{"status":"invalid"}}"#, #"{"plan":["internal","find_tasks","irrelevant"],"tool":"find_tasks","arguments":{"status":"pending"}}"#, finish])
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

    func testAssistantCannotSetCreationSource() {
        XCTAssertThrowsError(try AssistantRequest(.create, ["title": "提交", "source": "WorkBuddy"]))
    }

    func testValidationAndHiddenReasoning() throws {
        XCTAssertThrowsError(try AssistantRequest(.create, ["time":"2027-02-29", "title":"提交"]))
        XCTAssertThrowsError(try AssistantRequest(.create, ["title":"   "]))
        XCTAssertThrowsError(try AssistantRequest(.create, ["title":String(repeating: "字", count: 101)]))
        XCTAssertThrowsError(try AssistantRequest(.route, ["from":"P1", "to":"P2", "mode":"fly"]))
        guard case .execute(let request, let plan, _) = try AssistantDecision.parse("<think>private</think>\n```json\n" + write + "\n```") else {
            return XCTFail("Expected a tool call")
        }
        XCTAssertEqual(request.action, .create)
        XCTAssertEqual(plan, [.create])
    }

    @MainActor func testDraftPlanningRejectsWritesBeforeConfirmation() async {
        for scope in [AssistantScope.taskDraft(batch: true), .taskDraft(batch: false), .daily, .document, .meeting, .atlas] {
            let h = Harness([write])
            do {
                _ = try await h.engine.prepare(question: "请先起草", history: "", scope: scope)
                XCTFail("A scoped planner should reject writes")
            } catch { XCTAssertTrue(error is AssistantError) }
            XCTAssertTrue(h.operations.isEmpty)
            XCTAssertTrue(h.approved.isEmpty)
        }
    }

    @MainActor func testNativeLookupDoesNotStartAnAdditionalModelOrToolLoop() async throws {
        let h = Harness([write])
        let context = try await h.engine.prepare(question: "本机筛选", history: "", scope: .lookup)
        XCTAssertTrue(h.prompts.isEmpty)
        XCTAssertTrue(context.evidence.isEmpty)
        XCTAssertFalse(context.denied)
    }

    @MainActor func testRecordingPlannerSeesBoundedPageMaterialSeparatelyFromRequest() async throws {
        let h = Harness([write, finish])
        let transcript = "周报会议\n" + String(repeating: "中", count: 5000) + "\n周五提交周报"
        let context = try await h.engine.prepare(question: "把提到的事加进任务", history: "", scope: .recording,
                                                 pageContext: transcript)
        let prompt = try XCTUnwrap(h.prompts.first)
        XCTAssertTrue(prompt.contains("周报会议"))
        XCTAssertTrue(prompt.contains("周五提交周报"))
        XCTAssertFalse(prompt.contains(String(repeating: "中", count: 4001)))
        XCTAssertTrue(prompt.contains("本轮用户问题：把提到的事加进任务"))
        XCTAssertEqual(h.operations, h.approved)
        XCTAssertEqual(h.operations.map(\.action), [.create])
        XCTAssertFalse(context.evidence.contains("周报会议"))
    }

    @MainActor func testOnlyToolRecordsReachNativeResponder() async throws {
        let h = Harness([#"{"plan":["find_tasks","create_task"],"tool":"find_tasks"}"#, finish])
        let context = try await h.engine.prepare(question: "查周报", history: "历史私密内容", scope: .document)
        XCTAssertTrue(context.evidence.contains("find_tasks 的真实结果"))
        XCTAssertFalse(context.evidence.contains("历史私密内容"))
        XCTAssertFalse(context.evidence.contains("查周报"))
        XCTAssertEqual(h.log, ["查询庶务", "查询庶务", "完成", "结论"])
        XCTAssertEqual(h.prompts.count, 2)
        XCTAssertFalse(context.denied)
    }

    @MainActor func testDenialCanStopNativeAndWebTools() async throws {
        let h = Harness([#"{"tool":"find_recordings"}"#, finish])
        h.permits = false
        let context = try await h.engine.prepare(question: "查录音", history: "", scope: .taskDraft(batch: false))
        XCTAssertTrue(context.denied)
        XCTAssertTrue(h.operations.isEmpty)
        XCTAssertEqual(h.prompts.count, 1)
    }

    func testToolScopesRespectNativeOperations() {
        XCTAssertEqual(AssistantScope.assistant.tools, AssistantAction.allCases)
        XCTAssertFalse(AssistantScope.taskDraft(batch: true).tools.contains(.tasks))
        XCTAssertTrue(AssistantScope.taskDraft(batch: false).tools.contains(.tasks))
        XCTAssertTrue(AssistantScope.recording.tools.contains(.create))
        XCTAssertFalse(AssistantScope.recording.tools.contains(.record))
        XCTAssertFalse(AssistantScope.atlas.tools.contains(.route))
        XCTAssertTrue(AssistantScope.atlas.tools.contains(.saved))
    }

    func testPublicHistoryRoundTripsWithoutPlansOrTransientState() throws {
        let start = Date(timeIntervalSince1970: 120)
        var trace = AssistantTrace(model: "model", started: start)
        trace.move(to: .waiting, plan: ["未执行步骤"])
        XCTAssertNil(trace.archived)
        trace.record("查询庶务", "2 项")
        trace.finish(.complete, basis: "今天有两项任务", now: start.addingTimeInterval(5))
        trace.record("过期回调", "应该忽略")
        trace.move(to: .working)
        let data = try XCTUnwrap(trace.archived)
        let loaded = try XCTUnwrap(AssistantTrace.restore(data))
        XCTAssertEqual(loaded.steps, trace.steps)
        XCTAssertEqual(loaded.steps.count, 1)
        XCTAssertEqual(loaded.basis, "今天有两项任务")
        XCTAssertEqual(loaded.summary(at: start.addingTimeInterval(90)), "已用时 5 秒 · 1 项操作")
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("未执行步骤"))
        XCTAssertNil(AssistantTrace.restore(nil))
        XCTAssertNil(AssistantTrace.restore(Data("invalid".utf8)))
    }

    func testPublicCaptionIsIndependentOfToolArguments() throws {
        guard case .execute(let request, _, let caption) = try AssistantDecision.parse(
            #"{"tool":"find_tasks","progress":"查找今天的待办。","arguments":{"day":"2027-01-15"}}"#) else {
            return XCTFail("Expected a tool call")
        }
        XCTAssertEqual(caption, "查找今天的待办。")
        XCTAssertEqual(request.arguments, ["day": "2027-01-15"])
        guard case .execute(_, _, let hidden) = try AssistantDecision.parse(#"{"tool":"find_tasks","progress":"<think>private</think>"}"#) else {
            return XCTFail("Expected a tool call")
        }
        XCTAssertNil(hidden)
        XCTAssertThrowsError(try AssistantDecision.parse(#"{"tool":"find_tasks","arguments":{"progress":"不属于参数"}}"#))
    }

    func testOperationTimingExcludesApprovalAndSupportsLegacyHistory() throws {
        let start = Date(timeIntervalSince1970: 100)
        var trace = AssistantTrace(model: "model", started: start)
        trace.move(to: .planning, plan: ["查询庶务"], progress: "查找周报。")
        trace.move(to: .waiting, plan: ["查询庶务"])
        trace.move(to: .working, activity: "查询庶务", plan: ["查询庶务"], now: start.addingTimeInterval(60))
        XCTAssertTrue(trace.initiallyExpanded)
        XCTAssertEqual(trace.summary(at: start.addingTimeInterval(61)), "正在查询庶务 · 1 分 1 秒 · 1 项操作")
        trace.record("查询庶务", "找到 1 项", now: start.addingTimeInterval(62))
        trace.record("校验草稿", "可预览", localOnly: true)
        trace.confirmDelivery(of: [0, 1], remote: true)
        trace.finish(.complete, now: start.addingTimeInterval(65))
        let saved = try XCTUnwrap(AssistantTrace.restore(trace.archived))
        XCTAssertEqual(saved.steps.first?.duration, 2)
        XCTAssertEqual(saved.steps.first?.caption, "查找周报。")
        XCTAssertEqual(saved.steps.first?.sent, true)
        XCTAssertEqual(saved.steps.last?.sent, false)
        XCTAssertFalse(saved.initiallyExpanded)
        XCTAssertEqual(saved.summary(at: start), "已用时 1 分 5 秒 · 2 项操作")
        let legacy = #"{"model":"old","state":"complete","steps":[{"title":"联网搜索","summary":"3 条参考资料","failed":false}],"elapsed":6,"basis":""}"#
        let old = try XCTUnwrap(AssistantTrace.restore(Data(legacy.utf8)))
        XCTAssertNil(old.steps.first?.sent)
        XCTAssertNil(old.steps.first?.duration)
        XCTAssertNotNil(old.steps.first?.caption)
    }

    func testActivitySummaryCountsRecordedOperationsOnlyAndFreezesAtCompletion() {
        let start = Date(timeIntervalSince1970: 100)
        var trace = AssistantTrace(model: "model", started: start)
        trace.move(to: .waiting, plan: ["查询庶务", "查看收藏地点和路线"])
        XCTAssertEqual(trace.summary(at: start.addingTimeInterval(3)), "等待确认 · 3 秒")
        trace.record("查询庶务", "找到 1 项任务")
        XCTAssertEqual(trace.summary(at: start.addingTimeInterval(6)), "正在核对资料 · 6 秒 · 1 项操作")
        trace.record("查看收藏地点和路线", "匹配 2 个收藏地点")
        trace.finish(.complete, now: start.addingTimeInterval(16))
        XCTAssertEqual(trace.summary(at: start.addingTimeInterval(20)), "已用时 16 秒 · 2 项操作")
        XCTAssertNil(trace.pendingProgress)
    }

    func testDirectReplyAndFailedOperationSummaries() {
        let start = Date(timeIntervalSince1970: 100)
        var direct = AssistantTrace(model: "model", started: start)
        direct.finish(.complete, now: start.addingTimeInterval(2))
        XCTAssertEqual(direct.summary(at: start), "已用时 2 秒")
        var failed = AssistantTrace(model: "model", started: start)
        failed.record("联网搜索", "已拒绝，未执行", failed: true)
        failed.finish(.complete, now: start.addingTimeInterval(4))
        XCTAssertEqual(failed.summary(at: start), "已用时 4 秒 · 1 项操作 · 1 项失败")
        XCTAssertTrue(failed.initiallyExpanded)
    }

    @MainActor func testDuplicateCallWithReorderedArgumentsStopsBeforeSecondApproval() async throws {
        let h = Harness([write, #"{"tool":"create_task","arguments":{"time":"2027-01-15 12:30","title":" 提交周报 "}}"#])
        _ = try await h.run()
        XCTAssertEqual(h.approved.count, 1)
        XCTAssertEqual(h.operations.count, 1)
        XCTAssertEqual(h.answerCalls, 1)
    }

    @MainActor func testInvalidatedRunAfterApprovalDoesNotWrite() async {
        let h = Harness([write, finish])
        var engine = h.engine
        engine.retry.check = {
            if !h.approved.isEmpty { throw CancellationError() }
        }
        do {
            _ = try await engine.run(question: "提交周报", history: "")
            XCTFail("The approval belongs to a cancelled turn")
        } catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(h.approved.count, 1)
        XCTAssertTrue(h.operations.isEmpty)
        XCTAssertEqual(h.answerCalls, 0)
    }

    func testSearchProgressKeepsOneOperationClock() {
        let start = Date(timeIntervalSince1970: 100)
        var trace = AssistantTrace(model: "example", started: start)
        trace.move(to: .working, activity: "联网搜索", plan: ["联网搜索"], now: start)
        trace.move(to: .working, activity: "检索网页", plan: ["联网搜索"], now: start.addingTimeInterval(4))
        trace.record("联网搜索", "3 个网页", now: start.addingTimeInterval(6))
        XCTAssertEqual(trace.steps.count, 1)
        XCTAssertEqual(trace.steps.first?.duration, 6)
        XCTAssertTrue(trace.plan.isEmpty)
    }

    func testStoppedRunCannotTurnIntoCompletedResult() {
        var trace = AssistantTrace(model: "model")
        trace.move(to: .waiting, plan: ["确认"])
        trace.finish(.stopped, basis: "不能出现")
        trace.finish(.complete, basis: "迟到的答复")
        XCTAssertTrue(trace.basis.isEmpty)
        XCTAssertEqual(trace.state, .stopped)
        XCTAssertTrue(trace.initiallyExpanded)
        XCTAssertEqual(trace.failureCount, 0)
        XCTAssertEqual(trace.steps.last?.summary, "已取消确认，未执行")
        XCTAssertTrue(trace.plan.isEmpty)
    }
}
