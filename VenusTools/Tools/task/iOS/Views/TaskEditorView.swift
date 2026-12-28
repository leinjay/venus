import SwiftUI
import PhotosUI
import UIKit
import UniformTypeIdentifiers

private struct TaskEditorSwipeExclusion: ViewModifier {
    func body(content: Content) -> some View {
        content.background {
            GeometryReader { geometry in
                Color.clear.preference(key: TaskPageSwipeExclusions.self, value: [geometry.frame(in: .global)])
            }
        }
    }
}

private extension View {
    func taskEditorSwipeExcluded() -> some View { modifier(TaskEditorSwipeExclusion()) }

    func measureTaskVoiceButton(_ frame: Binding<CGRect>) -> some View {
        onGeometryChange(for: CGRect.self) { geometry in
            geometry.frame(in: .named("task-editor"))
        } action: { rect in
            frame.wrappedValue = rect
        }
    }
}

private struct TaskRecordingWaveform: View {
    var level: Double
    var color: Color
    private let weights: [Double] = [0.3, 0.6, 0.9, 0.5, 0.75, 1, 0.65, 0.85, 0.4, 0.7, 0.95, 0.55, 0.3]
    var body: some View {
        HStack(spacing: 4) {
            ForEach(weights.indices, id: \.self) { index in
                Capsule().fill(color).frame(width: 4, height: 4 + 28 * level * weights[index])
            }
        }.frame(height: 32).animation(.easeOut(duration: 0.1), value: level)
    }
}

struct TaskEditorView: View {
    @ObservedObject var store: TaskStore
    @StateObject private var voice = TaskVoiceInput()
    @StateObject private var recorder = TaskAudioRecorder()
    @ObservedObject private var registry = ModelRegistry.shared
    @EnvironmentObject private var navigation: AppNavigation
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var inputFocused: Bool
    @FocusState private var focusedTranscriptID: UUID?
    @State private var draft: TaskDraft
    @State private var didLoadDraft = false
    @State private var restoredNotice: String?
    @State private var modelSettings = false
    @State private var openSettingsAfterDismiss = false
    @State private var followReply = true
    @State private var editorVisible = false
    @State private var assistantID: UUID?
    @State private var sentMessage: TaskMessage?
    @State private var lastProgressSaved = Date.distantPast
    @State private var speechTask: Task<Void, Never>?
    @State private var speechID = UUID()
    @State private var transcribingAudioID: UUID?
    @State private var showRetainedAudio = false
    @State private var speechError: String?
    @State private var error: String?
    @State private var analysis: Task<Void, Never>?
    @State private var requestID = UUID()
    @State private var processing = false
    @State private var agent: ConversationRun?
    @Environment(\.assistantWorkspace) private var workspace
    @State private var completedResponseID: UUID?
    @State private var appliedFields: [TaskField] = []
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var finished = false
    @State private var confirmingDiscard = false
    @State private var conversationHeight: CGFloat = 0
    @State private var conflicts: [TaskField] = []
    @State private var conflictingTask: ReminderItem?
    @State private var saveConflicts: [TaskField] = []
    @State private var choices: Set<TaskField> = []
    @State private var photos: [PhotosPickerItem] = []
    @State private var camera = false
    @State private var showDependencies = false
    @State private var previewMarkdown = false
    @State private var tagKey = ""
    @State private var tagValue = ""
    @GestureState private var voicePressed = false
    @State private var voiceMode = false
    @State private var voiceHold = TaskVoiceHold()
    @State private var voiceGestureConsumed = false
    @State private var voiceHoldShowsAction = false
    @State private var accessibleVoiceHold = false
    @State private var voiceButtonFrame = CGRect.zero
    @State private var recordingAudioID: UUID?
    @State private var voiceReviewOriginal: String?
    @State private var photoLibrary = false
    @State private var voicePrefix = ""
    @State private var lastVoiceInput = ""
    @State private var imageToPreview: TaskImage?
    @State private var showTaskDrafts = false
    @State private var swipeExclusions: [CGRect] = []
    private let isEmbedded: Bool
    private let isActive: Bool
    private let modelSettingsRequest: Int
    private let initialTask: ReminderItem?
    private let restoredVersion: ReminderItem?
    var onSaved: (UUID) -> Void
    var onBatchSaved: (() -> Void)?
    var onClose: () -> Void

    init(store: TaskStore, task: ReminderItem? = nil, restoredVersion: ReminderItem? = nil, newDraft: TaskDraft? = nil, isEmbedded: Bool = false, isActive: Bool = true, modelSettingsRequest: Int = 0, onSaved: @escaping (UUID) -> Void, onBatchSaved: (() -> Void)? = nil, onClose: @escaping () -> Void) {
        self.store = store; self.onSaved = onSaved; self.onBatchSaved = onBatchSaved; self.onClose = onClose
        self.isEmbedded = isEmbedded
        self.isActive = isActive
        self.modelSettingsRequest = modelSettingsRequest
        self.initialTask = task
        self.restoredVersion = restoredVersion
        var value = newDraft ?? TaskDraft()
        value.base = task
        if let initial = restoredVersion ?? task { value.task = initial }
        if let restoredVersion, let task { value.task.id = task.id; value.task.lifecycle = task.lifecycle; value.task.deletedAt = nil; value.task.notificationVersion = task.notificationVersion; value.tab = 1; _ = restoredVersion }
        _draft = State(initialValue: value)
    }

    private func loadInitialDraft() {
        guard !didLoadDraft else { return }
        didLoadDraft = true
        var value = draft
        var notice: String?
        if restoredVersion == nil, let saved = store.loadDraft(value.key), saved.base?.lifecycle == value.base?.lifecycle {
            value = saved; notice = "已恢复上次草稿"
        }
        if let task = initialTask {
            do {
                if let conversation = try store.conversation(task.id) {
                    value.conversationID = conversation.id
                    if value.messages.isEmpty { value.messages = conversation.messages }
                }
            } catch { notice = "历史对话读取失败，原文件已保留；请先保留本页内容再重试。" }
        }
        if !value.supportsTaskList, value.task.schedule.mode != .instant,
           value.meetingSuggestionID == nil || value.task.schedule.mode != .unplanned {
            value.task.schedule.instant = value.task.schedule.trigger() ?? Date()
            value.task.schedule.mode = .instant
        }
        value.conversationID = value.conversationID ?? value.task.id
        if let selected = value.selectedImageIDs {
            value.images.removeAll { !selected.contains($0.id) }
            value.selectedImageIDs = nil
        }
        value.messages = TaskConversation.recovered(value.messages)
        draft = value
        restoredNotice = notice
        conflicts = value.unresolvedConflicts ?? []
        conflictingTask = value.conflictProposal
    }

