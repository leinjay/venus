#if os(iOS)
import SwiftUI
import UIKit

struct ChatStreamHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ChatScrollMetrics: Equatable {
    var contentHeight: CGFloat = 0
    var viewportHeight: CGFloat = 0
}

struct ChatScrollMetricsKey: PreferenceKey {
    static var defaultValue = ChatScrollMetrics()
    static func reduce(value: inout ChatScrollMetrics, nextValue: () -> ChatScrollMetrics) {
        let next = nextValue()
        value.contentHeight = max(value.contentHeight, next.contentHeight)
        value.viewportHeight = max(value.viewportHeight, next.viewportHeight)
    }
}

struct ChatJumpToLatestButton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let action: () -> Void

    var body: some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.24), action)
        } label: {
            Image(systemName: "arrow.down")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(AppTheme.ink)
                .frame(width: 44, height: 44)
                .background(AppTheme.surface, in: Circle())
                .overlay { Circle().strokeBorder(AppTheme.line, lineWidth: 1) }
                .shadow(color: .black.opacity(0.09), radius: 3, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("回到最新对话")
        .padding(.bottom, 10)
    }
}

private struct ChatDraftActions {
    let quote: (String) -> Void
    let repeatQuestion: ((String) -> Void)?
}

private struct ChatDraftKey: EnvironmentKey {
    static let defaultValue: ChatDraftActions? = nil
}

private extension EnvironmentValues {
    var chatDraft: ChatDraftActions? {
        get { self[ChatDraftKey.self] }
        set { self[ChatDraftKey.self] = newValue }
    }
}

