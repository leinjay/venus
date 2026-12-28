import SwiftUI

struct RecordingGenerationDialogue<Draft: Encodable> {
    struct Turn: Identifiable {
        let id: UUID
        let instruction: String
        let reply: RecordingGenerationReply<Draft>
        let trace: AssistantTrace
    }

    var input = ""
    var turns: [Turn] = []
}

struct RecordingGenerationActions<Actions: View>: View {
    @ViewBuilder var actions: () -> Actions

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8, content: actions)
            VStack(spacing: 8, content: actions)
        }
        .controlSize(.large)
        .tint(AppTheme.pine)
    }
}

struct RecordingGenerationDrawer<Draft: Encodable, Preview: View>: View {
    let title: String
    let sourceDescription: String
    let example: String
    let applyTitle: String
    let modelConversation: ModelConversation
    var selectionKey: String? = nil
    @Binding var dialogue: RecordingGenerationDialogue<Draft>
    let planningMaterial: () throws -> String
    let generate: (RecordingGenerationGuidance<Draft>, ConversationRun) async throws -> RecordingGenerationReply<Draft>
    let onApply: (Draft) async throws -> Void
    @ViewBuilder var preview: (Draft) -> Preview

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var height: PresentationDetent = .large
    @State private var request: Task<Void, Never>?
    @State private var pending: Pending?
    @Environment(\.assistantWorkspace) private var workspace
    @State private var follow = true
    @State private var interruption: Pending?
    @State private var applying = false
    @State private var error: String?

