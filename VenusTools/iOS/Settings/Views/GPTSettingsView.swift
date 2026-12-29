import SwiftUI

struct GPTSettingsView: View {
    private enum Tab: Hashable { case proxy, gpt }

    @ObservedObject private var registry = ModelRegistry.shared
    @State private var tab = Tab.proxy
    @State private var keyInput = ""
    @State private var keyError: String?

    var body: some View {
        VStack(spacing: 0) {
            if registry.usesManagerGPT {
                Form {
                    Section {
                        LabeledContent("调用方式", value: "Venus Remotes Manager")
                        LabeledContent("可测试模型", value: "\(registry.availableGPTModels.count) 个")
                        if registry.managerAPI == nil {
                            Text("请先登录 Venus Remotes。").foregroundStyle(.secondary)
                        }
                        Button("切换到个人 GPT 配置") {
                            do { try registry.usePersonalGPT(); keyError = nil }
                            catch { keyError = "切换失败，原配置已保留。" }
                        }
                        if let keyError { Text(keyError).foregroundStyle(.red) }
                    } footer: {
                        Text("GPT 请求由 Manager 转发，OpenAI 密钥保留在服务器。本机无需配置代理。")
                    }
                    GPTParametersSection()
                    Section("用量") {
                        LabeledContent("本机累计 Token", value: registry.gptUsage.total.formatted())
                    }
                }
            } else {
                personalSettings
            }
        }
        .safeAreaInset(edge: .bottom) {
            Text("GPT 仅供配置测试，对话只使用百炼模型。")
                .font(.footnote).foregroundStyle(.secondary).padding(.vertical, 8)
        }
        .task { await registry.monitorGPTProxy() }
        .navigationTitle("GPT")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var personalSettings: some View {
        VStack(spacing: 0) {
            Picker("GPT 设置", selection: $tab) {
                Text("代理订阅").tag(Tab.proxy)
                Text("GPT").tag(Tab.gpt)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            Form {
                switch tab {
                case .proxy:
                    GPTProxySettingsSection()
                    GPTVPNQuotaSection()
                case .gpt:
                    Section("OpenAI API Key") {
                        LabeledContent("密钥", value: registry.hasGPTKey ? "已保存" : "未设置")
                        SecureField(registry.hasGPTKey ? "输入新的 API Key" : "输入 API Key", text: $keyInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("保存 API Key", action: saveKey)
                            .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if let keyError { Text(keyError).foregroundStyle(.red) }
                        if let error = registry.gptModelListError { Text(error).font(.caption).foregroundStyle(.secondary) }
                    }
                    GPTParametersSection()
                    GPTUsageSection()
                }
            }
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func saveKey() {
        keyError = nil
        do {
            try registry.saveGPTKey(keyInput)
            keyInput = ""
        } catch { keyError = error.localizedDescription }
    }
}

private struct GPTProxySettingsSection: View {
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var regions = ModelRegistry.shared.gptProxySettings.regions
    @State private var address = ""
    @State private var savedAddress = ""
    @State private var error: String?

    private var normalizedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var changed: Bool { regions != registry.gptProxySettings.regions || normalizedAddress != savedAddress }
    private var snapshot: GPTProxySnapshot? { registry.gptProxySnapshot }
    private var canSave: Bool { !regions.isEmpty && !normalizedAddress.isEmpty && changed }

    var body: some View {
        Section("订阅地址配置") {
            TextField("HTTPS Clash 订阅地址", text: $address, axis: .vertical)
                .lineLimit(2...6)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityLabel("订阅地址")
            Button("保存代理设置", action: save).disabled(!canSave)
            if let error { Text(error).foregroundStyle(.red) }
        }
        .onAppear(perform: load)
        .onChange(of: address) { _, _ in error = nil }
        .onChange(of: regions) { _, _ in error = nil }

        Section {
            ForEach(GPTProxyRegion.allCases) { region in
                Toggle(isOn: regionBinding(region)) {
                    HStack {
                        Text(region.title)
                        if !changed, regions.contains(region) {
                            Spacer()
                            Text(regionLatency(region)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: {
            Text("代理地区")
        } footer: {
            if regions.isEmpty { Text("请至少选择一个地区。") }
        }

        Section {
            if let active = snapshot?.activeNode, let latency = active.latencyMS {
                LabeledContent("当前节点", value: "\(active.name) · \(latency) ms")
            }
            if registry.gptProxyChecking {
                ProgressView("正在测速…")
            } else {
                Button("立即测速") { Task { await registry.refreshGPTProxy() } }
                    .disabled(changed || normalizedAddress.isEmpty)
            }
            if let issue = registry.gptProxyError, !changed {
                Text(issue).font(.caption).foregroundStyle(.secondary)
            }
            if let snapshot, !changed {
                Text("上次测速 \(snapshot.checkedAt.formatted(date: .omitted, time: .standard))")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: {
            Text("连接状态")
        } footer: {
            Text(changed ? "保存后自动测速。" : "前台每 30 秒测速。当前节点失效，或延迟达到其他可用节点平均值的两倍时，自动切换。")
        }

        if let snapshot, !changed, !snapshot.nodes.isEmpty {
            Section("节点延迟") {
                ForEach(snapshot.nodes) { node in
                    LabeledContent {
                        Text(node.latencyMS.map { "\($0) ms" } ?? "不可用")
                            .monospacedDigit()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: node.name)
                            Text(node.name == snapshot.active ? "\(node.region.title) · 当前使用" : node.region.title)
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func regionBinding(_ region: GPTProxyRegion) -> Binding<Bool> {
        Binding(get: { regions.contains(region) }, set: { included in
            if included { regions.insert(region) }
            else { regions.remove(region) }
        })
    }

    private func regionLatency(_ region: GPTProxyRegion) -> String {
        guard let snapshot else { return "—" }
        let nodes = snapshot.nodes.filter { $0.region == region }
        if let best = nodes.compactMap(\.latencyMS).min() { return "\(best) ms" }
        return nodes.isEmpty ? "无节点" : "不可用"
    }

    private func load() {
        do {
            savedAddress = try registry.storedGPTSubscription() ?? ""
            address = savedAddress
        } catch { self.error = error.localizedDescription }
    }

    private func save() {
        do {
            try registry.saveGPTProxy(regions: regions, subscription: normalizedAddress)
            savedAddress = normalizedAddress
            address = savedAddress
            error = nil
        } catch { self.error = error.localizedDescription }
    }
}

private struct GPTParametersSection: View {
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var draft = GPTRequestOptions(ModelRegistry.shared.gptConfiguration)
    @State private var result: ModelTestResult?
    @State private var testTask: Task<Void, Never>?
    @State private var error: String?

    private var matchesSaved: Bool { draft == GPTRequestOptions(registry.gptConfiguration) }

    var body: some View {
        Section("请求参数") {
            RequestParameterFields(stream: $draft.stream, maxTokens: $draft.maxCompletionTokens, timeout: $draft.timeoutSeconds)
                .disabled(testTask != nil)
            Button("保存参数", action: save).disabled(matchesSaved || testTask != nil)
            if let error { Text(error).foregroundStyle(.red) }
        }

        Section {
            if let testTask {
                HStack {
                    ProgressView()
                    Text("正在测试 GPT…")
                    Spacer()
                    Button("取消") { testTask.cancel() }.buttonStyle(.borderless)
                }
            } else {
                Button("测试 GPT", action: test)
                    .disabled(registry.usesManagerGPT ? registry.managerAPI == nil : !registry.hasGPTKey)
            }
            if let status = result ?? (matchesSaved ? registry.gptConfiguration.validTest : nil) {
                ModelConnectionResult(result: status)
            }
        } footer: {
            Text(registry.usesManagerGPT ? "通过 Manager 发送固定测试消息。" : "使用已保存的代理和 API Key，自动选择一个模型发送固定测试消息。")
        }
        .onChange(of: draft) { _, _ in result = nil; error = nil }
        .onChange(of: registry.gptProxySettings) { _, _ in cancelTest() }
        .onChange(of: registry.gptConfiguration.credentialRef) { _, _ in cancelTest() }
        .onDisappear { testTask?.cancel() }
    }

    private func save() {
        do {
            try registry.saveGPTOptions(draft, test: result)
            draft = GPTRequestOptions(registry.gptConfiguration)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func cancelTest() {
        testTask?.cancel()
        result = nil
    }

    private func test() {
        error = nil
        result = nil
        let snapshot = registry.gptTestConfiguration(options: draft)
        testTask = Task {
            defer { testTask = nil }
            let status = await ModelConnectionResult.test(snapshot)
            guard !Task.isCancelled else { return }
            result = status
            let saved = registry.gptConfiguration
            if saved.fingerprint == snapshot.fingerprint {
                do { try registry.recordTest(id: saved.id, fingerprint: saved.fingerprint, result: status) }
                catch { self.error = error.localizedDescription }
            }
        }
    }
}

struct AliyunSettingsView: View {
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var keyInput = ""
    @State private var keyError: String?
    @State private var removingKey = false
    @State private var draft = ModelRegistry.shared.aliyunRequestOptions
    @State private var usageModelID: UUID?
    @State private var result: ModelTestResult?
    @State private var testTask: Task<Void, Never>?
    @State private var error: String?

    private var defaultModel: ModelConfiguration { registry.defaultAliyunConfiguration() }

    var body: some View {
        let hasKey = registry.hasAliyunKey
        Form {
            Section {
                LabeledContent("密钥", value: hasKey ? "已保存" : "未设置")
                SecureField(hasKey ? "输入新的 API Key" : "输入 API Key", text: $keyInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("保存 API Key") { updateKey(remove: false) }
                    .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if hasKey {
                    Button("移除 API Key", role: .destructive) { removingKey = true }
                }
                if let keyError { Text(keyError).foregroundStyle(.red) }
            } header: {
                Text("阿里云百炼 API Key")
            } footer: {
                Text("请使用百炼北京地域的 API Key。密钥保存在本机钥匙串，供对话和语音转写共用。AI 助手联网搜索由 Venus Remotes 提供。")
            }
            .disabled(testTask != nil)
            .onChange(of: keyInput) { _, _ in keyError = nil; result = nil }
            Section("请求参数") {
                LabeledContent("默认模型") {
                    ModelLabel(title: defaultModel.displayTitle, provider: defaultModel.displayProvider)
                }
                RequestParameterFields(stream: $draft.stream, maxTokens: $draft.maxTokens, timeout: $draft.timeoutSeconds)
                    .disabled(testTask != nil)
                Button("保存参数", action: save).disabled(draft == registry.aliyunRequestOptions || testTask != nil)
                if let error { Text(error).foregroundStyle(.red) }
            }
            Section {
                if let testTask {
                    HStack {
                        ProgressView()
                        Text("正在测试阿里云…")
                        Spacer()
                        Button("取消") { testTask.cancel() }.buttonStyle(.borderless)
                    }
                } else {
                    Button("测试阿里云", action: test).disabled(!hasKey || !keyInput.isEmpty)
                }
                if let result { ModelConnectionResult(result: result) }
            } footer: {
                Text("使用已保存的 API Key，向默认模型发送一条固定测试消息。")
            }
            Section("模型用量") {
                Picker("模型", selection: $usageModelID) {
                    Text("默认").tag(nil as UUID?)
                    ForEach(registry.availableDomesticModels.filter { !$0.isTencent }) { model in
                        ModelLabel(title: model.title, provider: "阿里云").tag(Optional(model.id))
                    }
                }
                AliyunUsageCard(configuration: registry.configuration(usageModelID) ?? defaultModel)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle("阿里云")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("移除阿里云 API Key？", isPresented: $removingKey, titleVisibility: .visible) {
            Button("移除", role: .destructive) { updateKey(remove: true) }
        } message: {
            Text("重新配置前，百炼对话和语音转写将不可用。")
        }
        .onChange(of: draft) { _, _ in result = nil; error = nil }
        .onChange(of: defaultModel.fingerprint) { _, _ in testTask?.cancel(); result = nil }
        .onDisappear { testTask?.cancel() }
    }

    private func updateKey(remove: Bool) {
        do {
            if remove { try registry.removeAliyunKey() }
            else { try registry.saveAliyunKey(keyInput) }
            keyInput = ""
            keyError = nil
            result = nil
        } catch { keyError = error.localizedDescription }
    }

    private func save() {
        do {
            try registry.saveAliyunOptions(draft)
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private func test() {
        result = nil
        let snapshot = registry.defaultAliyunConfiguration(options: draft)
        testTask = Task {
            defer { testTask = nil }
            let status = await ModelConnectionResult.test(snapshot)
            if !Task.isCancelled { result = status }
        }
    }
}

private struct RequestParameterFields: View {
    @Binding var stream: Bool
    @Binding var maxTokens: Int?
    @Binding var timeout: Int

    var body: some View {
        Toggle("流式回复", isOn: $stream)
        TextField("最大输出 Token（留空为默认）", value: $maxTokens, format: .number)
            .keyboardType(.numberPad)
        Stepper("超时 \(timeout) 秒", value: $timeout, in: 10...120, step: 5)
    }
}

private struct ModelConnectionResult: View {
    let result: ModelTestResult

    var body: some View {
        Label(result.message, systemImage: result.success ? "checkmark.circle" : "exclamationmark.circle")
            .foregroundStyle(result.success ? AppTheme.pine : Color.red)
        Text(result.date.formatted()).font(.caption).foregroundStyle(.secondary)
    }

    @MainActor
    static func test(_ config: ModelConfiguration) async -> ModelTestResult {
        let message: String
        let success: Bool
        do {
            let credential = try ModelRegistry.shared.credential(config)
            _ = try await ConfiguredModelService.shared.test(config: config, credential: credential)
            message = "\(config.modelID) 连接成功"
            success = true
        } catch {
            message = error.localizedDescription
            success = false
        }
        return ModelTestResult(fingerprint: config.fingerprint, date: .now, message: message, success: success)
    }
}

private struct GPTVPNQuotaSection: View {
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var refreshID = UUID()
    @State private var allowance: GPTProxyAllowance?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        Section("VPN 额度") {
            if loading { ProgressView("正在查询…") }
            if let allowance {
                if let remaining = allowance.remainingBytes { LabeledContent("剩余流量", value: size(remaining)) }
                if let used = allowance.usedBytes { LabeledContent("已用流量", value: size(used)) }
                if let total = allowance.totalBytes { LabeledContent("总流量", value: total > 0 ? size(total) : "不限") }
                if let expiry = allowance.expiresAt { LabeledContent("到期时间", value: expiry.formatted()) }
            }
            if let error { Text(error).foregroundStyle(.secondary) }
            Button("刷新 VPN 额度") { refreshID = UUID() }.disabled(loading)
        }
        .task(id: refreshID) { await refresh() }
        .onChange(of: registry.gptProxySettings) { _, _ in refreshID = UUID() }
    }

    private func size(_ bytes: Int64) -> String { ByteCountFormatter.string(fromByteCount: bytes, countStyle: .binary) }

    private func refresh() async {
        loading = true
        allowance = nil
        error = nil
        defer { if !Task.isCancelled { loading = false } }
        do {
            let result = try await GPTProxyTransport.allowance(try registry.gptProxyRoute())
            try Task.checkCancellation()
            allowance = result
        } catch {
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }
}

private struct GPTUsageSection: View {
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var selectedModel = ""
    private static let billing = URL(string: "https://platform.openai.com/settings/organization/billing/overview")!
    private static let accountLimits = URL(string: "https://platform.openai.com/settings/organization/limits")!

    private var snapshots: [GPTRateLimits] { registry.gptRateLimits.values.sorted { $0.updatedAt > $1.updatedAt } }

    private var model: Binding<String> {
        Binding(get: {
            registry.gptRateLimits[selectedModel] == nil ? snapshots.first?.modelID ?? "" : selectedModel
        }, set: { selectedModel = $0 })
    }

    var body: some View {
        Section {
            if let limits = registry.gptRateLimits[model.wrappedValue] {
                if snapshots.count > 1 {
                    Picker("模型", selection: model) {
                        ForEach(snapshots, id: \.modelID) {
                            ModelLabel(title: $0.modelID, provider: registry.gptConfiguration.displayProvider).tag($0.modelID)
                        }
                    }
                } else {
                    LabeledContent("模型") {
                        ModelLabel(title: limits.modelID, provider: registry.gptConfiguration.displayProvider)
                    }
                }
                limitRow("请求数", remaining: limits.remainingRequests, total: limits.requestLimit, reset: limits.requestResetAt)
                limitRow("Token", remaining: limits.remainingTokens, total: limits.tokenLimit, reset: limits.tokenResetAt)
                limitRow("项目 Token", remaining: limits.remainingProjectTokens, total: limits.projectTokenLimit, reset: limits.projectTokenResetAt)
                Text("采集于 \(limits.updatedAt.formatted())").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("完成一次 GPT 测试后，显示 API 返回的限额。").font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("本机累计 Token", value: registry.gptUsage.total.formatted())
            Link("查看 API 项目限额", destination: Self.accountLimits)
            Link("查看 API 账户余额", destination: Self.billing)
        } header: {
            Text("GPT 额度")
        } footer: {
            Text("每个模型显示其最近一次 API 响应的速率限额。部分模型共享额度，采集值随限流窗口变化。")
        }
    }

    @ViewBuilder private func limitRow(_ name: String, remaining: Int?, total: Int?, reset: Date?) -> some View {
        if let remaining {
            let value = total.map { "\(remaining.formatted()) / \($0.formatted())" } ?? remaining.formatted()
            LabeledContent("剩余" + name, value: value)
        } else if let total {
            LabeledContent(name + "上限", value: total.formatted())
        }
        if let reset {
            LabeledContent(name + "重置", value: reset.formatted(date: .abbreviated, time: .standard))
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
