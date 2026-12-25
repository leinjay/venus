import Foundation

/// Fixed identities keep selections stable across launches and app upgrades.
enum AliyunModels {
    struct Model: Identifiable {
        let id: UUID
        let title: String
        let code: String
        var directSupply: Bool { !code.hasPrefix("qwen") }

        var reasoningEfforts: [ModelReasoningEffort] {
            switch code {
            case "qwen4-max": return [.none, .low, .high, .xhigh]
            case "qwen3.8-max", "qwen3.8-flash": return [.none, .low, .medium, .xhigh]
            case "qwen3.7-max", "qwen3.7-plus", "qwen3.7-flash": return [.none, .low, .medium, .high, .xhigh]
            case "kimi-k3": return [.none, .low, .high, .max]
            case "deepseek-v4.1-flash": return [.low, .high, .max]
            default: return []
            }
        }

        func reasoningParameters(_ effort: ModelReasoningEffort?) -> [String: Any] {
            if effort == ModelReasoningEffort.none || (effort == nil && code.hasPrefix("qwen")) {
                return ["enable_thinking": false]
            }
            guard let effort, reasoningEfforts.contains(effort) else { return [:] }
            if code.hasPrefix("qwen3.7") {
                let budget: [ModelReasoningEffort: Int] = [.low: 2048, .medium: 8192, .high: 16384, .xhigh: 32768]
                if let tokens = budget[effort] { return ["enable_thinking": true, "thinking_budget": tokens] }
            }
            return ["enable_thinking": true, "reasoning_effort": effort.rawValue]
        }
    }

    static let models: [Model] = [
        ("201", "Qwen4-Max", "qwen4-max"),
        ("202", "Qwen3.8-Max", "qwen3.8-max"),
        ("203", "Qwen3.8-Flash", "qwen3.8-flash"),
        ("204", "Kimi", "kimi-k3"),
        ("205", "Qwen3.7-Plus", "qwen3.7-plus"),
        ("206", "Qwen3.7-Max", "qwen3.7-max"),
        ("207", "Qwen3.7-Flash", "qwen3.7-flash"),
        ("208", "DeepSeek", "deepseek-v4.1-flash")
    ].map { suffix, title, code in
        Model(id: UUID(uuidString: "00000000-0000-4000-8000-000000000" + suffix)!, title: title, code: code)
    }
    static let legacyDefaultID = models[2].id
    static let consoleURL = URL(string: "https://bailian.console.aliyun.com/cn-beijing/costing-balance/free-quota")!

    static let defaultBaseURL = "https://dashscope.aliyuncs.com/compatible-mode/v1"

    /// The settings file stores only the endpoint and a new identifier for each saved key.
    struct Account: Codable, Equatable {
        let baseURL: String
        let credentialID: UUID
        let venusOwner: String?

        // Decoded accounts retain their existing Keychain binding. Newly saved keys use the shared Beijing endpoint.
        init(venusOwner: String? = nil) {
            self.venusOwner = venusOwner
            baseURL = defaultBaseURL
            credentialID = UUID()
        }

        // Bind the Keychain item to the saved host even if the settings file is edited.
        var keychainReference: String { "aliyun.\(credentialID.uuidString).\(baseURL)" }
    }

