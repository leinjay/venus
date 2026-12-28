import SwiftUI

struct TaskTodayView: View {
    @ObservedObject var store: TaskStore
    @ObservedObject private var registry = ModelRegistry.shared
    @Environment(\.dismiss) private var dismiss
    @State private var now = Date()
    @State private var messages: [TaskMessage] = []
    @State private var input = ""
    @State private var generating = false
    @State private var agent: ConversationRun?
    @Environment(\.assistantWorkspace) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var request: Task<Void, Never>?
    @State private var token = UUID()
    @State private var fallback = false
    @State private var failureReason: String?
    @State private var failedQuestion: String?
    @State private var modelExpanded = false
    @State private var followReply = true
    @State private var conversationDay = ""
    @State private var conversationWritable = true
    @State private var memoryError: String?
    @State private var lastProgressSaved = Date.distantPast
    @State private var showingHistory = false
    @FocusState private var focused: Bool
    var onManageModels: (() -> Void)? = nil
    var onOpen: (UUID) -> Void
    private var overview: TaskDailyOverview {
        TaskDailyOverview(tasks: store.reminders, history: store.database.executionHistory, now: now)
    }
    private var unplanned: [ReminderItem] { store.reminders.filter { !$0.isDone && $0.schedule.mode == .unplanned } }
    private var modelConversation: ModelConversation { .dailySummary(TaskSchedule.dayString(now)) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            Text(overview.headline).font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.pine)
                            if let memoryError { Text(memoryError).font(.caption).foregroundStyle(AppTheme.terracotta) }
                            ForEach(messages) { message in
                                DailyMessageRow(message: message,
                                                trace: message.state == .receiving ? agent?.trace : AssistantTrace.restore(message.analysisData))
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: message.state)
                                .id(message.id)
                            }
                            if fallback { Text("已使用本机固定摘要，任务统计来自真实记录。").font(.caption2).foregroundStyle(AppTheme.secondary) }
                            if let failureReason {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text(failureReason).font(.caption).foregroundStyle(AppTheme.secondary).textSelection(.enabled)
                                    HStack {
                                        Button("重试") { generate(question: failedQuestion ?? "", appendUserMessage: false) }
                                        Spacer()
                                        Button("检查模型") { withAnimation { modelExpanded = true; proxy.scrollTo("summary-model", anchor: .center) } }
                                    }.font(.caption.weight(.medium)).disabled(generating)
                                }.surfaceCard(padding: 14)
                            }
                            Color.clear.frame(height: 1).id("summary-bottom")
                            DisclosureGroup("查看完整任务清单") {
                                VStack(alignment: .leading, spacing: 14) {
                                    taskGroup("今日待办", tasks: overview.pending)
                                    taskGroup("逾期", tasks: overview.overdue)
                                    taskGroup("今天已完成", tasks: overview.completed)
                                    taskGroup("未安排", tasks: unplanned)
                                }.padding(.top, 12)
                            }.font(.subheadline).surfaceCard(padding: 14)
                            DisclosureGroup("今日总结模型", isExpanded: $modelExpanded) {
                                Text("这里的概览和问答使用本对话的模型。更改后可重试或刷新。")
                                    .font(.caption).foregroundStyle(AppTheme.secondary).padding(.vertical, 8)
                                ModelBindingPanel(purpose: .summary, conversation: modelConversation, onManage: onManageModels)
                                    .disabled(generating)
                            }
                                .font(.subheadline).surfaceCard(padding: 14)
                                .id("summary-model")
                        }.padding(16)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.24), value: messages.count)
                    }
                    .chatTranscript(draft: $input, focused: $focused, busy: generating)
                    .simultaneousGesture(DragGesture().onChanged { _ in followReply = false })
                    .onChange(of: messages.last?.text) { _, _ in
                        if followReply, let id = messages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                    }
                    .onPreferenceChange(ChatStreamHeightKey.self) { _ in
                        if followReply, let id = messages.last?.id { proxy.scrollTo(id, anchor: .bottom) }
                    }
                    .onChange(of: messages.count) { _, _ in
                        guard followReply, let id = messages.last?.id else { return }
                        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24)) { proxy.scrollTo(id, anchor: .top) }
                    }
                    .overlay(alignment: .bottom) {
                        if !followReply && !messages.isEmpty {
                            ChatJumpToLatestButton {
                                followReply = true
                                proxy.scrollTo("summary-bottom", anchor: .bottom)
                            }
                        }
                    }
                }
                ChatComposer(purpose: .summary, conversation: modelConversation, draftText: $input,
                             generating: generating, canSend: generating || (input.count <= ChatInput.limit && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
                             optionsDisabled: generating, onSend: {
                    if generating { cancel() } else { generate(question: input) }
                }) { EmptyView() } actions: { EmptyView() } input: {
                    ChatComposerField(placeholder: "问问今天的安排…", text: $input, focused: $focused,
                                      voiceEnabled: !generating)
                        .id(modelConversation.storageKey)
                }
                .conversationControls(agent)
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .tint(AppTheme.pine)
            .navigationTitle("今日任务概览").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("刷新") { generate() }.disabled(generating) }
                ToolbarItem(placement: .topBarTrailing) { Button("历史") { showingHistory = true } }
                ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } }
            }
        }
        .sheet(isPresented: $showingHistory) {
            DailyConversationHistoryView(store: store, onDelete: deleteConversation)
        }
        .task { restoreConversation(); if messages.isEmpty { generate() } }
        .onChange(of: input) { _, _ in persistConversation() }
        .onChange(of: store.revision) { _, _ in generate() }
        .onReceive(Timer.publish(every: 30, on: .main, in: .common).autoconnect()) { date in
            let changed = TaskSchedule.dayString(now) != TaskSchedule.dayString(date)
            if changed {
                cancel(); now = date; restoreConversation()
                if messages.isEmpty { generate() }
            } else { now = date }
        }
        .onDisappear { cancel() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in cancel() }
    }

    @ViewBuilder private func taskGroup(_ title: String, tasks: [ReminderItem]) -> some View {
        if !tasks.isEmpty {
            Text("\(title) · \(tasks.count) 项").font(.caption.weight(.semibold)).foregroundStyle(AppTheme.secondary)
            ForEach(tasks) { task in
                Button { onOpen(task.id) } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(task.title).foregroundStyle(AppTheme.ink)
                        Text(task.schedule.label).font(.caption).foregroundStyle(AppTheme.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.plain)
            }
        }
    }

    private func cancel() {
        token = UUID(); request?.cancel(); request = nil; generating = false
        for index in messages.indices where messages[index].state == .receiving {
            messages[index].state = .stopped
            messages[index].analysisData = agent?.finish(.stopped).archived
        }
        agent = nil
        persistConversation()
    }

    private func restoreConversation() {
        let day = TaskSchedule.dayString(now)
        guard day != conversationDay else { return }
        conversationDay = day; conversationWritable = true; memoryError = nil
        messages = []; input = ""
        do {
            if let saved = try store.dailyConversation(day) {
                messages = saved.messages; input = saved.input
            }
        } catch {
            conversationWritable = false
            memoryError = "历史对话读取失败，原记录已保留；本次仍可继续对话。"
        }
    }

    private func persistConversation() {
        guard !conversationDay.isEmpty, conversationWritable else { return }
        do {
            try store.saveDailyConversation(TaskDailyConversation(day: conversationDay, messages: messages, input: input))
            memoryError = nil
        } catch { memoryError = "对话暂未保存，请保留此页后重试。" }
    }

    private func deleteConversation(_ day: String) throws {
        if day == conversationDay { cancel() }
        try store.deleteDailyConversation(day)
        if day == conversationDay {
            messages = []; input = ""; conversationDay = ""; conversationWritable = false
            failureReason = nil; failedQuestion = nil; memoryError = nil
        }
    }

    private func generate(question: String = "", appendUserMessage: Bool = true) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard question.count <= ChatInput.limit else { return }
        cancel(); now = Date(); fallback = false; focused = false; followReply = true
        restoreConversation()
        failureReason = nil; failedQuestion = nil
        let snapshot = overview, current = token, revision = store.revision
        let conversation = modelConversation
        let selectedManagerGPT = ModelRegistry.shared.managerAPI != nil
        let context = selectedManagerGPT ? "" : TaskConversationMemory.context(messages)
        if !question.isEmpty && appendUserMessage { messages.append(TaskMessage(isUser: true, text: question, state: .complete)) }
        if !question.isEmpty && input.trimmingCharacters(in: .whitespacesAndNewlines) == question { input = "" }
        let assistant = TaskMessage(isUser: false, text: "", state: .receiving)
        messages.append(assistant); generating = true
        persistConversation()
        let run = ConversationRun(.summary, conversation)
        agent = run
        request = Task {
            do {
                try await run.prepare(.daily, question: question, history: context, pageContext: snapshot.context,
                                      workspace: workspace, online: false)
                run.record("汇总今日任务", "待办 \(snapshot.pending.count) 项，逾期 \(snapshot.overdue.count) 项，已完成 \(snapshot.completed.count) 项")
                let message = try await run.respond(
                    system: TaskOverviewReply.instructions + "\n前文是今天这段对话的记忆，请承接用户明确说过的偏好与问题；本轮最新任务统计优先于历史回答，不重复执行旧请求。",
                    prompt: snapshot.context + "\n最近对话（仅用于理解问题）：\n" + context + "\n用户问题：" + (question.isEmpty ? "分析今天的任务情况，简短说明先做什么。" : question),
                    onProgress: { partial in
                        guard current == token, generating, revision == store.revision,
                              let index = messages.firstIndex(where: { $0.id == assistant.id }) else { return }
                        messages[index].text = partial
                        if Date().timeIntervalSince(lastProgressSaved) >= 0.5 { lastProgressSaved = Date(); persistConversation() }
                    },
                    decode: ModelReplyPreview.finishedSummary(in:)
                )
                try await run.remember(question, message)
                try Task.checkCancellation()
                guard current == token, revision == store.revision,
                      let index = messages.firstIndex(where: { $0.id == assistant.id }) else { return }
                let concise = String(message.prefix(1900))
                messages[index].text = run.web?.appendingSources(to: concise) ?? concise
                messages[index].state = .complete; generating = false
                messages[index].date = Date()
                messages[index].analysisData = run.finish(.complete).archived
                persistConversation()
            } catch {
                guard !Task.isCancelled, current == token, revision == store.revision,
                      let index = messages.firstIndex(where: { $0.id == assistant.id }) else { return }
                if error is CancellationError {
                    if input.isEmpty { input = question }
                    cancel()
                    return
                }
                failureReason = error.localizedDescription
                fallback = question.isEmpty && messages[index].text.isEmpty
                if fallback {
                    messages[index].text = TaskOverviewReply.failure(question: question, reason: error.localizedDescription, overview: snapshot)
                    run.record("生成本机摘要", "模型不可用，使用本机任务统计", localOnly: true)
                }
                messages[index].analysisData = run.finish(fallback ? .local : .failed).archived
                messages[index].state = fallback ? .complete : .failed
                messages[index].date = Date()
                generating = false
                if !question.isEmpty {
                    failedQuestion = question
                    if input.isEmpty { input = question }
                }
                persistConversation()
            }
        }
    }
}

