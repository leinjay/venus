import SwiftUI

enum ReadingLanguage: String, CaseIterable {
    case original = "原文", zh = "中文", ja = "日文", parallel = "英中对照", japanese = "英日对照", both = "日中对照"
    var dual: Bool { [.parallel, .japanese, .both].contains(self) }
    var target: String { self == .both ? "both" : [.japanese, .ja].contains(self) ? "ja" : "zh" }
}

struct JournalReader: View {
    @Environment(ReaderClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    let card: JournalCard
    @State private var detail: JournalDetail?
    @State private var blocks: [ReaderBlock] = []
    @State private var mode: ReadingLanguage
    @State private var translations: [Int: [String: String]] = [:]
    @State private var error: String?
    @State private var translationError = false
    @State private var retry = 0
    @State private var translating = false
    @State private var bodyText = ""
    @State private var position: Int?
    @State private var visible: Int?

    init(card: JournalCard, initial: ReadingLanguage = .original) {
        self.card = card
        _mode = State(initialValue: initial)
    }

    private var context: ReaderContext { ReaderContext(route: "/read/" + card.id, title: card.title, text: bodyText) }
    private var english: Bool { detail?.language == "en" || card.language == "en" }
    private var positionKey: String { client.storageKey + ".article." + card.id }

    var body: some View {
        ScrollViewReader { proxy in
            ReaderPage(context: context, reload: load, scrollID: $visible) {
                Button { dismiss() } label: { Label("返回列表", systemImage: "chevron.left").readerButton() }
                    .padding(.top, 12)
                Text(card.label).font(.subheadline.bold()).foregroundStyle(ReaderTheme.pine).padding(.top)
                Text(card.title).font(.system(.title, design: .serif, weight: .bold)).lineSpacing(4)
                Text(card.byline).font(.subheadline).foregroundStyle(.secondary)
                JournalButtons(card: card)
                if let error {
                    ReaderRetry(message: error, retry: load)
                } else if let detail {
                    if let video = ReaderText.link(detail.videoUrl), video.pathExtension.lowercased() == "mp4" {
                        ReaderMedia(route: video.absoluteString)
                    } else {
                        if card.cover != nil || card.coverUrl != nil {
                            JournalImage(card: card).aspectRatio(1.6, contentMode: .fit).clipShape(.rect(cornerRadius: 12))
                        }
                        if let video = ReaderText.link(detail.videoUrl) { Link("观看视频", destination: video) }
                    }
                    if let credit = detail.imageCredit { Text("图源 " + credit).font(.caption).foregroundStyle(.secondary) }
                    if let commentary = detail.commentary, !commentary.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(card.aiRecommended == true ? (card.kind == "news" ? "AI 推荐理由" : "AI 导读") : "导读").font(.headline)
                            Text(commentary).lineSpacing(5).textSelection(.enabled)
                        }.padding().frame(maxWidth: .infinity, alignment: .leading).background(ReaderTheme.sage, in: .rect(cornerRadius: 12))
                    }
                    if english {
                        Picker("翻译", selection: $mode) {
                            ForEach(ReadingLanguage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }.pickerStyle(.menu)
                        if translating { ProgressView("正在翻译") }
                        if translationError { Button("部分内容未翻译，点此重试") { retry += 1 } }
                    }
                    if !mode.dual && !translating && !translationError {
                        let text = mode == .original ? bodyText : blocks.indices.map { translations[$0]?[mode.target] ?? blocks[$0].text }.joined(separator: "\n")
                        NarrationBar(text: text, lang: mode == .original ? (english ? "en" : "zh") : mode.target)
                    }
                    if let position, position > 0, blocks.indices.contains(position) {
                        Button("继续上次阅读", systemImage: "bookmark") { proxy.scrollTo(position, anchor: .top) }
                    }
                    ForEach(blocks.indices, id: \.self) { index in
                        paragraph(index)
                            .id(index)

                    }
                    if let license = detail.license, let name = license.label {
                        if let url = ReaderText.link(license.url) { Link(name, destination: url) }
                        else { Text(name).font(.footnote) }
                    }
                    if let url = ReaderText.link(detail.sourceUrl ?? card.sourceUrl) {
                        Link(destination: url) { Label("查看原文", systemImage: "arrow.up.right.square") }
                    }
                } else { ProgressView("正在加载正文") }
            }
        }
        .onChange(of: visible) { _, i in
            if let i, blocks.indices.contains(i) { UserDefaults.standard.set(i, forKey: positionKey) }
        }
        .toolbar(.hidden, for: .navigationBar)
        .task(id: mode.rawValue + "-\(retry)-\(blocks.count)") { await translate() }
    }

