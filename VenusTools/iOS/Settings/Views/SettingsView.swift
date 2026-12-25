import AuthenticationServices
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct SettingsView: View {
    let appleAccount: AppleAccountStore
    @AppStorage(AppSkin.storageKey) private var skin = AppSkin.classic.rawValue
    @ObservedObject private var registry = ModelRegistry.shared
    @EnvironmentObject private var navigation: AppNavigation
    private static let buildVersion: String = {
        guard let url = Bundle.main.url(forResource: "VenusBuildVersion", withExtension: "plist"),
              let data = try? Data(contentsOf: url),
              let values = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: String],
              let version = values["Version"] else { return "—" }
        return version
    }()

    private var selectedSkin: AppSkin { AppSkin(rawValue: skin) ?? .classic }
    var body: some View {
        NavigationStack(path: $navigation.settingsPath) {
            List {
                RemoteAccountSection()
                AppleAccountSection(account: appleAccount)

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
                    NavigationLink(value: SettingsRoute.models) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("模型列表")
                            Text("\(registry.configurations.count) 个具名配置 · 供各工具引用").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    NavigationLink("使用列表") { ModelBindingsView() }
                    RemoteModelKeyButton()
                    NavigationLink(value: SettingsRoute.gpt) {
                        providerLabel("GPT", logo: "OpenAILogo", artworkSize: 40)
                    }
                    NavigationLink(value: SettingsRoute.aliyun) {
                        providerLabel("阿里云", logo: "AliyunLogo", artworkSize: 33)
                    }
                    NavigationLink { WebSearchSettingsView() } label: {
                        Label("联网搜索", systemImage: "globe")
                    }
                } footer: { Text("对话默认使用每日轮换的阿里云模型。手动选择会保存在各自对话中。") }
                Section {
                    NavigationLink(value: SettingsRoute.atlasRouting) {
                        Label("四隅路线服务", systemImage: "map")
                    }
                }
                Section {
                    NavigationLink(value: SettingsRoute.storage) {
                        Label("存储空间分析", systemImage: "internaldrive")
                    }
                    LabeledContent {
                        Text(verbatim: Self.buildVersion).monospacedDigit().textSelection(.enabled)
                    } label: {
                        Text("版本号")
                    }
                }
                if let error = registry.storageError { Section { Text(error).foregroundStyle(.red) } }
            }.navigationTitle("设置")
                .navigationDestination(for: SettingsRoute.self) { route in
                    switch route {
                    case .models: ModelListView()
                    case .gpt: GPTSettingsView()
                    case .aliyun: AliyunSettingsView()
                    case .storage: AppStorageAnalysisView()
                    case .atlasRouting: AtlasRoutingSettingsView()
                    }
                }
        }
        .onChange(of: navigation.settingsPath) { _, path in
            if path.isEmpty && navigation.returnTab != nil { navigation.returnFromSettings() }
        }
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
                    message = "GPT 已由 Manager 代调。阿里云密钥已存入本机钥匙串，退出账号后仍可直连百炼。"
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
    @EnvironmentObject private var navigation: AppNavigation
    @AppStorage(AtlasRoutingSettings.trafficKey) private var refreshTraffic = true
    @AppStorage(AtlasRoutingSettings.preferDrivingKey) private var preferAmapDriving = false
    @AppStorage(AtlasRoutingSettings.lanesKey) private var showsLanes = true
    @State private var key = ""
    @State private var hasSavedKey: Bool?
    @State private var managed = false
    @State private var error: String?
    @State private var confirmingRemoval = false

    private var returnsToAtlas: Bool {
        navigation.returnTab == AppNavigation.atlasTab && navigation.settingsPath == [.atlasRouting]
    }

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
        .navigationBarBackButtonHidden(returnsToAtlas)
        .toolbar {
            if returnsToAtlas {
                ToolbarItem(placement: .topBarLeading) {
                    Button { navigation.returnFromSettings() } label: { Label("返回四隅", systemImage: "chevron.left") }
                }
            }
        }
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
                NavigationLink { GPTSettingsView() } label: {
                    LabeledContent("GPT 联网", value: registry.gptWebSearchConfiguration() == nil ? "待配置" : "可用")
                }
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
                Text("选择支持原生联网的百炼模型后，应用优先用百炼检索。其他情况优先用 Tavily，再用已配置的 GPT。检索服务只接收本轮搜索文字，答复由当前对话模型生成。")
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

