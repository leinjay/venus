import SwiftUI
import UniformTypeIdentifiers

struct RecordingAnalysisView: View {
    @ObservedObject var store: RecordingStore
    let item: VoiceRecording
    let isVisible: Bool
    let transcriptionAvailable: Bool

    @Environment(\.assistantWorkspace) private var workspace
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var messages: [RecordingAnalysisMessage] = []
    @State private var input = ""
    @State private var partial = ""
    @State private var agent: ConversationRun?
    @State private var disabledTools = Set<AssistantAction>()
    @State private var request: Task<Void, Never>?
    @State private var token = UUID()
    @State private var cache: RecordingAnalysisArchive?
    @State private var cacheMatchesTranscript = false
    @State private var error: String?
    @State private var canRetry = false
    @State private var showingTemplates = false
    @State private var lastReportTemplate: RecordingAnalysisTemplate?

    private var generating: Bool { request != nil }
    private var savedAnalysis: RecordingAnalysisArchive? { store.analysisHistory.first { $0.recordingID == item.id } }
    private var hasCachedMessages: Bool { cache?.messages.isEmpty == false }
    private var modelConversation: ModelConversation { .recordingAnalysis(item.id) }
    private var template: RecordingAnalysisTemplate { store.analysisTemplates.selected(for: item.id) }

