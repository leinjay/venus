import Foundation
import Combine
import Security
import CryptoKit

struct ModelCredential: Codable, Equatable {
    var key = ""
    var headers: [String: String] = [:]
}
private enum ModelKeychain {
    static let service = (Bundle.main.bundleIdentifier ?? "Venus") + ".models"
    static func read(_ reference: String?) throws -> ModelCredential? {
        guard let reference else { return nil }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: reference, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw ModelFailure("无法读取安全存储，请解锁手机或重新填写凭据") }
        return try JSONDecoder().decode(ModelCredential.self, from: data)
    }
    static func write(_ value: ModelCredential, reference: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: reference, kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly, kSecValueData as String: try JSONEncoder().encode(value)]
        guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else { throw ModelFailure("凭据写入失败，原配置已保留") }
    }
    static func delete(_ reference: String) {
        SecItemDelete([kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: reference] as CFDictionary)
    }
}
@MainActor
final class ModelRegistry: ObservableObject {
    static let shared = ModelRegistry()
    @Published private var data: ModelSettingsData
    @Published private var modelDay = AliyunModelRotation.localDay()
    @Published private(set) var callEpoch = 0
    @Published var storageError: String?
    @Published private(set) var aliyunUsage: [String: ModelTokenUsage] = {
        guard let bytes = UserDefaults.standard.data(forKey: "models.aliyun.usage.v1") else { return [:] }
        return (try? JSONDecoder().decode([String: ModelTokenUsage].self, from: bytes)) ?? [:]
    }()
    @Published private(set) var gptUsage: ModelTokenUsage = {
        guard let bytes = UserDefaults.standard.data(forKey: "models.gpt.usage.v1"),
              let value = try? JSONDecoder().decode(ModelTokenUsage.self, from: bytes) else {
            return ModelTokenUsage(input: 0, output: 0, total: 0)
        }
        return value
    }()
    @Published private(set) var gptRateLimits: GPTRateLimits? = {
        guard let bytes = UserDefaults.standard.data(forKey: "models.gpt.rate-limits.v1") else { return nil }
        return try? JSONDecoder().decode(GPTRateLimits.self, from: bytes)
    }()
    private let file: URL
    private var writable = true
    var configurations: [ModelConfiguration] {
        AliyunModels.configurations + [gptConfiguration]
            + data.configurations.filter { $0.id != GPTModel.id && !AliyunModels.contains($0.id) && $0.execution != .onDevice && $0.textCapable && $0.modelID.lowercased().contains("deepseek") }.sorted { $0.createdAt < $1.createdAt }
    }
    var gptConfiguration: ModelConfiguration {
        var config = GPTModel.configuration
        if let saved = data.configurations.first(where: { $0.id == GPTModel.id }) {
            config = GPTRequestOptions(saved).applying(to: config)
            config.credentialRef = saved.credentialRef
            config.revision = saved.revision
            config.createdAt = saved.createdAt
            config.updatedAt = saved.updatedAt
            config.test = saved.test
        }
        return config
    }
    var gptProxySettings: GPTProxySettings { data.gptProxy ?? GPTProxySettings() }
    var hasGPTKey: Bool { (try? credential(gptConfiguration))?.key.isEmpty == false }