private struct AppleAccountSection: View {
    @ObservedObject var account: AppleAccountStore
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Section("账户") {
            if let profile = account.profile {
                HStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.fill")
                        .font(.system(size: 42))
                        .foregroundStyle(AppTheme.pine)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 4) {
                        if let name = profile.name {
                            Text(name).font(.headline)
                            Text("已通过 Apple 登录").font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("已通过 Apple 登录")
                        }
                    }
                }
                Button("退出登录", role: .destructive, action: account.signOut)
            } else if AppleAccountStore.isSignInEnabled {
                SignInWithAppleButton(.signIn, onRequest: account.prepareSignIn, onCompletion: account.completeSignIn)
                    .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                    .frame(height: 44)
            } else {
                Label("当前签名不支持 Apple 登录", systemImage: "person.crop.circle")
                    .foregroundStyle(.secondary)
            }
            if let errorMessage = account.errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(.red)
            }
        }
    }
}

struct ModelListView: View {
    @EnvironmentObject private var navigation: AppNavigation
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var adding = false
    @State private var deleting: ModelConfiguration?
    @State private var importer = false
    @State private var importData: Data?
    @State private var importPassword = ""
    @State private var importSheet = false
    @State private var importError: String?
    @State private var message: String?
    var body: some View {
        List {
            Section {
                NavigationLink("使用列表") { ModelBindingsView() }
                Button("导入加密初始化文件") { importer = true }
            }
            Section("模型列表") {
                if registry.configurations.isEmpty { Text("添加第一个具名配置，工具即可按名称选择。") }
                ForEach(registry.configurations) { config in
                    if AliyunModels.contains(config.id) {
                        NavigationLink {
                            ScrollView { AliyunUsageCard(configuration: config).padding() }
                                .navigationTitle(config.name).navigationBarTitleDisplayMode(.inline)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(config.name).font(.headline)
                                Text(config.modelID).font(.caption).foregroundStyle(.secondary)
                                Text(registry.status(config)).font(.caption).foregroundStyle(AppTheme.pine)
                            }.padding(.vertical, 4)
                        }.padding(.vertical, 4)
                    } else if config.id == GPTModel.id {
                        NavigationLink(value: SettingsRoute.gpt) {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("GPT").font(.headline)
                                Text(registry.status(config)).font(.caption).foregroundStyle(AppTheme.pine)
                            }.padding(.vertical, 4)
                        }
                    } else {
                    NavigationLink { ModelConfigurationEditor(configuration: config) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(config.name).font(.headline)
                            Text("\(config.execution.title) · \(config.provider)").font(.caption)
                            Text(config.modelID).font(.caption2).foregroundStyle(.secondary)
                            Text("\(registry.status(config)) · \(config.capabilityTitle) · \(registry.references(config.id).count) 个功能引用").font(.caption2).foregroundStyle(.secondary)
                            if let test = config.validTest { Text("最近测试 \(test.date.formatted())").font(.caption2).foregroundStyle(.secondary) }
                        }
                    }.swipeActions { Button("删除", role: .destructive) { deleting = config } }
                    }
                }
            }
        }.navigationTitle("模型列表")
            .navigationBarBackButtonHidden(navigation.returnTab != nil && navigation.settingsPath == [.models])
            .toolbar {
                if navigation.returnTab != nil && navigation.settingsPath == [.models] {
                    ToolbarItem(placement: .topBarLeading) { Button { navigation.returnFromSettings() } label: { Label("返回任务", systemImage: "chevron.left") } }
                }
            }
            .sheet(item: $deleting) { ModelDeleteView(configuration: $0) }
            .fileImporter(isPresented: $importer, allowedContentTypes: [.data, .json]) { result in
                do {
                    let url = try result.get(), granted = url.startAccessingSecurityScopedResource()
                    defer { if granted { url.stopAccessingSecurityScopedResource() } }
                    guard (try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 100_001) <= 100_000 else { throw ModelFailure("初始化文件过大") }
                    importData = try Data(contentsOf: url); importPassword = ""; importError = nil; importSheet = true
                } catch { message = "无法读取初始化文件，请重新选择" }
            }
            .sheet(isPresented: $importSheet, onDismiss: { importData = nil; importPassword = "" }) {
                NavigationStack { Form {
                    Text("此文件用于本次私人初始化。导入后密钥只写入手机 Keychain，不改变任何工具的模型选择。")
                    SecureField("初始化口令", text: $importPassword).textInputAutocapitalization(.never).autocorrectionDisabled()
                    Button("解密并导入") {
                        do {
                            guard let bytes = importData else { return }
                            try registry.importSetup(bytes, passphrase: importPassword)
                            importSheet = false; message = "模型凭据已导入。请打开配置测试，再为所需工具选择模型。"
                        } catch { importError = error.localizedDescription }
                    }
                    if let importError { Text(importError).foregroundStyle(.red) }
                }.navigationTitle("导入初始化").toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { importSheet = false } } } }
            }
            .alert("模型配置", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) { Button("知道了") { message = nil } } message: { Text(message ?? "") }
    }
}

