import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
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
                    NavigationLink(value: SettingsRoute.gpt) { Label("GPT", systemImage: "key") }
                } footer: { Text("百炼模型默认每日轮换。选择 GPT 后会持续使用，直到切换模型。今日总结可单独选择。") }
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
                    case .storage: AppStorageAnalysisView()
                    }
                }
        }
        .onChange(of: navigation.settingsPath) { _, path in
            if path.isEmpty && navigation.returnTab != nil { navigation.returnFromSettings() }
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
                                Text(config.modelID).font(.caption).foregroundStyle(.secondary)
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
            Section { ModelBindingPanel(purpose: .dialogue); ModelBindingPanel(purpose: .summary); ModelBindingPanel(purpose: .search); ModelBindingPanel(purpose: .transcription); ModelBindingPanel(purpose: .recordingSummary); ModelBindingPanel(purpose: .recordingTranscription) }
            Section { Text("模型改名后引用保持有效；禁用、删除或调用参数变更后，旧请求会停止。配置测试仅使用固定样本。").font(.caption).foregroundStyle(.secondary) }
        }.navigationTitle("使用列表")
    }
}

struct ModelBindingPanel: View {
    let purpose: ModelPurpose
    var onManage: (() -> Void)? = nil
    @ObservedObject private var registry = ModelRegistry.shared
    @EnvironmentObject private var navigation: AppNavigation

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(purpose.title + "模型").font(.headline)
            if purpose == .transcription || purpose == .recordingTranscription {
                Text(registry.selected(purpose)?.modelID ?? "").font(.subheadline)
            } else if purpose == .search || purpose == .recordingSummary {
                Text("跟随任务对话：\(registry.selected(purpose)?.name ?? "未配置")").font(.subheadline)
            } else {
                ConversationModelControl(purpose: purpose)
                if let selected = registry.selected(purpose), AliyunModels.contains(selected.id) { AliyunUsageCard(configuration: selected) }
            }
            Button("管理模型配置") { if let onManage { onManage() } else { navigation.openModels() } }
                .font(.caption).buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }
}

struct ConversationModelControl<Actions: View>: View {
    let purpose: ModelPurpose
    var compact = false
    var modelEnabled = true
    @ViewBuilder var actions: () -> Actions
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var showingUsage = false
    @State private var showingGPTParameters = false
    @State private var error: String?
    private var selected: ModelConfiguration? { registry.selected(purpose) }
    private var selectedAliyun: ModelConfiguration? { selected.flatMap { AliyunModels.contains($0.id) ? $0 : nil } }
    private var modelTitle: String {
        if selected?.id == GPTModel.id { return "GPT" }
        return AliyunModels.models.first { $0.id == selected?.id }?.title ?? "选择对话模型"
    }

    var body: some View {
        Group {
            if compact {
                Menu {
                    actions()
                    Section {
                        Menu { choices } label: { Label(modelTitle, systemImage: "sparkles") }
                            .disabled(!modelEnabled)
                        if selected?.id == GPTModel.id {
                            Button("GPT 参数", systemImage: "slider.horizontal.3") { showingGPTParameters = true }
                                .disabled(!modelEnabled)
                        }
                        if selectedAliyun != nil { Button("查看模型用量", systemImage: "chart.bar.xaxis") { showingUsage = true } }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 23)).foregroundStyle(AppTheme.pine)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("对话选项")
                .accessibilityValue(modelTitle)
                .popover(isPresented: $showingUsage, content: usage)
            } else {
                HStack(spacing: 12) {
                    Menu { choices } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "sparkles")
                            Text(modelTitle)
                            Image(systemName: "chevron.down").font(.caption2)
                        }.font(.caption.weight(.medium)).foregroundStyle(AppTheme.pine)
                    }.accessibilityLabel(purpose.title + "模型：" + (selected?.name ?? "未选择"))
                    Spacer(minLength: 0)
                    if selected?.id == GPTModel.id {
                        Button("GPT 参数", systemImage: "slider.horizontal.3") { showingGPTParameters = true }
                            .font(.caption).buttonStyle(.plain)
                            .disabled(!modelEnabled)
                    } else if selectedAliyun != nil {
                        Button { showingUsage = true } label: {
                            Image(systemName: "chart.bar.xaxis").foregroundStyle(AppTheme.pine).padding(8)
                                .background(AppTheme.sage, in: Capsule())
                        }.buttonStyle(.plain).accessibilityLabel("查看模型用量")
                            .popover(isPresented: $showingUsage, content: usage)
                    }
                }
            }
        }
        .sheet(isPresented: $showingGPTParameters) { GPTParametersSheet() }
        .alert("切换模型失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
    }

    @ViewBuilder private var choices: some View {
        let manualID = registry.manualTextModel(purpose)
        Button { select(nil) } label: {
            if manualID == nil { Label("每日轮换", systemImage: "checkmark") }
            else { Text("每日轮换") }
        }
        Button { select(GPTModel.id) } label: {
            if manualID == GPTModel.id { Label("GPT", systemImage: "checkmark") }
            else { Text("GPT") }
        }
        ForEach(AliyunModels.models) { model in
            let title = model.title + (model.directSupply ? " · 阿里直供" : "")
            Button { select(model.id) } label: {
                if manualID == model.id { Label(title, systemImage: "checkmark") }
                else { Text(title) }
            }
        }
    }

    @ViewBuilder private func usage() -> some View {
        if let selected = selectedAliyun {
            AliyunUsageCard(configuration: selected).padding(20).frame(idealWidth: 340)
                .presentationCompactAdaptation(.popover)
        }
    }

    private func select(_ id: UUID?) {
        do { try registry.bind(id, to: purpose) }
        catch { self.error = error.localizedDescription }
    }
}

extension ConversationModelControl where Actions == EmptyView {
    init(purpose: ModelPurpose) {
        self.init(purpose: purpose) { EmptyView() }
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
