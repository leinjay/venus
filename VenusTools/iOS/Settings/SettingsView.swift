import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @AppStorage(AppSkin.storageKey) private var skin = AppSkin.classic.rawValue
    @AppStorage("diagnostics.localModels.enabled") private var diagnosticsEnabled = true
    @State private var exportingDiagnostics = false
    @State private var diagnosticsDocument = LocalModelLogDocument(data: Data())
    @State private var diagnosticsError: String?
    @ObservedObject private var registry = ModelRegistry.shared
    @EnvironmentObject private var navigation: AppNavigation
    var body: some View {
        NavigationStack(path: $navigation.settingsPath) {
            List {
                Section("外观") {
                    Picker("皮肤", selection: $skin) {
                        ForEach(AppSkin.allCases) { skin in Text(skin.title).tag(skin.rawValue) }
                    }
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles").font(.title2).foregroundStyle(AppTheme.pine)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(skin == AppSkin.sky.rawValue ? "晴空蓝" : "松林绿").foregroundStyle(AppTheme.ink)
                            Text("清爽底色 · 柔和卡片 · 清晰文字").font(.caption).foregroundStyle(AppTheme.secondary)
                        }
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
                } footer: { Text("任务对话和今日总结使用阿里云模型，可分别选择。语音使用内置 Qwen3-ASR 1.7B。") }
                Section {
                    Toggle("记录本地模型诊断日志", isOn: $diagnosticsEnabled)
                    Button("导出诊断日志") {
                        do {
                            let retained = try LocalModelDiagnostics.cleanAndRead()
                            let data = retained.isEmpty ? Data("暂无本地模型诊断记录。\n".utf8) : retained
                            diagnosticsDocument = LocalModelLogDocument(data: data)
                            exportingDiagnostics = true
                        } catch { diagnosticsError = "读取诊断日志失败：\(error.localizedDescription)" }
                    }
                } header: { Text("诊断") } footer: {
                    Text("记录本地模型的操作、时间、错误类型和代码位置，不记录录音、转写内容、提示词或密钥。日志保留一个月，最多约 256 KB；打开应用或导出时清理过期记录。")
                }
                if let error = registry.storageError { Section { Text(error).foregroundStyle(.red) } }
            }.navigationTitle("设置")
                .navigationDestination(for: SettingsRoute.self) { _ in ModelListView() }
        }
        .onChange(of: navigation.settingsPath) { _, path in
            if path.isEmpty && navigation.returnTab != nil { navigation.returnFromSettings() }
        }
        .fileExporter(isPresented: $exportingDiagnostics, document: diagnosticsDocument,
                      contentType: .plainText, defaultFilename: "Venus本地模型诊断日志") { result in
            if case .failure(let error) = result { diagnosticsError = "导出失败：\(error.localizedDescription)" }
        }
        .alert("诊断日志", isPresented: Binding(get: { diagnosticsError != nil }, set: { if !$0 { diagnosticsError = nil } })) {
            Button("好", role: .cancel) { diagnosticsError = nil }
        } message: { Text(diagnosticsError ?? "") }
    }
}

private struct LocalModelLogDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

struct ModelListView: View {
    @EnvironmentObject private var navigation: AppNavigation
    @ObservedObject private var registry = ModelRegistry.shared
    @ObservedObject private var local = LocalQwenService.shared
    @ObservedObject private var speechModels = OfflineSpeechModels.shared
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
                ForEach(registry.configurations.filter { !($0.execution == .onDevice && $0.modelID == "mlx-community/Qwen2-VL-2B-Instruct-4bit") }) { config in
                    if ModelConfiguration.localSpeechIDs.contains(config.modelID) {
                        OfflineSpeechModelRow(config: config)
                    } else if AliyunModels.contains(config.id) {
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
                    } else {
                    NavigationLink { ModelConfigurationEditor(configuration: config) } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(config.name).font(.headline)
                            HStack(spacing: 8) {
                                Text(config.execution == .onDevice ? "离线" : "在线")
                                Text(config.adapter == .transcription ? "语音" : (config.textCapable ? "文字" : (config.modelID == "whisper-small" ? "语音" : "图像")))
                                Text(config.execution == .onDevice && config.modelID == LocalQwenService.modelID ? "约 985 MB" : (config.execution == .onDevice ? "大小未知" : "云端 · 无本地大小"))
                            }.font(.caption2).foregroundStyle(AppTheme.pine)
                            Text("\(config.execution.title) · \(config.provider)").font(.caption)
                            Text(config.modelID).font(.caption2).foregroundStyle(.secondary)
                            Text("\(registry.status(config)) · \(config.capabilityTitle) · \(registry.references(config.id).count) 个功能引用").font(.caption2).foregroundStyle(.secondary)
                            if config.execution == .onDevice && config.modelID == LocalQwenService.modelID && !local.ready {
                                Text("点击进入下载或导入模型").font(.caption).foregroundStyle(AppTheme.pine)
                            }
                            if config.execution == .onDevice && !config.textCapable {
                                Text(config.modelID == "whisper-small" ? "尚未集成 WhisperKit；可另配音频转写模型，或选择系统离线识别。" : "尚未集成视觉运行库；当前图片使用本机文字提取。")
                                    .font(.caption).foregroundStyle(AppTheme.terracotta)
                            }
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

struct OfflineSpeechModelRow: View {
    let config: ModelConfiguration
    @ObservedObject private var models = OfflineSpeechModels.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text(config.name).font(.headline)
                    Text("离线 · 语音 · \(ByteCountFormatter.string(fromByteCount: models.size(config.modelID), countStyle: .file))")
                        .font(.caption).foregroundStyle(AppTheme.pine)
                    Text(models.isBundled(config.modelID) ? "随应用内置 · 无需下载" : "来源：Hugging Face（中国境外）")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if models.isReady(config.modelID) {
                    if models.isBundled(config.modelID) {
                        Text("已内置").font(.caption).foregroundStyle(AppTheme.pine)
                    } else {
                        VStack(alignment: .trailing) {
                            Text("已下载").font(.caption).foregroundStyle(AppTheme.pine)
                            Button(role: .destructive) { models.remove(config.modelID) } label: {
                                Image(systemName: "trash")
                            }.buttonStyle(.borderless).accessibilityLabel("删除 \(config.name)")
                        }
                    }
                } else if models.progress[config.modelID] == nil {
                    Button { Task { await models.download(config.modelID) } } label: {
                        Image(systemName: "arrow.down.circle").font(.title2)
                    }.buttonStyle(.borderless).accessibilityLabel("下载 \(config.name)")
                }
            }
            if let progress = models.progress[config.modelID] {
                ProgressView(value: progress).progressViewStyle(.linear).tint(.blue)
                HStack {
                    Text("下载中 \(Int(progress * 100))%")
                    Spacer()
                    Text("\(ByteCountFormatter.string(fromByteCount: Int64(models.speed[config.modelID] ?? 0), countStyle: .file))/s")
                }.font(.caption2).foregroundStyle(.secondary)
            }
            if let error = models.errors[config.modelID] {
                Text("操作失败：\(error)").font(.caption).foregroundStyle(AppTheme.terracotta).textSelection(.enabled)
            }
        }.padding(.vertical, 5)
    }
}

