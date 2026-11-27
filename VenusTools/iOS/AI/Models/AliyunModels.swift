import Foundation

/// Fixed identities keep selections stable across launches and app upgrades.
enum AliyunModels {
    struct Model: Identifiable {
        let id: UUID
        let title: String
        let code: String
        var directSupply: Bool { !code.hasPrefix("qwen") }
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

    private struct BundledSettings: Decodable {
        var apiKey: String
        var baseURL: String
    }
    private static let settings: BundledSettings? = {
        guard let url = Bundle.main.url(forResource: "AliyunCredentials", withExtension: "plist"),
              let bytes = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListDecoder().decode(BundledSettings.self, from: bytes)
    }()
    static var baseURL: String { settings?.baseURL ?? "https://dashscope.aliyuncs.com/compatible-mode/v1" }
    static var configurations: [ModelConfiguration] {
        models.map { model in
            var config = ModelConfiguration()
            config.id = model.id
            config.name = "阿里云 · " + model.title
            config.execution = .thirdParty
            config.adapter = .openAI
            config.provider = "阿里云百炼"
            config.modelID = model.code
            config.baseURL = baseURL
            config.requiresKey = true
            config.timeoutSeconds = 120
            config.generation.stream = true
            return config
        }
    }
    static func contains(_ id: UUID) -> Bool { models.contains { $0.id == id } }
    static func usesDailyRotation(_ purpose: ModelPurpose) -> Bool {
        switch purpose {
        case .dialogue, .summary, .search, .recordingSummary: return true
        case .transcription, .recordingTranscription: return false
        }
    }
    static func rotationBinding(for purpose: ModelPurpose) -> String {
        (purpose == .recordingSummary ? ModelPurpose.dialogue : purpose).binding
    }
    static func key(for config: ModelConfiguration) throws -> String? {
        guard contains(config.id) else { return nil }
        // Never forward a bundled credential to a user-edited destination.
        guard configurations.contains(where: { $0.id == config.id && $0.fingerprint == config.fingerprint }) else {
            throw ModelFailure("阿里云内置模型配置不匹配，请重新选择模型")
        }
        return try bundledKey()
    }
    static func bundledKey() throws -> String {
        guard let key = settings?.apiKey, !key.isEmpty else {
            throw ModelFailure("安装包未包含阿里云密钥，请重新构建安装包")
        }
        return key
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

struct ModelSettingsData: Codable {
    var schema = 1
    var configurations: [ModelConfiguration]
    var bindings: [String: UUID]
    var grants: [String: String] = [:]
    var aliyunTaskModelsVersion: Int?
    var aliyunRotation: AliyunModelRotation?
    var gptProxy: GPTProxySettings?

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
              let input = usage["prompt_tokens"] as? Int,
              let output = usage["completion_tokens"] as? Int,
              input >= 0, output >= 0, input <= Int.max - output else { return nil }
        let total = usage["total_tokens"] as? Int ?? input + output
        guard total >= input + output else { return nil }
        return ModelTokenUsage(input: input, output: output, total: total)
    }
}
