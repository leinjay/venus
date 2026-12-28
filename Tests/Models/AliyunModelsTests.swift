import XCTest
@testable import VenusModelCore

final class AliyunModelsTests: XCTestCase {
    func testReasoningParametersFollowEachAliyunModelsWireFormat() throws {
        func body(_ code: String, effort: ModelReasoningEffort) throws -> [String: Any] {
            let model = try XCTUnwrap(AliyunModels.models.first { $0.code == code })
            let config = AliyunModels.configuration(for: model, options: .init(stream: false), effort: effort)
            let request = try ModelWire.request(config, key: "test-key", system: "系统", prompt: "问题")
            return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        }
        for code in ["qwen4-max", "qwen4-35b-a3b"] {
            let qwen = try body(code, effort: .low)
            XCTAssertEqual(qwen["enable_thinking"] as? Bool, true)
            XCTAssertEqual(qwen["stream"] as? Bool, true)
            XCTAssertEqual(qwen["reasoning_effort"] as? String, "low")
            XCTAssertNil(qwen["thinking_budget"])
        }
        let kimi = try body("kimi-k3.1-pro", effort: .medium)
        XCTAssertEqual(kimi["reasoning_effort"] as? String, "medium")
        XCTAssertEqual(try body("kimi-k3.1-pro", effort: .none)["enable_thinking"] as? Bool, false)
        let glm = try body("glm-5.4", effort: .max)
        XCTAssertEqual(glm["reasoning_effort"] as? String, "max")
        XCTAssertThrowsError(try body("glm-5.4", effort: .none))
        XCTAssertThrowsError(try body("glm-5.4", effort: .medium))
    }

