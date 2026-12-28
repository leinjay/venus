import SwiftUI

struct ReaderAssistant: View {
    @Environment(ReaderClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let context: ReaderContext
    @State private var thread: ReaderThread?
    @State private var input = ""
    @State private var model = ""
    @State private var effort = ""
    @State private var fast = false
    @State private var search = false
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

    private var selected: ReaderThread.Model? { thread?.models.first { $0.id == model } }
    private var excerpt: String { ReaderText.limited(ReaderText.redacted(context.text), to: 24000) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                heading
                if settings { options }
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            if let thread {
                                if thread.turns.isEmpty {
                                    Text(thread.configured ? "可以针对这一页提问，也可以选取正文加入对话。" : "当前账号尚未配置模型。")
                                        .foregroundStyle(ReaderTheme.muted)
                                }
                                ForEach(thread.turns.indices, id: \.self) { i in
                                    let turn = thread.turns[i]
                                    if let selections = turn.selections, !selections.isEmpty {
                                        DisclosureGroup("引用内容 · \(selections.count)") {
                                            Text(selections.joined(separator: "\n\n")).textSelection(.enabled)
                                        }.font(.footnote)
                                    }
                                    Text(turn.question).padding(12).background(ReaderTheme.sage, in: .rect(cornerRadius: 14))
                                        .frame(maxWidth: .infinity, alignment: .trailing).textSelection(.enabled)
                                    if let model = turn.model { Text(model).font(.caption).foregroundStyle(ReaderTheme.muted) }
                                    if answers.indices.contains(i) {
                                        ForEach(answers[i].indices, id: \.self) { j in
                                            ReaderBlockView(block: answers[i][j], context: nil)
                                        }
                                    }
                                }
                            }
                            if !outgoing.isEmpty {
                                Text(outgoing).padding(12).background(ReaderTheme.sage, in: .rect(cornerRadius: 14))
                                    .frame(maxWidth: .infinity, alignment: .trailing)
                            }
                            if busy { ProgressView("正在处理…") }
                            else if thread?.busy == true {
                                Button("本页仍在生成回复，点此刷新") { perform("load") }
                            }
                            if let error {
                                Text(error).foregroundStyle(ReaderTheme.muted)
                                Button("重新读取会话") { perform("load") }
                            }
                            Color.clear.frame(height: 2).id("end")
                        }.padding()
                    }.onChange(of: outgoing) { _, _ in proxy.scrollTo("end") }
                    .onChange(of: thread?.version) { _, _ in proxy.scrollTo("end") }
                }
                Divider()
                if !settings { controls.padding(.horizontal) }
                if !quotes.isEmpty { quoteList }
                HStack {
                    TextField("问点什么…", text: $input, axis: .vertical).lineLimit(1...5).padding(12)
                        .background(ReaderTheme.surface, in: .rect(cornerRadius: 16))
                        .disabled(busy)
                    if busy {
                        Button("停止") { work?.cancel() }
                    } else {
                        Button { perform("appAsk") } label: {
                            Image(systemName: "arrow.up").font(.headline).foregroundStyle(.white)
                                .frame(width: 42, height: 42).background(ReaderTheme.assistant, in: Circle())
                        }.accessibilityLabel("发送")
                            .disabled(thread?.configured != true || thread?.busy == true || input.utf16.count > 4000 || input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }.padding([.horizontal, .bottom])
            }
            .background(ReaderTheme.canvas.ignoresSafeArea())
            .foregroundStyle(ReaderTheme.ink)
            .tint(ReaderTheme.assistant)
            .confirmationDialog("清空本页的对话记录？", isPresented: $confirm) {
                Button("清空对话", role: .destructive) { perform("clear") }
            }
        }
        .onAppear {
            perform("load")
            let draft = client.drafts[context.page] ?? .init()
            input = draft.question
            quotes = draft.quotes
            let quote = ReaderText.limited(ReaderText.redacted(context.quote), to: 8000)
            if !quote.isEmpty && !quotes.contains(quote) {
                if quotes.count < 8 && quotes.joined().utf16.count + quote.utf16.count <= 12000 {
                    quotes.append(quote)
                } else {
                    error = "引用已满，请移除部分内容后重新选择。"
                }
            }
        }
        .onDisappear {
            work?.cancel()
            client.drafts[context.page] = input.isEmpty && quotes.isEmpty ? nil : .init(question: input, quotes: quotes)
        }
    }

    private var quoteList: some View {
        ScrollView(.horizontal) {
            HStack {
                ForEach(quotes, id: \.self) { quote in
                    HStack {
                        Text(quote).font(.caption).lineLimit(3).frame(maxWidth: 225, alignment: .leading)
                        Button("移除") { quotes.removeAll { $0 == quote } }
                    }.padding(10).background(ReaderTheme.sage, in: .rect(cornerRadius: 10))
                }
            }
        }.padding(.horizontal)
    }

    private var heading: some View {
        HStack(spacing: 12) {
            Button("收起助手", systemImage: "chevron.down") { dismiss() }.labelStyle(.iconOnly)
            VStack(alignment: .leading) {
                Text("AI 助手").font(.headline)
                Text(context.title).font(.caption).foregroundStyle(ReaderTheme.muted).lineLimit(1)
            }
            Spacer()
            if thread?.turns.isEmpty == false {
                Button("清空") { confirm = true }.font(.subheadline).disabled(busy)
            }
            Button("对话设置", systemImage: "slider.horizontal.3") { settings.toggle() }.labelStyle(.iconOnly)
        }.padding(.horizontal, 16).frame(height: 64).overlay(alignment: .bottom) { Divider() }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("首选模型") {
                Picker("首选模型", selection: $model) {
                    ForEach(thread?.models ?? []) { Text($0.id).tag($0.id) }
                }.labelsHidden().onChange(of: model) { _, _ in effort = ""; search = false; fast = false }
            }
            if let selected {
                LabeledContent("推理程度") {
                    Picker("推理程度", selection: $effort) {
                        Text("推理 · 默认").tag("")
                        ForEach(selected.efforts, id: \.self) { id in
                            Text(ModelReasoningEffort(rawValue: id)?.title ?? id).tag(id)
                        }
                    }.labelsHidden().disabled(selected.efforts.isEmpty)
                }
                if selected.fast == true {
                    LabeledContent("速度") {
                        GPTFastButton(enabled: fast) { fast.toggle() }
                    }
                }
                Toggle("联网搜索", isOn: $search).disabled(!selected.search)
            }
            if let fallback = thread?.fallbackModel {
                Text("首选模型不可用时，本次问题和所附上下文将交给阿里云 " + fallback + " 回答。").font(.footnote)
            }
        }.padding().font(.subheadline).background(ReaderTheme.surface).disabled(busy)
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 10) {
            if !context.text.isEmpty {
                Button { include.toggle() } label: {
                    Label("附上本页文字", systemImage: include ? "checkmark.square.fill" : "square").fixedSize()
                }.accessibilityValue(include ? "已选" : "未选")
                Button("预览") { preview.toggle() }.fixedSize()
            }
            Spacer()
            Button(model.isEmpty ? "模型设置" : model + (search ? " · 联网" : "")) { settings.toggle() }
                .lineLimit(1).foregroundStyle(ReaderTheme.muted)
        }.font(.system(size: 13)).disabled(busy)
        if preview { ScrollView { Text(excerpt).font(.footnote).textSelection(.enabled) }.frame(maxHeight: 110) }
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
                    payload["search"] = search
                    payload["title"] = include ? ReaderText.limited(ReaderText.redacted(context.title), to: 300) : ""
                    payload["pageText"] = include ? excerpt : ""
                }
                let result: ReaderThread = try await client.json("assistant", payload)
                answers = await Task.detached { result.turns.map { ReaderMarkup.read($0.answerHtml) } }.value
                try Task.checkCancellation()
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
                if action == "appAsk" { input = ""; quotes = [] }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
