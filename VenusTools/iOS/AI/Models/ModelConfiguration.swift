import Foundation

struct ModelFailure: LocalizedError {
    let message: String
    let retryable: Bool
    var errorDescription: String? { message }
    init(_ message: String, retryable: Bool = true) {
        self.message = message
        self.retryable = retryable
    }
}

enum ModelExecution: String, Codable, CaseIterable, Identifiable {
    case onDevice, lanService, thirdParty
    var id: String { rawValue }
    var title: String { switch self { case .onDevice: return "iPhone 本机"; case .lanService: return "局域网服务"; case .thirdParty: return "第三方服务" } }
}
enum ModelAdapter: String, Codable, CaseIterable, Identifiable {
    case mlx, openAI, anthropic, gemini, transcription
    var id: String { rawValue }
    var title: String { switch self { case .mlx: return "本机 MLX"; case .openAI: return "Chat Completions 兼容"; case .anthropic: return "Anthropic Messages"; case .gemini: return "Gemini generateContent"; case .transcription: return "音频转写兼容接口" } }
}
enum ModelPurpose: String, CaseIterable, Identifiable {
    case dialogue, summary, search, transcription, recordingSummary, recordingTranscription, routePlanning
    var id: String { rawValue }
    var binding: String {
        switch self {
        case .recordingSummary: return "recordings.summary"
        case .recordingTranscription: return "recordings.transcription"
        case .search: return "reminders." + ModelPurpose.dialogue.rawValue
        case .routePlanning: return "atlas.routePlanning"
        default: return "reminders." + rawValue
        }
    }
    var title: String {
        switch self {
        case .dialogue: return "任务 AI 对话"
        case .summary: return "今日总结"
        case .search: return "智能查找"
        case .transcription: return "任务语音转文字"
        case .recordingSummary: return "录音分析"
        case .recordingTranscription: return "录音转文字"
        case .routePlanning: return "四隅路线规划"
        }
    }
    func accepts(_ config: ModelConfiguration) -> Bool {
        switch self {
        case .transcription, .recordingTranscription: return config.adapter == .transcription
        default: return config.textCapable && config.adapter != .transcription
        }
    }
    var disclosure: String {
        switch self {
        case .dialogue: return "本轮文字及附图、必要对话、最新任务草稿、明确相关的依赖候选、新建对话按需查询到的已保存任务，以及语音转写文字。附图随消息提交给当前模型。"
        case .summary: return "本次问题、当前今日总结对话，以及今日及此前逾期任务中前 30 项的标题、概要、时间、重要程度和未完成前置数量。完整清单留在手机。"
        case .search: return "本次问题、近期查找对话、上次筛选条件、当前日期和时区。任务与录音的匹配在本机完成。"
        case .transcription: return "本次麦克风录音（最多两分钟）将发送到此服务进行语音转文字，不发送任务或对话。转写文字会先放入输入栏供核对，发送给文字模型需另行操作。"
        case .recordingSummary: return "本次录音的转写文字将发送到所选服务生成摘要、主题和行动项。原始音频、任务及其他对话不会发送。"
        case .recordingTranscription: return "你主动选择的本次录音音频（最多 20 MB）将发送到所选服务转写。任务、摘要和其他对话不会发送。"
        case .routePlanning: return "本轮问题、近期对话、地图选点、视野中心和地点搜索结果会发给所选模型。使用当前位置时会一并发送设备定位。开启联网后，网页检索服务会接收本轮问题。"
        }
    }
}
struct ModelGeneration: Codable, Equatable {
    var temperature: Double?
    var topP: Double?
    var maxTokens: Int?
    var tokenField = "max_tokens"
    var repetitionPenalty: Float?
    var stop: [String] = []
    var stream = false
    var jsonOutput = false
    var reasoningEffort: ModelReasoningEffort?
    var fast: Bool?
}
struct ModelTestResult: Codable, Equatable {
    var fingerprint: String
    var date: Date
    var message: String
    var success: Bool
}
struct ModelConfiguration: Codable, Equatable, Identifiable {
    static let senseVoiceID = "sherpa-onnx/sensevoice-small-int8"
    static let qwenASRID = "sherpa-onnx/qwen3-asr-1.7b-int8"
    static let localSpeechIDs = [senseVoiceID, qwenASRID]
    static var localSpeechModels: [ModelConfiguration] {
        [(senseVoiceID, "SenseVoice Small", "00000000-0000-4000-8000-000000000101"),
         (qwenASRID, "Qwen3-ASR 1.7B", "00000000-0000-4000-8000-000000000102")].map { modelID, name, id in
            var config = ModelConfiguration()
            config.id = UUID(uuidString: id)!
            config.name = name
            config.modelID = modelID
            config.provider = "sherpa-onnx"
            config.adapter = .transcription
            config.textCapable = false
            return config
        }
    }
    var id = UUID()
    var name = ""
    var execution = ModelExecution.onDevice
    var adapter = ModelAdapter.mlx
    var provider = "MLX"
    var displayProvider: String {
        switch provider {
        case "腾讯云 TokenHub": return "腾讯云"
        case "阿里云百炼": return "阿里云"
        default: return provider
        }
    }
    var displayTitle: String {
        if id == GPTModel.id || baseURL == AliyunModels.tencentBaseURL { return modelID }
        return AliyunModels.model(id)?.title ?? name
    }
    static func logo(for modelID: String) -> String? {
        if modelID.hasPrefix("gpt-") { return "OpenAILogo" }
        if modelID.hasPrefix("deepseek-") { return "DeepSeekLogo" }
        if modelID.hasPrefix("hy4") { return "HunyuanLogo" }
        if modelID.hasPrefix("kimi-") { return "KimiLogo" }
        if modelID.hasPrefix("minimax-") { return "MiniMaxLogo" }
        return modelID.hasPrefix("qwen") ? "AliyunLogo" : nil
    }
    var modelID = "mlx-community/Qwen3-1.7B-4bit"
    var baseURL = ""
    var requiresKey = false
    var credentialRef: String?
    var enabled = true
    var timeoutSeconds = 60
    var generation = ModelGeneration()
    var apiVersion = "2023-06-01"
    var revision = 1
    var createdAt = Date()
    var updatedAt = Date()
    var test: ModelTestResult?
    var textCapable = true