    private struct Pending {
        let id = UUID()
        let instruction: String
        let run: ConversationRun
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if dialogue.turns.isEmpty && pending == nil && interruption == nil { introduction }
                            ForEach(dialogue.turns) { turn in
                                ChatMessageCard(text: turn.instruction, isUser: true) { EmptyView() }
                                ChatMessageCard(text: turn.reply.message, isUser: false, trace: turn.trace) {
                                    if turn.id == dialogue.turns.last?.id { preview(turn.reply.draft) }
                                }
                                .id(turn.id)
                            }
                            if let pending {
                                ChatMessageCard(text: pending.instruction, isUser: true) { EmptyView() }
                                ChatMessageCard(text: pending.run.preview, isUser: false, trace: pending.run.trace) { EmptyView() }
                            } else if let interruption {
                                ChatMessageCard(text: interruption.instruction, isUser: true) { EmptyView() }
                                ChatMessageCard(text: interruption.run.preview, isUser: false, trace: interruption.run.trace) { EmptyView() }
                            }
                            if let error {
                                Text(error).font(.footnote).foregroundStyle(AppTheme.terracotta).textSelection(.enabled)
                            }
                            Color.clear.frame(height: 1).id("generation-bottom")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }
                    .chatTranscript(draft: $dialogue.input, focused: $focused, busy: pending != nil || applying)
                    .simultaneousGesture(DragGesture().onChanged { _ in follow = false })
                    .onPreferenceChange(ChatStreamHeightKey.self) { _ in
                        if follow && pending != nil { scroll.scrollTo("generation-bottom", anchor: .bottom) }
                    }
                    .overlay(alignment: .bottom) {
                        if !follow {
                            ChatJumpToLatestButton {
                                follow = true
                                scroll.scrollTo("generation-bottom", anchor: .bottom)
                            }
                        }
                    }
                    .onChange(of: pending?.id) { _, id in
                        if follow && id != nil { scroll.scrollTo("generation-bottom", anchor: .bottom) }
                    }
                    .onChange(of: dialogue.turns.last?.id, initial: true) { _, id in
                        if follow, let id { scroll.scrollTo(id, anchor: .top) }
                    }
                    .onChange(of: error) { _, message in
                        if follow && message != nil { scroll.scrollTo("generation-bottom", anchor: .bottom) }
                    }
                }
                composer.conversationControls(pending?.run)
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if pending == nil && !dialogue.turns.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("新对话") { dialogue = .init(); error = nil; interruption = nil; follow = true }.disabled(applying)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("关闭") { stop(); dismiss() }.disabled(applying)
                }
            }
        }
        .chatDrawerPresentation(selection: $height)
        .interactiveDismissDisabled(applying)
        .onDisappear { stop() }
        .onChange(of: scenePhase) { _, phase in if phase == .background { stop() } }
    }

    private var introduction: some View {
        ChatIntroduction(title: "你想生成什么样的内容？") {
            Text(sourceDescription).font(.subheadline).foregroundStyle(AppTheme.secondary)
            Button {
                dialogue.input = example
                focused = true
            } label: {
                Label(example, systemImage: "arrow.up.left").font(.subheadline).foregroundStyle(AppTheme.pine)
            }.buttonStyle(.plain)
        }
    }

    private var composer: some View {
        let input = dialogue.input.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(spacing: 6) {
            if let draft = dialogue.turns.last?.reply.draft, pending == nil {
                Button { apply(draft) } label: {
                    HStack(spacing: 7) {
                        if applying { ProgressView() }
                        Text(applying ? "正在保存…" : applyTitle).font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .padding(.horizontal, 12)
                .tint(AppTheme.pine)
                .disabled(applying)
            }
            ChatComposer(purpose: .dialogue, conversation: modelConversation, draftText: $dialogue.input,
                         generating: pending != nil,
                         canSend: !applying && (pending != nil || (!input.isEmpty && dialogue.input.count <= ChatInput.limit)),
                         optionsDisabled: pending != nil || applying, onSend: sendOrStop) {
                EmptyView()
            } actions: { EmptyView() } input: {
                ChatComposerField(placeholder: "输入要求或继续修改…", text: $dialogue.input, focused: $focused,
                                  voiceEnabled: pending == nil && !applying)
                    .disabled(pending != nil || applying)
            }
        }
    }

    private func sendOrStop() {
        if pending != nil { stop(); return }
        let instruction = dialogue.input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !applying, !instruction.isEmpty, instruction.count <= ChatInput.limit else { return }
        let memory = selectionKey.map { SceneConversation("document", $0) }
        let agent = ConversationRun(.dialogue, modelConversation, memory: memory)
        let run = Pending(instruction: instruction, run: agent)
        let guidance = RecordingGenerationGuidance(instruction: instruction,
                                                   previousInstructions: agent.usesMemory ? [] : dialogue.turns.suffix(6).map(\.instruction),
                                                   previousDraft: dialogue.turns.last?.reply.draft)
        focused = false
        dialogue.input = ""
        error = nil
        interruption = nil
        follow = true
        pending = run
        request = Task {
            do {
                let scope: AssistantScope
                if case .meeting = modelConversation { scope = .meeting } else { scope = .document }
                try await agent.prepare(scope, question: instruction, history: guidance.previousInstructions.joined(separator: "\n"),
                                        pageContext: planningMaterial(), workspace: workspace, online: false)
                let reply = try await generate(guidance, agent)
                let draftText = (try? JSONEncoder().encode(reply.draft)).map { String(decoding: $0, as: UTF8.self) } ?? ""
                try await agent.remember(instruction, reply.message + "\n" + draftText)
                try Task.checkCancellation()
                guard pending?.id == run.id else { return }
                let message = agent.web?.appendingSources(to: reply.message) ?? reply.message
                agent.record("校验草稿", "内容可预览，等待你确认", localOnly: true)
                dialogue.turns.append(.init(id: run.id, instruction: instruction, reply: .init(draft: reply.draft, message: message),
                                            trace: agent.finish(.complete)))
                pending = nil
                request = nil
            } catch {
                guard pending?.id == run.id else { return }
                if !(error is CancellationError) { agent.finish(.failed) }
                stop()
                self.error = error is CancellationError ? "本次生成已停止。" : error.localizedDescription
            }
        }
    }

    private func stop() {
        guard let pending else { return }
        self.pending = nil
        pending.run.finish(.stopped)
        interruption = pending
        request?.cancel()
        request = nil
        if dialogue.input.isEmpty { dialogue.input = pending.instruction }
    }

    private func apply(_ draft: Draft) {
        guard !applying, pending == nil else { return }
        focused = false
        applying = true
        error = nil
        Task {
            defer { applying = false }
            do {
                try await onApply(draft)
                dismiss()
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