private struct ChatQuotePreview: View {
    let text: String
    var remove: (() -> Void)?
    @State private var expanded = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            if expanded && remove != nil {
                ScrollView {
                    Text(verbatim: text).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 76)
                Button("收起引用", systemImage: "chevron.up") { expanded = false }.labelStyle(.iconOnly)
            } else {
                Button { expanded.toggle() } label: {
                    Text(verbatim: text).lineLimit(expanded ? nil : 2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityHint(expanded ? "收起引用" : "展开引用")
            }
            if let remove {
                Button("移除引用", systemImage: "xmark", action: remove).labelStyle(.iconOnly)
                    .frame(minWidth: 28, minHeight: 28)
            }
        }
        .buttonStyle(.plain)
        .font(.footnote).foregroundStyle(AppTheme.ink.opacity(0.75))
        .padding(9)
        .background(Color(hex: 0xE9EBF0), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct ChatMessageCard<Footer: View>: View {
    @Environment(\.chatDraft) private var draft
    let text: String
    let isUser: Bool
    var state: TaskMessageState? = nil
    var trace: AssistantTrace?
    var links: [Int: [AssistantDestination]] = [:]
    var open: ((AssistantDestination) -> Void)?
    @ViewBuilder var footer: () -> Footer
    @State private var disclosure: Bool?
    @State private var details = Set<Int>()
    @State private var copyFeedback: String?
    private var expanded: Bool { disclosure ?? trace?.initiallyExpanded ?? false }

    private var generating: Bool { trace?.active ?? (state == .receiving) }
    private var interrupted: Bool {
        state == .stopped || state == .failed || trace?.state == .stopped || trace?.state == .failed
    }
    private var message: String { isUser ? text : ChatMarkdownDocument.replyBody(text) }

    var body: some View {
        Group {
            if isUser { userBubble } else { answer }
        }
        .frame(maxWidth: 680)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isUser ? "你" : "助手")
    }

    private var userBubble: some View {
        let input = ChatInput(text)
        return HStack(alignment: .center, spacing: 4) {
            if !text.isEmpty, let repeatQuestion = draft?.repeatQuestion {
                Button { repeatQuestion(text) } label: {
                    Image(systemName: "arrow.uturn.backward").font(.footnote)
                        .frame(width: 40, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain).foregroundStyle(AppTheme.secondary)
                .accessibilityLabel("再次提问")
            } else {
                Color.clear.frame(width: 40, height: 1)
            }
            VStack(alignment: .trailing, spacing: 7) {
                if let quote = input.quote { ChatQuotePreview(text: quote) }
                if !input.question.isEmpty {
                    ChatMarkdownText(text: input.question, compact: true, plain: true, quote: draft?.quote)
                }
                footer()
            }
            .foregroundStyle(AppTheme.ink)
            .padding(.horizontal, 15).padding(.vertical, 11)
            .background(Color(hex: 0xF2F2F4), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .accessibilityAction(named: Text("复制问题")) { copy() }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var answer: some View {
        let reply = ChatMarkdownDocument.splitSources(message, searched:
            !generating && trace?.steps.contains { $0.title == "联网搜索" && !$0.failed } == true)
        return VStack(alignment: .leading, spacing: 12) {
            assistantHeader
            if let trace {
                if trace.hasDetails || trace.active || interrupted { activity(trace) }
            } else if generating {
                ProgressView("正在回复").font(.subheadline)
            } else if interrupted {
                Label(state == .stopped ? "已停止" : "未完成", systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(AppTheme.terracotta)
            }
            if !reply.body.isEmpty {
                ChatMarkdownText(text: reply.body, streaming: generating, allowsLinks: false, quote: draft?.quote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !expanded { destinations(shortcuts) }
            }
            if !reply.sources.isEmpty {
                DisclosureGroup("\(reply.sources.count) 条参考资料") {
                    ForEach(reply.sources, id: \.self) { source in
                        Text(verbatim: source).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 4)
                    }
                }
                .font(.footnote).foregroundStyle(AppTheme.secondary)
            }
            footer()
            if !reply.body.isEmpty && !generating {
                Button(action: copy) {
                    HStack(spacing: 6) {
                        Image(systemName: copyFeedback == "已复制" ? "checkmark" : "doc.on.doc")
                        if let copyFeedback { Text(copyFeedback) }
                    }
                    .frame(minWidth: 32, minHeight: 32, alignment: .leading)
                }
                .font(.caption).foregroundStyle(AppTheme.secondary)
                .buttonStyle(.plain)
                .accessibilityLabel(copyFeedback ?? "复制回答")
                .task(id: copyFeedback) {
                    guard copyFeedback != nil else { return }
                    do { try await Task.sleep(for: .seconds(2)) } catch { return }
                    copyFeedback = nil
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(GeometryReader { geo in
            Color.clear.preference(key: ChatStreamHeightKey.self, value: generating ? geo.size.height : 0)
        })
    }

    private func copy() {
        let board = UIPasteboard.general
        let previous = board.changeCount
        board.string = isUser ? text : ChatMarkdownDocument(message).plainText
        copyFeedback = board.changeCount != previous ? "已复制" : "复制失败，请选择文字复制"
    }

    private var assistantHeader: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                Circle().frame(width: 4, height: 4)
                Circle().frame(width: 4, height: 4).opacity(0.55)
            }
            .frame(width: 25, height: 25)
            .background(Color(hex: 0xF5F5F6), in: Circle())
            .accessibilityHidden(true)
            Text(trace?.state == .local ? "本机" : (trace?.model ?? "助手"))
                .font(.footnote).textSelection(.enabled)
        }
        .foregroundStyle(AppTheme.ink)
    }

    private func activity(_ trace: AssistantTrace) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if trace.hasDetails {
                Button { disclosure = !expanded } label: {
                    HStack(spacing: 6) {
                        summary(trace)
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.caption2)
                    }
                    .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityValue(expanded ? "已展开" : "已折叠")
            } else {
                summary(trace)
            }
            if expanded && trace.hasDetails {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(trace.steps.enumerated()), id: \.offset) { index, step in
                        if let caption = step.caption,
                           step.progress != nil || index == 0 || caption != trace.steps[index - 1].caption {
                            note(caption)
                        }
                        operation(step, index: index)
                    }
                    if let progress = trace.pendingProgress { note(progress) }
                    if !trace.plan.isEmpty { plan(trace) }
                    if !trace.basis.isEmpty { note(ChatMarkdownDocument.replyBody(trace.basis)) }
                }
                .padding(.bottom, 4)
            }
        }
        .font(.footnote)
        .foregroundStyle(AppTheme.secondary)
    }

    private func summary(_ trace: AssistantTrace) -> some View {
        Group {
            if trace.active {
                TimelineView(.periodic(from: trace.started, by: 1)) { context in
                    Text(trace.summary(at: context.date))
                }
            } else {
                Text(trace.summary(at: .now))
            }
        }
        .monospacedDigit()
        .multilineTextAlignment(.leading)
        .foregroundStyle(interrupted || trace.failureCount > 0 ? AppTheme.terracotta : AppTheme.secondary)
    }

    private func note(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: "text.alignleft").frame(width: 20).accessibilityHidden(true)
            Text(verbatim: text).lineSpacing(4).foregroundStyle(AppTheme.ink.opacity(0.8)).textSelection(.enabled)
        }
    }

    private func plan(_ trace: AssistantTrace) -> some View {
        let done = trace.steps.filter { !$0.failed }.count
        return HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: "list.bullet").frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("任务计划 · \(done)/\(done + trace.plan.count)").foregroundStyle(AppTheme.ink)
                ForEach(Array(trace.plan.enumerated()), id: \.offset) { index, title in
                    HStack {
                        Image(systemName: index == 0 ? "circle.inset.filled" : "circle")
                            .font(.caption2).accessibilityHidden(true)
                        Text(title)
                        if index == 0 {
                            Text(trace.state == .waiting ? "等待确认" : trace.state == .working ? "进行中" : "待执行")
                                .font(.caption)
                        }
                    }
                }
            }
        }
    }

    private func operation(_ step: AssistantTrace.Step, index: Int) -> some View {
        let shown = details.contains(index)
        let targets = links[index] ?? []
        let canInspect = step.sent != nil || !targets.isEmpty || step.summary.count > 32
        return HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: step.failed ? "exclamationmark.circle" : step.symbol)
                .frame(width: 20).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Button {
                    disclosure = true
                    if shown { details.remove(index) } else { details.insert(index) }
                } label: {
                    HStack(spacing: 6) {
                        Text(step.title).foregroundStyle(step.failed ? AppTheme.terracotta : AppTheme.ink)
                        if step.failed { Text(step.stopped == true ? "已停止" : "失败").font(.caption) }
                        if let duration = step.duration, duration >= 1 {
                            Text("\(duration, specifier: "%.1f") 秒").font(.caption).monospacedDigit()
                        }
                        if canInspect {
                            Image(systemName: shown ? "chevron.down" : "chevron.right").font(.caption2)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canInspect)
                .accessibilityValue(canInspect ? (shown ? "已展开" : "已折叠") : "")
                if !step.summary.isEmpty {
                    Text(step.summary).font(.caption).lineSpacing(3)
                        .lineLimit(shown || !canInspect || step.failed ? nil : 1).textSelection(.enabled)
                }
                if shown {
                    if let sent = step.sent {
                        Label(sent ? "已发送给对话模型" : "仅本机", systemImage: sent ? "paperplane" : "iphone")
                            .font(.caption)
                    }
                    destinations(targets)
                }
            }
        }
        .foregroundStyle(step.failed ? AppTheme.terracotta : AppTheme.secondary)
    }

    private var shortcuts: [AssistantDestination] {
        var seen = Set<UUID>()
        return Array(links.keys.sorted(by: >).flatMap { links[$0] ?? [] }.filter { seen.insert($0.id).inserted }.prefix(3))
    }

    @ViewBuilder private func destinations(_ links: [AssistantDestination]) -> some View {
        if !links.isEmpty, let open {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                        Button { open(link) } label: {
                            Label(link.title, systemImage: link.symbol)
                                .font(.footnote.weight(.medium)).lineLimit(1).frame(maxWidth: 200)
                                .foregroundStyle(AppTheme.pine).padding(.horizontal, 12).padding(.vertical, 9)
                                .background(AppTheme.surface, in: Capsule())
                                .overlay { Capsule().strokeBorder(AppTheme.line) }
                        }
                        .buttonStyle(.plain)
                        .disabled(generating)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
    }
}

