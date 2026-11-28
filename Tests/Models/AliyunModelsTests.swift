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
        let qwen = try body("qwen3.7-plus", effort: .low)
        XCTAssertEqual(qwen["thinking_budget"] as? Int, 2_048)
        XCTAssertEqual(qwen["enable_thinking"] as? Bool, true)
        XCTAssertEqual(qwen["stream"] as? Bool, true)
        XCTAssertNil(qwen["reasoning_effort"])

        let kimi = try body("kimi-k3", effort: .max)
        XCTAssertEqual(kimi["reasoning_effort"] as? String, "max")
        XCTAssertNil(kimi["thinking_budget"])
        XCTAssertThrowsError(try body("deepseek-v4.1-flash", effort: .medium))
    }

    func testConversationChoicesRoundTripIndependentlyAndDoNotChangeRotation() throws {
        let first = ModelConversation.task(UUID()), second = ModelConversation.task(UUID())
        let daily = ModelConversation.dailySummary("2026-11-27")
        let gpt = ConversationModelSelection(GPTModel.id, gptModelID: "gpt-6.2-sol", reasoningEffort: .high)
        var rotation = ConversationModelSelection()
        rotation.rotationReasoningEffort = .low
        var settings = ModelSettingsData(configurations: [], bindings: [:])
        settings.installAliyunModelRotation(on: 100)
        settings.select(gpt, for: first)
        settings.select(rotation, for: daily)
        var loaded = try JSONDecoder().decode(ModelSettingsData.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(loaded.selection(for: first), gpt)
        XCTAssertEqual(loaded.selection(for: daily), rotation)
        XCTAssertNil(loaded.selection(for: daily)?.providerID)
        XCTAssertNil(loaded.selection(for: second))
        XCTAssertEqual(loaded.aliyunRotation?.rotatingModelID(on: 101), AliyunModels.models[1].id)
        loaded.select(nil, for: first)
        XCTAssertNil(loaded.selection(for: first))
        XCTAssertEqual(loaded.selection(for: daily), rotation)
    }

    func testImageMessagesEncodeJPEGPartsForSelectedModel() throws {
        let config = try XCTUnwrap(AliyunModels.configurations.first { $0.id == AliyunModels.legacyDefaultID })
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
        XCTAssertEqual(AliyunModels.models.map(\.title), ["Qwen4-Max", "Qwen3.8-Max", "Qwen3.8-Flash", "Kimi", "Qwen3.7-Plus", "Qwen3.7-Max", "Qwen3.7-Flash", "DeepSeek"])
        let first = AliyunModels.configurations, second = AliyunModels.configurations
        XCTAssertEqual(first.map(\.id), second.map(\.id))
        XCTAssertEqual(first.map(\.fingerprint), second.map(\.fingerprint))
        XCTAssertEqual(Set(first.map(\.id)).count, 8)
        XCTAssertEqual(AliyunModels.models.filter(\.directSupply).map(\.title), ["Kimi", "DeepSeek"])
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
        let startDay = 10_000
        XCTAssertTrue(original.installAliyunModelRotation(on: startDay))
        XCTAssertEqual(original.configurations, legacy)
        XCTAssertNil(original.bindings[ModelPurpose.dialogue.binding])
        XCTAssertNil(original.bindings[ModelPurpose.summary.binding])
        XCTAssertEqual(original.aliyunRotation?.modelID(for: .dialogue, on: startDay), AliyunModels.models[0].id)
        XCTAssertEqual(original.aliyunRotation?.modelID(for: .summary, on: startDay), AliyunModels.models[0].id)
        XCTAssertEqual(original.bindings[ModelPurpose.recordingSummary.binding], legacy.last!.id)
        XCTAssertEqual(original.grants, ["recordingSummary": "preserve"])

        var restored = try JSONDecoder().decode(ModelSettingsData.self, from: JSONEncoder().encode(original))
        XCTAssertFalse(restored.installAliyunModelRotation(on: startDay + 1))
        XCTAssertEqual(restored.bindings, original.bindings)
        XCTAssertEqual(restored.aliyunRotation?.modelID(for: .dialogue, on: startDay + 1), AliyunModels.models[1].id)
    }

    func testRotationUsesListOrderAndLocalMidnightAcrossDaylightSaving() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let formatter = ISO8601DateFormatter()
        func day(_ timestamp: String) throws -> Int {
            AliyunModelRotation.localDay(at: try XCTUnwrap(formatter.date(from: timestamp)), timeZone: zone)
        }
        let start = try day("2026-03-08T05:00:00Z")
        XCTAssertEqual(try day("2026-03-09T03:59:59Z"), start)
        XCTAssertEqual(try day("2026-03-09T04:00:00Z"), start + 1)

        let rotation = AliyunModelRotation(startDay: start)
        let textPurposes = ModelPurpose.allCases.filter(AliyunModels.usesDailyRotation)
        XCTAssertEqual(Set(textPurposes), [.dialogue, .search, .summary, .recordingSummary, .routePlanning])
        for purpose in textPurposes {
            let ids = (0...AliyunModels.models.count).map { rotation.modelID(for: purpose, on: start + $0) }
            XCTAssertEqual(ids, AliyunModels.models.map(\.id) + [AliyunModels.models[0].id])
        }
    }

    func testPreviousManualSelectionAndOverridesExpireAtNextLocalDay() throws {
        let day = 10_000
        let models = AliyunModels.models
        var settings = ModelSettingsData(configurations: [], bindings: [
            ModelPurpose.dialogue.binding: models[3].id,
            ModelPurpose.summary.binding: AliyunModels.legacyDefaultID
        ], aliyunTaskModelsVersion: 1)
        XCTAssertTrue(settings.installAliyunModelRotation(on: day))
        XCTAssertEqual(settings.aliyunRotation?.manualID(for: .dialogue, on: day), models[3].id)
        XCTAssertNil(settings.aliyunRotation?.manualID(for: .summary, on: day))

        settings.aliyunRotation?.select(models[6].id, for: .summary, on: day)
        let restored = try JSONDecoder().decode(ModelSettingsData.self, from: JSONEncoder().encode(settings))
        var rotation = try XCTUnwrap(restored.aliyunRotation)
        XCTAssertEqual(rotation.modelID(for: .search, on: day), models[3].id)
        XCTAssertEqual(rotation.modelID(for: .recordingSummary, on: day), models[3].id)
        XCTAssertEqual(rotation.modelID(for: .summary, on: day), models[6].id)
        XCTAssertEqual(rotation.modelID(for: .dialogue, on: day + 1), models[1].id)
        XCTAssertEqual(rotation.modelID(for: .summary, on: day + 1), models[1].id)

        rotation.select(models[4].id, for: .recordingSummary, on: day + 1)
        XCTAssertEqual(rotation.modelID(for: .dialogue, on: day + 1), models[4].id)
        XCTAssertEqual(rotation.modelID(for: .summary, on: day + 1), models[1].id)
        rotation.select(nil, for: .dialogue, on: day + 1)
        XCTAssertEqual(rotation.modelID(for: .recordingSummary, on: day + 1), models[1].id)
    }

    func testBuiltinKeyRejectsChangedDestinationAndModelBeforeReadingCredential() {
        var config = AliyunModels.configurations[0]
        config.baseURL = "https://example.com/v1"
        XCTAssertThrowsError(try AliyunModels.key(for: config)) { error in
            XCTAssertEqual(error.localizedDescription, "阿里云内置模型配置不匹配，请重新选择模型")
        }
        config = AliyunModels.configurations[0]
        config.modelID = "another-model"
        XCTAssertThrowsError(try AliyunModels.key(for: config))
        config.id = UUID()
        XCTAssertNil(try AliyunModels.key(for: config))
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