    static func compatibleURL(_ address: String) -> URL? {
        guard let url = URLComponents(string: address), url.scheme?.lowercased() == "https",
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port == nil || url.port == 443,
              ["/compatible-mode/v1", "/compatible-mode/v1/"].contains(url.percentEncodedPath),
              let host = url.host?.lowercased(),
              host.wholeMatch(of: #/(?:dashscope(?:-[a-z0-9-]+)?|[a-z0-9-]+\.[a-z0-9-]+\.maas)\.aliyuncs\.com/#) != nil else { return nil }
        return URL(string: "https://\(host)/compatible-mode/v1")
    }

    static func validatedKey(_ input: String) throws -> String {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !key.contains(where: \.isWhitespace) else { throw ModelFailure("请填写有效的阿里云 API Key") }
        try ModelValidation.validateKey(key)
        return key
    }

    static var configurations: [ModelConfiguration] {
        models.map { configuration(for: $0) }
    }
    static func configuration(for model: Model, options: AliyunRequestOptions = .init(), effort: ModelReasoningEffort? = nil,
                              account: Account? = nil) -> ModelConfiguration {
        var config = ModelConfiguration()
        config.id = model.id
        config.name = "阿里云 · " + model.title
        config.execution = .thirdParty
        config.adapter = .openAI
        config.provider = "阿里云百炼"
        config.modelID = model.code
        config.baseURL = account?.baseURL ?? defaultBaseURL
        config.credentialRef = account?.credentialID.uuidString
        config.requiresKey = true
        config.timeoutSeconds = options.timeoutSeconds
        config.generation.stream = options.stream || (model.code.hasPrefix("qwen") && effort != nil && effort != ModelReasoningEffort.none)
        config.generation.maxTokens = options.maxTokens
        config.generation.reasoningEffort = effort
        return config
    }

    static func model(_ id: UUID) -> Model? { models.first { $0.id == id } }
    static func contains(_ id: UUID) -> Bool { models.contains { $0.id == id } }
    static func usesDailyRotation(_ purpose: ModelPurpose) -> Bool {
        switch purpose {
        case .dialogue, .summary, .search, .recordingSummary, .routePlanning: return true
        case .transcription, .recordingTranscription: return false
        }
    }
    static func rotationBinding(for purpose: ModelPurpose) -> String {
        (purpose == .recordingSummary ? ModelPurpose.dialogue : purpose).binding
    }
    static func validateDestination(_ config: ModelConfiguration, account: Account?) throws {
        guard let model = model(config.id) else { throw ModelFailure("请选择阿里云内置模型") }
        let options = AliyunRequestOptions(stream: config.generation.stream, maxTokens: config.generation.maxTokens,
                                          timeoutSeconds: config.timeoutSeconds)
        let expected = configuration(for: model, options: options, effort: config.generation.reasoningEffort, account: account)
        guard expected.fingerprint == config.fingerprint else {
            throw ModelFailure("阿里云内置模型配置不匹配，请重新选择模型")
        }
    }
}

struct AliyunRequestOptions: Codable, Equatable {
    var stream = true
    var maxTokens: Int?
    var timeoutSeconds = 120
}

struct ConversationModelSelection: Codable, Equatable {
    let providerID: UUID?
    let gptModelID: String?
    var reasoningEffort: ModelReasoningEffort?
    var rotationReasoningEffort: ModelReasoningEffort?

    init(_ providerID: UUID? = nil, gptModelID: String? = nil, reasoningEffort: ModelReasoningEffort? = nil) {
        self.providerID = providerID
        self.gptModelID = gptModelID
        self.reasoningEffort = reasoningEffort
    }
}

enum ModelConversation {
    case task(UUID)
    case dailySummary(String)
    case search(UUID)
    case recordingAnalysis(UUID)
    case meeting(UUID)
    case recordingDocument(UUID)
    case atlasPlanner
    case assistant

    var storageKey: String {
        switch self {
        case .task(let id): return "task." + id.uuidString
        case .dailySummary(let day): return "summary." + day
        case .search(let id): return "search." + id.uuidString
        case .recordingAnalysis(let id): return "recording." + id.uuidString
        case .meeting(let id): return "meeting." + id.uuidString
        case .recordingDocument(let id): return "recording-document." + id.uuidString
        case .atlasPlanner: return "atlas.planner"
        case .assistant: return "venus.assistant"
        }
    }
}

struct AliyunModelRotation: Codable {
    let startDay: Int
    private var overrideDay: Int
    private var overrides: [String: UUID]

    init(startDay: Int, overrides: [String: UUID] = [:]) {
        self.startDay = startDay
        self.overrideDay = startDay
        self.overrides = overrides
    }

    static func localDay(at date: Date = .now, timeZone: TimeZone = .autoupdatingCurrent) -> Int {
        // Use the offset at this instant so the rotation changes at local midnight even across DST.
        let localSeconds = date.timeIntervalSinceReferenceDate + TimeInterval(timeZone.secondsFromGMT(for: date))
        return Int(floor(localSeconds / 86_400))
    }

    func modelID(for purpose: ModelPurpose, on day: Int) -> UUID {
        if let id = manualID(for: purpose, on: day) { return id }
        return rotatingModelID(on: day)
    }

    func rotatingModelID(on day: Int) -> UUID {
        let count = AliyunModels.models.count
        let offset = day % count - startDay % count
        return AliyunModels.models[(offset % count + count) % count].id
    }

    func manualID(for purpose: ModelPurpose, on day: Int) -> UUID? {
        guard overrideDay == day else { return nil }
        return overrides[AliyunModels.rotationBinding(for: purpose)]
    }

