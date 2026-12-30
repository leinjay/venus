import SwiftUI
import UIKit

private enum SigningExpiration {
    static func earliest(in app: URL) -> Date? {
        var bundles = [app]
        for folder in ["PlugIns", "Watch"] {
            let directory = app.appendingPathComponent(folder, isDirectory: true)
            let children = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            bundles += (children ?? []).filter { $0.pathExtension == "appex" || $0.pathExtension == "app" }
        }
        return bundles.compactMap(expiration).min()
    }

    private static func expiration(in bundle: URL) -> Date? {
        // The signed CMS envelope contains the provisioning profile as an XML property list.
        let url = bundle.appendingPathComponent("embedded.mobileprovision")
        guard let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<plist".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.upperBound..<data.endIndex),
              let profile = try? PropertyListSerialization.propertyList(
                  from: data[start.lowerBound..<end.upperBound], format: nil
              ) as? [String: Any] else { return nil }
        return profile["ExpirationDate"] as? Date
    }
}

struct SettingsView: View {
    let page: AppNavigation.SettingsPage
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppSkin.storageKey) private var skin = AppSkin.classic.rawValue
    @ObservedObject private var registry = ModelRegistry.shared
    static let buildVersion: String = {
        guard let url = Bundle.main.url(forResource: "VenusBuildVersion", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String],
              let version = values["Version"] else { return "—" }
        return version
    }()
    static let signatureExpiration = SigningExpiration.earliest(in: Bundle.main.bundleURL)

    private var selectedSkin: AppSkin { AppSkin(rawValue: skin) ?? .classic }
    var body: some View {
        NavigationStack {
            Group {
                switch page {
                case .home: home
                case .models: ModelListView()
                case .atlasRouting: AtlasRoutingSettingsView()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") { dismiss() }
                }
            }
            .navigationDestination(for: SettingsRoute.self) { route in
                switch route {
                case .models: ModelListView()
                case .gpt: GPTSettingsView()
                case .aliyun: AliyunSettingsView()
                case .storage: AppStorageAnalysisView()
                case .atlasRouting: AtlasRoutingSettingsView()
                case .installations: InstallationView()
                }
            }
        }
        .presentationDragIndicator(.visible)
        .tint(AppTheme.pine)
    }

    private var home: some View {
        List {
            RemoteAccountSection()

            Section("外观") {
                Picker("皮肤", selection: $skin) {
                    ForEach(AppSkin.allCases) { skin in Text(skin.title).tag(skin.rawValue) }
                }.pickerStyle(.menu)
                HStack(spacing: 12) {
                    Image(systemName: "sparkles").font(.title2).foregroundStyle(AppTheme.pine)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(selectedSkin.title).foregroundStyle(AppTheme.ink)
                        Text("清爽底色 · 柔和卡片 · 清晰文字").font(.caption).foregroundStyle(AppTheme.secondary)
                    }
                    Spacer(minLength: 0)
                    HStack(spacing: 5) {
                        ForEach([selectedSkin.palette.accent, selectedSkin.palette.soft, selectedSkin.palette.highlight], id: \.self) { color in
                            Circle().fill(Color(hex: color)).frame(width: 14, height: 14)
                        }
                    }.accessibilityHidden(true)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 12))
            }

            Section {
                NavigationLink {
                    ModelConfigurationEditor()
                } label: {
                    Label("添加新模型", systemImage: "plus.circle")
                }
            } header: {
                Text("AI 模型")
            } footer: {
                Text("登录 Venus Remotes 后自动配置 Manager 提供的 GPT、国内模型及语音转文字。")
            }
            Section {
                NavigationLink(value: SettingsRoute.atlasRouting) {
                    Label("四隅路线服务", systemImage: "map")
                }
            }
            Section {
                NavigationLink(value: SettingsRoute.installations) {
                    InstallationLink()
                }
                NavigationLink(value: SettingsRoute.storage) {
                    Label("存储空间分析", systemImage: "internaldrive")
                }
                LabeledContent {
                    Text(verbatim: Self.buildVersion).monospacedDigit().textSelection(.enabled)
                } label: {
                    Text("版本号")
                }
                LabeledContent("签名到期时间") {
                    if let expiration = Self.signatureExpiration {
                        Text(expiration, format: .dateTime.year().month(.twoDigits).day(.twoDigits)
                            .hour(.twoDigits(amPM: .omitted)).minute(.twoDigits))
                            .monospacedDigit().textSelection(.enabled)
                    } else {
                        Text("无法读取")
                    }
                }
            }
            if let error = registry.storageError { Section { Text(error).foregroundStyle(.red) } }
        }
        .scrollContentBackground(.hidden)
        .background(AppTheme.canvas)
        .navigationTitle("设置")
    }

    private func providerLabel(_ title: LocalizedStringKey, logo: String, artworkSize: CGFloat) -> some View {
        Label {
            Text(title)
        } icon: {
            Image(logo)
                .renderingMode(.original)
                .resizable()
                .scaledToFit()
                .frame(width: artworkSize, height: artworkSize)
                .frame(width: 27, height: 24)
                .accessibilityHidden(true)
        }
    }
}

