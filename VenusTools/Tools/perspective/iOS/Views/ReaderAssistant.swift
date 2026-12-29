import SwiftUI

struct ReaderAssistant: View {
    @Environment(ReaderClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let context: ReaderContext
    @State private var thread: ReaderThread?
    @State private var input = ""
    @State private var model = ""
    @State private var effort = ""
    @State private var showingReasoning = false
    @State private var fast = false
    @State private var include = true
    @State private var settings = false
    @State private var preview = false
    @State private var outgoing = ""
    @State private var quotes = [String]()
    @State private var confirm = false
    @State private var busy = false
    @State private var error: String?
    @State private var work: Task<Void, Never>?
    @State private var answers: [[ReaderBlock]] = []
    @FocusState private var focused: Bool

    private var selected: ReaderThread.Model? { thread?.models.first { $0.id == model } }
    private var excerpt: String { ReaderText.limited(ReaderText.redacted(context.text), to: 24000) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                heading
                timeline
                composer
            }
            .background(ChatColors.canvas.ignoresSafeArea())
            .foregroundStyle(.primary)
            .tint(ChatColors.accent)
            .sheet(isPresented: $settings) {
                NavigationStack {
                    options
                        .navigationTitle("对话设置")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("完成") { settings = false } }
                }
                .presentationDetents([.medium, .large])
            }
            .confirmationDialog("清空本页的对话记录？", isPresented: $confirm) {
                Button("清空对话", role: .destructive) { perform("clear") }
            }
        }
        .onAppear {
            perform("load")
            let draft = client.drafts[context.page] ?? .init()
            input = draft.question
            quotes = draft.quotes
            addQuote(context.quote)
        }
        .onDisappear {
            work?.cancel()
            client.drafts[context.page] = input.isEmpty && quotes.isEmpty ? nil : .init(question: input, quotes: quotes)
        }
    }

    private var timeline: some View {
        ChatTimeline(generating: busy, hasMessages: thread?.turns.isEmpty == false || !outgoing.isEmpty) { _ in
            LazyVStack(alignment: .leading, spacing: 16) {
                if let thread {
                    if thread.turns.isEmpty && outgoing.isEmpty {
                        ChatIntroduction(title: "问问这篇内容") {
                            Text(thread.configured ? "可以选取正文加入对话。" : "当前账号尚未配置模型。")
                                .foregroundStyle(ReaderTheme.muted)
                        }
                    }
                    ForEach(thread.turns.indices, id: \.self) { index in
                        readerTurn(thread.turns[index], at: index)
                    }
                }
                if !outgoing.isEmpty {
                    ChatMessageCard(text: outgoing, isUser: true) { EmptyView() }
                }
                if busy {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(outgoing.isEmpty ? "正在读取会话" : "正在回复")
                    }
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(ChatColors.activity, in: RoundedRectangle(cornerRadius: 16))
                } else if thread?.busy == true {
                    Button("本页仍在生成回复，点此刷新") { perform("load") }
                }
                if let error {
                    Text(error).foregroundStyle(ReaderTheme.muted)
                    Button("重新读取会话") { perform("load") }
                }
            }
            .padding(16)
        }
    }

    @ViewBuilder private func readerTurn(_ turn: ReaderThread.Turn, at index: Int) -> some View {
        ChatMessageCard(text: turn.question, isUser: true, edit: busy || !input.isEmpty ? nil : {
            input = turn.question
            focused = true
        }) {
            if let selections = turn.selections, !selections.isEmpty {
                DisclosureGroup("引用内容 · \(selections.count)") {
                    Text(selections.joined(separator: "\n\n")).textSelection(.enabled)
                }.font(.footnote)
            }
        }
        if answers.indices.contains(index) {
            let blocks = answers[index]
            VStack(alignment: .leading, spacing: 10) {
                ChatAuthorLabel(model: turn.model ?? "阅读助手", provider: turn.model == nil ? nil : GPTModel.configuration.displayProvider)
                ForEach(blocks.indices, id: \.self) { item in
                    ReaderBlockView(block: blocks[item], context: nil)
                }
                let plain = blocks.map(\.text).joined(separator: "\n\n")
                if !plain.isEmpty {
                    ChatReplyActions(text: plain, markdown: false, quote: busy ? nil : addQuote)
                }
            }
        }
    }

    private var composer: some View {
        ChatComposerPanel {
            if preview && !settings {
                ScrollView { Text(excerpt).font(.footnote).textSelection(.enabled) }.frame(maxHeight: 110)
            }
            if !quotes.isEmpty { quoteList }
            TextField("问点什么…", text: $input, axis: .vertical)
                .lineLimit(1...6).frame(minHeight: 42)
                .focused($focused)
                .disabled(busy)
        } controls: {
            controls
            ChatSendButton(generating: busy, compact: true) {
                if busy { work?.cancel() } else { perform("appAsk") }
            }
            .disabled(!busy && (thread?.configured != true || thread?.busy == true || input.utf16.count > 4000 ||
                                input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
        }
    }

    private func addQuote(_ value: String) {
        let quote = ReaderText.limited(ReaderText.redacted(value), to: 8000)
        guard !quote.isEmpty, !quotes.contains(quote) else { return }
        guard quotes.count < 8, quotes.joined().utf16.count + quote.utf16.count <= 12000 else {
            error = "引用已满，请移除部分内容后重新选择。"
            return
        }
        quotes.append(quote)
    }

    private var quoteList: some View {
        ScrollView(.horizontal) {
            HStack {
                ForEach(quotes, id: \.self) { quote in
                    HStack {
                        Text(quote).font(.caption).lineLimit(3).frame(maxWidth: 225, alignment: .leading)
                        Button("移除") { quotes.removeAll { $0 == quote } }
                    }.padding(10).background(ChatColors.bubble, in: .rect(cornerRadius: 10))
                }
            }
        }.padding(.horizontal)
    }

    private var heading: some View {
        HStack(spacing: 4) {
            ChatIconButton(title: "收起助手", symbol: "chevron.down") { dismiss() }
            VStack(alignment: .leading, spacing: 3) {
                Text(context.title.isEmpty ? "阅读助手" : context.title).font(.body.weight(.medium)).lineLimit(1)
                ModelLabel(title: model.isEmpty ? "阅读助手" : model,
                           provider: model.isEmpty ? nil : GPTModel.configuration.displayProvider)
                    .font(.caption).foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ChatIconButton(title: "清空对话", symbol: "trash") { confirm = true }
                .disabled(busy || thread == nil)
        }
        .padding(.horizontal, 10).padding(.vertical, 5)
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("模型") {
                Picker("模型", selection: $model) {
                    ForEach(thread?.models ?? []) {
                        ModelLabel(title: $0.id, provider: GPTModel.configuration.displayProvider).tag($0.id)
                    }
                }.labelsHidden().onChange(of: model) { _, _ in effort = ""; fast = false }
            }
            if let selected {
                LabeledContent("推理程度") {
                    Button(ModelReasoningEffort(rawValue: effort)?.title ?? "自动") { showingReasoning = true }
                        .sheet(isPresented: $showingReasoning) {
                            ReasoningSheet(efforts: selected.efforts.compactMap(ModelReasoningEffort.init(rawValue:)),
                                           selection: ModelReasoningEffort(rawValue: effort)) { value in
                                effort = value?.rawValue ?? ""
                            }
                        }
                }
                if selected.fast == true {
                    LabeledContent("速度") {
                        GPTFastButton(enabled: fast) { fast.toggle() }
                    }
                }
            }
        }.padding().font(.subheadline).disabled(busy)
    }

    @ViewBuilder private var controls: some View {
        ChatIconButton(title: "模型和推理程度", symbol: "cpu") {
            focused = false
            settings = true
        }
        .foregroundStyle(ChatColors.accent)
        .accessibilityValue(model)
        .disabled(busy)
        if !context.text.isEmpty {
            ChatIconButton(title: "附上本页文字", symbol: include ? "doc.text.fill" : "doc.text") { include.toggle() }
                .foregroundStyle(include ? ChatColors.accent : Color.secondary)
                .accessibilityValue(include ? "已选" : "未选")
                .disabled(busy)
            ChatIconButton(title: "预览本页文字", symbol: preview ? "eye.slash" : "eye") { preview.toggle() }
                .foregroundStyle(.secondary)
                .disabled(busy)
        }
        Spacer(minLength: 0)
    }

    private func perform(_ action: String) {
        guard !busy else { return }
        busy = true
        error = nil
        work = Task {
            defer { busy = false; outgoing = "" }
            do {
                var payload: [String: Any] = ["action": action, "page": context.page]
                if let thread { payload["version"] = thread.version }
                if action == "appAsk" {
                    outgoing = input
                    payload["question"] = input.trimmingCharacters(in: .whitespacesAndNewlines)
                    payload["selections"] = quotes
                    if !model.isEmpty { payload["model"] = model }
                    if !effort.isEmpty { payload["effort"] = effort }
                    if selected?.fast == true { payload["fast"] = fast }
                    payload["search"] = false
                    payload["title"] = include ? ReaderText.limited(ReaderText.redacted(context.title), to: 300) : ""
                    payload["pageText"] = include ? excerpt : ""
                }
                let result: ReaderThread = try await client.json("assistant", payload)
                let parsed = await Task.detached { result.turns.map { ReaderMarkup.read($0.answerHtml) } }.value
                try Task.checkCancellation()
                answers = parsed
                thread = result
                if model.isEmpty {
                    let previous = result.turns.last
                    let preferred = previous?.requestedModel ?? previous?.model
                    let choice = result.models.first { $0.id == preferred } ?? result.models.first
                    model = choice?.id ?? ""
                    if let value = previous?.requestedEffort ?? previous?.effort, choice?.efforts.contains(value) == true {
                        effort = value
                    }
                }
                if action == "appAsk" || action == "clear" {
                    input = ""
                    quotes = []
                    client.drafts[context.page] = nil
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