    func testBailianWebSearchUsesResponsesForTheSelectedBuiltInModel() throws {
        let code = "qwen4-max"
        let model = try XCTUnwrap(AliyunModels.models.first { $0.code == code })
        var config = AliyunModels.configuration(for: model, options: .init(maxTokens: 750), effort: .low)
        config.baseURL = "https://workspace.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
        XCTAssertTrue(ModelWire.supportsAliyunWebSearch(config))
        XCTAssertFalse(ModelWire.supportsWebSearch(config))
        let request = try ModelWire.request(config, key: "test-key", system: "搜索规则", prompt: "查询文字", webSearch: true)
        XCTAssertEqual(request.url?.absoluteString, config.baseURL + "/responses")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, code)
        XCTAssertEqual(body["tools"] as? [[String: String]], [["type": "web_search"]])
        XCTAssertEqual(body["tool_choice"] as? String, "required")
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["reasoning"] as? [String: String], ["effort": "low"])
        XCTAssertEqual(body["max_output_tokens"] as? Int, 750)
        XCTAssertNil(body["reasoning_effort"])
        XCTAssertNil(body["enable_search"])
        XCTAssertNil(body["messages"])
        let messages = try XCTUnwrap(body["input"] as? [[String: Any]])
        XCTAssertEqual(messages.first?["content"] as? [[String: String]], [["type": "input_text", "text": "查询文字"]])

        let ordinary = try ModelWire.request(config, key: "test-key", system: "系统", prompt: "文字")
        let ordinaryBody = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(ordinary.httpBody)) as? [String: Any])
        XCTAssertEqual(ordinary.url?.absoluteString, config.baseURL + "/chat/completions")
        XCTAssertNil(ordinaryBody["tools"])
        XCTAssertNil(ordinaryBody["enable_search"])
    }

    func testBailianWebSearchRequiresADocumentedModelAndEndpoint() throws {
        let config = try XCTUnwrap(AliyunModels.configurations.first { $0.modelID == "qwen4-max" })
        var unavailable = config
        for address in [
            "https://dashscope.aliyuncs.com.evil.test/compatible-mode/v1",
            "https://workspace.ap-southeast-1.maas.aliyuncs.com/compatible-mode/v1",
            "https://workspace.cn-beijing.maas.aliyuncs.com/v1",
            "https://workspace.cn-beijing.maas.aliyuncs.com:8443/compatible-mode/v1",
            "https://workspace.cn-beijing.maas.aliyuncs.com/compatible-mode/v1?extra=1"
        ] {
            unavailable.baseURL = address
            XCTAssertFalse(ModelWire.supportsAliyunWebSearch(unavailable), address)
        }
        unavailable = config
        unavailable.id = UUID()
        XCTAssertFalse(ModelWire.supportsAliyunWebSearch(unavailable))
        unavailable = config
        unavailable.modelID = "qwen4-35b-a3b"
        XCTAssertFalse(ModelWire.supportsAliyunWebSearch(unavailable))
        let kimi = try XCTUnwrap(AliyunModels.configurations.first { $0.modelID == "kimi-k3.1-pro" })
        XCTAssertThrowsError(try ModelWire.request(kimi, key: "test-key", system: "系统", prompt: "文字", webSearch: true))
    }

    func testBailianWebReplyUsesOnlyValidToolSources() throws {
        let searchCall: [String: Any] = [
            "type": "web_search_call", "status": "completed",
            "action": ["type": "search", "sources": [
                ["type": "url", "url": "https://example.com/article"],
                ["type": "url", "url": "https://example.com/article"],
                ["type": "url", "url": "https://another.example/news", "title": " 新闻　报道 "],
                ["type": "url", "url": "file:///private"],
                ["type": "url", "url": "https://user:password@example.com"]
            ]]
        ]
        let message: [String: Any] = ["type": "message", "role": "assistant", "content": [[
            "type": "output_text", "text": "网页摘要",
            "annotations": [["type": "url_citation", "url": "https://annotation.example"]]
        ]]]
        let reply = try ModelWire.webReply(["status": "completed", "output": [searchCall, message]], aliyun: true)
        XCTAssertEqual(reply.text, "网页摘要")
        XCTAssertEqual(reply.citations.map(\.url.absoluteString), ["https://example.com/article", "https://another.example/news"])
        XCTAssertEqual(reply.citations.map(\.title), ["example.com", "新闻 报道"])
        let emptyCall = ["type": "web_search_call", "status": "completed"]
        XCTAssertThrowsError(try ModelWire.webReply(["status": "completed", "output": [emptyCall, message]], aliyun: true))
        XCTAssertThrowsError(try ModelWire.webReply(["status": "incomplete", "output": [searchCall, message]], aliyun: true))
    }

    func testBailianStreamSurvivesSparseTerminalResponse() throws {
        let items = [
            #"{"type":"response.output_item.done","item":{"type":"web_search_call","status":"completed","action":{"type":"search","sources":[{"type":"url","url":"https://example.com/news"}]}}}"#,
            #"{"type":"response.output_text.delta","delta":"搜索摘要"}"#,
            #"{"type":"response.completed","response":{"status":"completed","usage":{"input_tokens":45,"output_tokens":5,"total_tokens":50}}}"#
        ]
        var decoder = ModelStreamDecoder(adapter: .openAI, responses: true, webSearch: true, aliyunWebSearch: true)
        for byte in items.map({ "data: " + $0 + "\n\n" }).joined().utf8 { _ = try decoder.append(byte) }
        XCTAssertEqual(try decoder.finish(), "搜索摘要")
        XCTAssertEqual(decoder.webReply?.text, "搜索摘要")
        XCTAssertEqual(decoder.webReply?.citations.map(\.url.absoluteString), ["https://example.com/news"])
        XCTAssertEqual(decoder.usage, ModelTokenUsage(input: 45, output: 5, total: 50))
    }

    func testConversationChoicesRoundTripIndependentlyAndDoNotChangeDefault() throws {
        let first = ModelConversation.task(UUID()), second = ModelConversation.task(UUID())
        let daily = ModelConversation.dailySummary("2026-11-27")
        let choice = ConversationModelSelection(AliyunModels.models[2].id, reasoningEffort: .high)
        var preference = ConversationModelSelection()
        preference.defaultReasoningEffort = .low
        var settings = ModelSettingsData(configurations: [], bindings: [:])
        settings.installFixedTextModels()
        settings.select(choice, for: first)
        settings.select(preference, for: daily)
        var loaded = try JSONDecoder().decode(ModelSettingsData.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(loaded.selection(for: first), choice)
        XCTAssertEqual(loaded.selection(for: daily), preference)
        XCTAssertNil(loaded.selection(for: daily)?.providerID)
        XCTAssertNil(loaded.selection(for: second))
        XCTAssertEqual(loaded.textModelID(for: .dialogue), AliyunModels.defaultModel.id)
        loaded.select(nil, for: first)
        XCTAssertNil(loaded.selection(for: first))
        XCTAssertEqual(loaded.selection(for: daily), preference)
    }

    func testImageMessagesEncodeJPEGPartsForSelectedModel() throws {
        let config = try XCTUnwrap(AliyunModels.configurations.first { $0.modelID == "qwen4-max" })
        let jpeg = Data([0xff, 0xd8, 0xff, 0xd9])
        let request = try ModelWire.request(config, key: "test-key", system: "规则", prompt: "看看这张图片",
                                            imageJPEGs: [jpeg])
        let body = try XCTUnwrap(try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(body["model"] as? String, config.modelID)
        XCTAssertEqual(messages.first?["content"] as? String, "规则")
        let parts = try XCTUnwrap(messages.last?["content"] as? [[String: Any]])
        XCTAssertEqual(parts.map { $0["type"] as? String }, ["text", "image_url"])
        XCTAssertEqual(parts.first?["text"] as? String, "看看这张图片")
        XCTAssertEqual((parts.last?["image_url"] as? [String: String])?["url"],
                       "data:image/jpeg;base64," + jpeg.base64EncodedString())
    }

    func testCatalogMatchesRequestedOrderAndCreatesStableUsableConfigurations() throws {
        XCTAssertEqual(AliyunModels.models.map(\.title), ["GLM-5.4", "Qwen4-Max", "Kimi-K3.1-Pro", "Qwen4-35B-A3B"])
        XCTAssertEqual(AliyunModels.models.map(\.code), ["glm-5.4", "qwen4-max", "kimi-k3.1-pro", "qwen4-35b-a3b"])
        XCTAssertEqual(AliyunModels.models.first { $0.code == "qwen4-max" }?.id, UUID(uuidString: "00000000-0000-4000-8000-000000000201"))
        let first = AliyunModels.configurations, second = AliyunModels.configurations
        XCTAssertEqual(first.map(\.id), second.map(\.id))
        XCTAssertEqual(first.map(\.fingerprint), second.map(\.fingerprint))
        XCTAssertEqual(Set(first.map(\.id)).count, 4)
        XCTAssertEqual(AliyunModels.models.filter(\.directSupply).map(\.title), ["GLM-5.4", "Kimi-K3.1-Pro"])
        for config in first {
            try ModelValidation.validate(config, among: first)
            XCTAssertTrue(ModelPurpose.dialogue.accepts(config))
            XCTAssertTrue(ModelPurpose.summary.accepts(config))
            XCTAssertNil(config.credentialRef)
            let request = try ModelWire.request(config, key: "test-key", system: "系统", prompt: "文字")
            XCTAssertEqual(request.url?.path, "/compatible-mode/v1/chat/completions")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
            XCTAssertEqual(body["model"] as? String, config.modelID)
            XCTAssertEqual((body["stream_options"] as? [String: Bool])?["include_usage"], true)
            if config.modelID.hasPrefix("qwen") { XCTAssertEqual(body["enable_thinking"] as? Bool, false) }
            else { XCTAssertNil(body["enable_thinking"]) }
        }
    }

    func testOldSettingsMigrateOnceWithoutChangingOtherPurposesOrCredentials() throws {
        let legacy = ModelConfiguration.defaults()
        var original = ModelSettingsData(configurations: legacy, bindings: [
            ModelPurpose.dialogue.binding: legacy.last!.id,
            ModelPurpose.summary.binding: legacy.last!.id,
            ModelPurpose.recordingSummary.binding: legacy.last!.id
        ], grants: ["dialogue": "old", "summary": "old", "search": "old", "recordingSummary": "preserve"])
        // Decode the actual old schema, which has no migration version field.
        let bytes = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        object.removeValue(forKey: "aliyunTaskModelsVersion")
        original = try JSONDecoder().decode(ModelSettingsData.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertTrue(original.installFixedTextModels())
        XCTAssertEqual(original.configurations, legacy)
        XCTAssertNil(original.bindings[ModelPurpose.dialogue.binding])
        XCTAssertNil(original.bindings[ModelPurpose.summary.binding])
        XCTAssertEqual(original.textModelID(for: .dialogue), AliyunModels.defaultModel.id)
        XCTAssertEqual(original.textModelID(for: .summary), AliyunModels.defaultModel.id)
        XCTAssertEqual(original.bindings[ModelPurpose.recordingSummary.binding], legacy.last!.id)
        XCTAssertEqual(original.grants, ["recordingSummary": "preserve"])

        var restored = try JSONDecoder().decode(ModelSettingsData.self, from: JSONEncoder().encode(original))
        XCTAssertFalse(restored.installFixedTextModels())
        XCTAssertEqual(restored.bindings, original.bindings)
        XCTAssertEqual(restored.textModelID(for: .dialogue), AliyunModels.defaultModel.id)
    }

    func testGLMIsTheFixedDefaultForEveryTextPurpose() {
        let settings = ModelSettingsData(configurations: [], bindings: [:])
        XCTAssertEqual(AliyunModels.defaultModel.code, "glm-5.4")
        XCTAssertEqual(AliyunModels.models.first?.id, AliyunModels.defaultModel.id)
        let purposes = ModelPurpose.allCases.filter(AliyunModels.isTextPurpose)
        XCTAssertEqual(Set(purposes), [.dialogue, .search, .summary, .recordingSummary, .routePlanning])
        for purpose in purposes {
            XCTAssertEqual(AliyunModels.model(settings.textModelID(for: purpose))?.code, "glm-5.4")
        }
    }

    func testUpgradeIgnoresTemporaryOverridesAndPreservesExplicitConversationChoices() throws {
        let legacy = Data("""
        {"schema":1,"configurations":[],"bindings":{},"grants":{},"aliyunTaskModelsVersion":2,
         "aliyunRotation":{"startDay":123,"overrideDay":123,"overrides":{
            "reminders.dialogue":"00000000-0000-4000-8000-000000000201"}},
         "conversationModels":{
            "venus.assistant":{"providerID":"00000000-0000-4000-8000-000000000210"},
            "atlas.planner":{"providerID":"00000000-0000-4000-8000-000000000203","rotationReasoningEffort":"low"}}}
        """.utf8)
        var settings = try JSONDecoder().decode(ModelSettingsData.self, from: legacy)
        XCTAssertTrue(settings.installFixedTextModels())
        let saved = try JSONEncoder().encode(settings)
        XCTAssertFalse(String(decoding: saved, as: UTF8.self).contains("aliyunRotation"))
        var restored = try JSONDecoder().decode(ModelSettingsData.self, from: saved)
        XCTAssertFalse(restored.installFixedTextModels())
        XCTAssertNil(restored.manualTextModelID(for: .dialogue))
        XCTAssertEqual(restored.textModelID(for: .dialogue), AliyunModels.defaultModel.id)
        // The assistant tab keeps its own selection across upgrades.
        XCTAssertEqual(restored.selection(for: .assistant)?.providerID, AliyunModels.models[2].id)
        XCTAssertNil(restored.selection(for: .atlasPlanner)?.providerID)
        XCTAssertEqual(restored.selection(for: .atlasPlanner)?.defaultReasoningEffort, .low)
    }

    func testManualChoicesPersistUntilResetToGLM() throws {
        let models = AliyunModels.models
        var settings = ModelSettingsData(configurations: [], bindings: [:])
        settings.installFixedTextModels()
        XCTAssertTrue(settings.selectTextModel(models[3].id, for: .dialogue))
        XCTAssertTrue(settings.selectTextModel(models[2].id, for: .summary))
        var restored = try JSONDecoder().decode(ModelSettingsData.self, from: JSONEncoder().encode(settings))
        XCTAssertFalse(restored.installFixedTextModels())
        XCTAssertEqual(restored.textModelID(for: .search), models[3].id)
        XCTAssertEqual(restored.textModelID(for: .recordingSummary), models[3].id)
        XCTAssertEqual(restored.textModelID(for: .summary), models[2].id)
        XCTAssertTrue(restored.selectTextModel(nil, for: .recordingSummary))
        XCTAssertEqual(restored.textModelID(for: .dialogue), AliyunModels.defaultModel.id)
        XCTAssertEqual(restored.textModelID(for: .summary), models[2].id)
        XCTAssertFalse(restored.selectTextModel(models[2].id, for: .transcription))
    }

    func testAliyunKeyAndEndpointValidation() throws {
        XCTAssertEqual(try AliyunModels.validatedKey("  test-key\n"), "test-key")
        for key in ["", " \n", "two keys", "bad\nheader", "bad\u{0}key", String(repeating: "x", count: 4097)] {
            XCTAssertThrowsError(try AliyunModels.validatedKey(key))
        }
        let address = "https://ws-test.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
        XCTAssertEqual(AliyunModels.compatibleURL(address + "/")?.absoluteString, address)
        for invalid in [
            "", "http://dashscope.aliyuncs.com/compatible-mode/v1",
            "https://dashscope.aliyuncs.com.evil.test/compatible-mode/v1",
            "https://unrelated.aliyuncs.com/compatible-mode/v1",
            "https://user:pass@dashscope.aliyuncs.com/compatible-mode/v1",
            "https://dashscope.aliyuncs.com:8443/compatible-mode/v1",
            address + "?key=secret", address + "#fragment", address + "/chat/completions"
        ] {
            XCTAssertNil(AliyunModels.compatibleURL(invalid), invalid)
        }
    }

    func testKeyOnlyAccountUsesSharedBeijingEndpointAndKeepsExistingWorkspaceBindings() throws {
        let account = AliyunModels.Account()
        let model = AliyunModels.defaultModel
        let config = AliyunModels.configuration(for: model, account: account)
        let base = "https://dashscope.aliyuncs.com/compatible-mode/v1"
        XCTAssertEqual(config.baseURL, base)
        let chat = try ModelWire.request(config, key: "test-key", system: "规则", prompt: "问题")
        XCTAssertFalse(ModelWire.supportsAliyunWebSearch(config))
        let qwen = try XCTUnwrap(AliyunModels.models.first { $0.code == "qwen4-max" })
        let searchConfig = AliyunModels.configuration(for: qwen, account: account)
        let search = try ModelWire.request(searchConfig, key: "test-key", system: "规则", prompt: "问题", webSearch: true)
        XCTAssertEqual(chat.url?.absoluteString, base + "/chat/completions")
        XCTAssertEqual(search.url?.absoluteString, base + "/responses")

        let workspace = "https://ws-test.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
        let oldID = UUID()
        let previous = try JSONEncoder().encode(["baseURL": workspace, "credentialID": oldID.uuidString])
        let restored = try JSONDecoder().decode(AliyunModels.Account.self, from: previous)
        XCTAssertEqual(restored.keychainReference, "aliyun.\(oldID.uuidString).\(workspace)")
        XCTAssertEqual(AliyunModels.configuration(for: model, account: restored).baseURL, workspace)
        XCTAssertThrowsError(try AliyunModels.validateDestination(config, account: restored))
    }

    func testAliyunAccountRoundTripAndKeyReplacementPreserveModelSelection() throws {
        let model = AliyunModels.models[0]
        let conversation = ModelConversation.task(UUID())
        var settings = ModelSettingsData(configurations: [], bindings: [:])
        settings.select(ConversationModelSelection(model.id), for: conversation)
        let legacy = try JSONDecoder().decode(ModelSettingsData.self, from: JSONEncoder().encode(settings))
        XCTAssertNil(legacy.aliyunAccount)
        let account = AliyunModels.Account()
        settings.aliyunAccount = account
        let bytes = try JSONEncoder().encode(settings)
        let restored = try JSONDecoder().decode(ModelSettingsData.self, from: bytes)
        XCTAssertEqual(restored.aliyunAccount, account)
        XCTAssertEqual(restored.selection(for: conversation), legacy.selection(for: conversation))
        let config = AliyunModels.configuration(for: model, account: restored.aliyunAccount)
        XCTAssertEqual(config.baseURL, AliyunModels.defaultBaseURL)
        XCTAssertEqual(config.credentialRef, account.credentialID.uuidString)
        try AliyunModels.validateDestination(config, account: account)
        let replacement = AliyunModels.Account()
        XCTAssertNotEqual(replacement.keychainReference, account.keychainReference)
        XCTAssertNotEqual(config.fingerprint, AliyunModels.configuration(for: model, account: replacement).fingerprint)
        XCTAssertThrowsError(try AliyunModels.validateDestination(config, account: replacement))
        XCTAssertThrowsError(try AliyunModels.validateDestination(config, account: nil))
    }

    func testManagedGPTAndAddedDomesticSelectionsSurviveSettingsRoundTrip() throws {
        let conversation = ModelConversation.task(UUID())
        var settings = ModelSettingsData(configurations: [], bindings: [:])
        settings.managedGPT = ManagedGPT(owner: "U000001", models: ["gpt-6.2-sol"], defaultModel: "gpt-6.2-sol")
        let gpt = ConversationModelSelection(GPTModel.id, gptModelID: "gpt-6.2-sol", reasoningEffort: .high)
        settings.select(gpt, for: conversation)
        XCTAssertEqual(settings.selection(for: conversation), gpt)

        settings.managedDomesticModels = ["custom-domestic-model"]
        settings.managedDomesticOwner = "U000001"
        let domestic = ConversationModelSelection(AliyunModels.managedID("custom-domestic-model"))
        settings.select(domestic, for: conversation)
        let restored = try JSONDecoder().decode(ModelSettingsData.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored.selection(for: conversation), domestic)
        XCTAssertEqual(restored.managedDomesticOwner, "U000001")
    }

    func testManagedDomesticTextBuildsKeylessProviderBody() throws {
        let config = AliyunModels.configuration(for: AliyunModels.defaultModel)
        let request = try ModelWire.request(config, key: nil, system: "规则", prompt: "问题", managerDomestic: true)
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.url?.absoluteString, AliyunModels.defaultBaseURL + "/chat/completions")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, AliyunModels.defaultModel.code)
        XCTAssertThrowsError(try ModelWire.request(config, key: "private", system: "", prompt: "", managerDomestic: true))
        XCTAssertThrowsError(try ModelWire.request(GPTModel.configuration, key: nil, system: "", prompt: "", managerDomestic: true))
    }

    func testBuiltinKeyRejectsChangedDestinationAndModelBeforeReadingCredential() {
        let account = AliyunModels.Account()
        let original = AliyunModels.configuration(for: AliyunModels.models[0], account: account)
        var config = original
        config.baseURL = "https://other.cn-beijing.maas.aliyuncs.com/compatible-mode/v1"
        XCTAssertThrowsError(try AliyunModels.validateDestination(config, account: account)) { error in
            XCTAssertEqual(error.localizedDescription, "阿里云内置模型配置不匹配，请重新选择模型")
        }
        config = original
        config.modelID = "another-model"
        XCTAssertThrowsError(try AliyunModels.validateDestination(config, account: account))
        config = original
        config.id = UUID()
        XCTAssertThrowsError(try AliyunModels.validateDestination(config, account: account))
    }

    func testUsagePacketWithNoChoicesDoesNotPolluteStreamedReply() throws {
        let raw = """
        data: {"choices":[{"delta":{"reasoning_content":"隐藏"}}]}

        data: {"choices":[{"delta":{"content":"回答"},"finish_reason":"stop"}],"usage":null}

        data: {"choices":[],"usage":{"prompt_tokens":50,"completion_tokens":12,"total_tokens":62}}

        data: [DONE]


        """
        var decoder = ModelStreamDecoder(adapter: .openAI)
        XCTAssertEqual(decoder.phase, .waiting)
        for byte in raw.utf8 { _ = try decoder.append(byte) }
        XCTAssertEqual(try decoder.finish(), "回答")
        XCTAssertEqual(decoder.usage, ModelTokenUsage(input: 50, output: 12, total: 62))
        XCTAssertEqual(decoder.phase, .responding)
        var noUsage = ModelStreamDecoder(adapter: .openAI)
        for byte in "data: {\"choices\":[{\"delta\":{\"content\":\"回答\"}}]}\n\ndata: [DONE]\n\n".utf8 {
            _ = try noUsage.append(byte)
        }
        XCTAssertEqual(try noUsage.finish(), "回答")
        XCTAssertNil(noUsage.usage)
    }

    func testUsageHandlesMissingAndInvalidCountsWithoutInventingBalance() {
        XCTAssertNil(ModelTokenUsage.decode([:]))
        XCTAssertNil(ModelTokenUsage.decode(["usage": ["prompt_tokens": -1, "completion_tokens": 2]]))
        XCTAssertNil(ModelTokenUsage.decode(["usage": ["prompt_tokens": 9, "completion_tokens": 2, "total_tokens": 5]]))
        XCTAssertNil(ModelTokenUsage.decode(["usage": ["prompt_tokens": Int.max, "completion_tokens": 2]]))
        XCTAssertEqual(ModelTokenUsage.decode(["usage": ["prompt_tokens": 9, "completion_tokens": 2]]), ModelTokenUsage(input: 9, output: 2, total: 11))
    }

    func testFreeQuotaExhaustionIsNotReportedAsAnInvalidKey() {
        let config = AliyunModels.configurations[2]
        for json in [#"{"error":{"code":"AllocationQuota.FreeTierOnly"}}"#,
                     #"{"code":"AllocationQuota.FreeTierOnly"}"#] {
            XCTAssertThrowsError(try ModelWire.response(Data(json.utf8), config: config, status: 403)) { error in
                XCTAssertTrue(error.localizedDescription.contains("免费额度已用尽或到期"))
                XCTAssertFalse(error.localizedDescription.contains("鉴权失败"))
            }
        }
        XCTAssertThrowsError(try ModelWire.response(Data(#"{"error":{"code":"Arrearage"}}"#.utf8), config: config, status: 400)) { error in
            XCTAssertTrue(error.localizedDescription.contains("余额或额度不足"))
        }
    }

    func testReasoningSignalsActivityWithoutRevealingPrivateContent() throws {
        var decoder = ModelStreamDecoder(adapter: .openAI)
        for byte in "data: {\"choices\":[{\"delta\":{\"reasoning_content\":\"内部推理\"}}]}\n\n".utf8 {
            _ = try decoder.append(byte)
        }
        XCTAssertEqual(decoder.phase, .thinking)
        XCTAssertEqual(decoder.text, "")
        for byte in "data: {\"choices\":[{\"delta\":{\"content\":\"正文\"}}]}\n\ndata: [DONE]\n\n".utf8 {
            _ = try decoder.append(byte)
        }
        XCTAssertEqual(decoder.phase, .responding)
        XCTAssertEqual(try decoder.finish(), "正文")
    }
}