private struct RemoteModelKeyButton: View {
    @EnvironmentObject private var remote: RemoteAccount
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var confirming = false
    @State private var importing = false
    @State private var message: String?

    var body: some View {
        if remote.api != nil {
            Button {
                if registry.hasAliyunKey || (registry.hasGPTKey && !registry.usesManagerGPT) {
                    confirming = true
                } else {
                    start()
                }
            } label: {
                HStack {
                    Label("一键配置 GPT 和阿里云", systemImage: "key.fill")
                    if importing { Spacer(); ProgressView() }
                }
            }
            .disabled(importing)
            .confirmationDialog("更新模型配置", isPresented: $confirming, titleVisibility: .visible) {
                Button("确认更新") { start() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("阿里云密钥将替换本机已保存的密钥。GPT 将由 Manager 代为调用，原个人配置会保留。")
            }
            .onChange(of: remote.sessionID) { _, _ in message = nil }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func start() {
        guard !importing, let api = remote.api, let owner = remote.owner else { return }
        let session = remote.sessionID
        let epoch = registry.callEpoch
        importing = true
        message = nil
        Task { @MainActor in
            defer { importing = false }
            do {
                let setup = try await api.modelSetup(for: owner)
                guard remote.sessionID == session else { return }
                guard registry.callEpoch == epoch else {
                    message = "模型设置已变更，请重新确认后再配置。"
                    return
                }
                do {
                    try registry.installRemoteModels(setup, owner: owner.accountId)
                    message = "GPT 和国内文字模型由 Manager 代调。阿里云密钥已存入本机钥匙串，转写仍由设备直连百炼。"
                } catch {
                    message = "无法保存模型设置，原配置已保留。请解锁设备后重试。"
                }
            } catch {
                guard remote.sessionID == session else { return }
                switch error {
                case RemoteFailure.expired:
                    remote.signOut(expired: true)
                    remote.showLogin = true
                case RemoteFailure.forbidden, RemoteFailure.wrongOwner:
                    message = "当前账号无权导入密钥，请检查登录账号。"
                default:
                    message = "导入失败，原配置已保留。请检查网络和服务器的两份密钥配置。"
                }
            }
        }
    }
}

struct AtlasRoutingSettingsView: View {
    @EnvironmentObject private var remote: RemoteAccount
    @AppStorage(AtlasRoutingSettings.trafficKey) private var refreshTraffic = true
    @AppStorage(AtlasRoutingSettings.preferDrivingKey) private var preferAmapDriving = false
    @AppStorage(AtlasRoutingSettings.lanesKey) private var showsLanes = true
    @State private var key = ""
    @State private var hasSavedKey: Bool?
    @State private var managed = false
    @State private var error: String?
    @State private var confirmingRemoval = false

    var body: some View {
        Form {
            Section {
                LabeledContent("高德 Web 服务", value: status)
                if remote.api != nil {
                    if remote.atlasSync == .fetching {
                        ProgressView("正在同步配置")
                    } else {
                        Button(remote.atlasSync == .retry ? "同步失败，重新获取" : "刷新 Venus 配置") {
                            remote.refreshAtlasKey(force: true)
                        }
                    }
                } else if !managed {
                    Button("登录 Venus 自动配置") { remote.showLogin = true }
                }
                if managed {
                    if remote.api == nil {
                        Button("移除本机 Venus 配置", role: .destructive) { confirmingRemoval = true }
                    }
                } else if hasSavedKey != nil {
                    DisclosureGroup("手动配置") {
                        SecureField(hasSavedKey == true ? "更新 Web 服务 Key" : "高德 Web 服务 Key", text: $key)
                            .textContentType(.password)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Button("保存 Key") { save(key) }
                            .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        if hasSavedKey == true {
                            Button("移除个人 Key", role: .destructive) { confirmingRemoval = true }
                        }
                        Link("申请高德 Web 服务 Key",
                             destination: URL(string: "https://lbs.amap.com/api/webservice/create-project-and-key")!)
                    }
                }
            } footer: {
                Text("登录 Venus 后自动同步，Key 保存在本机钥匙串，退出后仍可使用。四隅直接向高德发送路线所需的坐标。")
            }
            if hasSavedKey == true {
                Section {
                    Toggle("驾车优先使用高德路线", isOn: $preferAmapDriving)
                    Toggle("导航中刷新高德路况", isOn: $refreshTraffic)
                } footer: {
                    Text("高德驾车导航每分钟向高德发送路线上的当前位置及剩余站点坐标。每段行程各消耗一次路径规划额度，必要时另需坐标转换。严重拥堵时提示更快路线，确认后才切换。")
                }
            }
            Section {
                Toggle("路口车道示意", isOn: $showsLanes)
                AtlasRegionSettings()
                Link("© OpenStreetMap 贡献者 · ODbL", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
                if let city = AtlasStreetMap.dataURL {
                    ShareLink(item: city) { Label("导出离线街道与建筑数据", systemImage: "square.and.arrow.up") }
                }
                if let data = AtlasLaneGuidance.dataURL {
                    ShareLink(item: data) { Label("导出离线车道数据", systemImage: "square.and.arrow.up") }
                }
            } footer: {
                Text("驾车时按已记录的车道数和转向绘制。资料随应用离线提供，覆盖情况随路段而异。")
            }
            if let error { Section { Text(error).foregroundStyle(AppTheme.terracotta) } }
        }
        .navigationTitle("四隅路线服务")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: remote.atlasSync) { readKeys() }
        .confirmationDialog(managed ? "移除本机配置？下次登录会重新获取。" : "移除个人 Key？",
                            isPresented: $confirmingRemoval, titleVisibility: .visible) {
            Button("移除", role: .destructive) {
                if managed, let owner = remote.owner, remote.api == nil {
                    do {
                        try AtlasRoutingSettings.setManagedKey(nil, owner: owner.accountId)
                        readKeys()
                    } catch { self.error = error.localizedDescription }
                } else if !managed { save(nil) }
            }
        }
    }

    private func readKeys() {
        do {
            managed = try AtlasRoutingSettings.managedKey() != nil
            hasSavedKey = try AtlasRoutingSettings.key() != nil
            if managed { key = "" }
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    private var status: String {
        if managed { return remote.api == nil || remote.atlasSync == .retry ? "使用本机缓存" : "Venus 已配置" }
        if let hasSavedKey { return hasSavedKey ? "使用个人 Key" : "待同步" }
        return error == nil ? "正在读取配置" : "无法读取配置"
    }

    private func save(_ value: String?) {
        do {
            try AtlasRoutingSettings.setKey(value)
            hasSavedKey = value != nil
            key = ""
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct WebSearchSettingsView: View {
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var key = ""
    @State private var error: String?
    @State private var removing = false

    var body: some View {
        Form {
            Section {
                NavigationLink { AliyunSettingsView() } label: {
                    LabeledContent("百炼原生联网", value: registry.hasAliyunWebSearch ? "已配置" : registry.hasAliyunKey ? "当前地址不支持" : "待配置")
                }
                LabeledContent("Tavily", value: registry.hasWebSearchKey ? "API Key 已保存" : "可选")
                SecureField(registry.hasWebSearchKey ? "更新 API Key" : "Tavily API Key", text: $key)
                    .textContentType(.password)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("保存 API Key") { save(key) }
                    .disabled(key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if registry.hasWebSearchKey {
                    Button("移除 API Key", role: .destructive) { removing = true }
                }
            } footer: {
                Text("选择支持原生联网的百炼模型后，应用优先用百炼检索。其他情况使用已配置的 Tavily。检索服务只接收本轮搜索文字，答复由当前对话模型生成。")
            }
            Section {
                Link("获取 Tavily API Key", destination: URL(string: "https://app.tavily.com/")!)
            }
            if let error { Section { Text(error).foregroundStyle(AppTheme.terracotta) } }
        }
        .navigationTitle("联网搜索")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("移除这个 API Key？", isPresented: $removing, titleVisibility: .visible) {
            Button("移除", role: .destructive) { save(nil) }
        }
    }

    private func save(_ value: String?) {
        do {
            try registry.setWebSearchKey(value)
            key = ""
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct ModelListView: View {
    @ObservedObject private var registry = ModelRegistry.shared
    var body: some View {
        List {
            Section {
                NavigationLink("使用列表") { ModelBindingsView() }
            }
            Section("模型列表") {
                ForEach(registry.configurations) { config in
                    NavigationLink {
                        ScrollView { AliyunUsageCard(configuration: config).padding() }
                            .navigationTitle(config.displayTitle).navigationBarTitleDisplayMode(.inline)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            ModelLabel(title: config.displayTitle, provider: config.displayProvider).font(.headline)
                            if config.displayTitle != config.modelID {
                                Text(config.modelID).font(.caption).foregroundStyle(.secondary)
                            }
                            Text(registry.status(config)).font(.caption).foregroundStyle(AppTheme.pine)
                        }.padding(.vertical, 4)
                    }.padding(.vertical, 4)
                }
            }
        }.navigationTitle("模型列表")
    }
}

struct ModelBindingsView: View {
    @ObservedObject private var registry = ModelRegistry.shared
    var body: some View {
        List {
            Section { ModelBindingPanel(purpose: .dialogue); ModelBindingPanel(purpose: .summary); ModelBindingPanel(purpose: .search); ModelBindingPanel(purpose: .transcription); ModelBindingPanel(purpose: .recordingSummary); ModelBindingPanel(purpose: .recordingTranscription); ModelBindingPanel(purpose: .routePlanning) }
            if let model = registry.selected(.dialogue) {
                Section {
                    ModelLabel(title: "默认模型 · " + model.displayTitle, provider: model.displayProvider)
                        .font(.caption)
                }
            }
        }.navigationTitle("使用列表")
    }
}

struct ModelBindingPanel: View {
    let purpose: ModelPurpose
    var conversation: ModelConversation? = nil
    var onManage: (() -> Void)? = nil
    @EnvironmentObject private var navigation: AppNavigation
    var onModelChanged: () -> Void = {}
    @ObservedObject private var registry = ModelRegistry.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(purpose.title + "模型").font(.headline)
            if purpose == .transcription || purpose == .recordingTranscription {
                if let model = registry.selected(purpose) {
                    ModelLabel(title: model.modelID, provider: model.displayProvider).font(.subheadline)
                }
            } else if conversation == nil && (purpose == .search || purpose == .recordingSummary || purpose == .routePlanning) {
                Text("对话内可单独选择模型").font(.subheadline)
            } else {
                ConversationModelControl(purpose: purpose, conversation: conversation, onModelChanged: onModelChanged)
                if conversation == nil, let selected = registry.selected(purpose), AliyunModels.contains(selected.id) {
                    AliyunUsageCard(configuration: selected)
                }
            }
            Group {
                if let onManage {
                    Button("管理模型配置", action: onManage)
                } else if navigation.settings != nil {
                    NavigationLink("管理模型配置", value: SettingsRoute.models)
                } else {
                    Button("管理模型配置") { navigation.openModels() }
                }
            }.font(.caption).buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }
}

struct GPTFastButton: View {
    let enabled: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            Label("加速", systemImage: enabled ? "bolt.fill" : "bolt")
                .font(.caption.weight(.semibold))
                .fixedSize()
                .padding(.horizontal, 9)
                .frame(height: 30)
                .foregroundStyle(enabled ? Color.white : AppTheme.pine)
                .background(enabled ? AppTheme.pine : AppTheme.sage, in: Capsule())
                .frame(minHeight: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(enabled ? "已开启" : "已关闭")
        .accessibilityHint("请求更快的回复，费用可能更高")
        .accessibilityAddTraits(enabled ? .isSelected : [])
    }
}

struct ConversationModelControl: View {
    let purpose: ModelPurpose
    var conversation: ModelConversation? = nil
    var onModelChanged: () -> Void = {}
    var compact = false
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var showingModelPicker = false
    @State private var showingReasoning = false
    @State private var error: String?

    private var selected: ModelConfiguration? { registry.selected(purpose, conversation: conversation) }
    private var manual: ConversationModelSelection? {
        if let conversation { return registry.activeModel(for: conversation) }
        guard let id = registry.manualTextModel(purpose), id == selected?.id else { return nil }
        return ConversationModelSelection(id)
    }
    private var modelTitle: String { selected?.displayTitle ?? "选择对话模型" }
    private var efforts: [ModelReasoningEffort] {
        guard let selected else { return [] }
        return selected.id == GPTModel.id ? registry.gptEfforts(for: selected.modelID) :
            registry.availableDomesticModels.first(where: { $0.id == selected.id })?.reasoningEfforts ?? []
    }

    private var reasoningEffort: ModelReasoningEffort? { selected?.generation.reasoningEffort }
    private var showsModelTitle: Bool {
        if compact, case .assistant = conversation { return false }
        return true
    }

    var body: some View {
        HStack(spacing: compact ? 2 : 8) {
            if compact { modelButton }
            if let conversation {
                if let selected, selected.id == GPTModel.id, registry.supportsFast(selected.modelID) {
                    GPTFastButton(enabled: selected.generation.fast == true) {
                        do {
                            try registry.setFast(selected.generation.fast != true, for: conversation)
                            onModelChanged()
                        } catch { self.error = error.localizedDescription }
                    }
                }
                reasoningMenu.layoutPriority(1)
            }
            if !compact {
                Spacer(minLength: 0)
                modelButton
            }
        }
        .font(.caption.weight(.medium))
        .alert("更新对话模型失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
    }

    private var modelButton: some View {
        Button { showingModelPicker = true } label: {
            HStack(spacing: 5) {
                ModelIcon(modelID: selected?.modelID ?? "", size: compact ? 22 : 17)
                    .id(selected?.modelID)
                    .transition(.opacity)
                if showsModelTitle {
                    ModelLabel(title: modelTitle, provider: selected?.displayProvider)
                        .frame(maxWidth: compact ? 160 : nil)
                    Image(systemName: "chevron.down").font(.caption2)
                }
            }
            .frame(minWidth: compact ? 40 : nil, minHeight: 44)
            .contentShape(Rectangle())
            .foregroundStyle(compact ? ChatColors.accent : AppTheme.pine)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("模型")
        .accessibilityValue([modelTitle, selected?.displayProvider].compactMap { $0 }.joined(separator: " "))
        .background {
            ModelPickerAnchor(isPresented: showingModelPicker, content: ConversationModelPicker(
                selection: manual,
                onSelect: select, onClose: { showingModelPicker = false }
            ))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
        }
    }

    private var reasoningMenu: some View {
        let value = efforts.isEmpty ? "使用模型默认设置" : reasoningEffort?.title ?? "自动"
        return Button { showingReasoning = true } label: {
            HStack(spacing: 4) {
                if compact {
                    Image(systemName: reasoningEffort == nil ? "lightbulb" : "lightbulb.fill")
                        .font(.body).frame(width: 40)
                } else {
                    ViewThatFits(in: .horizontal) {
                        Text("推理程度 · " + value).fixedSize()
                        Text("推理 · " + value).fixedSize()
                        Text(value).lineLimit(1)
                    }
                    if !efforts.isEmpty { Image(systemName: "chevron.down").font(.caption2) }
                }
            }
            .frame(minHeight: 38)
            .contentShape(Rectangle())
            .foregroundStyle(compact ? (reasoningEffort == nil ? Color.secondary : ChatColors.accent) :
                                (efforts.isEmpty ? AppTheme.secondary : AppTheme.pine))
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showingReasoning) {
            ReasoningSheet(efforts: efforts, selection: reasoningEffort, onSelect: setReasoning)
        }
        .accessibilityLabel("推理程度")
        .accessibilityValue(value)
    }

    private func setReasoning(_ effort: ModelReasoningEffort?) {
        guard let conversation else { return }
        do {
            try registry.setReasoning(effort, for: conversation)
            onModelChanged()
        }
        catch { self.error = error.localizedDescription }
    }

    private func select(_ selection: ConversationModelSelection?) throws {
        guard selection != manual || (selection == nil && conversation != nil) else { return }
        if let conversation {
            try registry.selectModel(selection, for: conversation)
            onModelChanged()
        } else { try registry.bind(selection?.providerID, to: purpose) }
    }
}

struct ReasoningSheet: View {
    let efforts: [ModelReasoningEffort]
    let selection: ModelReasoningEffort?
    let onSelect: (ModelReasoningEffort?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var position: Int?

    private var choices: [ModelReasoningEffort?] {
        let sorted = ModelReasoningEffort.allCases.filter { efforts.contains($0) }
        return sorted.contains(.none) ? [ModelReasoningEffort.none, nil] + sorted.dropFirst().map(Optional.some)
            : [nil] + sorted.map(Optional.some)
    }
    private var index: Int { position ?? choices.firstIndex(of: selection) ?? choices.firstIndex(of: nil) ?? 0 }
    private var current: ModelReasoningEffort? { choices[ index ] }
    private var detail: String {
        switch current {
        case .none: return "使用模型或供应商的默认设置"
        case .some(.none): return "直接回答，关闭额外推理"
        case .minimal, .low: return "适合简短问答和日常整理"
        case .medium: return "兼顾回答速度和推理深度"
        case .high, .xhigh, .max: return "适合多步骤分析，可能需要更长时间"
        }
    }

    var body: some View {
        VStack(spacing: 16) {
            Label(current?.title ?? "自动", systemImage: "lightbulb")
                .font(.title3.weight(.semibold)).foregroundStyle(ChatColors.accent)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            if !efforts.isEmpty {
                track
                Button("完成") { onSelect(current); dismiss() }
                    .buttonStyle(.borderedProminent).tint(ChatColors.accent)
            } else {
                Text("此模型只提供自动推理").font(.footnote).foregroundStyle(.secondary)
                Button("完成") { dismiss() }
            }
        }
        .padding(.horizontal, 26).padding(.vertical, 20)
        .frame(maxWidth: .infinity)
        .presentationDetents([.height(234), .medium])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(26)
    }

    private var track: some View {
        GeometryReader { proxy in
            let width = max(1, proxy.size.width - 38)
            let step = width / CGFloat(choices.count - 1)
            let offset = step * CGFloat(index)
            ZStack(alignment: .leading) {
                Capsule().fill(ChatColors.bubble).frame(height: 32)
                Capsule().fill(ChatColors.accent).frame(width: offset + 38, height: 32)
                ForEach(choices.indices, id: \.self) { i in
                    Circle().fill(i <= index ? Color.white : Color.secondary.opacity(0.45))
                        .frame(width: 7, height: 7).offset(x: 15.5 + step * CGFloat(i))
                }
                Circle().fill(.white).frame(width: 38, height: 38)
                    .shadow(color: .black.opacity(0.15), radius: 5, y: 2).offset(x: offset)
            }
            .frame(height: 48).contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                let nearest = Int(((value.location.x - 19) / step).rounded())
                position = min(max(nearest, 0), choices.count - 1)
            })
            .animation(.snappy(duration: 0.15), value: index)
            .sensoryFeedback(.selection, trigger: index)
            .accessibilityElement()
            .accessibilityLabel("推理强度")
            .accessibilityValue(current?.title ?? "自动")
            .accessibilityAdjustableAction { direction in
                if direction == .increment { position = min(index + 1, choices.count - 1) }
                if direction == .decrement { position = max(0, index - 1) }
            }
        }
        .frame(height: 48)
    }
}

private struct ConversationModelPicker: View {
    static let width: CGFloat = 326

    let selection: ConversationModelSelection?
    let onSelect: (ConversationModelSelection?) throws -> Void
    let onClose: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight: CGFloat = 40
    @State private var error: String?

    @ObservedObject private var registry = ModelRegistry.shared
    private var listHeight: CGFloat {
        rowHeight * CGFloat(registry.availableGPTModels.count + registry.configurations.filter(\.textCapable).count)
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(registry.availableGPTModels, id: \.self) { id in
                        let isDefault = id == registry.defaultGPTModel
                        row(id + (isDefault ? " · 默认" : ""), modelID: id, provider: registry.gptConfiguration.displayProvider,
                            selected: (selection?.providerID ?? GPTModel.id) == GPTModel.id &&
                                (selection?.gptModelID ?? registry.defaultGPTModel) == id) {
                            choose(isDefault ? nil : ConversationModelSelection(GPTModel.id, gptModelID: id))
                        }
                    }
                    ForEach(registry.configurations.filter(\.textCapable)) { model in
                        row(model.displayTitle, modelID: model.modelID, provider: model.displayProvider, selected: selection?.providerID == model.id) {
                            choose(ConversationModelSelection(model.id))
                        }
                    }
                }
            }
            .frame(idealHeight: listHeight, maxHeight: listHeight)
            if let error {
                Divider()
                Text(error).font(.caption).foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
            }
        }
        .frame(idealWidth: Self.width, maxWidth: Self.width)
        .font(.subheadline)
        .padding(.vertical, 4)
        .tint(AppTheme.pine)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(AppTheme.line, lineWidth: 1).allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
        .accessibilityAction(.escape, onClose)
    }

    private func row(_ title: String, modelID: String, provider: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                ModelIcon(modelID: modelID, size: 19)
                ModelLabel(title: title, provider: provider).foregroundStyle(AppTheme.ink)
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(AppTheme.pine) }
            }
            .padding(.horizontal, 12)
            .frame(height: rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func choose(_ selection: ConversationModelSelection?) {
        do {
            try onSelect(selection)
            onClose()
        } catch { self.error = error.localizedDescription }
    }
}

private struct ModelPickerAnchor: UIViewControllerRepresentable {
    let isPresented: Bool
    let content: ConversationModelPicker

    func makeUIViewController(context: Context) -> ModelPickerAnchorController {
        ModelPickerAnchorController()
    }

    func updateUIViewController(_ controller: ModelPickerAnchorController, context: Context) {
        controller.update(isPresented ? content : nil)
    }

    static func dismantleUIViewController(_ controller: ModelPickerAnchorController, coordinator: ()) {
        controller.update(nil)
    }
}

private final class ModelPickerAnchorController: UIViewController, UIViewControllerTransitioningDelegate {
    private var content: ConversationModelPicker?
    private var picker: UIHostingController<ConversationModelPicker>?

    override func loadView() {
        view = UIView()
        view.isUserInteractionEnabled = false
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        showPickerIfNeeded()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        picker?.presentationController?.containerView?.setNeedsLayout()
    }

    func update(_ content: ConversationModelPicker?) {
        self.content = content
        guard let content else {
            picker?.dismiss(animated: false)
            picker = nil
            return
        }
        if let picker {
            picker.rootView = content
            picker.presentationController?.containerView?.setNeedsLayout()
        } else {
            DispatchQueue.main.async { [weak self] in self?.showPickerIfNeeded() }
        }
    }

    private func showPickerIfNeeded() {
        guard picker == nil, let content, viewIfLoaded?.window != nil else { return }
        let host = UIHostingController(rootView: content)
        host.modalPresentationStyle = .custom
        host.transitioningDelegate = self
        host.safeAreaRegions = []
        host.sizingOptions = .preferredContentSize
        host.preferredContentSize = host.sizeThatFits(in: CGSize(
            width: ConversationModelPicker.width, height: UIView.layoutFittingExpandedSize.height
        ))
        host.view.backgroundColor = .clear
        host.view.accessibilityViewIsModal = true
        picker = host
        present(host, animated: false)
    }

    func presentationController(forPresented presented: UIViewController, presenting: UIViewController?,
                                source: UIViewController) -> UIPresentationController? {
        ModelPickerPresentation(presented: presented, presenting: presenting, anchor: view) { [weak self] in
            self?.content?.onClose()
        }
    }
}

private final class ModelPickerPresentation: UIPresentationController {
    private weak var anchor: UIView?
    private let dismissPicker: () -> Void
    private let backdrop = UIControl()

    init(presented: UIViewController, presenting: UIViewController?, anchor: UIView, dismissPicker: @escaping () -> Void) {
        self.anchor = anchor
        self.dismissPicker = dismissPicker
        super.init(presentedViewController: presented, presenting: presenting)
    }

    override var shouldRemovePresentersView: Bool { false }
    override var adaptivePresentationStyle: UIModalPresentationStyle { .none }
    override func adaptivePresentationStyle(for traitCollection: UITraitCollection) -> UIModalPresentationStyle { .none }

    override var frameOfPresentedViewInContainerView: CGRect {
        guard let containerView, let anchor, let window = anchor.window else { return .zero }
        let windowSafeArea = containerView.convert(window.safeAreaLayoutGuide.layoutFrame, from: window)
        let available = containerView.bounds.intersection(windowSafeArea).insetBy(dx: 8, dy: 8)
        return Self.frame(for: anchor.convert(anchor.bounds, to: containerView),
                          size: presentedViewController.preferredContentSize, within: available)
    }

    private static func frame(for anchor: CGRect, size: CGSize, within available: CGRect) -> CGRect {
        guard available.width > 0, available.height > 0 else { return .zero }
        let gap: CGFloat = 6
        let upperEdge = min(anchor.minY - gap, available.maxY)
        let lowerEdge = max(anchor.maxY + gap, available.minY)
        let roomAbove = max(0, upperEdge - available.minY)
        let roomBelow = max(0, available.maxY - lowerEdge)
        let opensAbove = roomAbove >= size.height || roomAbove >= roomBelow
        let height = min(size.height, opensAbove ? roomAbove : roomBelow)
        let width = min(size.width, available.width)
        let left = min(max(anchor.maxX - width, available.minX), available.maxX - width)
        return CGRect(x: left, y: opensAbove ? upperEdge - height : lowerEdge, width: width, height: height)
    }

    override func presentationTransitionWillBegin() {
        guard let containerView else { return }
        backdrop.frame = containerView.bounds
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.addAction(UIAction { [weak self] _ in self?.dismissPicker() }, for: .touchUpInside)
        containerView.insertSubview(backdrop, at: 0)
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardFrameChanged),
                                               name: UIResponder.keyboardDidChangeFrameNotification, object: nil)
    }

    @objc private func keyboardFrameChanged() {
        containerView?.setNeedsLayout()
    }

    override func preferredContentSizeDidChange(forChildContentContainer container: any UIContentContainer) {
        super.preferredContentSizeDidChange(forChildContentContainer: container)
        containerView?.setNeedsLayout()
    }

    override func containerViewWillLayoutSubviews() {
        super.containerViewWillLayoutSubviews()
        presentedView?.frame = frameOfPresentedViewInContainerView
    }
}

struct AliyunUsageCard: View {
    let configuration: ModelConfiguration
    @ObservedObject private var registry = ModelRegistry.shared
    private var isTencent: Bool { configuration.baseURL == AliyunModels.tencentBaseURL }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("剩余用量（免费）", systemImage: "chart.line.uptrend.xyaxis").foregroundStyle(AppTheme.secondary)
                Spacer()
                Link("详情 ↗", destination: isTencent ? URL(string: "https://console.cloud.tencent.com/tokenhub/")! : AliyunModels.consoleURL).font(.caption)
            }
            Text(isTencent ? "需在腾讯云控制台查看" : "需在阿里云控制台查看").font(.subheadline)
            Text("API Key 无法查询免费余量；详情中可查看实际剩余量和有效期。")
                .font(.caption).foregroundStyle(AppTheme.secondary)
            Divider()
            ModelLabel(title: configuration.displayTitle, provider: configuration.displayProvider).font(.caption.weight(.medium))
            if let usage = registry.usage(for: configuration) {
                Text("本机累计使用 \(usage.total.formatted()) Token").font(.subheadline.monospacedDigit())
                Text("输入 \(usage.input.formatted()) · 输出 \(usage.output.formatted())").font(.caption.monospacedDigit()).foregroundStyle(AppTheme.secondary)
            } else { Text("本机暂无用量记录").font(.caption).foregroundStyle(AppTheme.secondary) }
            Text("仅统计此设备收到的调用用量，不代表账户余量；中断或未返回用量的请求可能未计入。")
                .font(.caption2).foregroundStyle(AppTheme.secondary)
        }.padding(14).background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 16))
    }
}

private struct AtlasRegionSettings: View {
    @ObservedObject private var storage = AtlasStreetDownloads.shared
    @AppStorage(AtlasStreetDownloads.preference) private var automatic = true
    @State private var confirming = false

    private func bytes(_ count: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    var body: some View {
        if AtlasStreetMap.dataURL == nil {
            Toggle("按需下载 3D 地图", isOn: $automatic)
            Text("3D 驾车时从 Venus Remote 下载附近区域并离线保存。可能使用蜂窝流量，下载地址对应大致区域。关闭后仍可使用已下载的地图。")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("本地地图", value: storage.storage)
                .onAppear { storage.refresh() }
            if storage.busy {
                let progress = storage.progress
                ProgressView(value: progress.fraction) {
                    LabeledContent("3D 地图下载", value: progress.label)
                } currentValueLabel: {
                    Text(bytes(progress.received) + " / " + bytes(progress.total))
                }
                .monospacedDigit()
            }
            if let failure = storage.failure {
                Text(failure).font(.caption).foregroundStyle(.secondary)
            }
            if storage.hasFiles {
                Button("清除下载的地图", role: .destructive) { confirming = true }
                    .disabled(storage.busy)
                    .confirmationDialog("清除所有已下载的 3D 地图？", isPresented: $confirming) {
                        Button("清除地图", role: .destructive) { storage.clear() }
                    }
            }
            Link("地图数据与许可", destination: AtlasStreetDownloads.license)
        }
    }
}
