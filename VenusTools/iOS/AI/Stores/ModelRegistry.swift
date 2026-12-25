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
    static func replace(_ value: ModelCredential?, reference: String) throws {
        let query = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                     kSecAttrAccount as String: reference] as CFDictionary
        guard let value else {
            let status = SecItemDelete(query)
            guard status == errSecSuccess || status == errSecItemNotFound else { throw ModelFailure("无法移除安全存储中的凭据") }
            return
        }
        let changes = [kSecValueData as String: try JSONEncoder().encode(value)] as CFDictionary
        let status = SecItemUpdate(query, changes)
        if status == errSecItemNotFound { try write(value, reference: reference) }
        else if status != errSecSuccess { throw ModelFailure("凭据写入失败，原配置已保留") }
    }
}

enum AtlasRoutingSettings {
    private static let keyReference = "atlas.routing.amap"
    static let trafficKey = "atlas.routing.refreshTraffic"
    static let preferDrivingKey = "atlas.routing.preferAmapDriving"
    static let lanesKey = "atlas.navigation.laneDiagrams"

    // The bound account survives logout. A signed-out launch may reuse its local
    // cache, but a fresh install without an account cannot read a managed key.
    @MainActor static var boundAccount: String?

    @MainActor static func managedKey() throws -> String? {
        guard let boundAccount else { return nil }
        return try ModelKeychain.read(keyReference + ".venus." + boundAccount)?.key
    }

    @MainActor static func key() throws -> String? {
        try managedKey() ?? ModelKeychain.read(keyReference)?.key
    }

    @MainActor static func setManagedKey(_ key: String?, owner: String) throws {
        guard boundAccount == owner else { throw RemoteFailure.wrongOwner }
        if let key {
            guard key.utf8.count == 32, key.allSatisfy(\.isHexDigit) else { throw RemoteFailure.invalid }
        }
        let previous = try managedKey()
        guard previous != key else { return }
        try ModelKeychain.replace(key.map { ModelCredential(key: $0) }, reference: keyReference + ".venus." + owner)
        if key != nil && UserDefaults.standard.object(forKey: preferDrivingKey) == nil {
            UserDefaults.standard.set(true, forKey: preferDrivingKey)
        }
    }

    static func setKey(_ input: String?) throws {
        let key = input?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let key {
            guard !key.isEmpty, !key.contains(where: \.isWhitespace) else {
                throw ModelFailure("请输入有效的高德 Web 服务 Key")
            }
            try ModelValidation.validateKey(key)
        }
        try ModelKeychain.replace(key.map { ModelCredential(key: $0) }, reference: keyReference)
    }
}

enum ModelWebSearchProvider: Equatable {
    case aliyun(ModelConfiguration)
    case tavily
    case gpt(ModelConfiguration, shared: Bool)

    var usesSharedGPT: Bool {
        if case .gpt(_, shared: true) = self { return true }
        return false
    }
}

@MainActor
final class ModelRegistry: ObservableObject {
    static let shared = ModelRegistry()
    private static let webSearchKeyReference = "chat.web-search.tavily"
    @Published private var data: ModelSettingsData
    @Published private var modelDay = AliyunModelRotation.localDay()
    @Published private(set) var callEpoch = 0
    @Published var storageError: String?
    @Published private(set) var hasWebSearchKey = (try? ModelKeychain.read(ModelRegistry.webSearchKeyReference))?.key.isEmpty == false

    func webSearchKey() throws -> String? {
        try ModelKeychain.read(Self.webSearchKeyReference)?.key
    }