private extension AssistantTrace.Step {
    var symbol: String {
        switch title {
        case "联网搜索", "读取选定资料", "读取会议转写", "核对当前录音": return "book"
        case "查询地址", "核对地图范围": return "map"
        case "查找本机任务", "查找本机录音", "解析查找条件", "查询已保存任务": return "magnifyingglass"
        default: return AssistantAction.allCases.first { $0.title == title }?.symbol ?? "doc.text"
        }
    }
}

private struct ConversationApprovalCard: View {
    let run: ConversationRun
    let item: ConversationRun.Approval

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(item.title, systemImage: item.symbol)
                .font(.headline).foregroundStyle(AppTheme.pine)
            Text("本轮模型 · \(run.trace.model) · \(run.modelRecipient)")
                .font(.caption).foregroundStyle(AppTheme.secondary)
            ViewThatFits(in: .vertical) {
                Text(item.detail).fixedSize(horizontal: false, vertical: true)
                ScrollView { Text(item.detail).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 110)
            }
            .font(.subheadline).foregroundStyle(AppTheme.ink).lineSpacing(3)
            .frame(maxHeight: 120, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button { run.resolve(false, id: item.id) } label: {
                    Text("拒绝").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button { run.resolve(true, id: item.id) } label: {
                    Text(item.writes ? "确认执行" : "允许一次").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(16)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(AppTheme.line) }
        .padding(.horizontal, 12).padding(.bottom, 6)
        .tint(AppTheme.pine)
    }
}

extension View {
    func chatTranscript(draft: Binding<String>, focused: FocusState<Bool>.Binding,
                        busy: Bool, prepare: @escaping () -> Void = {}) -> some View {
        let actions = ChatDraftActions(quote: { selection in
            var value = ChatInput(draft.wrappedValue)
            value.quote = selection
            draft.wrappedValue = value.text
            prepare()
            focused.wrappedValue = true
        }, repeatQuestion: draft.wrappedValue.isEmpty ? { question in
            guard draft.wrappedValue.isEmpty else { return }
            draft.wrappedValue = question
            prepare()
            focused.wrappedValue = true
        } : nil)
        return scrollDismissesKeyboard(.interactively)
            .environment(\.chatDraft, busy ? nil : actions)
            .background(Color.white)
    }

