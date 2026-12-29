#if os(iOS)
import SwiftUI
import UIKit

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

struct ChatQuotePreview: View {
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
        .background(AppTheme.pine.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
    }
}

enum ChatSourceStatus {
    case none, confirmed, historical
}

struct ChatMessageCard<Footer: View>: View {
    @Environment(\.chatDraft) private var draft
    let text: String
    let isUser: Bool
    var state: TaskMessageState? = nil
    var trace: AssistantTrace?
    var savedSources: ChatSourceStatus = .none
    var links: [Int: [AssistantDestination]] = [:]
    var open: ((AssistantDestination) -> Void)?
    @ViewBuilder var footer: () -> Footer
    @State private var disclosure: Bool?
    @State private var details = Set<Int>()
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
            .background(AppTheme.sage, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contextMenu {
                Button("复制问题", systemImage: "doc.on.doc") { UIPasteboard.general.string = input.question }
                if let draft, !input.question.isEmpty {
                    Button("引用问题", systemImage: "text.quote") { draft.quote(input.question) }
                }
            }
            .accessibilityAction(named: Text("复制问题")) { UIPasteboard.general.string = input.question }
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var answer: some View {
        let confirmed = savedSources == .confirmed ||
            (trace?.state == .complete && trace?.steps.contains { $0.title == "联网搜索" && !$0.failed } == true)
        let reply = ChatMarkdownDocument.splitSources(message, searched: confirmed || savedSources == .historical)
        return VStack(alignment: .leading, spacing: 12) {
            ChatAuthorLabel(model: trace?.state == .local ? "本机" : (trace?.model ?? "助手"))
            if let trace {
                if trace.hasDetails || trace.active || interrupted { activity(trace) }
            } else if generating {
                ProgressView("正在回复").font(.subheadline)
            } else if interrupted {
                Label(state == .stopped ? "已停止" : "未完成", systemImage: "exclamationmark.circle")
                    .font(.subheadline).foregroundStyle(AppTheme.terracotta)
            }
            if !reply.body.isEmpty {
                ChatMarkdownText(text: reply.body, streaming: generating, allowsLinks: false, quote: draft?.quote,
                                 citations: confirmed ? reply.sources : [])
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !expanded { destinations(shortcuts) }
            }
            if !reply.sources.isEmpty {
                ChatWebSources(sources: reply.sources, confirmed: confirmed)
            }
            footer()
            if !reply.body.isEmpty && !generating {
                ChatReplyActions(text: message, quote: draft?.quote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func activity(_ trace: AssistantTrace) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if trace.hasDetails {
                Button { disclosure = !expanded } label: {
                    HStack(spacing: 6) {
                        activityIndicator(trace)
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
                HStack(spacing: 6) {
                    activityIndicator(trace)
                    summary(trace)
                }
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
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Capsule().fill(AppTheme.pine.opacity(0.25)).frame(width: 2)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(AppTheme.pine.opacity(0.055), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .font(.footnote)
        .foregroundStyle(AppTheme.secondary)
    }

    @ViewBuilder private func activityIndicator(_ trace: AssistantTrace) -> some View {
        if trace.active && trace.state != .waiting {
            ProgressView().controlSize(.mini).tint(AppTheme.pine)
        } else {
            Image(systemName: trace.state == .waiting ? "hand.raised" :
                    interrupted || trace.failureCount > 0 ? "exclamationmark.circle" : "checkmark.circle")
                .foregroundStyle(interrupted || trace.failureCount > 0 ? AppTheme.terracotta : AppTheme.pine)
        }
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
                .frame(width: 26, height: 26)
                .background(AppTheme.surface, in: Circle()).accessibilityHidden(true)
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

private struct ChatWebSources: View {
    let sources: [ChatMarkdownDocument.Source]
    let confirmed: Bool
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { expanded.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "globe").foregroundStyle(AppTheme.pine)
                    Text("\(sources.count) 个网页")
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                }
                .padding(.horizontal, 12).frame(minHeight: 32)
                .background(AppTheme.surface, in: Capsule())
                .overlay { Capsule().strokeBorder(AppTheme.line) }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                ForEach(sources, id: \.url) { source in
                    if confirmed {
                        Link(destination: source.url) { row(source) }
                    } else {
                        row(source)
                    }
                }
            }
        }
        .font(.footnote).foregroundStyle(AppTheme.secondary)
    }

    private func row(_ source: ChatMarkdownDocument.Source) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text(source.title).foregroundStyle(AppTheme.ink)
                Text(source.url.host ?? "").font(.caption)
            }
            Spacer()
            if confirmed { Image(systemName: "arrow.up.right") }
        }
        .frame(minHeight: 44).contentShape(Rectangle())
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
        return self.environment(\.chatDraft, busy ? nil : actions)
            .background(AppTheme.canvas)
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

#endif