    private init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Settings", isDirectory: true)
        file = folder.appendingPathComponent("models-v1.json")
        let defaults = ModelConfiguration.defaults().filter { $0.execution != .onDevice }
        data = ModelSettingsData(configurations: defaults, bindings: [:])
        data.installAliyunModelRotation(on: modelDay)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if FileManager.default.fileExists(atPath: file.path) {
                let loaded = try JSONDecoder().decode(ModelSettingsData.self, from: Data(contentsOf: file))
                guard loaded.schema == 1 else { throw ModelFailure("模型配置版本不兼容，原文件已保留") }
                data = loaded
                var needsWrite = data.installAliyunModelRotation(on: modelDay)
                for index in data.configurations.indices where
                    data.configurations[index].adapter == .openAI &&
                    data.configurations[index].modelID.localizedCaseInsensitiveContains("deepseek") &&
                    !data.configurations[index].generation.stream {
                    data.configurations[index].generation.stream = true
                    data.configurations[index].test = nil
                    needsWrite = true
                }
                if !data.configurations.contains(where: { $0.modelID.lowercased().contains("deepseek") && $0.execution != .onDevice }),
                   let defaultDeepSeek = defaults.first(where: { $0.modelID == "deepseek-v4-flash" }) {
                    data.configurations.append(defaultDeepSeek)
                    needsWrite = true
                }
                if needsWrite { try write(data) }
            } else { try write(data) }
        } catch { writable = false; storageError = "模型配置读取失败，已停止写入：\(error.localizedDescription)" }
    }
    private func write(_ value: ModelSettingsData) throws {
        guard writable else { throw ModelFailure("配置存储不可写，请先处理读取错误") }
        try JSONEncoder().encode(value).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
    func configuration(_ id: UUID?) -> ModelConfiguration? { configurations.first { $0.id == id } }
    func usage(for config: ModelConfiguration) -> ModelTokenUsage? { aliyunUsage[config.baseURL + "/" + config.modelID] }
    func recordUsage(_ usage: ModelTokenUsage?, for config: ModelConfiguration) {
        guard let usage else { return }
        if config.id == GPTModel.id {
            guard let accumulated = gptUsage.adding(usage) else { return }
            gptUsage = accumulated
            if let bytes = try? JSONEncoder().encode(accumulated) { UserDefaults.standard.set(bytes, forKey: "models.gpt.usage.v1") }
            return
        }
        guard AliyunModels.contains(config.id) else { return }
        let key = config.baseURL + "/" + config.modelID
        let old = aliyunUsage[key] ?? ModelTokenUsage(input: 0, output: 0, total: 0)
        guard let accumulated = old.adding(usage) else { return }
        aliyunUsage[key] = accumulated
        if let bytes = try? JSONEncoder().encode(aliyunUsage) { UserDefaults.standard.set(bytes, forKey: "models.aliyun.usage.v1") }
    }
    func recordGPTRateLimits(_ json: String, for config: ModelConfiguration) {
        guard config.credentialRef == gptConfiguration.credentialRef,
              let limits = GPTRateLimits(json: json, modelID: config.modelID) else { return }
        gptRateLimits = limits
        if let bytes = try? JSONEncoder().encode(limits) { UserDefaults.standard.set(bytes, forKey: "models.gpt.rate-limits.v1") }
    }
    func refreshModelDay() {
        let day = AliyunModelRotation.localDay()
        if modelDay != day { modelDay = day }
    }
    func manualTextModel(_ purpose: ModelPurpose) -> UUID? {
        data.manualTextModelID(for: purpose, on: modelDay)
    }
    func selected(_ purpose: ModelPurpose, on day: Int? = nil) -> ModelConfiguration? {
        if purpose == .transcription || purpose == .recordingTranscription {
            var config = ModelConfiguration()
            config.name = "阿里云百炼"
            config.execution = .thirdParty
            config.adapter = .transcription
            config.modelID = purpose == .transcription ? AliyunRecordingTranscription.shortModel : AliyunRecordingTranscription.model
            config.baseURL = AliyunModels.baseURL
            config.textCapable = false
            return config
        }
        return configuration(data.textModelID(for: purpose, on: day ?? modelDay))
    }
    func saveGPTKey(_ input: String) throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ModelFailure("请填写 OpenAI API Key") }
        let config = gptConfiguration
        try save(config, credential: ModelCredential(key: key))
        if config.credentialRef != gptConfiguration.credentialRef {
            gptRateLimits = nil
            UserDefaults.standard.removeObject(forKey: "models.gpt.rate-limits.v1")
        }
    }
    func saveGPTOptions(_ options: GPTRequestOptions, test: ModelTestResult?) throws {
        var config = options.applying(to: gptConfiguration)
        if test?.fingerprint == config.fingerprint { config.test = test }
        try save(config, credential: credential(config))
    }

    func gptProxyRoute() throws -> GPTProxyRoute {
        let settings = gptProxySettings
        return try gptProxyRoute(source: settings.source, regions: settings.regions)
    }

    func gptProxyRoute(source: GPTSubscriptionSource, regions: Set<GPTProxyRegion>, customURL: String = "") throws -> GPTProxyRoute {
        guard !regions.isEmpty else { throw ModelFailure("请至少选择一个代理地区") }
        let subscription: String
        switch source {
        case .bundled:
            guard let bundled = GPTProxyTransport.bundledSubscription else { throw ModelFailure("安装包未包含 GPT 代理订阅") }
            subscription = bundled
        case .custom:
            subscription = try gptCustomSubscription(customURL)
        }
        return GPTProxyRoute(subscription: subscription, regions: regions)
    }

    func saveGPTProxy(source: GPTSubscriptionSource, regions: Set<GPTProxyRegion>, customURL: String) throws {
        guard !regions.isEmpty else { throw ModelFailure("请至少选择一个代理地区") }
        let previous = gptProxySettings
        var updated = previous
        updated.source = source
        updated.regions = regions
        var stagedReference: String?
        if source == .custom {
            let url = try gptCustomSubscription(customURL)
            if url != (try ModelKeychain.read(previous.customSubscriptionRef))?.key {
                let reference = UUID().uuidString
                try ModelKeychain.write(ModelCredential(key: url), reference: reference)
                stagedReference = reference
                updated.customSubscriptionRef = reference
            }
        }
        guard updated != previous else { return }
        var next = data
        next.gptProxy = updated
        if let index = next.configurations.firstIndex(where: { $0.id == GPTModel.id }) { next.configurations[index].test = nil }
        do {
            try write(next)
            data = next
            callEpoch += 1
        } catch {
            if let stagedReference { ModelKeychain.delete(stagedReference) }
            throw error
        }
        if let stale = previous.customSubscriptionRef, stale != updated.customSubscriptionRef { ModelKeychain.delete(stale) }
    }

    private func gptCustomSubscription(_ input: String) throws -> String {
        if !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try GPTProxySettings.validateSubscription(input)
        }
        guard let saved = try ModelKeychain.read(gptProxySettings.customSubscriptionRef) else {
            throw ModelFailure("请填写自定义订阅链接")
        }
        return try GPTProxySettings.validateSubscription(saved.key)
    }
    func credential(_ configuration: ModelConfiguration) throws -> ModelCredential? {
        if let key = try AliyunModels.key(for: configuration) { return ModelCredential(key: key) }
        return try ModelKeychain.read(configuration.credentialRef)
    }
    func references(_ id: UUID) -> [ModelPurpose] { ModelPurpose.allCases.filter { data.bindings[$0.binding] == id } }
    func status(_ config: ModelConfiguration) -> String {
        if !config.enabled { return config.execution == .onDevice && !config.textCapable ? "尚未接入运行能力" : "已禁用" }
        if config.execution == .onDevice { return "本机模型已停用" }
        if config.requiresKey, (try? credential(config))?.key.isEmpty != false { return "请填写或导入密钥" }
        if AliyunModels.contains(config.id) { return "已内置密钥 · 可直接使用" }
        guard let test = config.validTest else { return "未测试" }
        return test.success ? (config.adapter == .transcription ? "音频转写测试成功" : "文字测试成功") : "测试失败"
    }
    func save(_ value: ModelConfiguration, credential: ModelCredential?) throws {
        guard value.execution != .onDevice else { throw ModelFailure("请选择云端或局域网模型。") }
        guard !AliyunModels.contains(value.id) else { throw ModelFailure("阿里云内置模型无需编辑，请直接选择使用") }
        if value.id == GPTModel.id, credential?.headers.isEmpty == false { throw ModelFailure("GPT 只使用 OpenAI API Key") }
        var config = value; config.name = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        config.modelID = config.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        config.baseURL = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let old = configuration(config.id), previousCredential = try old.flatMap { try self.credential($0) }
        var addedReference: String?
        if config.execution == .onDevice { config.credentialRef = nil }
        else if let credential, !credential.key.isEmpty || !credential.headers.isEmpty {
            try Self.validateHeaders(credential.headers)
            try ModelValidation.validateKey(credential.key)
            if !credential.headers.isEmpty, URL(string: config.baseURL)?.scheme != "https" { throw ModelFailure("携带敏感请求头的服务必须使用 HTTPS") }
            if credential == previousCredential { config.credentialRef = old?.credentialRef }
            else {
                let reference = config.credentialRef != old?.credentialRef ? (config.credentialRef ?? UUID().uuidString) : UUID().uuidString
                try ModelKeychain.write(credential, reference: reference); addedReference = reference; config.credentialRef = reference
            }
        } else { config.credentialRef = nil }
        do {
            try ModelValidation.validate(config, among: data.configurations)
            if config.requiresKey, config.id != GPTModel.id, credential?.key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false { throw ModelFailure("请填写 API Key；凭据不可用时不能保存为已配置") }
            let (revision, overflow) = (old?.revision ?? 0).addingReportingOverflow(1)
            guard !overflow else { throw ModelFailure("模型配置版本已达上限，无法保存更新") }
            config.revision = revision
            config.createdAt = old?.createdAt ?? value.createdAt
            config.updatedAt = Date()
            if config.test?.fingerprint != config.fingerprint { config.test = nil }
            var next = data
            if let index = next.configurations.firstIndex(where: { $0.id == config.id }) { next.configurations[index] = config }
            else { next.configurations.append(config) }
            let changed = old?.fingerprint != config.fingerprint
            if changed { for purpose in ModelPurpose.allCases where next.bindings[purpose.binding] == config.id { next.grants.removeValue(forKey: purpose.rawValue) } }
            try write(next); data = next
            if changed { callEpoch += 1 }
            if let reference = old?.credentialRef, reference != config.credentialRef, !next.configurations.contains(where: { $0.credentialRef == reference }) { ModelKeychain.delete(reference) }
        } catch { if let addedReference { ModelKeychain.delete(addedReference) }; throw error }
    }
    func bind(_ id: UUID?, to purpose: ModelPurpose) throws {
        if let id { guard let config = configuration(id), config.enabled, purpose.accepts(config) else { throw ModelFailure("请选择已启用且支持此功能的模型配置") } }
        let rotates = AliyunModels.usesDailyRotation(purpose)
        var next = data
        if rotates {
            if let id, id != GPTModel.id, !AliyunModels.contains(id) { throw ModelFailure("请选择列表中的对话模型") }
            refreshModelDay()
            guard next.selectTextModel(id, for: purpose, on: modelDay) else { return }
        } else {
            guard next.bindings[purpose.binding] != id else { return }
            next.bindings[purpose.binding] = id
        }
        let binding = rotates ? AliyunModels.rotationBinding(for: purpose) : purpose.binding
        for affected in ModelPurpose.allCases where (rotates ? AliyunModels.rotationBinding(for: affected) : affected.binding) == binding {
            next.grants.removeValue(forKey: affected.rawValue)
        }
        try write(next); data = next; callEpoch += 1
    }
    func delete(_ config: ModelConfiguration, replacingWith replacement: UUID? = nil) throws {
        guard !AliyunModels.contains(config.id) else { throw ModelFailure("阿里云内置模型无需删除，可切换到其他模型") }
        guard config.id != GPTModel.id else { throw ModelFailure("GPT 是内置对话模型") }
        if let replacement { guard replacement != config.id, let target = configuration(replacement), target.enabled, references(config.id).allSatisfy({ $0.accepts(target) }) else { throw ModelFailure("替代配置须支持所有被引用功能") } }
        var next = data
        for purpose in ModelPurpose.allCases where next.bindings[purpose.binding] == config.id {
            next.bindings[purpose.binding] = replacement; next.grants.removeValue(forKey: purpose.rawValue)
        }
        next.configurations.removeAll { $0.id == config.id }
        try write(next); data = next; callEpoch += 1
        if let reference = config.credentialRef, !next.configurations.contains(where: { $0.credentialRef == reference }) { ModelKeychain.delete(reference) }
    }
    func authorized(_ purpose: ModelPurpose, config: ModelConfiguration) -> Bool {
        true
    }
    func setAuthorization(_ allowed: Bool, purpose: ModelPurpose) throws {
        guard let config = selected(purpose) else { throw ModelFailure("请先选择模型配置") }
        var next = data; next.grants[purpose.rawValue] = allowed ? config.fingerprint + purpose.disclosure : nil
        try write(next); data = next; callEpoch += 1
    }
    func resolve(_ purpose: ModelPurpose, on day: Int) throws -> ModelConfiguration {
        guard let config = selected(purpose, on: day) else { throw ModelFailure("\(purpose.title)尚未配置模型，请在设置中选择") }
        guard config.enabled, purpose.accepts(config) else { throw ModelFailure("所选配置已禁用或不支持此功能，请重新选择") }
        return config
    }
    func recordTest(id: UUID, fingerprint: String, result: ModelTestResult) throws {
        guard let config = configuration(id), config.fingerprint == fingerprint else { return }
        var next = data; if let index = next.configurations.firstIndex(where: { $0.id == id }) { next.configurations[index].test = result }
        try write(next); data = next
    }
    static func validateHeaders(_ headers: [String: String]) throws {
        let blocked = Set(["authorization", "x-api-key", "x-goog-api-key", "host", "content-type", "content-length", "anthropic-version", "cookie", "connection"])
        guard headers.count <= 8 else { throw ModelFailure("高级请求头最多 8 项") }
        for (key, value) in headers {
            guard key.range(of: "^[A-Za-z0-9-]+$", options: .regularExpression) != nil, !blocked.contains(key.lowercased()), !value.contains("\r"), !value.contains("\n"), value.count <= 2000 else { throw ModelFailure("请求头格式无效或覆盖了应用管理的字段") }
        }
    }
    func importSetup(_ bytes: Data, passphrase: String) throws {
        struct Envelope: Decodable { var version: Int; var combined: String }
        struct Setup: Decodable { var name: String; var baseURL: String; var modelID: String; var apiKey: String }
        guard bytes.count < 100_000, let envelope = try? JSONDecoder().decode(Envelope.self, from: bytes), envelope.version == 1,
              let encrypted = Data(base64Encoded: envelope.combined) else { throw ModelFailure("不是有效的加密初始化文件") }
        let key = SymmetricKey(data: SHA256.hash(data: Data(passphrase.trimmingCharacters(in: .whitespacesAndNewlines).utf8)))
        guard let clear = try? AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: key), let setup = try? JSONDecoder().decode(Setup.self, from: clear) else { throw ModelFailure("导入口令不正确或文件已损坏") }
        var config = configurations.first { $0.name == setup.name && $0.baseURL == setup.baseURL && $0.modelID == setup.modelID } ?? ModelConfiguration()
        config.name = setup.name; config.execution = .thirdParty; config.adapter = .openAI; config.provider = "博查兼容网关"
        config.baseURL = setup.baseURL; config.modelID = setup.modelID; config.requiresKey = true; config.enabled = true
        if config.modelID.localizedCaseInsensitiveContains("deepseek") { config.generation.stream = true }
        try save(config, credential: ModelCredential(key: setup.apiKey))
    }
}