private struct ModelDeleteView: View {
    let configuration: ModelConfiguration
    @ObservedObject private var registry = ModelRegistry.shared
    @Environment(\.dismiss) private var dismiss
    @State private var replacement: UUID?
    @State private var error: String?
    var body: some View {
        NavigationStack { Form {
            Text("删除“\(configuration.name)”？模型资源、任务和已保存文本会保留，专属凭据会从手机清理。")
            let references = registry.references(configuration.id)
            if !references.isEmpty {
                Text("正在引用：\(references.map(\.title).joined(separator: "、"))；智能查找跟随对话。")
                Picker("引用处理", selection: $replacement) {
                    Text("解除以上引用").tag(UUID?.none)
                    ForEach(registry.configurations.filter { candidate in candidate.id != configuration.id && candidate.enabled && references.allSatisfy({ $0.accepts(candidate) }) }) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            if let error { Text(error).foregroundStyle(.red) }
            Button("确认删除", role: .destructive) {
                do { try registry.delete(configuration, replacingWith: replacement); dismiss() }
                catch { self.error = error.localizedDescription }
            }
        }.navigationTitle("删除模型配置").toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } } }
    }
}

struct ModelBindingsView: View {
    var body: some View {
        List {
            Section { ModelBindingPanel(purpose: .dialogue); ModelBindingPanel(purpose: .summary); ModelBindingPanel(purpose: .search); ModelBindingPanel(purpose: .transcription); ModelBindingPanel(purpose: .recordingSummary); ModelBindingPanel(purpose: .recordingTranscription); ModelBindingPanel(purpose: .routePlanning) }
            Section { Text("模型改名后引用保持有效；禁用、删除或调用参数变更后，旧请求会停止。配置测试仅使用固定样本。").font(.caption).foregroundStyle(.secondary) }
        }.navigationTitle("使用列表")
    }
}

struct ModelBindingPanel: View {
    let purpose: ModelPurpose
    var conversation: ModelConversation? = nil
    var onManage: (() -> Void)? = nil
    var onModelChanged: () -> Void = {}
    @ObservedObject private var registry = ModelRegistry.shared
    @EnvironmentObject private var navigation: AppNavigation

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(purpose.title + "模型").font(.headline)
            if purpose == .transcription || purpose == .recordingTranscription {
                Text(registry.selected(purpose)?.modelID ?? "").font(.subheadline)
            } else if conversation == nil && (purpose == .search || purpose == .recordingSummary || purpose == .routePlanning) {
                Text("对话内可单独选择模型").font(.subheadline)
            } else {
                ConversationModelControl(purpose: purpose, conversation: conversation, onModelChanged: onModelChanged)
                if let selected = registry.selected(purpose, conversation: conversation), AliyunModels.contains(selected.id) { AliyunUsageCard(configuration: selected) }
            }
            Button("管理模型配置") { if let onManage { onManage() } else { navigation.openModels() } }
                .font(.caption).buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }
}

