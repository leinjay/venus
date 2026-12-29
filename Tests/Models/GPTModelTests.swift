import XCTest
@testable import VenusModelCore

final class GPTModelTests: XCTestCase {
    func testManagedTencentChatAndSearchUseTheManagerWithoutADeviceKey() throws {
        let model = AliyunModels.Model(id: AliyunModels.managedID("hy4"), title: "hy4", code: "hy4", isTencent: true)
        let config = AliyunModels.configuration(for: model, account: AliyunModels.Account())
        XCTAssertEqual(config.name, "腾讯云 · hy4")
        XCTAssertNil(config.credentialRef)
        XCTAssertEqual(try ModelWire.managerSearchModel(config, managerGPT: false), "hy4")
        let request = try ModelWire.request(config, key: nil, system: "rules", prompt: "hello", managerDomestic: true)
        XCTAssertEqual(request.url?.absoluteString, AliyunModels.tencentBaseURL + "/chat/completions")
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertThrowsError(try ModelWire.request(config, key: nil, system: "", prompt: ""))
        XCTAssertThrowsError(try ModelWire.request(config, key: "test-aliyun", system: "", prompt: "", managerDomestic: true))
        let off = AliyunModels.configuration(for: model, effort: ModelReasoningEffort.none)
        let body = try ModelWire.request(off, key: nil, system: "rules", prompt: "hello", managerDomestic: true)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(body.httpBody)) as? [String: Any])
        XCTAssertEqual(payload["reasoning_effort"] as? String, "no_think")
        XCTAssertEqual(ModelConfiguration.logo(for: model.code), "HunyuanLogo")
        XCTAssertEqual(ModelConfiguration.logo(for: "deepseek-v4-pro"), "DeepSeekLogo")
    }

    func testOnlyBailianAndManagedGPTCanRequestManagerSearch() throws {
        for model in AliyunModels.models {
            let config = AliyunModels.configuration(for: model)
            XCTAssertEqual(try ModelWire.managerSearchModel(config, managerGPT: false), model.code)
        }
        XCTAssertEqual(try ModelWire.managerSearchModel(GPTModel.configuration, managerGPT: true), GPTModel.configuration.modelID)
        var blocked = GPTModel.configuration
        blocked.modelID = "gpt-6.3-astra"
        XCTAssertThrowsError(try ModelWire.managerSearchModel(blocked, managerGPT: true))
        XCTAssertThrowsError(try ModelWire.managerSearchModel(GPTModel.configuration, managerGPT: false))
        var custom = ModelConfiguration()
        custom.modelID = "qwen4-max"
        XCTAssertThrowsError(try ModelWire.managerSearchModel(custom, managerGPT: false))
    }

    func testManagerWebReplyRequiresBoundedEvidenceAndValidatedLinks() throws {
        let json = #"{"text":"检索摘要","sources":[{"title":"官方\n文档","url":"https://example.org/a(1)"}]}"#
        let result = try ModelWebReply.managerReply(Data(json.utf8))
        XCTAssertEqual(result.citations.first?.title, "官方 文档")
        XCTAssertTrue(result.appendingSources(to: "答案").contains("[官方 文档](https://example.org/a%281%29)"))
        for invalid in [#"{"text":"摘要","sources":[]}"#, json.replacingOccurrences(of: "检索摘要", with: " "),
                        json.replacingOccurrences(of: "https://", with: "file://"),
                        json.replacingOccurrences(of: "https://", with: "https://user@")] {
            XCTAssertThrowsError(try ModelWebReply.managerReply(Data(invalid.utf8)))
        }
    }

    func testManagedCatalogAndBillingErrors() throws {
        for id in ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6.1-terra", "gpt-6.1-sol",
                   "gpt-6-astra", "gpt-6-sol", "gpt-6-luna"] {
            XCTAssertTrue(GPTModel.permitsManagedModel(id))
        }
        XCTAssertFalse(GPTModel.permitsManagedModel("gpt-6.2-astra"))
        XCTAssertFalse(GPTModel.permitsManagedModel("gpt-6.2-astra-2026-12-01"))
        XCTAssertFalse(GPTModel.permitsManagedModel("gpt-5.5"))
        for code in ["GPT_BALANCE_EXHAUSTED", "GPT_QUOTA_EXCEEDED", "GPT_RATE_LIMITED"] {
            let data = try JSONSerialization.data(withJSONObject: ["error": ["code": code]])
            XCTAssertThrowsError(try ModelWire.response(data, config: GPTModel.configuration, status: 429)) { error in
                XCTAssertEqual((error as? ModelFailure)?.retryable, code == "GPT_RATE_LIMITED")
                if code == "GPT_BALANCE_EXHAUSTED" { XCTAssertTrue(error.localizedDescription.contains("余额")) }
            }
        }
    }

    func testManagerSpeedAndEffortForDefaultAndExplicitModels() throws {
        let sol = "gpt-6.2-sol", luna = "gpt-6-luna"
        let managed = ManagedGPT(owner: "test", models: [sol, luna], defaultModel: sol, options: [
            sol: .init(efforts: ["medium", "high"], fast: true),
            luna: .init(efforts: ["low"], fast: false)
        ])
        func body(_ choice: ConversationModelSelection, search: Bool = false) throws -> [String: Any] {
            let config = try XCTUnwrap(managed.configuration(for: choice, base: GPTModel.configuration))
            let request = try ModelWire.request(config, key: nil, system: "规则", prompt: "问题",
                                                webSearch: search, managerGPT: true)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        }
        var choice = ConversationModelSelection()
        choice.defaultReasoningEffort = .high
        let standard = try body(choice)
        XCTAssertEqual(standard["service_tier"] as? String, "default")
        XCTAssertEqual(standard["reasoning_effort"] as? String, "high")
        choice.fast = true
        let saved = try JSONDecoder().decode(ConversationModelSelection.self, from: JSONEncoder().encode(choice))
        let fast = try body(saved, search: true)
        XCTAssertEqual(fast["service_tier"] as? String, "fast")
        XCTAssertEqual((fast["reasoning"] as? [String: String])?["effort"], "high")
        var explicit = ConversationModelSelection(GPTModel.id, gptModelID: luna, reasoningEffort: .high)
        explicit.fast = true
        let restricted = try body(explicit)
        XCTAssertEqual(restricted["model"] as? String, luna)
        XCTAssertEqual(restricted["service_tier"] as? String, "default")
        XCTAssertNil(restricted["reasoning_effort"])
        explicit.reasoningEffort = .low
        XCTAssertEqual(try body(explicit)["reasoning_effort"] as? String, "low")
    }

    func testManagerGPTUsesOnlyBuiltInRequestBodiesWithoutProviderCredential() throws {
        for search in [false, true] {
            let request = try ModelWire.request(GPTModel.configuration, key: nil, system: "说明", prompt: "问题",
                                                webSearch: search, managerGPT: true)
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            XCTAssertEqual(request.url?.path, search ? "/v1/responses" : "/v1/chat/completions")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(body["store"] as? Bool, false)
        }
        XCTAssertThrowsError(try ModelWire.request(GPTModel.configuration, key: "personal", system: "", prompt: "", managerGPT: true))
        XCTAssertThrowsError(try ModelWire.request(AliyunModels.configurations[0], key: nil, system: "", prompt: "", managerGPT: true))
        var settings = ModelSettingsData(configurations: [], bindings: [:])
        settings.managedGPT = ManagedGPT(owner: "U000001", models: ["gpt-5.4-mini"])
        let restored = try JSONDecoder().decode(ModelSettingsData.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored.managedGPT, settings.managedGPT)
    }

    func testLegacyGPTBindingsAndConversationsFallBackToTheFixedCatalog() throws {
        let task = ModelConversation.task(UUID())
        var settings = ModelSettingsData(configurations: [], bindings: [:])
        settings.installFixedTextModels()
        settings.bindings[ModelPurpose.dialogue.binding] = GPTModel.id
        settings.select(ConversationModelSelection(GPTModel.id, gptModelID: "gpt-6.2-sol"), for: task)
        XCTAssertFalse(settings.selectTextModel(GPTModel.id, for: .dialogue))

        let restored = try JSONDecoder().decode(ModelSettingsData.self, from: JSONEncoder().encode(settings))
        XCTAssertNil(restored.selection(for: task))
        for purpose in [ModelPurpose.dialogue, .search, .recordingSummary] {
            XCTAssertNil(restored.manualTextModelID(for: purpose))
            XCTAssertEqual(restored.textModelID(for: purpose), AliyunModels.defaultModel.id)
        }
    }

    func testGPTKeyCanOnlyBeUsedWithFixedOpenAIDestination() throws {
        var config = GPTModel.configuration
        let request = try ModelWire.request(config, key: "test-key", system: "系统", prompt: "问题")
        XCTAssertEqual(request.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual((body["messages"] as? [[String: String]])?.first?["role"], "developer")
        XCTAssertEqual((body["stream_options"] as? [String: Bool])?["include_usage"], true)
        XCTAssertNil(body["reasoning_effort"])
        XCTAssertNil(body["enable_thinking"])
        XCTAssertThrowsError(try ModelWire.request(config, key: nil, system: "", prompt: "问题"))

        config.baseURL = "https://example.com/v1"
        XCTAssertThrowsError(try ModelWire.request(config, key: "test-key", system: "系统", prompt: "问题"))
    }

    func testNonStreamingChatSendsConfiguredModelAndReasoningParameters() throws {
        var options = GPTRequestOptions(GPTModel.configuration)
        options.modelID = "gpt-6.2-sol"
        options.reasoningEffort = .high
        options.maxCompletionTokens = 2_000
        options.timeoutSeconds = 30
        options.stream = false
        let config = options.applying(to: GPTModel.configuration)
        let request = try ModelWire.request(config, key: "test-key", system: "系统", prompt: "问题")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "gpt-6.2-sol")
        XCTAssertEqual(body["reasoning_effort"] as? String, "high")
        XCTAssertEqual(body["max_completion_tokens"] as? Int, 2_000)
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertNil(body["stream_options"])
        XCTAssertEqual(request.timeoutInterval, 30)
    }

    func testRateLimitSnapshotPreservesAnExhaustedQuota() throws {
        let observed = Date(timeIntervalSince1970: 500)
        let limits = try XCTUnwrap(GPTRateLimits(
            json: #"{"x-ratelimit-remaining-requests":"0","x-ratelimit-limit-requests":"60","x-ratelimit-reset-requests":"1m1.25s","x-ratelimit-reset-tokens":"450ms","x-ratelimit-remaining-tokens":"invalid"}"#,
            modelID: "test-model", date: observed
        ))
        XCTAssertEqual(limits.remainingRequests, 0)
        XCTAssertEqual(limits.requestLimit, 60)
        XCTAssertNil(limits.remainingTokens)
        XCTAssertEqual(try XCTUnwrap(limits.requestResetAt).timeIntervalSince(observed), 61.25, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(limits.tokenResetAt).timeIntervalSince(observed), 0.45, accuracy: 0.001)
        XCTAssertNil(GPTRateLimits(json: "{}", modelID: "test-model"))
    }

    func testCatalogKeepsGPTSixOrNewerTextModelsAndSkipsShutdownModels() throws {
        let json = """
        {"data":[{"id":"gpt-6.2-sol"},{"id":"gpt-5.5-pro"},{"id":"gpt-6-audio-preview"},
                 {"id":"gpt-image-1"},{"id":"gpt-7"},{"id":"gpt-6-cyber"},
                 {"id":"gpt-6-legacy","shutdown_date":"2025-12-01"},{"id":"chat-latest","shutdown_date":null},
                 {"id":"ft:gpt-6-luna:team:instance:abcd"},{"id":"gpt-6.2-sol"}]}
        """
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-27T00:00:00Z"))
        let models = try GPTModel.conversationModels(from: Data(json.utf8), now: now)
        XCTAssertEqual(Set(models), ["gpt-6.2-sol", "gpt-7", "ft:gpt-6-luna:team:instance:abcd"])
        XCTAssertEqual(models.count, 3)
        XCTAssertEqual(GPTModel.defaultModel(in: ["gpt-6-luna", "gpt-6.2-sol"]), "gpt-6.2-sol")
        XCTAssertEqual(GPTModel.defaultModel(in: ["gpt-6-luna"]), "gpt-6-luna")
        XCTAssertNil(GPTModel.defaultModel(in: []))
        XCTAssertFalse(GPTModel.reasoningEfforts(for: "gpt-6.2-sol").contains(.none))
        XCTAssertTrue(GPTModel.reasoningEfforts(for: "gpt-6-luna").contains(.max))
        XCTAssertEqual(GPTModel.reasoningEfforts(for: "gpt-4.1"), [])
    }

    func testResponsesOnlyModelsUseRealCompletionAndUsageEvents() throws {
        var options = GPTRequestOptions(GPTModel.configuration)
        options.modelID = "gpt-5.5-pro"
        options.reasoningEffort = .high
        options.maxCompletionTokens = 120
        let config = options.applying(to: GPTModel.configuration)
        let request = try ModelWire.request(config, key: "test-key", system: "说明", prompt: "输入", imageJPEGs: [Data([0xFF])])
        XCTAssertEqual(request.url?.path, "/v1/responses")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["max_output_tokens"] as? Int, 120)
        XCTAssertEqual((body["reasoning"] as? [String: String])?["effort"], "high")
        XCTAssertNil(body["messages"])
        let delta = #"data: {"type":"response.output_text.delta","delta":"成功"}"# + "\n\n"
        let complete = #"data: {"type":"response.completed","response":{"status":"completed","error":null,"output":[{"type":"message","role":"assistant","content":[{"type":"output_text","text":"成功"}]}],"usage":{"input_tokens":3,"output_tokens":4,"total_tokens":7}}}"# + "\n\n"
        var decoder = ModelStreamDecoder(adapter: .openAI, responses: true)
        for byte in (delta + complete).utf8 { _ = try decoder.append(byte) }
        XCTAssertEqual(try decoder.finish(), "成功")
        XCTAssertEqual(decoder.usage, ModelTokenUsage(input: 3, output: 4, total: 7))
        XCTAssertThrowsError(try ModelWire.response(Data(delta.utf8), config: config, status: 200))
    }

    func testWebSearchUsesResponsesOnlyWhenEnabled() throws {
        let config = GPTModel.configuration
        let regular = try ModelWire.request(config, key: "test-key", system: "系统", prompt: "问题")
        let search = try ModelWire.request(config, key: "test-key", system: "系统", prompt: "问题", webSearch: true)
        let regularBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(regular.httpBody)) as? [String: Any])
        let searchBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(search.httpBody)) as? [String: Any])
        XCTAssertEqual(regular.url?.path, "/v1/chat/completions")
        XCTAssertNil(regularBody["tools"])
        XCTAssertEqual(search.url?.path, "/v1/responses")
        XCTAssertEqual(searchBody["tools"] as? [[String: String]], [["type": "web_search"]])
        XCTAssertEqual(searchBody["tool_choice"] as? String, "required")
        XCTAssertEqual(searchBody["store"] as? Bool, false)
    }

    func testSearchCitationsSurviveStreamingAndIgnoreInvalidURLs() throws {
        let payload = #"""
        {"status":"completed","output":[
          {"type":"web_search_call","status":"completed"},
          {"type":"message","role":"assistant","content":[
            {"type":"output_text","text":"外滩🌙"},
            {"type":"output_text","text":"开放","annotations":[
              {"type":"url_citation","title":"官方页面","url":"https://example.com/visit","end_index":2},
              {"type":"url_citation","title":"内部","url":"file:///example","end_index":1}
            ]}
          ]}
        ]}
        """#
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any])
        let compact = String(decoding: try JSONSerialization.data(withJSONObject: raw), as: UTF8.self)
        let event = "data: {\"type\":\"response.completed\",\"response\":\(compact)}\n\n"
        var decoder = ModelStreamDecoder(adapter: .openAI, responses: true, webSearch: true)
        for byte in event.utf8 { _ = try decoder.append(byte) }
        XCTAssertEqual(try decoder.finish(), "外滩🌙开放")
        let reply = try XCTUnwrap(decoder.webReply)
        XCTAssertEqual(reply.citations.map(\.endIndex), [5])
        XCTAssertEqual(reply.citations.first?.url.absoluteString, "https://example.com/visit")
        XCTAssertEqual(try ModelWire.webReply(raw).citations.map(\.title), ["官方页面"])
        XCTAssertThrowsError(try ModelWire.webReply(["status": "completed", "output": []]))
    }

    func testLegacyProxyDefaultsAddGermanyAndKeepSavedAddressReference() throws {
        let existing = try JSONDecoder().decode(GPTProxySettings.self,
            from: Data(#"{"source":"custom","regions":["JP","US","SG"],"customSubscriptionRef":"ref"}"#.utf8))
        XCTAssertEqual(existing.regions, Set(GPTProxyRegion.allCases))
        XCTAssertEqual(existing.customSubscriptionRef, "ref")
        let partial = try JSONDecoder().decode(GPTProxySettings.self, from: Data(#"{"source":"bundled","regions":["JP"]}"#.utf8))
        XCTAssertEqual(partial.regions, [.japan])
        XCTAssertEqual(try JSONDecoder().decode(GPTProxySettings.self, from: JSONEncoder().encode(partial)), partial)
    }

    func testSharedSearchUsesIndependentCredentialsAndUntrustedSnippets() throws {
        let request = try TavilySearchWire.request(query: " 上海\n  豫园 ", key: "search-fixture")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(request.url?.absoluteString, "https://api.tavily.com/search")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer search-fixture")
        XCTAssertEqual(body["query"] as? String, "上海 豫园")
        XCTAssertFalse(String(decoding: try XCTUnwrap(request.httpBody), as: UTF8.self).contains("search-fixture"))
        XCTAssertThrowsError(try TavilySearchWire.request(query: "  ", key: "search-fixture"))

        let payload = #"""
        {"results":[
          {"title":"信息 [官方]","url":"https://example.com/visit","content":"开放信息"},
          {"title":"重复","url":"https://example.com/visit","content":"重复内容"},
          {"title":"文件","url":"file:///example","content":"非网页"},
          {"title":"有凭据的链接","url":"https://secret@example.com/visit","content":"非网页"}
        ]}
        """#
        let reply = try TavilySearchWire.response(Data(payload.utf8), status: 200)
        XCTAssertEqual(reply.citations.map(\.url.absoluteString), ["https://example.com/visit"])
        XCTAssertTrue(reply.promptContext.contains("开放信息"))
        XCTAssertFalse(reply.promptContext.contains("非网页"))
        XCTAssertTrue(reply.appendingSources(to: "回答").contains("](https://example.com/visit)"))
        XCTAssertThrowsError(try TavilySearchWire.response(Data(), status: 401))
    }
}
