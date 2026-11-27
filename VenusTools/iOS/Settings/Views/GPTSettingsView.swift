import SwiftUI

struct GPTSettingsView: View {
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var keyInput = ""
    @State private var keyError: String?

    var body: some View {
        Form {
            GPTProxySettingsSection()
            GPTVPNQuotaSection()
            Section("OpenAI API Key") {
                LabeledContent("密钥", value: registry.hasGPTKey ? "已保存" : "未设置")
                SecureField(registry.hasGPTKey ? "输入新的 API Key" : "输入 API Key", text: $keyInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("保存 API Key", action: saveKey)
                    .disabled(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let keyError { Text(keyError).foregroundStyle(.red) }
            }
            GPTParametersSection()
            GPTUsageSection()
        }
        .navigationTitle("GPT")
    }

    private func saveKey() {
        keyError = nil
        do {
            try registry.saveGPTKey(keyInput)
            keyInput = ""
        } catch { keyError = error.localizedDescription }
    }
}

struct GPTParametersSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form { GPTParametersSection() }
                .navigationTitle("GPT 参数")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
                }
        }
    }
}

private struct GPTProxySettingsSection: View {
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var source: GPTSubscriptionSource
    @State private var regions: Set<GPTProxyRegion>
    @State private var customURL = ""
    @State private var probe: GPTProxyProbeResult?
    @State private var testTask: Task<Void, Never>?
    @State private var error: String?

    init() {
        let saved = ModelRegistry.shared.gptProxySettings
        _source = State(initialValue: saved.source)
        _regions = State(initialValue: saved.regions)
    }

    private var hasCustomURL: Bool { registry.gptProxySettings.customSubscriptionRef != nil }