struct ConversationModelControl: View {
    let purpose: ModelPurpose
    var conversation: ModelConversation? = nil
    var onModelChanged: () -> Void = {}
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var showingUsage = false
    @State private var showingModelPicker = false
    @State private var pickerGPTModels: [String] = []
    @State private var error: String?

    private var selected: ModelConfiguration? { registry.selected(purpose, conversation: conversation) }
    private var manual: ConversationModelSelection? {
        if let conversation { return registry.activeModel(for: conversation) }
        guard let id = registry.manualTextModel(purpose), id == selected?.id else { return nil }
        return ConversationModelSelection(id)
    }
    private var selectedAliyun: ModelConfiguration? { selected.flatMap { AliyunModels.contains($0.id) ? $0 : nil } }
    private var modelTitle: String {
        if selected?.id == GPTModel.id, let selected { return selected.modelID }
        guard let selected else { return "选择对话模型" }
        return AliyunModels.model(selected.id)?.title ?? selected.name
    }
    private var efforts: [ModelReasoningEffort] {
        guard let selected else { return [] }
        if selected.id == GPTModel.id { return GPTModel.reasoningEfforts(for: selected.modelID) }
        return AliyunModels.model(selected.id)?.reasoningEfforts ?? []
    }

    private var reasoningEffort: ModelReasoningEffort? { selected?.generation.reasoningEffort }

    var body: some View {
        HStack(spacing: 12) {
            if conversation != nil { reasoningMenu }
            if selectedAliyun != nil {
                Button { showingUsage = true } label: {
                    Image(systemName: "chart.bar.xaxis").foregroundStyle(AppTheme.pine).padding(8)
                        .background(AppTheme.sage, in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel("查看模型用量")
            }
            Spacer(minLength: 0)
            Button {
                pickerGPTModels = registry.availableGPTModels
                showingModelPicker = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "sparkles")
                    Text("模型 · " + modelTitle).lineLimit(1)
                    Image(systemName: "chevron.down").font(.caption2)
                }
                .frame(minHeight: 38)
                .foregroundStyle(AppTheme.pine)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("模型")
            .accessibilityValue(modelTitle)
            .background {
                ModelPickerAnchor(isPresented: showingModelPicker, content: ConversationModelPicker(
                    gptModels: pickerGPTModels, selection: manual, selectsGPTModel: conversation != nil,
                    onSelect: select, onClose: { showingModelPicker = false }
                ))
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            }
        }
        .font(.caption.weight(.medium))
        .onChange(of: registry.availableGPTModels.isEmpty) { _, empty in
            if showingModelPicker { pickerGPTModels = empty ? [] : registry.availableGPTModels }
        }
        .popover(isPresented: $showingUsage, content: usage)
        .alert("更新对话模型失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
    }

    private var reasoningMenu: some View {
        let value = efforts.isEmpty ? "不支持" : reasoningEffort?.title ?? "默认"
        return Menu {
            choice("模型默认", selected: reasoningEffort == nil) { setReasoning(nil) }
            ForEach(efforts) { effort in
                choice(effort.title, selected: reasoningEffort == effort) { setReasoning(effort) }
            }
        } label: {
            HStack(spacing: 4) {
                Text("推理程度 · " + value)
                if !efforts.isEmpty { Image(systemName: "chevron.down").font(.caption2) }
            }
            .frame(minHeight: 38)
            .foregroundStyle(efforts.isEmpty ? AppTheme.secondary : AppTheme.pine)
        }
        .disabled(efforts.isEmpty)
        .accessibilityLabel("推理程度")
        .accessibilityValue(value)
    }

    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if selected { Label(title, systemImage: "checkmark") }
            else { Text(title) }
        }
    }

    @ViewBuilder private func usage() -> some View {
        if let selected = selectedAliyun {
            AliyunUsageCard(configuration: selected).padding(20).frame(idealWidth: 340)
                .presentationCompactAdaptation(.popover)
        }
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
        guard selection?.providerID != manual?.providerID || selection?.gptModelID != manual?.gptModelID || (selection == nil && conversation != nil) else { return }
        if let conversation {
            try registry.selectModel(selection, for: conversation)
            onModelChanged()
        } else { try registry.bind(selection?.providerID, to: purpose) }
    }
}