    @ViewBuilder
    func conversationControls(_ run: ConversationRun?) -> some View {
        if let run, let item = run.approval {
            ConversationApprovalCard(run: run, item: item).id(item.id)
        } else {
            self
        }
    }
}

struct ChatSendButton: View {
    let generating: Bool
    var compact = false
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        Button(action: action) {
            let fill = AppTheme.pine.opacity(isEnabled ? 1 : 0.4)
            if compact {
                icon
                    .frame(width: 34, height: 34)
                    .background(fill, in: Circle())
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            } else {
                icon
                    .frame(width: 46, height: 46)
                    .background(fill, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(generating ? "停止回复" : "发送")
    }

    private var icon: some View {
        Image(systemName: generating ? "stop.fill" : "arrow.up")
            .font(.body.weight(.semibold))
            .foregroundStyle(.white)
    }
}

struct ChatIntroduction<Details: View>: View {
    let title: String
    @ViewBuilder var details: () -> Details

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "sparkles")
                .font(.system(size: 30)).foregroundStyle(AppTheme.pine)
                .accessibilityHidden(true)
            Text(title).font(.title2.bold()).foregroundStyle(AppTheme.ink).accessibilityAddTraits(.isHeader)
            details()
        }
        .padding(.top, 24)
        .padding(.bottom, 12)
    }
}

struct ChatComposer<Header: View, Actions: View, Input: View>: View {
    let purpose: ModelPurpose
    let conversation: ModelConversation
    @Binding var draftText: String
    var online: Binding<Bool>?
    var didImport: () -> Void = {}
    var onModelChanged: () -> Void = {}
    private var inputCount: Int { draftText.count }
    let generating: Bool
    let canSend: Bool
    var optionsDisabled = false
    var showsSend = true
    let onSend: () -> Void
    @ViewBuilder var header: () -> Header
    @ViewBuilder var actions: () -> Actions
    @ViewBuilder var input: () -> Input
    @State private var choosingFile = false