    mutating func select(_ id: UUID?, for purpose: ModelPurpose, on day: Int) {
        if overrideDay != day {
            overrideDay = day
            overrides.removeAll()
        }
        overrides[AliyunModels.rotationBinding(for: purpose)] = id
    }
}

struct ManagedGPT: Codable, Equatable {
    let owner: String
    let models: [String]
}

struct ModelSettingsData: Codable {
    var schema = 1
    var configurations: [ModelConfiguration]
    var bindings: [String: UUID]
    var grants: [String: String] = [:]
    var aliyunTaskModelsVersion: Int?
    var aliyunRotation: AliyunModelRotation?
    var gptProxy: GPTProxySettings?
    var managedGPT: ManagedGPT?
    var aliyunAccount: AliyunModels.Account?
    var aliyunRequestOptions: AliyunRequestOptions?
    var conversationModels: [String: ConversationModelSelection]?

    mutating func select(_ selection: ConversationModelSelection?, for conversation: ModelConversation) {
        if conversationModels == nil { conversationModels = [:] }
        conversationModels?[conversation.storageKey] = selection
    }

    func selection(for conversation: ModelConversation) -> ConversationModelSelection? {
        conversationModels?[conversation.storageKey]
    }

    @discardableResult
    mutating func removeBochaConfigurations() -> [ModelConfiguration] {
        let removed = configurations.filter(\.isBocha)
        let ids = Set(removed.map(\.id))
        guard !ids.isEmpty else { return [] }
        configurations.removeAll { ids.contains($0.id) }
        for purpose in ModelPurpose.allCases {
            if let id = bindings[purpose.binding], ids.contains(id) {
                grants.removeValue(forKey: purpose.rawValue)
            }
        }
        bindings = bindings.filter { !ids.contains($0.value) }
        conversationModels = conversationModels?.filter { $0.value.providerID.map { !ids.contains($0) } ?? true }
        return removed
    }

    func textModelID(for purpose: ModelPurpose, on day: Int) -> UUID? {
        manualTextModelID(for: purpose, on: day) ?? aliyunRotation?.modelID(for: purpose, on: day)
    }

    func manualTextModelID(for purpose: ModelPurpose, on day: Int) -> UUID? {
        if bindings[AliyunModels.rotationBinding(for: purpose)] == GPTModel.id { return GPTModel.id }
        return aliyunRotation?.manualID(for: purpose, on: day)
    }

    @discardableResult mutating func selectTextModel(_ id: UUID?, for purpose: ModelPurpose, on day: Int) -> Bool {
        guard var rotation = aliyunRotation, manualTextModelID(for: purpose, on: day) != id else { return false }
        let binding = AliyunModels.rotationBinding(for: purpose)
        // GPT is an explicit choice across days. Overrides within Aliyun still expire at midnight.
        if id == GPTModel.id {
            bindings[binding] = id
            rotation.select(nil, for: purpose, on: day)
        } else {
            if bindings[binding] == GPTModel.id { bindings.removeValue(forKey: binding) }
            rotation.select(id, for: purpose, on: day)
        }
        aliyunRotation = rotation
        return true
    }

    @discardableResult mutating func installAliyunModelRotation(on day: Int) -> Bool {
        guard aliyunRotation == nil else { return false }
        var overrides: [String: UUID] = [:]
        for purpose in [ModelPurpose.dialogue, .summary] {
            if let id = bindings.removeValue(forKey: purpose.binding),
               aliyunTaskModelsVersion == 1, id != AliyunModels.legacyDefaultID, AliyunModels.contains(id) {
                overrides[purpose.binding] = id
            }
            grants.removeValue(forKey: purpose.rawValue)
        }
        grants.removeValue(forKey: ModelPurpose.search.rawValue)
        aliyunRotation = AliyunModelRotation(startDay: day, overrides: overrides)
        aliyunTaskModelsVersion = 2
        return true
    }
}

struct ModelTokenUsage: Codable, Equatable {
    var input: Int
    var output: Int
    var total: Int

    func adding(_ next: Self) -> Self? {
        guard input <= Int.max - next.input, output <= Int.max - next.output,
              total <= Int.max - next.total else { return nil }
        return Self(input: input + next.input, output: output + next.output, total: total + next.total)
    }

    static func decode(_ object: [String: Any]) -> ModelTokenUsage? {
        guard let usage = object["usage"] as? [String: Any],
              let input = (usage["prompt_tokens"] ?? usage["input_tokens"]) as? Int,
              let output = (usage["completion_tokens"] ?? usage["output_tokens"]) as? Int,
              input >= 0, output >= 0, input <= Int.max - output else { return nil }
        let total = usage["total_tokens"] as? Int ?? input + output
        guard total >= input + output else { return nil }
        return ModelTokenUsage(input: input, output: output, total: total)
    }
}
