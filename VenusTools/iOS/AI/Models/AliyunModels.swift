import Foundation
import CryptoKit

/// Fixed identities keep selections stable across launches and app upgrades.
enum AliyunModels {
    struct Model: Identifiable {
        let id: UUID
        let title: String
        let code: String
        var isTencent = false
        var directSupply: Bool { !code.hasPrefix("qwen") }

        var reasoningEfforts: [ModelReasoningEffort] {
            if isTencent { return AliyunModels.tencentEfforts(code) }
            switch code {
            case "qwen4-max", "qwen4-35b-a3b": return [.none, .low, .high, .xhigh]
            case "glm-5.4": return [.low, .high, .max]
            case "kimi-k3.1-pro": return [.none, .low, .medium, .high, .max]
            default: return []
            }
        }

        func reasoningParameters(_ effort: ModelReasoningEffort?) -> [String: Any] {
            guard let effort else { return code.hasPrefix("qwen") ? ["enable_thinking": false] : [:] }
            guard reasoningEfforts.contains(effort) else { return [:] }
            if effort == .none { return ["enable_thinking": false] }
            return ["enable_thinking": true, "reasoning_effort": effort.rawValue]
        }
    }

    static let defaultModel = Model(id: UUID(uuidString: "00000000-0000-4000-8000-000000000209")!,
                                    title: "GLM-5.4", code: "glm-5.4")
    static let models: [Model] = [
        defaultModel,
        Model(id: UUID(uuidString: "00000000-0000-4000-8000-000000000201")!, title: "Qwen4-Max", code: "qwen4-max"),
        Model(id: UUID(uuidString: "00000000-0000-4000-8000-000000000210")!, title: "Kimi-K3.1-Pro", code: "kimi-k3.1-pro"),
        Model(id: UUID(uuidString: "00000000-0000-4000-8000-000000000211")!, title: "Qwen4-35B-A3B", code: "qwen4-35b-a3b")
    ]
    static let consoleURL = URL(string: "https://bailian.console.aliyun.com/cn-beijing/costing-balance/free-quota")!

    static let defaultBaseURL = "https://dashscope.aliyuncs.com/compatible-mode/v1"
    static let tencentBaseURL = "https://tokenhub.tencentmaas.com/v1"