    // No name, timestamps or test status: renaming never invalidates a binding/grant.
    var fingerprint: String {
        var copy = self
        copy.name = ""; copy.revision = 0; copy.createdAt = .distantPast; copy.updatedAt = .distantPast; copy.test = nil
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(copy).base64EncodedString()) ?? "invalid"
    }
    var destination: String { URL(string: baseURL)?.host ?? "iPhone 本机" }
    var isBocha: Bool {
        let host = URLComponents(string: baseURL)?.host?.lowercased() ?? ""
        return provider.contains("博查") || host == "bocha.cn" || host.hasSuffix(".bocha.cn")
    }
    var validTest: ModelTestResult? { test?.fingerprint == fingerprint ? test : nil }
    var capabilityTitle: String {
        if adapter == .transcription { return "音频转写" }
        if textCapable { return "文字对话" }
        return modelID == "whisper-small" ? "语音模板 · 未接入运行库" : "视觉模板 · 未接入运行库"
    }
    static func defaults() -> [ModelConfiguration] {
        var text = ModelConfiguration(); text.name = "本机文字整理"
        var vision = ModelConfiguration(); vision.name = "本机图片理解"; vision.modelID = "mlx-community/Qwen2-VL-2B-Instruct-4bit"; vision.textCapable = false; vision.enabled = false
        var speech = ModelConfiguration(); speech.name = "本机语音转写"; speech.provider = "WhisperKit"; speech.modelID = "whisper-small"; speech.textCapable = false; speech.enabled = false
        return [text, vision, speech]
    }
}