    var body: some View {
        VStack(spacing: 0) {
            if hasCachedMessages || (cache == nil && !item.summary.isEmpty && !messages.isEmpty) {
                RecordingCacheStamp(date: cache?.savedAt, previousTranscript: cache != nil && !cacheMatchesTranscript)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 6)
            }
            ChatTimeline(generating: generating, hasMessages: !messages.isEmpty || hasCachedMessages) { _ in
                LazyVStack(alignment: .leading, spacing: 16) {
                    if let cache, !cacheMatchesTranscript {
                        ForEach(cache.messages) { message in
                            bubble(message)
                        }
                    }
                    if messages.isEmpty && !generating {
                        Button(action: generateReport) {
                            Label(template.isOriginalInspection ? "生成考察报告" : "生成报告", systemImage: "sparkles")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!transcriptionAvailable)
                    }
                    ForEach(messages) { message in
                        bubble(message)
                    }
                    if let agent, generating || canRetry {
                        ChatMessageCard(text: partial, isUser: false, trace: agent.trace) {
                            if canRetry && agent.committed {
                                Text("本轮已执行的任务操作仍然有效。").font(.footnote).foregroundStyle(AppTheme.secondary)
                            }
                        }
                    }
                    if let error {
                        VStack(alignment: .leading, spacing: 9) {
                            Text(error).font(.caption).foregroundStyle(AppTheme.terracotta)
                            if canRetry, let last = messages.last, last.role == .user {
                                Button("重试回复") {
                                    send(last.text, report: lastReportTemplate, append: false)
                                }.font(.caption.weight(.semibold))
                                    .disabled(generating || !transcriptionAvailable)
                            }
                        }
                        .surfaceCard(padding: 12)
                    }
                }
                .padding(16)
            }
            .chatTranscript(draft: $input, focused: $focused, busy: generating || !transcriptionAvailable)
            composer.conversationControls(agent)
        }
        .background(ChatColors.canvas)
        .sheet(isPresented: $showingTemplates) {
            RecordingTemplateManager(store: store, recordingID: item.id)
                .presentationDetents([.large])
        }
        .onAppear { restore() }
        .onChange(of: savedAnalysis) { _, updated in
            if !generating && updated != cache { restore() }
        }
        .onChange(of: item.transcriptLines.last?.id) { _, _ in stop(); restore() }
        .onChange(of: item.transcriptForAnalysis) { _, _ in stop(); restore() }
        .onChange(of: transcriptionAvailable) { _, ready in if !ready { focused = false; stop() } }
        .onChange(of: isVisible) { _, visible in if !visible { focused = false; interrupt() } }
        .onChange(of: scenePhase) { _, value in if value == .background { interrupt() } }
        .onDisappear { stop() }
    }

    private func bubble(_ message: RecordingAnalysisMessage) -> some View {
        ChatMessageCard(text: message.text, isUser: message.role == .user, date: message.createdAt,
                        trace: AssistantTrace.restore(message.analysisData)) { EmptyView() }
    }

    private var composer: some View {
        ChatComposer(purpose: .dialogue, conversation: modelConversation, draftText: $input,
                     generating: generating,
                     canSend: generating || (transcriptionAvailable && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && input.count <= ChatInput.limit),
                     optionsDisabled: generating || !transcriptionAvailable, scope: .recording,
                     disabledTools: $disabledTools, onSend: {
            if generating { interrupt() } else { send(input) }
        }) { EmptyView() } actions: { EmptyView() } input: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Button {
                        focused = false
                        showingTemplates = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "doc.text")
                            Text(template.name).lineLimit(1)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(ChatColors.activity, in: Capsule())
                        .frame(minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("分析模板，\(template.name)")
                    .accessibilityHint("选择或管理模板")
                    .disabled(generating || !transcriptionAvailable)
                    Spacer(minLength: 0)
                    if !messages.isEmpty {
                        Button("生成报告", systemImage: "sparkles", action: generateReport)
                            .fixedSize()
                            .disabled(generating || !transcriptionAvailable)
                    }
                    ClearChatButton(action: clearConversation)
                        .labelStyle(.iconOnly)
                        .frame(minWidth: 36, minHeight: 36)
                        .disabled(generating)
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(ChatColors.accent)
                .buttonStyle(.plain)
                ChatComposerField(placeholder: "询问这段录音…", text: $input, focused: $focused,
                                  voiceEnabled: !generating && isVisible && transcriptionAvailable)
                    .disabled(!transcriptionAvailable)
            }
        }
    }

    private func clearConversation() {
        guard !generating else { return }
        do {
            cache = try store.saveAnalysisArchive(for: item, turn: [])
        } catch {
            self.error = "清空失败，\(error.localizedDescription)"
            return
        }
        focused = false
        input = ""; partial = ""; messages = []
        agent = nil; lastReportTemplate = nil; canRetry = false; error = nil
        cacheMatchesTranscript = true
        disabledTools.removeAll()
        SceneConversation.make(modelConversation).reset()
    }

    private func interrupt() {
        guard generating else { return }
        stop()
        error = "回复已停止。"
        canRetry = true
    }

    private func restore() {
        let archive = savedAnalysis
        let context = item.analysisContext.trimmingCharacters(in: .whitespacesAndNewlines)
        cache = archive
        cacheMatchesTranscript = archive?.transcript == context
        messages = cacheMatchesTranscript ? (archive?.messages ?? [])
            : archive == nil && !item.summary.isEmpty ? [.init(role: .assistant, text: item.summary)] : []
        canRetry = false
        error = nil
    }

    private func stop() {
        token = UUID()
        request?.cancel()
        agent?.finish(.stopped)
        request = nil
    }

    private func generateReport() {
        let selected = template
        send(selected.reportRequest, report: selected)
    }

    private func send(_ question: String, report: RecordingAnalysisTemplate? = nil, append: Bool = true) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard request == nil, transcriptionAvailable, !question.isEmpty, question.count <= ChatInput.limit else { return }
        lastReportTemplate = report
        if append { messages.append(.init(role: .user, text: question)) }
        if report == nil && append { input = "" }
        focused = false
        error = nil
        canRetry = false
        partial = ""
        let id = UUID()
        token = id
        let context = item.analysisContext
        let notes = item.note
        let prior = messages.dropLast()
        var exchanges: [String] = []
        for (user, reply) in zip(prior, prior.dropFirst()) where user.role == .user && reply.role == .assistant {
            exchanges.append("用户：\(user.text)\n助手：\(reply.text)")
        }
        let history = ModelRegistry.shared.managerAPI != nil ? "" : exchanges.suffix(8).joined(separator: "\n")
        let system = (report ?? template).systemPrompt(forReport: report != nil)
        let run = ConversationRun(.dialogue, modelConversation, disabledTools: disabledTools)
        agent = run
        request = Task {
            defer {
                if token == id {
                    request = nil
                    if !canRetry { partial = "" }
                }
            }
            do {
                guard let source = store.recording(item.id), store.canUseTranscription(for: source),
                      source.analysisContext == context else { throw CancellationError() }
                if report == nil {
                    run.record("核对当前录音", notes.isEmpty ? "使用本段录音的转写" : "使用本段录音的转写和备注")
                }
                try await run.prepare(.recording, question: report == nil ? question : "", history: history,
                                      pageContext: "备注 \(notes.prefix(500))\n转写 \(context)",
                                      workspace: workspace, online: false)
                guard let live = store.recording(item.id), store.canUseTranscription(for: live),
                      live.analysisContext == context else { throw CancellationError() }
                let answer = try await run.respond(
                    system: system,
                    prompt: """
                    录音转写（含起止时间和说话人）
                    \(context)

                    录音备注
                    \(notes)

                    历史对话
                    \(history)

                    当前问题
                    \(question)
                    """,
                    structured: false,
                    onProgress: { value in if token == id { partial = value } },
                    decode: { $0 }
                )
                guard token == id, let latest = store.recording(item.id), store.canUseTranscription(for: latest),
                      context == latest.analysisContext else { throw CancellationError() }
                let cleaned = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { throw ModelFailure("模型没有返回分析内容。") }
                let text = report != nil || run.web == nil && !run.committed && latest.summary.isEmpty && messages.count == 1
                    ? try store.analyzedSummary(cleaned, for: item.id) : cleaned
                do { try await run.remember(question, text) }
                catch {
                    try Task.checkCancellation()
                    self.error = "对话记忆保存失败，分析结果仍会同步。"
                }
                guard token == id, let current = store.recording(item.id), store.canUseTranscription(for: current),
                      current.analysisContext == context else { throw CancellationError() }
                let reply = RecordingAnalysisMessage(role: .assistant, text: run.web?.appendingSources(to: text) ?? text,
                                                     analysisData: run.finish(.complete).archived)
                messages.append(reply)
                do {
                    cache = try store.saveAnalysisArchive(for: current, turn: Array(messages.suffix(2)),
                                                          isReport: report != nil)
                    cacheMatchesTranscript = true
                } catch {
                    self.error = "分析保存失败，回复仍可复制。\(error.localizedDescription)"
                }
            } catch is CancellationError {
                run.finish(.stopped)
                if token == id { self.error = "回复已停止。"; canRetry = true }
            } catch {
                run.finish(.failed)
                guard token == id else { return }
                self.error = error.localizedDescription
                canRetry = true
            }
        }
    }
}