    @ViewBuilder private func paragraph(_ i: Int) -> some View {
        let item = blocks[i]
        let translation = translations[i]?[mode == .both ? "zh" : mode.target]
        if mode == .original || translation == nil || mode == .parallel || mode == .japanese {
            ReaderBlockView(block: item, context: context)
        }
        if mode != .original, let translation {
            if mode == .both, let ja = translations[i]?["ja"] { Text(ja).lineSpacing(5).textSelection(.enabled) }
            ReaderBlockView(block: ReaderBlock(kind: item.kind == .heading ? .heading : .paragraph, text: translation), context: context)
                .foregroundStyle(mode.dual ? ReaderTheme.pine : ReaderTheme.ink)
        }
    }

    private func load() async {
        error = nil
        do {
            let result: JournalDetail = try await client.json("data/items/" + card.id)
            guard result.id == card.id else { throw ReaderFailure.invalid }
            var parts = await Task.detached(priority: .userInitiated) { ReaderBlock.article(result) }.value
            try Task.checkCancellation()
            if parts.isEmpty, let summary = card.summary, !summary.isEmpty { parts = [.init(text: summary)] }
            position = UserDefaults.standard.object(forKey: positionKey) as? Int
            let text = parts.map(\.text).joined(separator: "\n\n")
            bodyText = text
            translations = [:]
            detail = result
            blocks = parts
            retry += 1
            if !text.isEmpty {
                client.library.remember(PerspectiveReading(id: card.id, title: card.title, source: card.source,
                                                           section: card.section ?? card.label, body: text, link: result.sourceUrl ?? card.sourceUrl))
            }
        } catch {
            if case ReaderFailure.response(let code, _) = error, [404, 410].contains(code) {
                client.library.forget(card.id)
            }
            if !Task.isCancelled { self.error = error.localizedDescription }
        }
    }

    private func translate() async {
        struct Batch: Decodable { let items: [[String: String]] }
        translationError = false
        translating = false
        guard mode != .original, !blocks.isEmpty else { return }
        let target = mode.target
        translating = true
        defer { if !Task.isCancelled { translating = false } }
        do {
            let keys = target == "both" ? ["ja", "zh"] : [target]
            let paragraphs = blocks.enumerated().compactMap { i, block -> (Int, String)? in
                guard block.kind != .table, block.kind != .code,
                      keys.contains(where: { translations[i]?[$0] == nil }) else { return nil }
                return (i, block.text)
            }
            let batches = await Task.detached { TranslationSegment.batches(paragraphs) }.value
            var output: [String: String] = [:]
            var incomplete = false
            for batch in batches {
                try Task.checkCancellation()
                let response: Batch = try await client.json("translate/article", ["target": target, "texts": batch.map(\.text)])
                try Task.checkCancellation()
                guard response.items.count == batch.count else { throw ReaderFailure.invalid }
                for (part, row) in zip(batch, response.items) {
                    for key in keys {
                        guard let value = row[key], !value.isEmpty else { incomplete = true; continue }
                        output[key, default: ""] += value
                    }
                    if part.last {
                        if incomplete { translationError = true }
                        else { translations[part.index, default: [:]].merge(output) { _, new in new } }
                        output = [:]
                        incomplete = false
                    }
                }
            }
        } catch { if !Task.isCancelled { translationError = true } }
    }
}