    private var editorContent: some View {
        VStack(spacing: 0) {
            if processing && draft.tab == 1 {
                HStack {
                    ProgressView()
                    Text("正在回复，可继续编辑属性")
                    Spacer()
                    Button("停止", action: cancelAnalysis)
                }
                .font(.caption).padding(.horizontal).padding(.bottom, 8)
                .conversationControls(agent)
            }
            if draft.tab == 0 { conversation } else { form }
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .coordinateSpace(name: "task-editor")
        .overlay { recordingOverlay }
    }

    @ViewBuilder private var navigationEditor: some View {
        if isEmbedded {
            editorContent
        } else {
            editorContent
                .navigationTitle(draft.base == nil ? "新建任务" : "编辑任务")
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden()
                .toolbar(.hidden, for: .tabBar)
        }
    }

    @ToolbarContentBuilder private var editorToolbar: some ToolbarContent {
        if isActive {
            if !isEmbedded {
                ToolbarItem(placement: .topBarLeading) {
                    if draft.base == nil {
                        Button("舍弃", role: .destructive) { inputFocused = false; confirmingDiscard = true }
                    } else { Button("返回", action: leaveKeepingDraft) }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    inputFocused = false
                    draft.tab = draft.tab == 0 ? 1 : 0
                } label: {
                    Image(systemName: draft.tab == 0 ? "list.bullet.rectangle" : "bubble.left.and.bubble.right")
                }
                .accessibilityLabel(draft.tab == 0 ? "切换到属性表单" : "切换到与 AI 对话")
                .accessibilityHint("保留当前草稿并切换编辑方式")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button(draft.tasks.count > 1 ? "保存 \(draft.tasks.count) 条" : "保存", action: prepareSave)
                    .fontWeight(.semibold)
                    .accessibilityHint("保存任务草稿，停止尚未完成的回复")
            }
        }
    }

    private var observedEditor: some View {
        navigationEditor
        .toolbar { editorToolbar }
        .simultaneousGesture(DragGesture(minimumDistance: 30, coordinateSpace: .global).onEnded(handleCreationSwipe))
        .onPreferenceChange(TaskPageSwipeExclusions.self) { swipeExclusions = $0 }
        .onAppear { loadInitialDraft(); editorVisible = isActive }
        .onChange(of: modelSettingsRequest) { _, _ in if isActive { showModelOptions() } }
        .onChange(of: isActive) { _, active in
            editorVisible = active
            if active {
                if !draft.hasPendingEdits, let base = draft.base,
                   let latest = store.item(base.id), latest.revision != base.revision {
                    draft.base = latest
                    draft.task = latest
                }
            } else {
                inputFocused = false
                cancelAnalysis()
                cancelSpeech()
                cancelVoiceHold()
                persistDraft()
            }
        }
        .onChange(of: draft.task) { old, new in
            if !draft.supportsTaskList {
                for field in TaskField.allCases where field.value(old) != field.value(new) { draft.fieldRevisions[field.rawValue, default: 0] &+= 1 }
            }
            persistDraft()
        }
        .onChange(of: draft.input) { _, _ in persistDraft() }
        .onChange(of: draft.images) { _, _ in persistDraft() }
        .onChange(of: draft.tab) { _, _ in cancelVoiceHold(); persistDraft() }
        .onChange(of: voicePressed) { _, pressed in
            if !pressed {
                // onEnded owns an intentional release; a reset without it is an interruption.
                Task { @MainActor in
                    await Task.yield()
                    guard !voicePressed, !accessibleVoiceHold else { return }
                    if voiceHold.isActive { cancelVoiceHold() }
                    voiceGestureConsumed = false
                }
            }
        }
        .onChange(of: voice.recording) { _, recording in
            if !recording {
                if voiceHold.isActive { finishVoiceHold() }
                applyVoiceText(voice.text)
            }
        }
        .onChange(of: recorder.seconds) { _, seconds in
            if seconds >= 120 && voiceHold.isActive { finishVoiceHold() }
        }
        .onChange(of: photos) { _, values in
            Task { for value in values {
                do { if let data = try await value.loadTransferable(type: Data.self) { try addImage(data) } }
                catch { self.error = error.localizedDescription }
            }; photos = [] }
        }
        .onReceive(voice.$text) { text in
            if !voice.recording { applyVoiceText(text) }
        }
        .onDisappear { editorVisible = false; cancelAnalysis(); cancelSpeech(); cancelVoiceHold(); if !finished { persistDraft() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { editorVisible = isActive }
            else {
                cancelVoiceHold()
                if phase == .background { editorVisible = false; cancelAnalysis(); cancelSpeech(); persistDraft() }
            }
        }
    }

    private func handleCreationSwipe(_ value: DragGesture.Value) {
        guard !isEmbedded, draft.base == nil, isActive,
              !swipeExclusions.contains(where: { $0.contains(value.startLocation) }),
              !voiceHold.isActive, recordingAudioID == nil, transcribingAudioID == nil,
              !modelSettings, !showDependencies, !showTaskDrafts, imageToPreview == nil, !camera, !photoLibrary,
              saveConflicts.isEmpty else { return }

        switch TaskCreationSwipe.action(tab: draft.tab, translation: value.translation) {
        case .none:
            break
        case .exit:
            leaveKeepingDraft()
        case .tab(let selection):
            inputFocused = false
            withAnimation(.easeOut(duration: 0.2)) { draft.tab = selection }
        }
    }

    private var editorDialogs: some View {
        observedEditor
        .alert("请检查", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("知道了") { error = nil } } message: { Text(error ?? "") }
        .alert("舍弃本次新建任务？", isPresented: $confirmingDiscard) {
            Button("继续编辑", role: .cancel) {}
            Button("舍弃", role: .destructive, action: discardCreation)
        } message: {
            Text("将清空本次填写的内容、对话和图片、录音，并删除草稿。右滑返回仍会自动保留草稿。")
        }
    }

    var body: some View {
        editorDialogs
        .sheet(isPresented: $modelSettings, onDismiss: { if openSettingsAfterDismiss { openSettingsAfterDismiss = false; navigation.openModels() } }) {
            NavigationStack {
                List {
                    Section {
                        ModelBindingPanel(purpose: .dialogue, conversation: modelConversation, onManage: openModelSettings,
                                          onModelChanged: { persistDraft() })
                            .disabled(processing)
                    }
                    Section { ModelBindingPanel(purpose: .transcription, onManage: openModelSettings) }
                }.navigationTitle("本次任务使用的模型")
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { modelSettings = false } } }
            }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showDependencies) { dependencyPicker }
        .sheet(isPresented: $showTaskDrafts) {
            NavigationStack {
                List(draft.tasks) { item in draftTaskRow(item) }
                    .navigationTitle("任务草稿列表")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { showTaskDrafts = false } } }
            }
        }
        .sheet(item: $imageToPreview) { image in imagePreview(image) }
        .sheet(isPresented: $camera) {
            TaskCamera(onImage: { image in
                do {
                    if let data = image.jpegData(compressionQuality: 0.9) { try addImage(data) }
                } catch { self.error = error.localizedDescription }
            }, onUnavailable: { error = "此设备没有可用相机" })
        }
        .photosPicker(isPresented: $photoLibrary, selection: $photos, maxSelectionCount: 3, matching: .images)
        .sheet(isPresented: Binding(get: { !saveConflicts.isEmpty }, set: { if !$0 { saveConflicts = [] } })) { externalConflictSheet }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 18) {
                        if let restoredNotice {
                            Text(restoredNotice).font(.caption).foregroundStyle(AppTheme.secondary)
                        }
                        if draft.messages.isEmpty {
                            ChatIntroduction(title: "从一件想做的事开始") {
                                Text("说说你想做的事，也可以切到属性表单调整。离开后会自动保留草稿。")
                                    .font(.subheadline).foregroundStyle(AppTheme.secondary)
                            }
                        }
                        ForEach(draft.messages) { message in messageRow(message).id(message.id) }
                        if draft.supportsTaskList, draft.tasks.count > 1 {
                            VStack(alignment: .leading, spacing: 7) {
                                Text("任务草稿列表").font(.headline)
                                draftTaskSwitcher
                            }.surfaceCard()
                        }
                        conversationMaterials
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, 12)
                    .padding(.bottom, 6)
                    Color.clear.frame(height: 1).id("conversation-bottom")
                }
                .padding(.horizontal, 16)
                .background {
                    GeometryReader { geometry in
                        Color.clear.preference(key: ChatScrollMetricsKey.self, value: ChatScrollMetrics(contentHeight: geometry.size.height))
                    }
                }
            }
            .background {
                GeometryReader { geometry in
                    Color.clear.preference(key: ChatScrollMetricsKey.self, value: ChatScrollMetrics(viewportHeight: geometry.size.height))
                }
            }
            .chatTranscript(draft: $draft.input, focused: $inputFocused, busy: processing || voiceHold.isActive || isRecording || transcribing, prepare: { voiceMode = false; voiceReviewOriginal = nil })
            .simultaneousGesture(DragGesture().onChanged { _ in followReply = false })
            .onPreferenceChange(ChatScrollMetricsKey.self) { metrics in
                let grew = metrics.contentHeight > conversationHeight + 0.5
                conversationHeight = metrics.contentHeight
                guard followReply, grew, metrics.viewportHeight > 0,
                      metrics.contentHeight > metrics.viewportHeight else { return }
                // Run after layout; one nonanimated adjustment per actual height increase.
                Task { @MainActor in
                    await Task.yield()
                    guard followReply else { return }
                    var transaction = Transaction(); transaction.disablesAnimations = true
                    withTransaction(transaction) { proxy.scrollTo("conversation-bottom", anchor: .bottom) }
                }
            }
            .overlay(alignment: .bottom) {
                if !followReply && !draft.messages.isEmpty {
                    ChatJumpToLatestButton {
                        followReply = true
                        proxy.scrollTo("conversation-bottom", anchor: .bottom)
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { composer.conversationControls(agent).background { GeometryReader { geometry in Color.clear.preference(key: TaskPageSwipeExclusions.self, value: [geometry.frame(in: .global)]) } } }
        }
    }

    private func messageRow(_ message: TaskMessage) -> some View {
        ChatMessageCard(text: message.text, isUser: message.isUser, state: message.state,
                        trace: message.state == .receiving ? agent?.trace : AssistantTrace.restore(message.analysisData)) {
            if let images = message.images, !images.isEmpty { imageThumbnails(images) }
            if message.id == completedResponseID && !appliedFields.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(Array(appliedFields.enumerated()), id: \.element) { index, field in
                            AIResultChip(title: field == .isDone ? display(field, draft.task) : field.label, index: index)
                        }
                    }
                }
            }
            if message.state == .stopped {
                Text("已停止 · 本轮未应用属性").font(.caption).foregroundStyle(AppTheme.secondary)
            } else if message.state == .failed {
                Text("回复未完成 · 本轮未应用属性").font(.caption).foregroundStyle(AppTheme.terracotta)
            }
            if let date = message.date { Text(date.formatted(date: .omitted, time: .shortened)).font(.caption2).foregroundStyle(AppTheme.secondary) }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: message.state)
        .transition(.opacity.combined(with: .offset(y: reduceMotion ? 0 : 8)))
    }

    @ViewBuilder private var conversationMaterials: some View {
        if let issue = speechError ?? voice.error {
            VStack(alignment: .leading, spacing: 8) {
                Text(issue).font(.caption).foregroundStyle(AppTheme.terracotta)
                HStack {
                    Button("语音转写设置", action: showModelOptions)
                    if voice.needsSettings { Button("打开应用权限") { if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) } } }
                    Spacer()
                    Button { speechError = nil; voice.error = nil } label: { Image(systemName: "xmark") }.accessibilityLabel("收起语音提示")
                }.font(.caption)
            }.surfaceCard()
        }
        if !conflicts.isEmpty, let proposal = conflictingTask {
            VStack(alignment: .leading, spacing: 10) {
                Text("这些属性在 AI 处理期间有新修改，已保留当前值").font(.headline)
                ForEach(conflicts) { field in
                    VStack(alignment: .leading) {
                        Text(field.label).fontWeight(.medium)
                        Text("建议：\(display(field, proposal))").font(.caption).lineLimit(4)
                        HStack {
                            Button("使用建议") { field.copy(from: proposal, to: &draft.task); conflicts.removeAll { $0 == field }; persistDraft() }
                            Button("保留当前") { conflicts.removeAll { $0 == field }; persistDraft() }
                        }.buttonStyle(.bordered)
                    }
                }
            }.surfaceCard()
        }
    }

    private var canHoldComposerToRecord: Bool {
        draft.input.isEmpty && !inputFocused && focusedTranscriptID == nil
    }

    private var modelConversation: ModelConversation { .task(draft.conversationID ?? draft.task.id) }

    private var composer: some View {
        let hasContent = !draft.input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !draft.images.isEmpty
        let canSend = !voiceHold.isActive && (processing || (hasContent && !isRecording && !transcribing))
        return ChatComposer(purpose: .dialogue, conversation: modelConversation, draftText: $draft.input,
                            didImport: { voiceMode = false; voiceReviewOriginal = nil }, onModelChanged: { persistDraft() },
                            generating: processing, canSend: canSend,
                            optionsDisabled: voiceHold.isActive,
                            showsSend: !voiceMode || (voiceHold.isActive ? voiceHoldShowsAction : processing || !draft.images.isEmpty),
                            onSend: { if processing { cancelAnalysis(); persistDraft() } else { submit() } }) {
            if voice.finalizing { HStack(spacing: 8) { ProgressView().controlSize(.mini); Text("正在完成文字识别…") }.font(.caption).foregroundStyle(AppTheme.secondary) }
            retainedAudioControls
            if voiceReviewOriginal != nil {
                HStack {
                    Text("已转为文字，可修改后发送").foregroundStyle(AppTheme.secondary)
                    Spacer()
                    Button("取消这段") {
                        voiceHold.cancel(); voice.cancel()
                        if let original = voiceReviewOriginal { draft.input = original }
                        voiceReviewOriginal = nil; persistDraft()
                    }
                }.font(.caption)
            }
            if voiceMode {
                Text("松手转文字 · 上滑到 × 取消").font(.caption2).foregroundStyle(AppTheme.secondary)
            }
        } actions: {
            Button("从相册添加图片", systemImage: "photo") { inputFocused = false; photoLibrary = true }
            Button("拍摄", systemImage: "camera") {
                inputFocused = false
                if UIImagePickerController.isSourceTypeAvailable(.camera) { camera = true }
                else { error = "此设备没有可用相机" }
            }
            Button("粘贴图片", systemImage: "doc.on.clipboard") {
                guard let image = UIPasteboard.general.image, let data = image.jpegData(compressionQuality: 0.9) else {
                    error = "剪贴板中没有可用图片"
                    return
                }
                do { try addImage(data) }
                catch { self.error = error.localizedDescription }
            }
        } input: {
            VStack(alignment: .leading, spacing: 2) {
                if !draft.images.isEmpty {
                    ScrollView(.horizontal) { imageThumbnails(draft.images) }
                        .scrollIndicators(.hidden)
                        .padding(.top, 7)
                    Text("发送后由当前对话模型理解图片")
                        .font(.caption2).foregroundStyle(AppTheme.secondary)
                }
                if voiceMode {
                    HStack(spacing: 4) {
                        holdToTalk
                        Button(action: toggleVoiceMode) {
                            Image(systemName: "keyboard").foregroundStyle(AppTheme.pine).frame(width: 44, height: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("切换键盘输入")
                        .disabled(voiceHold.isActive)
                    }
                } else {
                    ChatComposerField(placeholder: "说说你想做的事…", text: $draft.input, focused: $inputFocused, usesSharedVoice: false)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .measureTaskVoiceButton($voiceButtonFrame)
                        .disabled(voiceHold.isActive)
                        .overlay {
                            if canHoldComposerToRecord {
                                // Keep this touch surface in place through release, even while recording.
                                ChatComposerTouchSurface(onTap: { inputFocused = true }, onHold: handleComposerHold)
                                    .accessibilityHidden(true)
                            }
                        }
                        .accessibilityAction(named: Text("切换按住说话"), toggleVoiceMode)
                }
            }
        }
    }

    private func toggleVoiceMode() {
        cancelVoiceHold()
        voiceReviewOriginal = nil
        voiceMode.toggle()
        inputFocused = !voiceMode
    }

    @ViewBuilder private var retainedAudioControls: some View {
        let clips = draft.audioClips.filter { $0.id != recordingAudioID }
        if clips.count == 1, let clip = clips.first {
            retainedAudioRow(clip, label: "录音已保留").disabled(voiceHold.isActive)
        } else if !clips.isEmpty {
            DisclosureGroup(isExpanded: $showRetainedAudio) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(clips.enumerated()), id: \.element.id) { index, clip in
                            retainedAudioRow(clip, label: "录音 \(index + 1)")
                        }
                    }.padding(.top, 8)
                }.frame(maxHeight: 140)
            } label: {
                Label(transcribing ? "正在转写 · 已保留 \(clips.count) 段" : "已保留 \(clips.count) 段录音", systemImage: "waveform")
                    .font(.caption)
            }.disabled(voiceHold.isActive)
        }
    }

    private func retainedAudioRow(_ clip: TaskAudio, label: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Label(transcribingAudioID == clip.id ? "正在转写录音…" : label, systemImage: "waveform")
                Spacer()
                if transcribingAudioID == clip.id {
                    Button("停止", action: cancelSpeech)
                } else if clip.transcript != nil {
                    Button("插入文字") { insertTranscript(for: clip.id) }.disabled(transcribing)
                } else {
                    Button("重试转写") { transcribeAudio(clip.id) }.disabled(transcribing)
                }
                Button { removeAudio(clip.id) } label: { Image(systemName: "trash") }
                    .accessibilityLabel("删除\(label == "录音已保留" ? "录音" : label)")
            }
            if let transcript = clip.transcript {
                TextField("核对转写文字", text: Binding(get: {
                    draft.audioClips.first { $0.id == clip.id }?.transcript ?? transcript
                }, set: {
                    guard let index = draft.audioClips.firstIndex(where: { $0.id == clip.id }) else { return }
                    draft.audioClips[index].transcript = $0
                    persistDraft()
                }), axis: .vertical)
                .lineLimit(2...4)
                .focused($focusedTranscriptID, equals: clip.id)
            }
        }.font(.caption)
    }

    private var isRecording: Bool { voice.recording || recorder.recording }
    private var transcribing: Bool { transcribingAudioID != nil }

    private var cancelRegion: CGRect { TaskVoiceHold.cancelRegion(above: voiceButtonFrame) }

    private var holdToTalk: some View {
        Text(transcribing ? "正在转文字…" : voiceHold.isActive ? "松开转文字" : "按住说话")
            .font(.body.weight(.medium))
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(AppTheme.sage, in: RoundedRectangle(cornerRadius: 16))
            .contentShape(Rectangle())
            .measureTaskVoiceButton($voiceButtonFrame)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("task-editor"))
                .updating($voicePressed) { _, pressed, _ in pressed = true }
                .onChanged { value in
                    if !voiceGestureConsumed { voiceGestureConsumed = true; beginVoiceHold() }
                    updateVoiceTarget(value.location)
                }
                .onEnded { value in
                    updateVoiceTarget(value.location); finishVoiceHold()
                    voiceGestureConsumed = false
                })
            .allowsHitTesting(!transcribing && !voice.finalizing)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(voiceHold.isActive ? "结束录音并转文字" : "按住说话，松开转文字")
            .accessibilityHint("向上滑入取消区后松手可撤销录音")
            .accessibilityAction {
                if voiceHold.isActive { finishVoiceHold() }
                else { beginVoiceHold(accessibility: true) }
            }
            .accessibilityAction(named: Text("取消录音")) { cancelVoiceHold() }
    }

    private func handleComposerHold(_ state: UIGestureRecognizer.State, location: CGPoint) {
        switch state {
        case .began:
            guard canHoldComposerToRecord else { return }
            beginVoiceHold()
        case .changed, .ended:
            updateVoiceTarget(CGPoint(x: voiceButtonFrame.minX + location.x, y: voiceButtonFrame.minY + location.y))
            if state == .ended { finishVoiceHold() }
        case .cancelled:
            if voiceHold.isActive { cancelVoiceHold() }
        default:
            break
        }
    }

    private var recordingOverlay: some View {
        GeometryReader { geometry in
            if voiceHold.isActive, !voiceButtonFrame.isEmpty {
                let cancel = cancelRegion
                let armed = voiceHold.cancelsOnRelease
                let feedback = armed ? Color(red: 0.93, green: 0.28, blue: 0.31) : AppTheme.sage
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.68).ignoresSafeArea()
                    if cancel.minY > 100 {
                        VStack(spacing: 14) {
                            if isRecording {
                                TaskRecordingWaveform(level: recorder.recording ? recorder.level : voice.level,
                                                      color: armed ? .white : AppTheme.ink)
                            } else { ProgressView().tint(armed ? .white : AppTheme.ink) }
                            Text(armed ? "松开取消" : isRecording ? "松开转文字" : "正在开启麦克风…")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(armed ? .white : AppTheme.ink)
                        }
                        .frame(width: min(230, geometry.size.width - 48), height: 100)
                        .background(feedback, in: RoundedRectangle(cornerRadius: 24))
                        .overlay(alignment: .bottom) {
                            Image(systemName: "arrowtriangle.down.fill").font(.system(size: 18))
                                .foregroundStyle(feedback).offset(y: 12)
                        }
                        .position(x: geometry.size.width / 2, y: cancel.midY - 125)
                    }
                    VStack(spacing: 6) {
                        Image(systemName: "xmark").font(.system(size: 24, weight: .medium))
                            .frame(width: 64, height: 64)
                            .background(armed ? feedback : .white.opacity(0.18), in: Circle())
                            .scaleEffect(armed ? 1.12 : 1)
                        Text(armed ? "松开取消" : "滑到这里取消").font(.caption)
                    }.foregroundStyle(.white)
                        .position(x: cancel.midX, y: cancel.midY + 10)
                    Text(armed ? "松开取消" : "松开转文字")
                        .font(.body.weight(.semibold)).foregroundStyle(.white)
                        .frame(width: voiceButtonFrame.width, height: voiceButtonFrame.height)
                        .background(armed ? feedback : .white.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
                        .position(x: voiceButtonFrame.midX, y: voiceButtonFrame.midY)
                }
                .animation(.easeOut(duration: 0.12), value: armed)
            }
        }.allowsHitTesting(false).accessibilityHidden(true)
    }

    private func updateVoiceTarget(_ point: CGPoint) {
        let previous = voiceHold.cancelsOnRelease
        voiceHold.move(to: point, cancelRegion: cancelRegion)
        if previous != voiceHold.cancelsOnRelease { UISelectionFeedbackGenerator().selectionChanged() }
    }

    @ViewBuilder private var draftTaskSwitcher: some View {
        if draft.tasks.count > 3 {
            Button { showTaskDrafts = true } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text("切换任务（\(draft.tasks.count)）")
                    Text(draftTaskTitle(draft.task)).font(.caption).foregroundStyle(AppTheme.secondary)
                }
            }
        } else {
            ForEach(draft.tasks) { item in draftTaskRow(item) }
        }
    }

    private func draftTaskTitle(_ item: ReminderItem) -> String {
        let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "标题待填写" : title
    }

    private func draftTaskRow(_ item: ReminderItem) -> some View {
        Button {
            showTaskDrafts = false
            openDraftTask(item.id)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(draftTaskTitle(item)).foregroundStyle(AppTheme.ink)
                    Text(item.schedule.label).font(.caption).foregroundStyle(AppTheme.secondary)
                }
                Spacer()
                Image(systemName: draft.task.id == item.id ? "checkmark" : "chevron.right")
                    .font(.caption)
            }
        }
        .accessibilityAddTraits(draft.task.id == item.id ? .isSelected : [])
    }

    private func openDraftTask(_ id: UUID) {
        inputFocused = false
        if draft.task.id != id {
            draft.replaceTasks(draft.tasks, selecting: id)
            tagKey = ""
            tagValue = ""
        }
        draft.tab = 1
        persistDraft()
    }

    private var intervalHours: Binding<Int> {
        Binding(get: { draft.task.schedule.intervalHours }, set: { value in
            if draft.task.schedule.intervalHours != value { draft.task.schedule.recurrenceAnchor = nil }
            draft.task.schedule.intervalHours = value
        })
    }

    private var form: some View {
        Form {
            if draft.tasks.count > 1 {
                Section("任务草稿列表") { draftTaskSwitcher }
            }
            Section("任务") {
                TextField("标题（必填）", text: $draft.task.title, axis: .vertical).taskEditorSwipeExcluded()
                LabeledContent("创建应用", value: draft.base?.source ?? ReminderItem.localSource)
                TextField("概要", text: $draft.task.summary, axis: .vertical).taskEditorSwipeExcluded()
                Picker("重要程度", selection: $draft.task.priority) { ForEach(TaskPriority.allCases) { Text($0.title).tag($0) } }.taskEditorSwipeExcluded()
                Toggle("已完成", isOn: $draft.task.isDone).taskEditorSwipeExcluded()
                Text("此处的修改在点击保存后生效").font(.caption).foregroundStyle(.secondary)
                if draft.tasks.count > 1 {
                    Button("移除这条草稿", role: .destructive) {
                        cancelAnalysis()
                        draft.removeTask(draft.task.id)
                        tagKey = ""
                        tagValue = ""
                        persistDraft()
                    }
                }
            }
            Section("时间") {
                if draft.task.schedule.mode == .unplanned {
                    Text("未安排时间").font(.caption).foregroundStyle(.secondary)
                }
                DatePicker("执行时间", selection: Binding(
                    get: { draft.task.schedule.instant },
                    set: {
                        draft.task.schedule.instant = $0
                        draft.task.schedule.mode = .instant
                        draft.task.schedule.recurrenceAnchor = nil
                        draft.task.schedule.timeZone = TimeZone.current.identifier
                    }
                ), displayedComponents: [.date, .hourAndMinute]).taskEditorSwipeExcluded()
                Picker("执行周期", selection: Binding(get: { draft.task.schedule.recurrence }, set: { cycle in
                    if cycle != draft.task.schedule.recurrence {
                        draft.task.schedule.recurrence = cycle
                        draft.task.schedule.recurrenceAnchor = nil
                        draft.task.schedule.timeZone = TimeZone.current.identifier
                    }
                })) {
                    ForEach(TaskSchedule.Recurrence.allCases) { Text($0.title).tag($0) }
                }.taskEditorSwipeExcluded()
                if draft.task.schedule.recurrence == .hourly {
                    Stepper("每 \(draft.task.schedule.intervalHours) 小时执行一次", value: intervalHours, in: 1...8760)
                    TextField("间隔小时数", value: intervalHours, format: .number).keyboardType(.numberPad).taskEditorSwipeExcluded()
                }
                if draft.task.schedule.recurrence != .once {
                    Text("完成本次后自动进入下一次。每天、每周和每月按设置时区的相同时刻执行；每月遇到短月在月末执行。").font(.caption).foregroundStyle(.secondary)
                    Text("系统最多预排 64 条通知，打开 App 时自动续排。").font(.caption).foregroundStyle(.secondary)
                }
            }
            Section("具体内容 · Markdown") {
                Toggle("阅读预览", isOn: $previewMarkdown).taskEditorSwipeExcluded()
                if previewMarkdown { Text(.init(draft.task.body.isEmpty ? "暂无内容" : draft.task.body)).textSelection(.enabled) }
                else { TextEditor(text: $draft.task.body).frame(minHeight: 180).background { GeometryReader { geometry in Color.clear.preference(key: TaskPageSwipeExclusions.self, value: [geometry.frame(in: .global)]) } } }
                Text("\(draft.task.body.count) / 20,000 字").font(.caption).foregroundStyle(.secondary)
            }
            Section("标签") {
                ForEach(Array(draft.task.tags.enumerated()), id: \.offset) { index, tag in
                    HStack { Text("\(tag.key): \(tag.value)"); Spacer(); Button(role: .destructive) { draft.task.tags.remove(at: index) } label: { Image(systemName: "minus.circle") } }
                }
                HStack { TextField("名称", text: $tagKey).taskEditorSwipeExcluded(); TextField("值", text: $tagValue).taskEditorSwipeExcluded(); Button("添加") { draft.task.tags = TaskRules.normalizedTags(draft.task.tags + [TaskTag(key: tagKey, value: tagValue)]); tagKey = ""; tagValue = "" } }
            }
            Section("前置任务") {
                ForEach(draft.task.prerequisiteIDs, id: \.self) { id in
                    HStack {
                        Text(dependencyCandidates.first(where: { $0.id == id })?.title ?? "已删除任务，请移除")
                        Spacer()
                        Button("移除") { draft.task.prerequisiteIDs.removeAll { $0 == id } }
                    }
                }
                Button("选择前置任务") { showDependencies = true }
                Text("依赖用于提示，不阻止任务完成或到时提醒。").font(.caption).foregroundStyle(.secondary)
            }
        }.scrollContentBackground(.hidden)
    }

    private var dependencyCandidates: [ReminderItem] {
        (store.reminders + (draft.supportsTaskList ? draft.tasks : [])).filter { $0.id != draft.task.id }
    }

    private var dependencyPicker: some View {
        NavigationStack { List(dependencyCandidates) { task in
            Button {
                if draft.task.prerequisiteIDs.contains(task.id) { draft.task.prerequisiteIDs.removeAll { $0 == task.id } }
                else {
                    var candidate = draft.task; candidate.prerequisiteIDs.append(task.id)
                    if candidate.title.isEmpty { candidate.title = "待补充" }
                    do { try TaskRules.validate(candidate, among: dependencyCandidates); draft.task.prerequisiteIDs.append(task.id) } catch { self.error = error.localizedDescription }
                }
            } label: { HStack { Text(task.title); Spacer(); if draft.task.prerequisiteIDs.contains(task.id) { Image(systemName: "checkmark") } } }
        }.navigationTitle("选择前置任务").toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { showDependencies = false } } } }
    }

    private func imageThumbnails(_ images: [TaskImage]) -> some View {
        HStack(spacing: 6) {
            ForEach(Array(images.enumerated()), id: \.element.id) { index, image in
                Button { imageToPreview = image } label: {
                    TaskChatImageThumbnail(url: store.imageURL(image))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看图片 \(index + 1)")
            }
        }
    }

    private func imagePreview(_ image: TaskImage) -> some View {
        NavigationStack {
            Group {
                if let value = UIImage(contentsOfFile: store.imageURL(image).path) {
                    Image(uiImage: value).resizable().scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .accessibilityLabel("已选图片")
                } else {
                    ContentUnavailableView("图片无法打开", systemImage: "photo")
                }
            }
            .navigationTitle("图片预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("完成") { imageToPreview = nil } }
            }
        }
    }

    private var externalConflictSheet: some View {
        NavigationStack { List {
            Section { Text("任务在其他入口被更新。默认保留最新已保存值，勾选才使用本页修改。") }
            ForEach(saveConflicts) { field in
                Toggle(isOn: Binding(get: { choices.contains(field) }, set: {
                    if $0 { choices.insert(field) } else { choices.remove(field) }
                })) {
                    VStack(alignment: .leading) {
                        Text(field.label)
                        Text("本页：\(display(field, draft.task))").font(.caption)
                        if let latest = store.item(draft.task.id) {
                            Text("已保存：\(display(field, latest))").font(.caption)
                        }
                    }
                }
            }
        }.navigationTitle("确认属性冲突").toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("取消") { saveConflicts = [] } }
            ToolbarItem(placement: .confirmationAction) { Button("确认保存") { finishSave() } }
        } }
    }
    private func display(_ field: TaskField, _ task: ReminderItem) -> String {
        if field == .schedule { return task.schedule.label }
        if field == .isDone { return task.isDone ? "已完成" : "未完成" }
        if field == .priority { return task.priority.title }
        if field == .addedAt { return task.addedAt.formatted() }
        if field == .prerequisiteIDs { return task.prerequisiteIDs.compactMap { store.item($0)?.title }.joined(separator: "、") }
        if field == .tags { return task.tags.map { "\($0.key):\($0.value)" }.joined(separator: "、") }
        return field.value(task)
    }
    @discardableResult
    private func persistDraft() -> Bool {
        guard !finished else { return true }
        if let base = draft.base, store.item(base.id) == nil { return true }
        var value = draft
        value.unresolvedConflicts = conflicts; value.conflictProposal = conflictingTask
        let keepForModelSelection = value.base == nil && registry.savedModel(for: modelConversation) != nil
        do { try store.saveDraft(value, keepForModelSelection: keepForModelSelection); return true }
        catch { self.error = "草稿保存失败：\(error.localizedDescription)"; return false }
    }
    private func cancelAnalysis() {
        requestID = UUID(); analysis?.cancel(); analysis = nil
        if processing, let id = assistantID, let index = draft.messages.firstIndex(where: { $0.id == id }) {
            draft.messages[index].state = .stopped
            draft.messages[index].analysisData = agent?.finish(.stopped).archived
        }
        agent = nil
        restoreSentMessage()
        processing = false; assistantID = nil; sentMessage = nil
    }
    private func restoreSentMessage() {
        guard let sentMessage, draft.input.isEmpty, draft.images.isEmpty else { return }
        draft.input = sentMessage.text
        draft.images = sentMessage.images ?? []
    }
    private func leaveKeepingDraft() {
        inputFocused = false; editorVisible = false
        cancelAnalysis(); cancelSpeech(); cancelVoiceHold()
        guard persistDraft() else { editorVisible = true; return }
        finished = true; onClose()
    }
    private func discardCreation() {
        guard draft.base == nil else { return }
        inputFocused = false
        cancelAnalysis(); cancelSpeech(); cancelVoiceHold()
        do { try store.discardDraft(draft.key) }
        catch { self.error = "舍弃失败，请重试：\(error.localizedDescription)"; return }
        // Suppress auto-save before resetting state or leaving the page.
        finished = true; editorVisible = false
        for clip in draft.audioClips { store.removeAudio(clip) }
        draft = TaskDraft()
        conflicts = []; conflictingTask = nil
        appliedFields = []; completedResponseID = nil; restoredNotice = nil
        photos = []; tagKey = ""; tagValue = ""
        onClose()
    }
    private func openModelSettings() {
        inputFocused = false; cancelAnalysis(); cancelSpeech(); cancelVoiceHold()
        guard persistDraft() else { return }
        openSettingsAfterDismiss = true; modelSettings = false
    }
    private func showModelOptions() {
        inputFocused = false; cancelVoiceHold(); cancelSpeech(); persistDraft()
        modelSettings = true
    }
    private func cancelSpeech() { speechID = UUID(); speechTask?.cancel(); speechTask = nil; transcribingAudioID = nil }
    private func applyVoiceText(_ text: String) {
        guard voiceHold.phase == .released, registry.selected(.transcription) == nil,
              !text.isEmpty, editorVisible, !finished, draft.input == lastVoiceInput else { return }
        let combined = voicePrefix + text
        guard combined.count <= ChatInput.limit else { speechError = "语音识别结果超过 8,000 字，请缩短录音后重试。"; return }
        if voiceReviewOriginal == nil { voiceReviewOriginal = lastVoiceInput }
        draft.input = combined; lastVoiceInput = draft.input; voiceMode = false
    }
    private func finishVoiceHold() {
        guard voiceHold.isActive else { return }
        guard voiceHold.release() else { cancelVoiceHold(); return }
        accessibleVoiceHold = false
        if voice.starting || recorder.starting { cancelVoiceHold(); return }
        if let id = recordingAudioID {
            recorder.stop(); recordingAudioID = nil; transcribeAudio(id)
        } else {
            voiceMode = false; voice.finish(); applyVoiceText(voice.text)
        }
    }
    private func cancelVoiceHold() {
        voiceHold.cancel(); accessibleVoiceHold = false
        voice.cancel(); recorder.stop()
        if let id = recordingAudioID, let audio = draft.audioClips.first(where: { $0.id == id }) {
            store.removeAudio(audio); draft.audioClips.removeAll { $0.id == id }
            persistDraft()
        }
        recordingAudioID = nil
    }
    private func beginVoiceHold(accessibility: Bool = false) {
        guard !transcribing, !voice.finalizing, !voice.starting, !recorder.starting, !voiceHold.isActive else { return }
        inputFocused = false; speechError = nil; voice.error = nil
        voiceReviewOriginal = nil
        voice.cancel(); voice.text = ""
        voiceHoldShowsAction = processing
        let token = voiceHold.begin(); accessibleVoiceHold = accessibility
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if registry.selected(.transcription) != nil {
            let audio = TaskAudio(filename: "audio-\(UUID()).m4a")
            Task {
                do {
                    guard editorVisible, voiceHold.isActive, voiceHold.accepts(token) else { return }
                    try await recorder.start(at: store.audioURL(audio))
                    guard editorVisible, voiceHold.isActive, voiceHold.accepts(token) else { store.removeAudio(audio); return }
                    recordingAudioID = audio.id; draft.audioClips.append(audio); persistDraft()
                } catch is CancellationError { store.removeAudio(audio) }
                catch {
                    store.removeAudio(audio)
                    guard voiceHold.accepts(token) else { return }
                    cancelVoiceHold(); speechError = error.localizedDescription
                }
            }
        } else {
            lastVoiceInput = draft.input; voicePrefix = draft.input.isEmpty ? "" : draft.input + "\n"
            Task {
                guard editorVisible, voiceHold.isActive, voiceHold.accepts(token) else { return }
                await voice.start()
                guard voiceHold.accepts(token) else { return }
                if !voice.recording { cancelVoiceHold() }
            }
        }
    }
    private func transcribeAudio(_ id: UUID) {
        guard !voiceHold.isActive, !isRecording, !transcribing,
              let audio = draft.audioClips.first(where: { $0.id == id }) else { return }
        cancelSpeech(); speechError = nil; let token = speechID
        let originalInput = draft.input
        transcribingAudioID = id
        speechTask = Task {
            defer {
                if token == speechID { transcribingAudioID = nil; speechTask = nil }
            }
            do {
                let url = store.audioURL(audio)
                guard FileManager.default.isReadableFile(atPath: url.path) else {
                    throw TaskFailure("录音文件已丢失，可以删除这一条记录或继续录音。")
                }
                let text = try await ConfiguredModelService.shared.transcribe(audio: url).trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                guard token == speechID, let index = draft.audioClips.firstIndex(where: { $0.id == id }) else { return }
                guard !text.isEmpty else { throw TaskFailure("没有识别到文字。录音已保留，可以重试或再录一段。") }
                draft.audioClips[index].transcript = text
                if draft.input == originalInput { insertTranscript(for: id) }
                else { showRetainedAudio = true; persistDraft() }
            } catch {
                guard token == speechID else { return }
                speechError = error is CancellationError ? "转写已停止，录音已保留。" : error.localizedDescription
                showRetainedAudio = true
            }
        }
    }
    private func insertTranscript(for id: UUID) {
        guard let audio = draft.audioClips.first(where: { $0.id == id }),
              let text = audio.transcript?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return }
        let combined = draft.input + (draft.input.isEmpty ? "" : "\n") + text
        guard combined.count <= ChatInput.limit else { speechError = "转写文字与当前输入超过 8,000 字，请编辑后再插入。"; showRetainedAudio = true; persistDraft(); return }
        let originalInput = draft.input
        guard removeAudio(id, replacingInput: combined) else { return }
        voiceReviewOriginal = originalInput
        speechError = nil; voiceMode = false; inputFocused = false
    }
    @discardableResult
    private func removeAudio(_ id: UUID, replacingInput: String? = nil) -> Bool {
        guard !voiceHold.isActive, let audio = draft.audioClips.first(where: { $0.id == id }) else { return false }
        if replacingInput == nil, transcribingAudioID == id { cancelSpeech() }
        let previous = draft
        draft.audioClips.removeAll { $0.id == id }
        if let replacingInput { draft.input = replacingInput }
        guard persistDraft() else { draft = previous; return false }
        store.removeAudio(audio)
        return true
    }
    private func addImage(_ data: Data) throws {
        guard !finished else { return }
        guard draft.images.count < 3 else { throw TaskFailure("每条消息最多添加 3 张图片") }
        let jpeg = try TaskImageReader.validatedJPEG(data)
        let image = try store.storeImage(jpeg)
        draft.images.append(image)
        if !persistDraft() {
            draft.images.removeLast()
            store.removeImage(image)
        }
    }
    private func submit() {
        guard !voiceHold.isActive else { return }
        voiceHold.cancel(); voice.cancel(); voiceReviewOriginal = nil
        let input = draft.input.trimmingCharacters(in: .whitespacesAndNewlines)
        let images = draft.images
        guard input.count <= ChatInput.limit else { error = "本轮文字最多 8,000 字"; return }
        guard !input.isEmpty || !images.isEmpty else { return }
        let imageJPEGs: [Data]
        do { imageJPEGs = try images.map { try Data(contentsOf: store.imageURL($0), options: .mappedIfSafe) } }
        catch { self.error = "无法读取待发送的图片，请重新选择。"; return }
        cancelAnalysis(); inputFocused = false; processing = true; followReply = true
        completedResponseID = nil; appliedFields = []
        let originalDraft = draft
        let conversation = modelConversation
        let token = requestID, base = draft.task, revisions = draft.fieldRevisions, dialogue = draft.messages
        let batch = draft.supportsTaskList ? draft.tasks : nil
        let user = TaskMessage(isUser: true, text: input, state: .complete, images: images.isEmpty ? nil : images)
        sentMessage = user
        draft.messages.append(user)
        let assistant = TaskMessage(isUser: false, text: "", state: .receiving)
        assistantID = assistant.id; draft.messages.append(assistant); draft.input = ""; draft.images = []
        guard persistDraft() else {
            draft = originalDraft
            processing = false; assistantID = nil; sentMessage = nil
            return
        }
        // A saved model can be bound to an older chat ID. Task memory follows the business UUID.
        let run = ConversationRun(.dialogue, conversation, memory: SceneConversation("task", base.id.uuidString))
        agent = run
        analysis = Task {
            do {
                let progress: @MainActor @Sendable (String) -> Void = { text in
                    guard token == requestID, processing, let index = draft.messages.firstIndex(where: { $0.id == assistant.id }) else { return }
                    draft.messages[index].text = text
                    if Date().timeIntervalSince(lastProgressSaved) >= 0.5 { lastProgressSaved = Date(); persistDraft() }
                }
                try await run.prepare(.taskDraft(batch: batch != nil), question: input,
                                      history: run.usesMemory ? "" : TaskConversationMemory.context(dialogue),
                                      pageContext: [base.title, base.summary].joined(separator: "\n"),
                                      workspace: workspace, online: false, images: imageJPEGs)
                run.record("读取任务草稿", "本轮有 \(batch?.count ?? 1) 条草稿、\(images.count) 张图片")
                let message: String
                if let batch {
                    let proposal = try await TaskAI.proposeBatch(input: input, imageJPEGs: imageJPEGs, drafts: batch, selectedID: base.id,
                                                                 candidates: store.reminders, dialogue: dialogue,
                                                                 run: run, onProgress: progress)
                    try Task.checkCancellation()
                    guard token == requestID else { return }
                    let keptEdits = proposal.tasks != batch && draft.mergeTasks(proposal.tasks, from: batch)
                    message = proposal.message + (keptEdits ? "\n已保留你在等待回复时对草稿的编辑。" : "")
                } else {
                    let proposal = try await TaskAI.propose(input: input, imageJPEGs: imageJPEGs, draft: base, candidates: store.reminders,
                                                            dialogue: dialogue, run: run, onProgress: progress)
                    try Task.checkCancellation()
                    guard token == requestID else { return }
                    if proposal.fields.isEmpty {
                        message = proposal.message
                    } else {
                        var changed = draft.task; conflicts = []; conflictingTask = proposal.task
                        for field in proposal.fields {
                            if draft.fieldRevisions[field.rawValue, default: 0] != revisions[field.rawValue, default: 0] || field.value(draft.task) != field.value(base) { conflicts.append(field) }
                            else { field.copy(from: proposal.task, to: &changed) }
                        }
                        draft.task = changed
                        appliedFields = TaskField.allCases.filter { proposal.fields.contains($0) && !conflicts.contains($0) && $0.value(base) != $0.value(changed) }
                        message = proposal.message + (conflicts.isEmpty ? "" : "\n有些属性同时被修改，我保留了你的值，请在下方核对建议。")
                    }
                }
                if let batch {
                    let changed = batch != draft.tasks
                    run.record("核对草稿", changed ? "当前有 \(draft.tasks.count) 条草稿，等待手动保存" : "草稿没有变化", localOnly: true)
                } else {
                    run.record("核对任务属性", "已更新 \(appliedFields.count) 项草稿属性，\(conflicts.count) 项冲突", localOnly: true)
                }
                try await run.remember(input, message, image: !imageJPEGs.isEmpty)
                guard token == requestID else { return }
                completedResponseID = assistant.id
                if let index = draft.messages.firstIndex(where: { $0.id == assistant.id }) {
                    draft.messages[index].text = run.web?.appendingSources(to: message) ?? message
                    draft.messages[index].analysisData = run.finish(.complete).archived
                    draft.messages[index].state = .complete
                }
                processing = false; assistantID = nil; sentMessage = nil; persistDraft()
            } catch {
                guard token == requestID else { return }; processing = false
                if let index = draft.messages.firstIndex(where: { $0.id == assistant.id }) {
                    draft.messages[index].state = error is CancellationError ? .stopped : .failed
                    draft.messages[index].analysisData = run.finish(error is CancellationError ? .stopped : .failed).archived
                    let prefix = draft.messages[index].text.isEmpty ? "" : draft.messages[index].text + "\n\n"
                    draft.messages[index].text = prefix + (error is CancellationError ? "本轮已停止。" : error.localizedDescription)
                }
                restoreSentMessage()
                assistantID = nil; sentMessage = nil; persistDraft()
            }
        }
    }
    private func prepareSave() {
        cancelAnalysis(); cancelSpeech(); cancelVoiceHold(); choices = []
        if let base = draft.base, let latest = store.item(base.id) {
            let (_, conflicts) = TaskRules.merge(base: base, draft: draft.task, latest: latest)
            if !conflicts.isEmpty { saveConflicts = conflicts; return }
        }
        finishSave()
    }
    private func finishSave() {
        do {
            if draft.tasks.count > 1 {
                try store.saveBatch(draft)
                finished = true
                (onBatchSaved ?? onClose)()
            } else {
                let id = try store.save(draft, resolving: choices)
                finished = true
                saveConflicts = []
                onSaved(id)
            }
        } catch let failure as TaskBatchSaveFailure {
            openDraftTask(failure.taskID)
            error = failure.localizedDescription
        } catch {
            self.error = error.localizedDescription
        }
    }
}


private struct TaskChatImageThumbnail: View {
    let url: URL
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            else { Image(systemName: "photo").foregroundStyle(AppTheme.secondary) }
        }
        .frame(width: 54, height: 54)
        .background(AppTheme.canvas)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .task(id: url) { image = TaskImageReader.thumbnail(url) }
    }
}
