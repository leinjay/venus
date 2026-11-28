import SwiftUI

struct RecordingGenerationDialogue<Draft: Encodable> {
    struct Turn: Identifiable {
        let id: UUID
        let instruction: String
        let reply: RecordingGenerationReply<Draft>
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
    @Binding var dialogue: RecordingGenerationDialogue<Draft>
    let generate: (RecordingGenerationGuidance<Draft>, @escaping @MainActor @Sendable (ModelResponsePhase) -> Void) async throws -> RecordingGenerationReply<Draft>
    let onApply: (Draft) async throws -> Void
    @ViewBuilder var preview: (Draft) -> Preview

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @FocusState private var focused: Bool
    @State private var height: PresentationDetent = .large
    @State private var request: Task<Void, Never>?
    @State private var pending: Pending?
    @State private var phase = ModelResponsePhase.waiting
    @State private var applying = false
    @State private var webSearchEnabled = false
    @State private var error: String?

    private struct Pending {
        let id = UUID()
        let instruction: String
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { scroll in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            if dialogue.turns.isEmpty && pending == nil { introduction }
                            ForEach(dialogue.turns) { turn in
                                ChatMessageCard(text: turn.instruction, isUser: true) { EmptyView() }
                                ChatMessageCard(text: turn.reply.message, isUser: false) {
                                    if turn.id == dialogue.turns.last?.id { preview(turn.reply.draft) }
                                }
                                .id(turn.id)
                            }
                            if let pending {
                                ChatMessageCard(text: pending.instruction, isUser: true) { EmptyView() }
                                ChatMessageCard(text: "", isUser: false, generating: true, activity: phase) { EmptyView() }
                            }
                            if let error {
                                Text(error).font(.footnote).foregroundStyle(AppTheme.terracotta).textSelection(.enabled)
                            }
                            Color.clear.frame(height: 1).id("generation-bottom")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .onChange(of: pending?.id) { _, id in
                        if id != nil { scroll.scrollTo("generation-bottom", anchor: .bottom) }
                    }
                    .onChange(of: dialogue.turns.last?.id, initial: true) { _, id in
                        if let id { scroll.scrollTo(id, anchor: .top) }
                    }
                    .onChange(of: error) { _, message in
                        if message != nil { scroll.scrollTo("generation-bottom", anchor: .bottom) }
                    }
                }
                composer
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if pending == nil && !dialogue.turns.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("新对话") { dialogue = .init(); error = nil }.disabled(applying)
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
                .tint(AppTheme.pine)
                .disabled(applying)
            }
            ConversationModelControl(purpose: .dialogue, conversation: modelConversation)
                .disabled(pending != nil || applying)
            HStack(alignment: .bottom, spacing: 8) {
                ChatWebSearchButton(enabled: $webSearchEnabled, purpose: .dialogue, conversation: modelConversation)
                    .disabled(pending != nil || applying)
                ChatComposerField(placeholder: "输入要求或继续修改…", text: $dialogue.input, focused: $focused,
                                  maximumLines: 3)
                    .chatInputSurface(verticalPadding: 0)
                    .disabled(pending != nil || applying)
                ChatSendButton(generating: pending != nil, action: sendOrStop)
                    .disabled(applying || (pending == nil && (input.isEmpty || input.count > 2000)))
            }
            if input.count > 2000 {
                Text("要求最多 2,000 字").font(.caption).foregroundStyle(AppTheme.terracotta)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .chatComposerSurface()
    }

    private func sendOrStop() {
        if pending != nil { stop(); return }
        let instruction = dialogue.input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !applying, !instruction.isEmpty, instruction.count <= 2000 else { return }
        let run = Pending(instruction: instruction)
        let guidance = RecordingGenerationGuidance(instruction: instruction,
                                                   previousInstructions: dialogue.turns.suffix(6).map(\.instruction),
                                                   previousDraft: dialogue.turns.last?.reply.draft)
        let searchWeb = webSearchEnabled
        focused = false
        dialogue.input = ""
        error = nil
        phase = .waiting
        pending = run
        request = Task {
            do {
                let updatePhase: @MainActor @Sendable (ModelResponsePhase) -> Void = { activity in
                    if pending?.id == run.id { phase = activity }
                }
                var context = guidance
                if searchWeb {
                    context.webContext = try await ConfiguredModelService.shared.research(
                        query: instruction, purpose: .dialogue, conversation: modelConversation, onActivity: updatePhase)
                }
                let reply = try await generate(context, updatePhase)
                try Task.checkCancellation()
                guard pending?.id == run.id else { return }
                let message = context.webContext?.appendingSources(to: reply.message) ?? reply.message
                dialogue.turns.append(.init(id: run.id, instruction: instruction, reply: .init(draft: reply.draft, message: message)))
                pending = nil
                request = nil
            } catch {
                guard pending?.id == run.id else { return }
                stop()
                self.error = error is CancellationError ? "本次生成已停止。" : error.localizedDescription
            }
        }
    }

    private func stop() {
        guard let pending else { return }
        self.pending = nil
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