struct ReaderBlockView: View {
    @Environment(ReaderClient.self) private var client
    let block: ReaderBlock
    let context: ReaderContext?
    var jump: ((String) -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch block.kind {
            case .image:
                if let src = block.source, src.hasPrefix("./resource/content/") {
                    ResourceImage(route: String(src.dropFirst(2)))
                } else if let url = ReaderText.link(block.source) {
                    AsyncImage(url: url) { image in image.resizable().scaledToFit() } placeholder: { Text(block.text) }
                }
            case .table:
                ScrollView(.horizontal) {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(block.rows.indices, id: \.self) { r in
                            HStack(alignment: .top, spacing: 0) {
                                ForEach(block.rows[r].indices, id: \.self) { c in
                                    Text(block.rows[r][c]).font(.subheadline.weight(r == 0 ? .semibold : .regular))
                                        .frame(width: 156, alignment: .leading).padding(9).textSelection(.enabled)
                                }
                            }.background(r == 0 ? ReaderTheme.sage : ReaderTheme.surface)
                            Divider()
                        }
                    }
                }
            case .heading: Text(block.text).font(.title3.bold()).padding(.top, 6).textSelection(.enabled)
            case .code: Text(block.text).font(.system(.footnote, design: .monospaced)).textSelection(.enabled).padding(10).background(ReaderTheme.surface)
            default:
                if let context {
                    ReaderSelectable(text: block.text) { excerpt in
                        var selection = context
                        selection.quote = ReaderText.limited(excerpt, to: 8000)
                        client.assistant = selection
                    }.padding(.leading, block.kind == .quote ? 12 : 0)
                        .overlay(alignment: .leading) { if block.kind == .quote { ReaderTheme.pine.frame(width: 3) } }
                } else { Text(block.text).lineSpacing(5).textSelection(.enabled) }
            }
            ForEach(block.links.indices, id: \.self) { idx in
                let link = block.links[idx]
                if let url = ReaderText.link(link.href) {
                    Link(link.title, destination: url).font(.subheadline)
                } else if link.href.hasPrefix("#"), let jump {
                    Button(link.title) { jump(link.href) }.font(.subheadline)
                }
            }
        }
    }
}

struct ReaderSelectable: UIViewRepresentable {
    @Environment(ReaderClient.self) private var client
    let text: String
    var fontSize: CGFloat = 18
    let quote: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(quote: quote) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.delegate = context.coordinator
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.quote = quote
        context.coordinator.lookup = { selection in client.lookup = .init(text: selection, context: text) }
        guard view.text != text || view.tag != Int(fontSize) else { return }
        view.tag = Int(fontSize)
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 7
        let font = UIFont(name: "Songti SC", size: fontSize) ?? UIFont.systemFont(ofSize: fontSize)
        view.attributedText = NSAttributedString(string: text, attributes: [
            .font: UIFontMetrics.default.scaledFont(for: font), .paragraphStyle: style, .foregroundColor: UIColor(ReaderTheme.ink)
        ])
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width else { return nil }
        return uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
    }
    final class Coordinator: NSObject, UITextViewDelegate {
        var lookup: ((String) -> Void)?
        var quote: (String) -> Void
        init(quote: @escaping (String) -> Void) { self.quote = quote }
        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard range.length > 0, let selection = Range(range, in: textView.text) else { return nil }
            let snippet = String(textView.text[selection])
            let ask = UIAction(title: "加入 AI 对话", image: UIImage(systemName: "sparkles")) { [weak self] _ in self?.quote(snippet) }
            let lookup = UIAction(title: "查词翻译", image: UIImage(systemName: "character.book.closed")) { [weak self] _ in self?.lookup?(snippet) }
            return UIMenu(children: [lookup, ask] + suggestedActions)
        }
    }
}