    var body: some View {
        let draft = ChatInput(draftText)
        let needsQuestion = draft.quote != nil && draft.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        VStack(alignment: .leading, spacing: 4) {
            ConversationModelControl(purpose: purpose, conversation: conversation, onModelChanged: onModelChanged)
                .disabled(generating || optionsDisabled)
            header()
            if let quote = draft.quote {
                ChatQuotePreview(text: quote) { draftText = draft.question }
                    .frame(maxHeight: 96)
            }
            HStack(alignment: .bottom, spacing: 4) {
                Menu {
                    actions()
                    ChatFileImportButton(choosing: $choosingFile).disabled(generating)
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 23)).foregroundStyle(AppTheme.pine)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("对话选项")
                .disabled(optionsDisabled)
                if let online {
                    ChatWebSearchButton(enabled: online, purpose: purpose, conversation: conversation)
                        .disabled(generating || optionsDisabled)
                }
                input()
                    .frame(maxWidth: .infinity, alignment: .leading)
                if showsSend {
                    ChatSendButton(generating: generating, compact: true, action: onSend)
                        .disabled(!canSend || (!generating && (inputCount > ChatInput.limit || needsQuestion)))
                }
            }
            .padding(2)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 22))
            .overlay {
                RoundedRectangle(cornerRadius: 22)
                    .strokeBorder(AppTheme.line, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            if inputCount >= ChatInput.limit - 200 {
                Text("\(inputCount) / 8,000 字")
                    .font(.caption2)
                    .foregroundStyle(inputCount > ChatInput.limit ? AppTheme.terracotta : AppTheme.secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 8)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .background(AppTheme.canvas)
        .chatFileImporter(isPresented: $choosingFile, input: $draftText, limit: ChatInput.limit, didImport: didImport)
    }
}

struct ChatWebSearchButton: View {
    @Binding var enabled: Bool
    let purpose: ModelPurpose
    let conversation: ModelConversation
    @ObservedObject private var registry = ModelRegistry.shared
    @State private var showingSettings = false
    @State private var enableAfterSetup = false
    @State private var confirmingSharedGPT = false

    private var provider: ModelWebSearchProvider? {
        registry.webSearchProvider(for: registry.selected(purpose, conversation: conversation))
    }

    private func serviceName(for provider: ModelWebSearchProvider?) -> String? {
        switch provider {
        case .aliyun: return "阿里云百炼"
        case .tavily: return "Tavily"
        case .gpt: return "GPT"
        case nil: return nil
        }
    }

    private var searchHint: String {
        switch provider {
        case .aliyun: return "由当前百炼模型检索本轮问题"
        case .tavily: return "开启后将本轮检索文字发给 Tavily"
        case .gpt(_, shared: true): return "由 GPT 检索本轮问题，再由当前对话模型回答"
        case .gpt: return "开启后由当前 GPT 模型检索本轮问题"
        case nil: return "打开联网搜索设置"
        }
    }

    var body: some View {
        Button {
            if enabled { enabled = false }
            else if provider != nil { enableSearch() }
            else {
                enableAfterSetup = true
                showingSettings = true
            }
        } label: {
            Image(systemName: "globe")
                .font(.body.weight(.semibold))
                .foregroundStyle(enabled ? .white : AppTheme.pine)
                .frame(width: 34, height: 34)
                .background(enabled ? AppTheme.pine : AppTheme.sage, in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("联网搜索")
        .accessibilityValue(enabled ? "已开启" : "已关闭")
        .accessibilityHint(searchHint)
        .contextMenu {
            Section(serviceName(for: provider).map { "检索服务 · \($0)" } ?? "检索服务待配置") {
                Button("联网搜索设置", systemImage: "gearshape") { showingSettings = true }
            }
        }
        .onChange(of: provider) { old, new in
            if new == nil || serviceName(for: old) != serviceName(for: new) ||
                (new?.usesSharedGPT == true && old?.usesSharedGPT != true) {
                enabled = false
            }
        }
        .sheet(isPresented: $showingSettings, onDismiss: {
            if enableAfterSetup { enableSearch() }
            enableAfterSetup = false
        }) { WebSearchSettingsSheet() }
        .alert("用 GPT 检索网页？", isPresented: $confirmingSharedGPT) {
            Button("开启联网") { enabled = provider?.usesSharedGPT == true }
            Button("取消", role: .cancel) {}
        } message: {
            Text("联网时，本轮搜索问题会发给 GPT。当前对话模型会根据检索结果继续回答。")
        }
    }

    private func enableSearch() {
        guard let provider else { return }
        if provider.usesSharedGPT { confirmingSharedGPT = true }
        else { enabled = true }
    }
}

private struct WebSearchSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WebSearchSettingsView()
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }
}

struct ChatComposerField: View {
    let placeholder: String
    @Binding var text: String
    let focused: FocusState<Bool>.Binding
    var maximumLines = 6
    var voiceEnabled = true
    var usesSharedVoice = true

    var body: some View {
        if usesSharedVoice {
            ChatVoiceInput(text: $text, focused: focused, available: voiceEnabled) { field }
        } else {
            field
        }
    }

    private var field: some View {
        TextField(placeholder, text: Binding(get: { ChatInput(text).question }, set: { value in
            var draft = ChatInput(text)
            draft.question = value
            text = draft.text
        }), axis: .vertical)
            .lineLimit(1...maximumLines)
            .focused(focused)
            .padding(.vertical, 9)
            .frame(minHeight: 44)
    }
}

extension View {
    func chatComposerSurface() -> some View {
        padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 4)
            .background(AppTheme.surface)
            .overlay(alignment: .top) { Rectangle().fill(AppTheme.line).frame(height: 1) }
    }

    func chatInputSurface(verticalPadding: CGFloat = 10) -> some View {
        padding(.horizontal, 12)
            .padding(.vertical, verticalPadding)
            .frame(minHeight: 46)
            .background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder func chatDrawerPresentation(selection: Binding<PresentationDetent>? = nil) -> some View {
        let drawer = presentationDragIndicator(.visible).presentationCornerRadius(28)
        if let selection {
            drawer.presentationDetents([.medium, .large], selection: selection)
        } else {
            drawer.presentationDetents([.medium, .large])
        }
    }
}
#endif