    static func tencentEfforts(_ code: String) -> [ModelReasoningEffort] {
        switch code {
        case "hy4", "hy4-flash", "deepseek-v4.1-flash-1214": return [.none, .high]
        case "deepseek-v4-pro": return [.none, .low, .high, .max]
        default: return []
        }
    }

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
        config.name = (model.isTencent ? "腾讯云 · " : "阿里云 · ") + model.title
        config.execution = .thirdParty
        config.adapter = .openAI
        config.provider = model.isTencent ? "腾讯云 TokenHub" : "阿里云百炼"
        config.modelID = model.code
        config.baseURL = model.isTencent ? tencentBaseURL : account?.baseURL ?? defaultBaseURL
        config.credentialRef = model.isTencent ? nil : account?.credentialID.uuidString
        config.requiresKey = true
        config.timeoutSeconds = options.timeoutSeconds
        config.generation.stream = options.stream || (model.code.hasPrefix("qwen") && effort != nil && effort != ModelReasoningEffort.none)
        config.generation.maxTokens = options.maxTokens
        config.generation.reasoningEffort = effort
        return config
    }

    static func model(_ id: UUID) -> Model? { models.first { $0.id == id } }
    static func managedID(_ code: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(("venus.aliyun." + code).utf8)))
        return UUID(uuid: (bytes[0],bytes[1],bytes[2],bytes[3],bytes[4],bytes[5],bytes[6],bytes[7],
                           bytes[8],bytes[9],bytes[10],bytes[11],bytes[12],bytes[13],bytes[14],bytes[15]))
    }
    static func contains(_ id: UUID) -> Bool { models.contains { $0.id == id } }
    static func isTextPurpose(_ purpose: ModelPurpose) -> Bool {
        switch purpose {
        case .dialogue, .summary, .search, .recordingSummary, .routePlanning: return true
        case .transcription, .recordingTranscription: return false
        }
    }
    static func binding(for purpose: ModelPurpose) -> String {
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
    var defaultReasoningEffort: ModelReasoningEffort?
    var fast: Bool?

    private enum CodingKeys: String, CodingKey {
        case providerID, gptModelID, reasoningEffort, fast
        case defaultReasoningEffort = "rotationReasoningEffort"
    }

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

struct ManagedGPT: Codable, Equatable {
    struct Options: Codable, Equatable {
        let efforts: [String]
        let fast: Bool
    }
    let owner: String
    let models: [String]
    let defaultModel: String?
    let options: [String: Options]?

    init(owner: String, models: [String], defaultModel: String? = nil, options: [String: Options]? = nil) {
        self.owner = owner
        self.models = models
        self.defaultModel = defaultModel
        self.options = options
    }

    func efforts(for id: String) -> [ModelReasoningEffort] {
        let supported = GPTModel.reasoningEfforts(for: id)
        guard let configured = options?[id]?.efforts else { return supported }
        return supported.filter { configured.contains($0.rawValue) }
    }

    func configuration(for selection: ConversationModelSelection, base: ModelConfiguration) -> ModelConfiguration? {
        let explicit = selection.providerID == GPTModel.id
        guard let id = (explicit ? selection.gptModelID : nil) ?? defaultModel ?? GPTModel.defaultModel(in: models),
              models.contains(id) else { return nil }
        var request = GPTRequestOptions(base)
        request.modelID = id
        let effort = explicit ? selection.reasoningEffort : selection.defaultReasoningEffort
        request.reasoningEffort = effort.flatMap { efforts(for: id).contains($0) ? $0 : nil }
        request.fast = options?[id]?.fast == true && selection.fast == true
        return request.applying(to: base)
    }
}

struct ModelSettingsData: Codable {
    var schema = 1
    var configurations: [ModelConfiguration]
    var bindings: [String: UUID]
    var grants: [String: String] = [:]
    var aliyunTaskModelsVersion: Int?
    var gptProxy: GPTProxySettings?
    var managedGPT: ManagedGPT?
    var managedDomesticModels: [String]?
    var managedTencentModels: [String]?
    var managedDomesticOwner: String?
    var managedTranscriptionModels: [String]?
    var aliyunAccount: AliyunModels.Account?
    var aliyunRequestOptions: AliyunRequestOptions?
    var conversationModels: [String: ConversationModelSelection]?

    mutating func select(_ selection: ConversationModelSelection?, for conversation: ModelConversation) {
        if conversationModels == nil { conversationModels = [:] }
        conversationModels?[conversation.storageKey] = selection
    }

    func selection(for conversation: ModelConversation) -> ConversationModelSelection? {
        guard let selection = conversationModels?[conversation.storageKey] else { return nil }
        if let id = selection.providerID,
           !(id == GPTModel.id && managedGPT.map({ managed in
               selection.gptModelID.map { managed.models.contains($0) } ?? true
           }) == true) &&
           !AliyunModels.contains(id) &&
           !configurations.contains(where: { $0.id == id }) &&
           !(managedDomesticModels ?? []).contains(where: { AliyunModels.managedID($0) == id }) {
            guard let effort = selection.defaultReasoningEffort else { return nil }
            var fallback = ConversationModelSelection()
            fallback.defaultReasoningEffort = effort
            return fallback
        }
        return selection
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

    func textModelID(for purpose: ModelPurpose) -> UUID {
        manualTextModelID(for: purpose) ?? AliyunModels.defaultModel.id
    }

    func manualTextModelID(for purpose: ModelPurpose) -> UUID? {
        guard let id = bindings[AliyunModels.binding(for: purpose)], AliyunModels.contains(id) else { return nil }
        return id
    }

    @discardableResult mutating func selectTextModel(_ id: UUID?, for purpose: ModelPurpose) -> Bool {
        guard AliyunModels.isTextPurpose(purpose), manualTextModelID(for: purpose) != id else { return false }
        if let id, !AliyunModels.contains(id) { return false }
        bindings[AliyunModels.binding(for: purpose)] = id
        return true
    }

    @discardableResult mutating func installFixedTextModels() -> Bool {
        guard (aliyunTaskModelsVersion ?? 0) < 3 else { return false }
        // Version 2 stored temporary overrides separately. Never turn those into permanent choices.
        for purpose in [ModelPurpose.dialogue, .summary, .routePlanning] {
            if aliyunTaskModelsVersion != 1 || manualTextModelID(for: purpose) == nil {
                bindings.removeValue(forKey: purpose.binding)
            }
            grants.removeValue(forKey: purpose.rawValue)
        }
        grants.removeValue(forKey: ModelPurpose.search.rawValue)
        aliyunTaskModelsVersion = 3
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