    func setWebSearchKey(_ input: String?) throws {
        let key = input?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let key {
            guard !key.isEmpty else { throw ModelFailure("请输入 Tavily API Key") }
            try ModelValidation.validateKey(key)
        }
        try ModelKeychain.replace(key.map { ModelCredential(key: $0) }, reference: Self.webSearchKeyReference)
        hasWebSearchKey = key != nil
    }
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
    @Published private(set) var gptRateLimits: [String: GPTRateLimits] = {
        let defaults = UserDefaults.standard, decoder = JSONDecoder()
        if let bytes = defaults.data(forKey: "models.gpt.rate-limits.v2"),
           let limits = try? decoder.decode([String: GPTRateLimits].self, from: bytes) { return limits }
        if let bytes = defaults.data(forKey: "models.gpt.rate-limits.v1"),
           let legacy = try? decoder.decode(GPTRateLimits.self, from: bytes) { return [legacy.modelID: legacy] }
        return [:]
    }()
    @Published private(set) var gptProxySnapshot: GPTProxySnapshot?
    @Published private(set) var gptProxyChecking = false
    @Published private(set) var gptProxyError: String?
    @Published private(set) var gptModelListError: String?
    @Published private var gptModels: [String] = []
    private var proxyProbeID: UUID?
    private var catalogTask: Task<Void, Never>?
    private var catalogCheckedAt = Date.distantPast
    private let file: URL
    private var writable = true
    var configurations: [ModelConfiguration] {
        aliyunConfigurations + [gptConfiguration]
            + data.configurations.filter { $0.id != GPTModel.id && !AliyunModels.contains($0.id) && $0.execution != .onDevice && $0.textCapable && $0.modelID.lowercased().contains("deepseek") }.sorted { $0.createdAt < $1.createdAt }
    }
    var gptConfiguration: ModelConfiguration {
        var config = GPTModel.configuration
        if let saved = data.configurations.first(where: { $0.id == GPTModel.id }) {
            config = GPTRequestOptions(saved).applying(to: config)
            if let effort = config.generation.reasoningEffort, !GPTModel.reasoningEfforts(for: config.modelID).contains(effort) {
                config.generation.reasoningEffort = nil
            }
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
    var availableGPTModels: [String] {
        if let managed = data.managedGPT { return managed.models }
        return gptProxySnapshot?.activeNode == nil ? [] : gptModels
    }
    var aliyunRequestOptions: AliyunRequestOptions { data.aliyunRequestOptions ?? AliyunRequestOptions() }
    var aliyunBaseURL: String { data.aliyunAccount?.baseURL ?? AliyunModels.defaultBaseURL }
    var aliyunCredentialID: UUID? { data.aliyunAccount?.credentialID }
    var hasAliyunKey: Bool { (try? aliyunCredentials()) != nil }
    private var aliyunConfigurations: [ModelConfiguration] {
        AliyunModels.models.map { AliyunModels.configuration(for: $0, options: aliyunRequestOptions, account: data.aliyunAccount) }
    }
    var hasAliyunWebSearch: Bool {
        hasAliyunKey && aliyunConfigurations.contains(where: ModelWire.supportsAliyunWebSearch)
    }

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
                let removed = data.removeBochaConfigurations()
                needsWrite = needsWrite || !removed.isEmpty
                for index in data.configurations.indices where
                    data.configurations[index].adapter == .openAI &&
                    data.configurations[index].modelID.localizedCaseInsensitiveContains("deepseek") &&
                    !data.configurations[index].generation.stream {
                    data.configurations[index].generation.stream = true
                    data.configurations[index].test = nil
                    needsWrite = true
                }
                if needsWrite { try write(data) }
                for config in removed {
                    if let reference = config.credentialRef, !data.configurations.contains(where: { $0.credentialRef == reference }) {
                        ModelKeychain.delete(reference)
                    }
                }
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
    func recordGPTRateLimits(_ json: String, status: Int, for config: ModelConfiguration) {
        guard (200...299).contains(status) || status == 429,
              config.credentialRef == gptConfiguration.credentialRef,
              let limits = GPTRateLimits(json: json, modelID: config.modelID) else { return }
        gptRateLimits[limits.modelID] = limits
        if let bytes = try? JSONEncoder().encode(gptRateLimits) { UserDefaults.standard.set(bytes, forKey: "models.gpt.rate-limits.v2") }
    }
    func refreshModelDay() {
        let day = AliyunModelRotation.localDay()
        if modelDay != day { modelDay = day }
    }
    func manualTextModel(_ purpose: ModelPurpose) -> UUID? {
        data.manualTextModelID(for: purpose, on: modelDay)
    }
    func dailyAliyunConfiguration(on day: Int? = nil, effort: ModelReasoningEffort? = nil,
                                  options: AliyunRequestOptions? = nil) -> ModelConfiguration {
        let model = data.aliyunRotation.map { $0.rotatingModelID(on: day ?? modelDay) }.flatMap(AliyunModels.model) ?? AliyunModels.models[0]
        let supportedEffort = effort.flatMap { model.reasoningEfforts.contains($0) ? $0 : nil }
        return AliyunModels.configuration(for: model, options: options ?? aliyunRequestOptions, effort: supportedEffort, account: data.aliyunAccount)
    }

    func savedModel(for conversation: ModelConversation?) -> ConversationModelSelection? {
        conversation.flatMap { data.selection(for: $0) }
    }

    func activeModel(for conversation: ModelConversation) -> ConversationModelSelection? {
        guard let selection = data.selection(for: conversation), let id = selection.providerID else { return nil }
        if id == GPTModel.id {
            guard availableGPTModel(for: selection.gptModelID) != nil else { return nil }
        } else if !AliyunModels.contains(id) {
            return nil
        }
        return selection
    }

    func selectModel(_ selection: ConversationModelSelection?, for conversation: ModelConversation) throws {
        var choice = selection ?? ConversationModelSelection()
        choice.rotationReasoningEffort = savedModel(for: conversation)?.rotationReasoningEffort
        try saveModel(choice, for: conversation)
    }

    func setReasoning(_ effort: ModelReasoningEffort?, for conversation: ModelConversation) throws {
        var selection = savedModel(for: conversation) ?? ConversationModelSelection()
        if activeModel(for: conversation) != nil { selection.reasoningEffort = effort }
        else { selection.rotationReasoningEffort = effort }
        try saveModel(selection, for: conversation)
    }

    func saveModel(_ selection: ConversationModelSelection?, for conversation: ModelConversation) throws {
        let previous = data.selection(for: conversation)
        let choice = selection.flatMap { $0.providerID == nil && $0.rotationReasoningEffort == nil ? nil : $0 }
        guard previous != choice else { return }
        if let selection = choice, let id = selection.providerID,
           selection.providerID != previous?.providerID || selection.gptModelID != previous?.gptModelID || selection.reasoningEffort != previous?.reasoningEffort {
            guard id == GPTModel.id ? availableGPTModel(for: selection.gptModelID) != nil : AliyunModels.contains(id) else {
                throw ModelFailure("所选对话模型当前不可用")
            }
            try ModelValidation.validate(configuration(for: selection), among: [])
        }
        var next = data
        next.select(choice, for: conversation)
        try write(next)
        data = next
    }

    private func configuration(for selection: ConversationModelSelection) -> ModelConfiguration {
        if let model = selection.providerID.flatMap(AliyunModels.model) {
            let effort = selection.reasoningEffort.flatMap { model.reasoningEfforts.contains($0) ? $0 : nil }
            return AliyunModels.configuration(for: model, options: aliyunRequestOptions, effort: effort, account: data.aliyunAccount)
        }
        let model = availableGPTModel(for: selection.gptModelID) ?? GPTModel.testModelID
        return gptConfiguration(for: model, effort: selection.reasoningEffort)
    }

    private func availableGPTModel(for model: String?) -> String? {
        let models = availableGPTModels
        if let model { return models.contains(model) ? model : nil }
        return GPTModel.defaultModel(in: models)
    }

    private func gptConfiguration(for model: String, effort: ModelReasoningEffort?) -> ModelConfiguration {
        let base = gptConfiguration
        var options = GPTRequestOptions(base)
        options.modelID = model
        options.reasoningEffort = effort.flatMap { GPTModel.reasoningEfforts(for: model).contains($0) ? $0 : nil }
        return options.applying(to: base)
    }

    func webSearchProvider(for selected: ModelConfiguration?) -> ModelWebSearchProvider? {
        if let selected, ModelWire.supportsAliyunWebSearch(selected), hasAliyunKey { return .aliyun(selected) }
        if hasWebSearchKey { return .tavily }
        guard let selected, selected.textCapable,
              let config = gptWebSearchConfiguration(preferred: selected) else { return nil }
        return .gpt(config, shared: selected.id != config.id || selected.modelID != config.modelID)
    }

    func gptWebSearchConfiguration(preferred: ModelConfiguration? = nil) -> ModelConfiguration? {
        let models = availableGPTModels
        let saved = gptConfiguration
        guard !models.isEmpty, usesManagerGPT || saved.credentialRef != nil else { return nil }
        if let preferred, models.contains(preferred.modelID), ModelWire.supportsWebSearch(preferred) { return preferred }
        if models.contains(saved.modelID), ModelWire.supportsWebSearch(saved) { return saved }

        let compatible = models.map { gptConfiguration(for: $0, effort: nil) }.filter(ModelWire.supportsWebSearch)
        let model = GPTModel.defaultModel(in: compatible.map(\.modelID))
        return compatible.first { $0.modelID == model }
    }

    func gptTestConfiguration(options: GPTRequestOptions) -> ModelConfiguration {
        var draft = options
        draft.modelID = GPTModel.defaultModel(in: availableGPTModels) ?? GPTModel.testModelID
        draft.reasoningEffort = nil
        return draft.applying(to: gptConfiguration)
    }

    func selected(_ purpose: ModelPurpose, on day: Int? = nil, conversation: ModelConversation? = nil) -> ModelConfiguration? {
        if purpose == .transcription || purpose == .recordingTranscription {
            var config = ModelConfiguration()
            config.name = "阿里云百炼"
            config.execution = .thirdParty
            config.adapter = .transcription
            config.modelID = purpose == .transcription ? AliyunRecordingTranscription.shortModel : AliyunRecordingTranscription.model
            config.baseURL = aliyunBaseURL
            config.textCapable = false
            return config
        }
        if let conversation {
            return activeModel(for: conversation).map { configuration(for: $0) }
                ?? dailyAliyunConfiguration(on: day, effort: savedModel(for: conversation)?.rotationReasoningEffort)
        }
        let config = configuration(data.textModelID(for: purpose, on: day ?? modelDay))
        if config?.id == GPTModel.id {
            if availableGPTModels.contains(gptConfiguration.modelID) { return gptConfiguration }
            if let model = availableGPTModels.first { return gptConfiguration(for: model, effort: nil) }
            return dailyAliyunConfiguration(on: day)
        }
        return config
    }

    func aliyunCredentials() throws -> (baseURL: URL, key: String, id: UUID) {
        guard let account = data.aliyunAccount, let url = AliyunModels.compatibleURL(account.baseURL),
              let credential = try ModelKeychain.read(account.keychainReference), !credential.key.isEmpty else {
            throw ModelFailure("请在「设置 → 阿里云」中保存百炼 API Key")
        }
        return (url, credential.key, account.credentialID)
    }

    func installAliyunKey(_ input: String, owner: String) throws {
        guard sessionOwner == owner, managerAPI != nil else { throw RemoteFailure.wrongOwner }
        // A personal credential has priority. Never silently replace it on login.
        if let account = data.aliyunAccount, account.venusOwner != owner, hasAliyunKey { return }
        try saveAliyunKey(input, venusOwner: owner)
    }

    func saveAliyunKey(_ input: String, venusOwner: String? = nil) throws {
        let key = try AliyunModels.validatedKey(input)
        if let saved = data.aliyunAccount, try ModelKeychain.read(saved.keychainReference)?.key == key { return }
        let account = AliyunModels.Account(venusOwner: venusOwner)
        try ModelKeychain.write(ModelCredential(key: key), reference: account.keychainReference)
        do { try updateAliyunAccount(account) }
        catch {
            ModelKeychain.delete(account.keychainReference)
            throw error
        }
    }

    func removeAliyunKey() throws {
        try updateAliyunAccount(nil)
    }

    private func updateAliyunAccount(_ account: AliyunModels.Account?) throws {
        let previous = data.aliyunAccount
        guard previous != account else { return }
        var next = data
        next.aliyunAccount = account
        try write(next)
        data = next
        callEpoch += 1
        if let previous { ModelKeychain.delete(previous.keychainReference) }
    }

    func saveAliyunOptions(_ options: AliyunRequestOptions) throws {
        guard options != aliyunRequestOptions else { return }
        try ModelValidation.validate(dailyAliyunConfiguration(options: options), among: [])
        var next = data
        next.aliyunRequestOptions = options
        try write(next)
        data = next
        callEpoch += 1
    }

    @Published private(set) var managerAPI: RemoteAPI?
    private var sessionOwner: String?
    var usesManagerGPT: Bool { data.managedGPT != nil }

    func setRemoteSession(_ api: RemoteAPI?, owner: String?) {
        sessionOwner = owner
        managerAPI = api
        if usesManagerGPT { callEpoch += 1 }
    }

    func managerGPTRequest(_ original: URLRequest) throws -> URLRequest {
        guard let managed = data.managedGPT, sessionOwner == managed.owner, let managerAPI else {
            throw ModelFailure("请登录配置 GPT 的 Venus Remotes 账号")
        }
        return try managerAPI.gptRequest(original)
    }

    func installRemoteModels(_ setup: RemoteAPI.ModelSetup, owner: String) throws {
        guard owner == sessionOwner, managerAPI != nil, !setup.models.isEmpty,
              setup.models.allSatisfy({ $0.range(of: #"\Agpt-[a-zA-Z0-9._:-]{1,128}\z"#, options: .regularExpression) != nil })
        else { throw RemoteFailure.invalid }
        let key = try AliyunModels.validatedKey(setup.aliyun)
        var next = data
        next.managedGPT = ManagedGPT(owner: owner, models: setup.models)
        let previous = data.aliyunAccount
        if try ModelKeychain.read(previous?.keychainReference)?.key != key {
            let account = AliyunModels.Account(venusOwner: owner)
            try ModelKeychain.write(ModelCredential(key: key), reference: account.keychainReference)
            next.aliyunAccount = account
        }
        do { try switchGPTMode(next) }
        catch {
            if let added = next.aliyunAccount, added != previous { ModelKeychain.delete(added.keychainReference) }
            throw error
        }
        if let previous, next.aliyunAccount != previous { ModelKeychain.delete(previous.keychainReference) }
    }

    func usePersonalGPT() throws {
        var next = data
        next.managedGPT = nil
        try switchGPTMode(next)
        Task { await refreshGPTProxy() }
    }

    private func switchGPTMode(_ settings: ModelSettingsData) throws {
        var next = settings
        if let index = next.configurations.firstIndex(where: { $0.id == GPTModel.id }) {
            next.configurations[index].test = nil
        } else { next.configurations.append(GPTModel.configuration) }
        try write(next)
        data = next
        callEpoch += 1
        resetGPTCatalog()
        gptProxySnapshot = nil
        gptProxyError = nil
        gptRateLimits = [:]
        UserDefaults.standard.removeObject(forKey: "models.gpt.rate-limits.v1")
        UserDefaults.standard.removeObject(forKey: "models.gpt.rate-limits.v2")
    }

    func saveGPTKey(_ input: String) throws {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { throw ModelFailure("请填写 OpenAI API Key") }
        let config = gptConfiguration
        try save(config, credential: ModelCredential(key: key))
        if config.credentialRef != gptConfiguration.credentialRef {
            gptRateLimits = [:]
            UserDefaults.standard.removeObject(forKey: "models.gpt.rate-limits.v1")
            UserDefaults.standard.removeObject(forKey: "models.gpt.rate-limits.v2")
            resetGPTCatalog()
            if let route = try? gptProxyRoute() { loadGPTCatalog(route) }
        }
    }
    func saveGPTOptions(_ options: GPTRequestOptions, test: ModelTestResult?) throws {
        var config = options.applying(to: gptConfiguration)
        if test?.fingerprint == config.fingerprint { config.test = test }
        try save(config, credential: credential(config))
    }

    func storedGPTSubscription() throws -> String? {
        if let saved = try ModelKeychain.read(gptProxySettings.customSubscriptionRef) {
            return try GPTProxySettings.validateSubscription(saved.key)
        }
        return GPTProxyTransport.presetCustomSubscription ?? GPTProxyTransport.bundledSubscription
    }

    func gptProxyRoute() throws -> GPTProxyRoute {
        guard !usesManagerGPT else { throw ModelFailure("GPT 当前由 Manager 代为调用") }
        let regions = gptProxySettings.regions
        guard !regions.isEmpty else { throw ModelFailure("请至少选择一个代理地区") }
        guard let subscription = try storedGPTSubscription() else { throw ModelFailure("请配置代理订阅地址") }
        return GPTProxyRoute(subscription: subscription, regions: regions)
    }

    func saveGPTProxy(regions: Set<GPTProxyRegion>, subscription: String) throws {
        guard !regions.isEmpty else { throw ModelFailure("请至少选择一个代理地区") }
        let url = try GPTProxySettings.validateSubscription(subscription)
        let previous = gptProxySettings
        var updated = previous
        updated.regions = regions
        var stagedReference: String?
        if url != (try ModelKeychain.read(previous.customSubscriptionRef))?.key {
            let reference = UUID().uuidString
            try ModelKeychain.write(ModelCredential(key: url), reference: reference)
            stagedReference = reference
            updated.customSubscriptionRef = reference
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
        gptProxySnapshot = nil
        gptProxyError = nil
        proxyProbeID = nil
        gptProxyChecking = false
        resetGPTCatalog()
        Task { await refreshGPTProxy() }
    }

    func monitorGPTProxy() async {
        while !Task.isCancelled {
            let next = ContinuousClock.now.advanced(by: .seconds(30))
            await refreshGPTProxy()
            do { try await ContinuousClock().sleep(until: next) }
            catch { return }
        }
    }

    func refreshGPTProxy(force: Bool = true) async {
        guard !usesManagerGPT, !Task.isCancelled, !force || proxyProbeID == nil else { return }
        let route: GPTProxyRoute
        do { route = try gptProxyRoute() }
        catch {
            gptProxySnapshot = nil
            gptProxyError = error.localizedDescription
            return
        }
        let probeID = UUID()
        if force {
            proxyProbeID = probeID
            gptProxyChecking = true
        }
        defer {
            if proxyProbeID == probeID {
                proxyProbeID = nil
                gptProxyChecking = false
            }
        }
        do {
            let snapshot = try await GPTProxyTransport.probe(route, refresh: force)
            try Task.checkCancellation()
            guard (try? gptProxyRoute()) == route,
                  snapshot.checkedAt >= (gptProxySnapshot?.checkedAt ?? .distantPast) else { return }
            gptProxySnapshot = snapshot
            gptProxyError = snapshot.activeNode == nil ? "所选地区没有可连接 OpenAI 的节点" : nil
            loadGPTCatalog(route)
        } catch {
            guard !Task.isCancelled, (try? gptProxyRoute()) == route,
                  force && proxyProbeID == probeID else { return }
            gptProxySnapshot = nil
            gptProxyError = error.localizedDescription
        }
    }

    func gptRequestFinished(on route: GPTProxyRoute) {
        guard (try? gptProxyRoute()) == route else { return }
        Task {
            await refreshGPTProxy(force: false)
            if gptProxySnapshot?.activeNode == nil { await refreshGPTProxy() }
        }
    }

    private func resetGPTCatalog() {
        catalogTask?.cancel()
        catalogTask = nil
        gptModels = []
        gptModelListError = nil
        catalogCheckedAt = .distantPast
    }

    private func loadGPTCatalog(_ route: GPTProxyRoute) {
        guard catalogTask == nil, gptProxySnapshot?.activeNode != nil,
              Date().timeIntervalSince(catalogCheckedAt) >= (gptModels.isEmpty ? 30 : 300),
              let key = (try? credential(gptConfiguration))?.key, !key.isEmpty else { return }
        let reference = gptConfiguration.credentialRef
        catalogCheckedAt = .now
        catalogTask = Task {
            defer { if !Task.isCancelled { catalogTask = nil } }
            do {
                let models = try await GPTProxyTransport.models(route, key: key)
                try Task.checkCancellation()
                guard reference == gptConfiguration.credentialRef, (try? gptProxyRoute()) == route else { return }
                gptModels = models
                gptModelListError = models.isEmpty ? "此 API Key 没有可用的 GPT 对话模型" : nil
            } catch {
                guard !Task.isCancelled, reference == gptConfiguration.credentialRef, (try? gptProxyRoute()) == route else { return }
                gptModels = []
                gptModelListError = error.localizedDescription
                await refreshGPTProxy(force: false)
            }
        }
    }
    func credential(_ configuration: ModelConfiguration) throws -> ModelCredential? {
        if configuration.id == GPTModel.id, usesManagerGPT { return nil }
        if AliyunModels.contains(configuration.id) {
            try AliyunModels.validateDestination(configuration, account: data.aliyunAccount)
            return try ModelCredential(key: aliyunCredentials().key)
        }
        if configuration.credentialRef?.hasPrefix("aliyun.") == true {
            throw ModelFailure("百炼密钥仅供阿里云内置模型使用")
        }
        return try ModelKeychain.read(configuration.credentialRef)
    }
    func references(_ id: UUID) -> [ModelPurpose] { ModelPurpose.allCases.filter { data.bindings[$0.binding] == id } }
    func status(_ config: ModelConfiguration) -> String {
        if config.id == GPTModel.id, usesManagerGPT {
            return managerAPI == nil ? "请登录 Venus Remotes 后使用 GPT" : "通过 Venus Remotes Manager 调用"
        }
        if !config.enabled { return config.execution == .onDevice && !config.textCapable ? "尚未接入运行能力" : "已禁用" }
        if config.execution == .onDevice { return "本机模型已停用" }
        if AliyunModels.contains(config.id) { return hasAliyunKey ? "阿里云 API Key 已保存" : "请在「设置 → 阿里云」中填写 API Key" }
        if config.requiresKey, (try? credential(config))?.key.isEmpty != false { return "请填写或导入密钥" }
        guard let test = config.validTest else { return "未测试" }
        return test.success ? (config.adapter == .transcription ? "音频转写测试成功" : "文字测试成功") : "测试失败"
    }
    func save(_ value: ModelConfiguration, credential: ModelCredential?) throws {
        guard value.execution != .onDevice else { throw ModelFailure("请选择云端或局域网模型。") }
        guard !value.isBocha else { throw ModelFailure("已移除博查配置") }
        guard !AliyunModels.contains(value.id) else { throw ModelFailure("阿里云内置模型无需编辑，请直接选择使用") }
        if value.id == GPTModel.id, credential?.headers.isEmpty == false { throw ModelFailure("GPT 只使用 OpenAI API Key") }
        var config = value; config.name = config.name.trimmingCharacters(in: .whitespacesAndNewlines)
        config.modelID = config.modelID.trimmingCharacters(in: .whitespacesAndNewlines)
        config.baseURL = config.baseURL.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let old = configuration(config.id), previousCredential = try old.flatMap { try self.credential($0) }
        var addedReference: String?
        if config.id == GPTModel.id && usesManagerGPT {
            guard credential == nil else { throw ModelFailure("请先切换到个人 GPT 配置") }
            config.credentialRef = old?.credentialRef
        } else if config.execution == .onDevice { config.credentialRef = nil }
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
    func resolve(_ purpose: ModelPurpose, on day: Int, conversation: ModelConversation? = nil,
                 expectedFingerprint: String? = nil) throws -> ModelConfiguration {
        guard let config = selected(purpose, on: day, conversation: conversation) else { throw ModelFailure("\(purpose.title)尚未配置模型，请在设置中选择") }
        guard config.enabled, purpose.accepts(config) else { throw ModelFailure("所选配置已禁用或不支持此功能，请重新选择") }
        if let expectedFingerprint, config.fingerprint != expectedFingerprint {
            throw ModelFailure("本轮使用的模型已不可用，请重试")
        }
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
        config.name = setup.name; config.execution = .thirdParty; config.adapter = .openAI; config.provider = "兼容网关"
        config.baseURL = setup.baseURL; config.modelID = setup.modelID; config.requiresKey = true; config.enabled = true
        if config.modelID.localizedCaseInsensitiveContains("deepseek") { config.generation.stream = true }
        try save(config, credential: ModelCredential(key: setup.apiKey))
    }
}