enum ModelValidation {
    static func nameKey(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCompatibilityMapping.lowercased()
    }
    static func isPrivateHost(_ host: String) -> Bool {
        let host = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if host == "localhost" || host == "::1" || host.hasSuffix(".local") { return true }
        if host.contains(":") { return host.hasPrefix("fc") || host.hasPrefix("fd") || host.hasPrefix("fe80:") }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        let parts = labels.compactMap { Int($0) }
        guard labels.count == 4, parts.count == 4, parts.allSatisfy({ (0...255).contains($0) }) else { return false }
        return parts[0] == 10 || parts[0] == 127 || (parts[0] == 172 && (16...31).contains(parts[1])) || (parts[0] == 192 && parts[1] == 168) || (parts[0] == 169 && parts[1] == 254)
    }
    static func validateKey(_ key: String) throws {
        guard key.count <= 4096, !key.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw ModelFailure("密钥含无效控制字符或长度超过限制") }
    }
    static func validate(_ config: ModelConfiguration, among all: [ModelConfiguration]) throws {
        if config.id == GPTModel.id {
            var builtIn = GPTRequestOptions(config).applying(to: GPTModel.configuration)
            builtIn.credentialRef = config.credentialRef
            guard config.fingerprint == builtIn.fingerprint else { throw ModelFailure("GPT 内置地址或协议无效") }
            guard config.modelID.range(of: "^[A-Za-z0-9._:-]+$", options: .regularExpression) != nil else {
                throw ModelFailure("请填写有效的 OpenAI 模型 ID")
            }
        }
        let name = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...50).contains(name.count), name.range(of: "[\\p{Han}]", options: .regularExpression) != nil else { throw ModelFailure("配置名称需为 1～50 字，包含中文") }
        guard !all.contains(where: { $0.id != config.id && nameKey($0.name) == nameKey(name) }) else { throw ModelFailure("已有同名配置，请使用唯一中文名称") }
        guard !config.modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, config.modelID.count <= 200 else { throw ModelFailure("请填写实际模型标识，最多 200 字") }
        guard !config.modelID.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { throw ModelFailure("模型标识不能包含换行或控制字符") }
        guard (10...120).contains(config.timeoutSeconds) else { throw ModelFailure("超时需为 10～120 秒") }
        if config.execution == .onDevice {
            if ModelConfiguration.localSpeechIDs.contains(config.modelID) {
                guard config.adapter == .transcription, !config.requiresKey, config.credentialRef == nil,
                      config.baseURL.isEmpty, !config.textCapable else { throw ModelFailure("本机语音模型配置无效") }
                return
            }
            guard config.adapter == .mlx, !config.requiresKey, config.credentialRef == nil, config.baseURL.isEmpty else { throw ModelFailure("本机配置不使用地址或推理密钥") }
            guard ["mlx-community/Qwen3-1.7B-4bit", "mlx-community/Qwen2-VL-2B-Instruct-4bit", "whisper-small"].contains(config.modelID) else { throw ModelFailure("请选择受支持的本机模板") }
            if config.modelID != "mlx-community/Qwen3-1.7B-4bit", config.enabled { throw ModelFailure("视觉 MLX / WhisperKit 运行库尚未接入，模板暂不可启用；现有本机 OCR 和系统语音仍可使用") }
        } else {
            guard config.adapter != .mlx, let url = URL(string: config.baseURL), let host = url.host, !host.isEmpty,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                  ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw ModelFailure("请填写无账号、查询参数或片段的 API 根地址") }
            let path = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            guard !["chat/completions", "audio/transcriptions", "messages", ":generateContent", ":streamGenerateContent"].contains(where: { path.hasSuffix($0) }) else { throw ModelFailure("请填写 API 根地址，移除末尾操作路径") }
            if config.execution == .lanService {
                guard isPrivateHost(host) else { throw ModelFailure("局域网地址需为私网 IP 或 .local 域名；公网服务请选择第三方") }
                guard url.scheme == "https" || !config.requiresKey else { throw ModelFailure("使用密钥的局域网服务必须启用 HTTPS") }
            } else if url.scheme != "https" { throw ModelFailure("第三方服务必须使用 HTTPS") }
            if config.execution == .lanService && config.adapter != .openAI && config.adapter != .transcription { throw ModelFailure("局域网服务使用文字或音频转写兼容协议") }
            if config.adapter == .gemini, config.modelID.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) == nil { throw ModelFailure("Gemini 模型标识只填名称，不包含 models/ 或其他路径") }
            if config.adapter == .anthropic, config.apiVersion.range(of: "^\\d{4}-\\d{2}-\\d{2}$", options: .regularExpression) == nil { throw ModelFailure("API 版本需为 yyyy-MM-dd 格式") }
            if config.adapter != .openAI && config.adapter != .transcription && !config.requiresKey { throw ModelFailure("此协议需要 API Key") }
        }
        guard !config.provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ModelFailure("请填写提供方") }
        let g = config.generation
        if let effort = g.reasoningEffort {
            let supported: [ModelReasoningEffort]
            if config.id == GPTModel.id { supported = GPTModel.reasoningEfforts(for: config.modelID) }
            else if config.baseURL == AliyunModels.tencentBaseURL, config.id == AliyunModels.managedID(config.modelID) {
                supported = AliyunModels.tencentEfforts(config.modelID)
            } else { supported = AliyunModels.model(config.id)?.reasoningEfforts ?? [] }
            guard supported.contains(effort) else { throw ModelFailure("所选模型不支持此推理程度") }
        }
        if config.adapter == .transcription {
            guard !config.textCapable, g == ModelGeneration() else { throw ModelFailure("音频转写不使用文字采样、流式或 JSON 输出参数") }
        }
        if let n = g.maxTokens, !(1...131_072).contains(n) { throw ModelFailure("输出上限需为 1～131072 的整数，并符合服务商模型限制") }
        if config.execution == .onDevice, let n = g.maxTokens, n > 4096 { throw ModelFailure("本机输出上限最多 4096 token") }
        if let t = g.temperature, !t.isFinite || !(0...2).contains(t) { throw ModelFailure("温度需在 0～2 范围内") }
        if let p = g.topP, !p.isFinite || p <= 0 || p > 1 { throw ModelFailure("Top-p 需大于 0 且不超过 1") }
        if let p = g.repetitionPenalty, !p.isFinite || p <= 0 || config.execution != .onDevice { throw ModelFailure("重复惩罚仅用于本机且必须大于 0") }
        if config.adapter == .anthropic, g.temperature != nil || g.topP != nil { throw ModelFailure("当前 Anthropic 参数模板不发送温度或 Top-p") }
        guard ["max_tokens", "max_completion_tokens"].contains(g.tokenField), g.stop.count <= 4, g.stop.allSatisfy({ !$0.isEmpty && $0.count <= 100 }) else { throw ModelFailure("请检查 token 字段及停止序列（最多 4 项，每项 100 字）") }
        if g.jsonOutput && config.adapter == .anthropic { throw ModelFailure("当前 Anthropic 模板不声明 JSON 模式，请使用应用结果校验") }
    }
}
