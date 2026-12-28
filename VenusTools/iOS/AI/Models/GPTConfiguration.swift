import Foundation

enum GPTModel {
    static let id = UUID(uuidString: "00000000-0000-4000-8000-000000000301")!
    static let baseURL = "https://api.openai.com/v1"
    static let testModelID = "gpt-6.2-sol"
    static let configuration: ModelConfiguration = {
        var config = ModelConfiguration()
        config.id = id
        config.name = "GPT 对话"
        config.execution = .thirdParty
        config.adapter = .openAI
        config.provider = "OpenAI"
        config.modelID = testModelID
        config.baseURL = baseURL
        config.requiresKey = true
        config.timeoutSeconds = 120
        config.generation.stream = true
        config.generation.tokenField = "max_completion_tokens"
        return config
    }()

    static func defaultModel(in available: [String]) -> String? {
        available.contains(testModelID) ? testModelID : available.first
    }

    static func permitsManagedModel(_ id: String) -> Bool {
        id.range(of: #"\Agpt-6(?:[.-][a-zA-Z0-9._:-]+)?\z"#, options: .regularExpression) != nil
            && id.count <= 128 && !id.lowercased().hasPrefix("gpt-6.2-astra")
    }

    static func conversationModels(from data: Data, now: Date = .now) throws -> [String] {
        struct ModelList: Decodable {
            struct Entry: Decodable {
                let id: String
                let shutdownDate: String?
            }
            let data: [Entry]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let today = now.ISO8601Format(.iso8601.year().month().day().dateSeparator(.dash))
        let models = try decoder.decode(ModelList.self, from: data).data.filter { entry in
            (entry.shutdownDate.map { $0 > today } ?? true) && permitsConversation(entry.id)
        }
        return Set(models.map(\.id)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func permitsConversation(_ model: String) -> Bool {
        let base = baseModelID(model)
        guard !base.lowercased().hasPrefix("gpt-6.2-astra"),
              model.count <= 200, model.range(of: "^[A-Za-z0-9._:-]+$", options: .regularExpression) != nil,
              base.range(of: #"^gpt-[0-9]+(?:\.[0-9]+)*(?:-[A-Za-z0-9._-]+)?$"#, options: .regularExpression) != nil,
              let major = Int(base.dropFirst("gpt-".count).prefix(while: { $0.isNumber })), major >= 6 else {
            return false
        }
        let specializations = ["audio", "realtime", "transcribe", "instruct", "search", "cyber", "health", "research"]
        let segments = base.split(separator: "-")
        return !specializations.contains { tag in segments.contains(Substring(tag)) }
    }

    private static func baseModelID(_ model: String) -> String {
        guard model.hasPrefix("ft:") else { return model }
        return model.split(separator: ":").dropFirst().first.map(String.init) ?? model
    }

    static func usesResponses(_ model: String) -> Bool {
        let segments = baseModelID(model).split(separator: "-")
        return segments.contains("pro") || segments.contains("codex")
    }

    static func reasoningEfforts(for modelID: String) -> [ModelReasoningEffort] {
        let model = baseModelID(modelID)
        let basic: [ModelReasoningEffort] = [.low, .medium, .high]
        let extended = basic + [.xhigh]
        if model.contains("-chat-") { return [] }
        if model.hasPrefix("gpt-6") || model.hasPrefix("gpt-5.6") {
            let choices = extended + [.max]
            if ["gpt-6.3-astra", "gpt-6.2-sol", "gpt-6-astra", "gpt-6.1-sol", "gpt-6-sol"]
                .contains(where: { model.hasPrefix($0) }) { return choices }
            return [.none] + choices
        }
        if model.hasPrefix("gpt-5-pro") { return [.high] }
        if model.contains("-pro") { return [.medium, .high, .xhigh] }
        if model.contains("-codex") { return extended }
        if ["gpt-5.5", "gpt-5.4", "gpt-5.2"].contains(where: { model.hasPrefix($0) }) { return [.none] + extended }
        if model.hasPrefix("gpt-5.1") { return [.none] + basic }
        if model == "gpt-5" || model.hasPrefix("gpt-5-") { return [.minimal] + basic }
        return []
    }

    static func tokenField(for model: String) -> String {
        baseModelID(model).hasPrefix("gpt-3.5") ? "max_tokens" : "max_completion_tokens"
    }

    static func instructionRole(for model: String) -> String {
        let base = baseModelID(model)
        return base.hasPrefix("gpt-3.5") || base.hasPrefix("gpt-4") ? "system" : "developer"
    }
}

enum ModelReasoningEffort: String, Codable, CaseIterable, Identifiable {
    case none, minimal, low, medium, high, xhigh, max

    var id: String { rawValue }
    var title: String {
        switch self {
        case .none: return "关闭推理"
        case .minimal: return "最低"
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        case .xhigh: return "很高"
        case .max: return "最高"
        }
    }
}

struct GPTRequestOptions: Equatable {
    var modelID: String
    var reasoningEffort: ModelReasoningEffort?
    var fast: Bool?
    var stream: Bool
    var maxCompletionTokens: Int?
    var timeoutSeconds: Int

    init(_ config: ModelConfiguration) {
        modelID = config.modelID
        reasoningEffort = config.generation.reasoningEffort
        fast = config.generation.fast
        stream = config.generation.stream
        maxCompletionTokens = config.generation.maxTokens
        timeoutSeconds = config.timeoutSeconds
    }

    func applying(to config: ModelConfiguration) -> ModelConfiguration {
        var updated = config
        updated.modelID = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        updated.generation.tokenField = GPTModel.tokenField(for: updated.modelID)
        updated.generation.reasoningEffort = reasoningEffort
        updated.generation.fast = fast
        updated.generation.stream = stream
        updated.generation.maxTokens = maxCompletionTokens
        updated.timeoutSeconds = timeoutSeconds
        return updated
    }
}

enum GPTProxyRegion: String, Codable, CaseIterable, Identifiable, Sendable {
    case japan = "JP"
    case unitedStates = "US"
    case singapore = "SG"
    case germany = "DE"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .japan: return "日本"
        case .unitedStates: return "美国"
        case .singapore: return "新加坡"
        case .germany: return "德国"
        }
    }
}

struct GPTProxySettings: Codable, Equatable {
    var regions = Set(GPTProxyRegion.allCases)
    var customSubscriptionRef: String?

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        regions = try container.decodeIfPresent(Set<GPTProxyRegion>.self, forKey: .regions) ?? Set(GPTProxyRegion.allCases)
        if legacy.contains(.source), regions == [.japan, .unitedStates, .singapore] {
            regions.insert(.germany)
        }
        customSubscriptionRef = try container.decodeIfPresent(String.self, forKey: .customSubscriptionRef)
    }

    private enum LegacyKeys: String, CodingKey { case source }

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

struct GPTProxyRoute: Equatable, Sendable {
    let subscription: String
    let regions: Set<GPTProxyRegion>

    var regionCodes: String { regions.map(\.rawValue).sorted().joined(separator: ",") }
}

struct GPTProxySnapshot: Decodable, Sendable {
    struct Node: Decodable, Identifiable, Sendable {
        let name: String
        let region: GPTProxyRegion
        let latencyMS: Int64?
        var id: String { name }
    }

    let active: String
    let nodes: [Node]
    let checkedAt: Date

    var activeNode: Node? { nodes.first { $0.name == active && $0.latencyMS != nil } }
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
    let requestResetAt: Date?
    let tokenResetAt: Date?
    let projectTokenResetAt: Date?

    init?(json: String, modelID: String, date: Date = .now) {
        guard let headers = try? JSONDecoder().decode([String: String].self, from: Data(json.utf8)) else { return nil }
        func count(_ name: String) -> Int? {
            guard let header = headers["x-ratelimit-" + name], let count = Int(header), count >= 0 else { return nil }
            return count
        }
        func reset(_ unit: String) -> Date? {
            guard let value = headers["x-ratelimit-reset-" + unit], let delay = Self.resetDelay(value) else { return nil }
            return date.addingTimeInterval(delay)
        }
        self.modelID = modelID
        updatedAt = date
        requestLimit = count("limit-requests")
        remainingRequests = count("remaining-requests")
        tokenLimit = count("limit-tokens")
        remainingTokens = count("remaining-tokens")
        projectTokenLimit = count("limit-project-tokens")
        remainingProjectTokens = count("remaining-project-tokens")
        requestResetAt = reset("requests")
        tokenResetAt = reset("tokens")
        projectTokenResetAt = reset("project-tokens")
        guard [requestLimit, remainingRequests, tokenLimit, remainingTokens, projectTokenLimit, remainingProjectTokens]
            .contains(where: { $0 != nil }) else { return nil }
    }

    private static func resetDelay(_ text: String) -> TimeInterval? {
        let units: [String: Double] = ["d": 86400, "h": 3600, "m": 60, "s": 1, "ms": 0.001, "us": 0.000001, "µs": 0.000001, "ns": 0.000000001]
        let regex = #/([0-9]+(?:\.[0-9]+)?)(ms|us|µs|ns|d|h|m|s)/#
        var rest = text[...]
        var seconds: TimeInterval = 0
        while let match = rest.prefixMatch(of: regex),
              let amount = Double(match.1), let multiplier = units[String(match.2)] {
            seconds += amount * multiplier
            rest = rest[match.range.upperBound...]
        }
        return !text.isEmpty && rest.isEmpty && seconds.isFinite ? seconds : nil
    }
}
