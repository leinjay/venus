import XCTest
@testable import VenusModelCore

final class GPTModelTests: XCTestCase {
    func testGPTStaysSelectedAcrossDaysWhileAliyunOverridesExpire() throws {
        let day = 10_000
        var settings = ModelSettingsData(configurations: [], bindings: [:])
        settings.installAliyunModelRotation(on: day)
        settings.selectTextModel(AliyunModels.models[5].id, for: .summary, on: day)
        settings.selectTextModel(GPTModel.id, for: .dialogue, on: day)

        var restored = try JSONDecoder().decode(ModelSettingsData.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(restored.textModelID(for: .summary, on: day), AliyunModels.models[5].id)
        XCTAssertEqual(restored.textModelID(for: .summary, on: day + 1), AliyunModels.models[1].id)
        for purpose in [ModelPurpose.dialogue, .search, .recordingSummary] {
            XCTAssertEqual(restored.manualTextModelID(for: purpose, on: day + 1), GPTModel.id)
            XCTAssertEqual(restored.textModelID(for: purpose, on: day + 1), GPTModel.id)
        }

        XCTAssertTrue(restored.selectTextModel(nil, for: .dialogue, on: day + 1))
        XCTAssertNil(restored.manualTextModelID(for: .dialogue, on: day + 1))
        XCTAssertEqual(restored.textModelID(for: .recordingSummary, on: day + 1), AliyunModels.models[1].id)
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
        let limits = try XCTUnwrap(GPTRateLimits(json: #"{"x-ratelimit-remaining-requests":"0","x-ratelimit-limit-requests":"60","x-ratelimit-remaining-tokens":"invalid"}"#,
                                               modelID: "test-model"))
        XCTAssertEqual(limits.remainingRequests, 0)
        XCTAssertEqual(limits.requestLimit, 60)
        XCTAssertNil(limits.remainingTokens)
        XCTAssertNil(GPTRateLimits(json: "{}", modelID: "test-model"))
    }
}