private struct DailyMessageRow: View {
    let message: TaskMessage
    let trace: AssistantTrace?

    var body: some View {
        VStack(spacing: 4) {
            ChatMessageCard(text: message.text, isUser: message.isUser, state: message.state, trace: trace) {
                EmptyView()
            }
            if let date = message.date {
                Text(date, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption2).foregroundStyle(AppTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
            } else {
                Text("旧记录未保存时间").font(.caption2).foregroundStyle(AppTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: message.isUser ? .trailing : .leading)
            }
        }
    }
}

private struct DailyConversationHistoryView: View {
    let store: TaskStore
    let onDelete: (String) throws -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var conversations: [TaskDailyConversation] = []
    @State private var path: [String] = []
    @State private var pendingDelete: String?
    @State private var failure: String?

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if let failure { Text(failure).foregroundStyle(AppTheme.terracotta) }
                ForEach(conversations, id: \.day) { conversation in
                    NavigationLink(value: conversation.day) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(conversation.day).font(.headline)
                            Text("最后更新：\(conversation.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption).foregroundStyle(AppTheme.secondary)
                        }
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) { pendingDelete = conversation.day }
                    }
                }
            }
            .overlay {
                if conversations.isEmpty && failure == nil { ContentUnavailableView("暂无历史对话", systemImage: "clock") }
            }
            .navigationTitle("每日对话历史")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("关闭") { dismiss() } } }
            .navigationDestination(for: String.self) { day in
                if let conversation = conversations.first(where: { $0.day == day }) {
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(conversation.messages) { message in
                                DailyMessageRow(message: message, trace: AssistantTrace.restore(message.analysisData))
                            }
                        }.padding()
                    }
                    .navigationTitle(day)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("删除", role: .destructive) { pendingDelete = day }
                        }
                    }
                }
            }
            .confirmationDialog("删除这一天的对话？", isPresented: Binding(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }
            ), titleVisibility: .visible) {
                Button("删除对话", role: .destructive) {
                    guard let day = pendingDelete else { return }
                    do {
                        try onDelete(day)
                        conversations.removeAll { $0.day == day }
                        path = []
                    } catch { failure = error.localizedDescription }
                    pendingDelete = nil
                }
            } message: {
                Text("此对话将从本机删除，并在下次同步时从 Manager 删除。")
            }
        }
        .task {
            do { conversations = try store.dailyConversations() }
            catch { failure = "历史对话读取失败：\(error.localizedDescription)" }
        }
    }
}