    private var canUseDraft: Bool {
        !regions.isEmpty && (source == .bundled || hasCustomURL || !customURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    private var changed: Bool {
        let saved = registry.gptProxySettings
        return source != saved.source || regions != saved.regions || (source == .custom && !customURL.isEmpty)
    }

    var body: some View {
        Section {
            Group {
                Picker("订阅来源", selection: $source) {
                    ForEach(GPTSubscriptionSource.allCases) { Text($0.title).tag($0) }
                }
                if source == .custom {
                    SecureField(hasCustomURL ? "替换已保存的订阅链接" : "HTTPS Clash 订阅链接", text: $customURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                ForEach(GPTProxyRegion.allCases) { region in
                    Toggle(region.title, isOn: Binding(
                        get: { regions.contains(region) },
                        set: { selected in
                            if selected { regions.insert(region) }
                            else { regions.remove(region) }
                        }
                    ))
                }
            }.disabled(testTask != nil)

            Button("保存代理设置", action: save).disabled(!canUseDraft || !changed || testTask != nil)
            if let testTask {
                HStack {
                    ProgressView()
                    Text("正在测速…")
                    Spacer()
                    Button("取消") { testTask.cancel() }.buttonStyle(.borderless)
                }
            } else {
                Button("测试代理", action: test).disabled(!canUseDraft)
            }
            if let probe {
                LabeledContent("最快节点", value: "\(probe.region.title) · \(probe.latencyMS) ms")
                if !probe.nodeName.isEmpty { Text(verbatim: probe.nodeName).font(.caption).foregroundStyle(.secondary) }
            }
            if let error { Text(error).foregroundStyle(.red) }
        } header: {
            Text("代理订阅")
        } footer: {
            Text(regions.isEmpty ? "请至少选择一个地区。" : "GPT 自动使用所选地区中连接 OpenAI 延迟最低的可用节点。")
        }
        .onChange(of: source) { _, _ in clearResult() }
        .onChange(of: regions) { _, _ in clearResult() }
        .onChange(of: customURL) { _, _ in clearResult() }
        .onDisappear { testTask?.cancel() }
    }

    private func clearResult() {
        probe = nil
        error = nil
    }

    private func save() {
        error = nil
        do {
            try registry.saveGPTProxy(source: source, regions: regions, customURL: customURL)
            customURL = ""
        } catch { self.error = error.localizedDescription }
    }

    private func test() {
        clearResult()
        testTask = Task {
            defer { testTask = nil }
            do {
                let route = try registry.gptProxyRoute(source: source, regions: regions, customURL: customURL)
                let measured = try await GPTProxyTransport.test(route)
                try Task.checkCancellation()
                probe = measured
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct GPTParametersSection: View {
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var draft: GPTRequestOptions
    @State private var isCustomModel: Bool
    @State private var result: ModelTestResult?
    @State private var testTask: Task<Void, Never>?
    @State private var error: String?

    init() {
        let saved = GPTRequestOptions(ModelRegistry.shared.gptConfiguration)
        _draft = State(initialValue: saved)
        _isCustomModel = State(initialValue: !GPTModel.presets.contains(saved.modelID))
    }

    private var selectedModel: Binding<String> {
        Binding(get: { isCustomModel ? "" : draft.modelID }, set: { modelID in
            isCustomModel = modelID.isEmpty
            draft.modelID = modelID
        })
    }

    private var matchesSaved: Bool { draft == GPTRequestOptions(registry.gptConfiguration) }

    var body: some View {
        Section("请求参数") {
            Group {
                Picker("模型", selection: selectedModel) {
                    ForEach(GPTModel.presets, id: \.self) { Text($0).tag($0) }
                    Text("自定义模型").tag("")
                }
                if isCustomModel {
                    TextField("OpenAI 模型 ID", text: $draft.modelID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Picker("推理程度", selection: $draft.reasoningEffort) {
                    Text("模型默认").tag(nil as GPTReasoningEffort?)
                    ForEach(GPTReasoningEffort.allCases) { Text($0.title).tag(Optional($0)) }
                }
                Toggle("流式回复", isOn: $draft.stream)
                TextField("最大输出 Token（留空为默认）", value: $draft.maxCompletionTokens, format: .number)
                    .keyboardType(.numberPad)
                Stepper("超时 \(draft.timeoutSeconds) 秒", value: $draft.timeoutSeconds, in: 10...120, step: 5)
            }.disabled(testTask != nil)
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
                Button("测试 GPT", action: test).disabled(!registry.hasGPTKey)
            }
            if let status = result ?? (matchesSaved ? registry.gptConfiguration.validTest : nil) {
                Label(status.message, systemImage: status.success ? "checkmark.circle" : "exclamationmark.circle")
                    .foregroundStyle(status.success ? AppTheme.pine : Color.red)
                Text(status.date.formatted()).font(.caption).foregroundStyle(.secondary)
            }
        } footer: {
            Text("使用已保存的代理和 API Key，按当前参数发送一条测试消息。")
        }
        .onChange(of: draft) { _, _ in
            result = nil
            error = nil
        }
        .onChange(of: registry.gptProxySettings) { _, _ in cancelTest() }
        .onChange(of: registry.gptConfiguration.credentialRef) { _, _ in cancelTest() }
        .onDisappear { testTask?.cancel() }
    }

    private func save() {
        error = nil
        do {
            try registry.saveGPTOptions(draft, test: result)
            draft = GPTRequestOptions(registry.gptConfiguration)
        } catch { self.error = error.localizedDescription }
    }

    private func cancelTest() {
        testTask?.cancel()
        result = nil
    }

    private func test() {
        error = nil
        result = nil
        let snapshot = draft.applying(to: registry.gptConfiguration)
        let proxySettings = registry.gptProxySettings
        testTask = Task {
            defer { testTask = nil }
            let status: ModelTestResult
            do {
                let credential = try registry.credential(snapshot)
                _ = try await ConfiguredModelService.shared.test(config: snapshot, credential: credential)
                status = ModelTestResult(fingerprint: snapshot.fingerprint, date: Date(), message: "GPT 连接成功", success: true)
            } catch {
                status = ModelTestResult(fingerprint: snapshot.fingerprint, date: Date(), message: error.localizedDescription, success: false)
            }
            let saved = registry.gptConfiguration
            guard !Task.isCancelled, saved.credentialRef == snapshot.credentialRef, proxySettings == registry.gptProxySettings else { return }
            result = status
            if saved.fingerprint == snapshot.fingerprint {
                do { try registry.recordTest(id: saved.id, fingerprint: saved.fingerprint, result: status) }
                catch { self.error = error.localizedDescription }
            }
        }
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
    private static let billing = URL(string: "https://platform.openai.com/settings/organization/billing/overview")!

    var body: some View {
        Section {
            if let limits = registry.gptRateLimits {
                limitRow("请求数", remaining: limits.remainingRequests, total: limits.requestLimit)
                limitRow("Token", remaining: limits.remainingTokens, total: limits.tokenLimit)
                limitRow("项目 Token", remaining: limits.remainingProjectTokens, total: limits.projectTokenLimit)
                Text("\(limits.modelID) · \(limits.updatedAt.formatted())").font(.caption).foregroundStyle(.secondary)
            } else {
                Text("发起对话或测试 GPT 后显示 API 限额。").font(.caption).foregroundStyle(.secondary)
            }
            LabeledContent("本机累计 Token", value: registry.gptUsage.total.formatted())
            Link("查看 API 账户余额", destination: Self.billing)
        } header: {
            Text("GPT 额度")
        } footer: {
            Text("请求和 Token 限额取自最近一次 API 响应。账户余额在 OpenAI 账单页查看。")
        }
    }

    @ViewBuilder private func limitRow(_ name: String, remaining: Int?, total: Int?) -> some View {
        if let remaining {
            let value = total.map { "\(remaining.formatted()) / \($0.formatted())" } ?? remaining.formatted()
            LabeledContent("剩余" + name, value: value)
        } else if let total {
            LabeledContent(name + "上限", value: total.formatted())
        }
    }
}
