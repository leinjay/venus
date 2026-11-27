import Foundation

enum GPTModel {
    static let id = UUID(uuidString: "00000000-0000-4000-8000-000000000301")!
    static let baseURL = "https://api.openai.com/v1"
    static let presets = ["gpt-6.2-astra", "gpt-6.2-sol", "gpt-6.1-sol"]
    static let configuration: ModelConfiguration = {
        var config = ModelConfiguration()
        config.id = id
        config.name = "GPT 对话"
        config.execution = .thirdParty
        config.adapter = .openAI
        config.provider = "OpenAI"
        config.modelID = presets[0]
        config.baseURL = baseURL
        config.requiresKey = true
        config.timeoutSeconds = 120
        config.generation.stream = true
        config.generation.tokenField = "max_completion_tokens"
        return config
    }()
}

enum GPTReasoningEffort: String, Codable, CaseIterable, Identifiable {
    case low, medium, high, xhigh

    var id: String { rawValue }
    var title: String {
        switch self {
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        case .xhigh: return "很高"
        }
    }
}

struct GPTRequestOptions: Equatable {
    var modelID: String
    var reasoningEffort: GPTReasoningEffort?
    var stream: Bool
    var maxCompletionTokens: Int?
    var timeoutSeconds: Int

    init(_ config: ModelConfiguration) {
        modelID = config.modelID
        reasoningEffort = config.generation.reasoningEffort
        stream = config.generation.stream
        maxCompletionTokens = config.generation.maxTokens
        timeoutSeconds = config.timeoutSeconds
    }

    func applying(to config: ModelConfiguration) -> ModelConfiguration {
        var updated = config
        updated.modelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.generation.reasoningEffort = reasoningEffort
        updated.generation.stream = stream
        updated.generation.maxTokens = maxCompletionTokens
        updated.timeoutSeconds = timeoutSeconds
        return updated
    }
}

enum GPTSubscriptionSource: String, Codable, CaseIterable, Identifiable {
    case bundled, custom

    var id: String { rawValue }
    var title: String { self == .bundled ? "内置订阅" : "自定义订阅" }
}

enum GPTProxyRegion: String, Codable, CaseIterable, Identifiable, Sendable {
    case japan = "JP"
    case unitedStates = "US"
    case singapore = "SG"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .japan: return "日本"
        case .unitedStates: return "美国"
        case .singapore: return "新加坡"
        }
    }
}

struct GPTProxySettings: Codable, Equatable {
    var source: GPTSubscriptionSource = .bundled
    var regions = Set(GPTProxyRegion.allCases)
    var customSubscriptionRef: String?

    static func validateSubscription(_ address: String) throws -> String {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard address.count <= 4_096,
              !address.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) }),
              let url = URLComponents(string: address), url.scheme?.lowercased() == "https",
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil, url.fragment == nil else {
            throw ModelFailure("请填写有效的 HTTPS 订阅链接")
        }
        return address
    }
}

struct GPTProxyRoute: Sendable {
    let subscription: String
    let regions: Set<GPTProxyRegion>

    var regionCodes: String { regions.map(\.rawValue).sorted().joined(separator: ",") }
}

struct GPTRateLimits: Codable, Equatable {
    let modelID: String
    let updatedAt: Date
    let requestLimit: Int?
    let remainingRequests: Int?
    let tokenLimit: Int?
    let remainingTokens: Int?
    let projectTokenLimit: Int?
    let remainingProjectTokens: Int?

    init?(json: String, modelID: String, date: Date = .now) {
        guard let headers = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)) else { return nil }
        func count(_ name: String) -> Int? {
            guard let header = headers["x-ratelimit-" + name], let count = Int(header), count >= 0 else { return nil }
            return count
        }
        self.modelID = modelID
        updatedAt = date
        requestLimit = count("limit-requests")
        remainingRequests = count("remaining-requests")
        tokenLimit = count("limit-tokens")
        remainingTokens = count("remaining-tokens")
        projectTokenLimit = count("limit-project-tokens")
        remainingProjectTokens = count("remaining-project-tokens")
        guard [requestLimit, remainingRequests, tokenLimit, remainingTokens, projectTokenLimit, remainingProjectTokens]
            .contains(where: { $0 != nil }) else { return nil }
    }
}