private struct ConversationModelPicker: View {
    private enum Provider: String, Hashable { case aliyun = "阿里云", gpt = "GPT" }
    static let width: CGFloat = 252

    let gptModels: [String]
    let selection: ConversationModelSelection?
    let selectsGPTModel: Bool
    let onSelect: (ConversationModelSelection?) throws -> Void
    let onClose: () -> Void
    @ScaledMetric(relativeTo: .subheadline) private var rowHeight: CGFloat = 40
    @State private var provider: Provider
    @State private var error: String?

    init(gptModels: [String], selection: ConversationModelSelection?, selectsGPTModel: Bool,
         onSelect: @escaping (ConversationModelSelection?) throws -> Void, onClose: @escaping () -> Void) {
        self.gptModels = gptModels
        self.selection = selection
        self.selectsGPTModel = selectsGPTModel
        self.onSelect = onSelect
        self.onClose = onClose
        _provider = State(initialValue: !gptModels.isEmpty && selection?.providerID == GPTModel.id ? .gpt : .aliyun)
    }

    private var showingGPT: Bool { provider == .gpt && !gptModels.isEmpty }
    private var defaultSelected: Bool {
        if showingGPT { return selection?.providerID == GPTModel.id && selection?.gptModelID == nil }
        return selection == nil
    }

    private var listHeight: CGFloat {
        let count = showingGPT ? (selectsGPTModel ? gptModels.count : 0) : AliyunModels.models.count
        return rowHeight * CGFloat(min(count + 1, 6))
    }

    var body: some View {
        VStack(spacing: 0) {
            if !gptModels.isEmpty {
                Picker("模型服务", selection: $provider) {
                    Text(Provider.aliyun.rawValue).tag(Provider.aliyun)
                    Text(Provider.gpt.rawValue).tag(Provider.gpt)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            ScrollView {
                VStack(spacing: 0) {
                    row("默认选择", selected: defaultSelected) {
                        choose(showingGPT ? ConversationModelSelection(GPTModel.id) : nil)
                    }
                    if showingGPT {
                        if selectsGPTModel {
                            ForEach(gptModels, id: \.self) { model in
                                row(model, selected: selection?.gptModelID == model) {
                                    choose(ConversationModelSelection(GPTModel.id, gptModelID: model))
                                }
                            }
                        }
                    } else {
                        ForEach(AliyunModels.models) { model in
                            row(model.title + (model.directSupply ? " · 阿里直供" : ""), selected: selection?.providerID == model.id) {
                                choose(ConversationModelSelection(model.id))
                            }
                        }
                    }
                }
            }
            .frame(idealHeight: listHeight, maxHeight: listHeight)
            .id(provider)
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
        .onChange(of: gptModels.isEmpty) { _, empty in if empty { provider = .aliyun } }
    }

    private func row(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(title).foregroundStyle(AppTheme.ink).lineLimit(1)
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
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("剩余用量（免费）", systemImage: "chart.line.uptrend.xyaxis").foregroundStyle(AppTheme.secondary)
                Spacer()
                Link("详情 ↗", destination: AliyunModels.consoleURL).font(.caption)
            }
            Text("需在阿里云控制台查看").font(.subheadline)
            Text("API Key 无法查询免费余量；详情中可查看实际剩余量和有效期。")
                .font(.caption).foregroundStyle(AppTheme.secondary)
            Divider()
            Text(configuration.name).font(.caption.weight(.medium))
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

    var body: some View {
        if AtlasStreetMap.dataURL == nil {
            Toggle("按需下载 3D 地图", isOn: $automatic)
            Text("3D 驾车时从 Venus Remote 下载附近区域并离线保存。可能使用蜂窝流量，下载地址对应大致区域。关闭后仍可使用已下载的地图。")
                .font(.caption).foregroundStyle(.secondary)
            LabeledContent("本地地图", value: storage.busy ? "下载中…" : storage.storage)
                .onAppear { storage.refresh() }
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