struct ModelBindingPanel: View {
    let purpose: ModelPurpose
    var onManage: (() -> Void)? = nil
    @EnvironmentObject private var navigation: AppNavigation
    @ObservedObject private var registry = ModelRegistry.shared
    @ObservedObject private var speechModels = OfflineSpeechModels.shared
    @ObservedObject private var localModel = LocalQwenService.shared
    @State private var error: String?
    private var selected: ModelConfiguration? { registry.selected(purpose) }
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(purpose.title + "模型").font(.headline)
            if purpose == .transcription || purpose == .recordingTranscription {
                Text("Qwen3-ASR 1.7B · 本机离线转写").font(.subheadline)
            } else if purpose == .search { Text("跟随 AI 对话：\(selected?.name ?? "未配置")").font(.subheadline) }
            else if AliyunModels.isTaskPurpose(purpose) {
                AliyunModelControl(purpose: purpose)
                if let selected { AliyunUsageCard(configuration: selected) }
            } else {
                Picker("模型", selection: Binding(get: { selected?.id }, set: { id in
                    do { try registry.bind(id, to: purpose) } catch { self.error = error.localizedDescription }
                })) {
                    Text(purpose == .transcription || purpose == .recordingTranscription ? "系统离线识别" : "未配置").tag(UUID?.none)
                    ForEach(registry.configurations.filter { $0.enabled && purpose.accepts($0) || $0.id == selected?.id }) { config in
                        let missingSpeech = ModelConfiguration.localSpeechIDs.contains(config.modelID) && !speechModels.isReady(config.modelID)
                        let missingText = config.execution == .onDevice && config.modelID == LocalQwenService.modelID && !localModel.ready
                        Text(config.name + " · " + config.execution.title + (missingSpeech || missingText ? "（未下载）" : (config.enabled ? "" : "（已禁用）")))
                            .tag(Optional(config.id)).disabled(missingSpeech || missingText)
                    }
                }
                if purpose == .transcription || purpose == .recordingTranscription {
                    Text("灰色模型尚未下载，请在模型列表中下载。").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let config = selected {
                Text("\(config.execution.title) · \(registry.status(config))").font(.caption).foregroundStyle(.secondary)
                if config.execution != .onDevice {
                    Text("目标：\(config.destination)").font(.caption).textSelection(.enabled)

                }
            }
            Button("管理模型配置") { if let onManage { onManage() } else { navigation.openModels() } }
                .font(.caption).buttonStyle(.borderless)
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
        }.padding(.vertical, 6)

    }
}

/// Also shown beside each conversation's input so switching needs no settings trip.
struct AliyunModelControl: View {
    let purpose: ModelPurpose
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var showingUsage = false
    @State private var error: String?
    private var selected: ModelConfiguration? { registry.selected(purpose) }
    var body: some View {
        HStack(spacing: 12) {
            Menu {
                ForEach(AliyunModels.models) { model in
                    Button {
                        do { try registry.bind(model.id, to: purpose) }
                        catch { self.error = error.localizedDescription }
                    } label: {
                        if selected?.id == model.id {
                            Label(model.title + (model.directSupply ? " · 阿里直供" : ""), systemImage: "checkmark")
                        } else { Text(model.title + (model.directSupply ? " · 阿里直供" : "")) }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                    Text(AliyunModels.models.first { $0.id == selected?.id }?.title ?? "选择阿里云模型")
                    Image(systemName: "chevron.down").font(.caption2)
                }.font(.caption.weight(.medium)).foregroundStyle(AppTheme.pine)
            }.accessibilityLabel(purpose.title + "模型：" + (selected?.name ?? "未选择"))
            Spacer(minLength: 0)
            Button { showingUsage = true } label: {
                Image(systemName: "chart.bar.xaxis").foregroundStyle(AppTheme.pine).padding(8)
                    .background(AppTheme.sage, in: Capsule())
            }.buttonStyle(.plain).accessibilityLabel("查看模型用量")
                .popover(isPresented: $showingUsage) {
                    if let selected {
                        AliyunUsageCard(configuration: selected).padding(20).frame(idealWidth: 340)
                            .presentationCompactAdaptation(.popover)
                    }
                }
        }
        .alert("切换模型失败", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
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