private struct RecordingTemplateManager: View {
    @ObservedObject var store: RecordingStore
    let recordingID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var editing: RecordingAnalysisTemplate?
    @State private var deleting: RecordingAnalysisTemplate?
    @State private var choosingFile = false
    @State private var readingFile = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.analysisTemplates.all) { template in
                    let selected = template.id == store.analysisTemplates.selected(for: recordingID).id
                    HStack(spacing: 12) {
                        Button {
                            select(template)
                        } label: {
                            HStack {
                                Text(template.name)
                                    .foregroundStyle(AppTheme.ink)
                                    .multilineTextAlignment(.leading)
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark").foregroundStyle(AppTheme.pine)
                                }
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        Button { editing = template } label: {
                            Image(systemName: "pencil")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("编辑" + template.name)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(AppTheme.pine)
                    .swipeActions(allowsFullSwipe: false) {
                        if !template.isBuiltIn {
                            Button("删除", systemImage: "trash", role: .destructive) { deleting = template }
                        }
                    }
                }
            }
            .navigationTitle("分析模板")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    if readingFile {
                        ProgressView().accessibilityLabel("正在读取模板")
                    } else {
                        Menu("添加模板", systemImage: "plus") {
                            Button("新建模板", systemImage: "square.and.pencil") { editing = .init() }
                            Button("导入 Markdown 文件", systemImage: "doc.badge.plus") { choosingFile = true }
                        }
                    }
                }
            }
            .disabled(readingFile)
            .fileImporter(isPresented: $choosingFile, allowedContentTypes: [ChatFileText.markdownType, .plainText],
                          onCompletion: importTemplate)
            .navigationDestination(item: $editing) { template in
                let isNew = !store.analysisTemplates.all.contains { $0.id == template.id }
                RecordingTemplateEditor(template: template, isNew: isNew) { draft in
                    try store.updateAnalysisTemplates {
                        try $0.save(draft, preservingWhitespace: true)
                        if isNew || draft.id != template.id { $0.select(draft, for: recordingID) }
                    }
                    dismiss()
                }
            }
            .alert("删除模板？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                   presenting: deleting) { template in
                Button("删除", role: .destructive) {
                    do { try store.updateAnalysisTemplates { $0.delete(template) } }
                    catch { self.error = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            } message: { template in
                Text("删除「\(template.name)」后，使用它的录音将恢复为「\(store.analysisTemplates.all[0].name)」。")
            }
            .alert("模板管理", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                Button("好", role: .cancel) {}
            } message: { Text(error ?? "") }
        }
        .tint(AppTheme.pine)
    }

    private func select(_ template: RecordingAnalysisTemplate) {
        do {
            try store.updateAnalysisTemplates { $0.select(template, for: recordingID) }
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func importTemplate(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else {
            if case .failure(let failure) = result, (failure as NSError).code != NSUserCancelledError {
                error = failure.localizedDescription
            }
            return
        }
        guard ["md", "markdown"].contains(url.pathExtension.lowercased()) else {
            error = "请选择 .md 或 .markdown 文件。"
            return
        }
        readingFile = true
        Task {
            defer { readingFile = false }
            do {
                let source = try await Task.detached(priority: .userInitiated) {
                    try ChatFileText.read(url, preservingWhitespace: true)
                }.value
                editing = .init(name: url.deletingPathExtension().lastPathComponent, instructions: source)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

private struct RecordingTemplateMarkdown: Transferable {
    let source: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: ChatFileText.markdownType) { template in
            Data(template.source.utf8)
        }
    }
}

private struct RecordingTemplateEditor: View {
    @State private var draft: RecordingAnalysisTemplate
    @State private var isNew: Bool
    @State private var restoring = false
    @State private var exporting = false
    @State private var error: String?
    let save: (RecordingAnalysisTemplate) throws -> Void

    init(template: RecordingAnalysisTemplate, isNew: Bool, save: @escaping (RecordingAnalysisTemplate) throws -> Void) {
        _draft = State(initialValue: template)
        _isNew = State(initialValue: isNew)
        self.save = save
    }

    private var emptySource: Bool {
        draft.instructions.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            TextField("模板名称", text: $draft.name)
                .font(.headline)
                .padding(.horizontal, 18)
                .padding(.vertical, 12)
            RecordingMarkdownEditor(source: $draft.instructions)
        }
        .background(Color(uiColor: .systemBackground))
        .navigationTitle(isNew ? "新建模板" : "编辑模板")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("模板选项", systemImage: "ellipsis.circle") {
                    Button("导出 Markdown", systemImage: "square.and.arrow.up") { exporting = true }
                        .disabled(emptySource)
                    Button("复制为新模板", systemImage: "doc.on.doc") {
                        draft = .init(name: draft.name + "副本", instructions: draft.instructions)
                        isNew = true
                    }
                    if draft.isBuiltIn && !draft.isOriginalInspection {
                        Button("恢复默认模板", systemImage: "arrow.counterclockwise") { restoring = true }
                    }
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(isNew ? "保存并选用" : "保存") {
                    do { try save(draft) }
                    catch { self.error = error.localizedDescription }
                }
                .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || emptySource)
            }
        }
        .alert("恢复默认模板？", isPresented: $restoring) {
            Button("恢复", role: .destructive) { draft = .inspection }
            Button("取消", role: .cancel) {}
        } message: {
            Text("当前草稿将恢复为六项考察模板。点「保存」后生效。")
        }
        .fileExporter(isPresented: $exporting, item: RecordingTemplateMarkdown(source: draft.instructions),
                      defaultFilename: RecordingExportFile.name(from: draft.name) + ".md") { result in
            if case .failure(let failure) = result { error = failure.localizedDescription }
        }
        .alert("模板操作", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(error ?? "") }
    }
}
