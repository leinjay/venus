import SwiftUI

struct ResourceImage: View {
    @Environment(ReaderClient.self) private var client
    let route: String
    @State private var image: UIImage?
    @State private var failed = false
    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().scaledToFit() }
            else if failed { Label("无法加载图片", systemImage: "photo") }
            else { ProgressView() }
        }.task(id: route) {
            let data = try? await client.data(route)
            if !Task.isCancelled {
                image = data.flatMap { UIImage(data: $0) }
                failed = image == nil
            }
        }
    }
}

struct ReaderResources: View {
    @Environment(ReaderClient.self) private var client
    let ref: String
    var anchor: String? = nil
    @State private var page: ReaderDirectory?
    @State private var blocks = [ReaderBlock]()
    @State private var truncated = false
    @State private var error: String?
    @State private var target: String?
    @State private var follow: String?
    @State private var destination = false
    @State private var text = ""
    private var route: String { ref.isEmpty ? "/files" : "/files/browse/" + ref }
    private var context: ReaderContext { ReaderContext(route: route, title: page?.current?.title ?? "资源", text: text) }

    var body: some View {
        ScrollViewReader { proxy in
            ReaderPage(context: context, reload: load) {
                ReaderHeading(title: context.title, date: nil)
                if let error { ReaderRetry(message: error, retry: load) }
                else if let page {
                    if !page.breadcrumbs.isEmpty {
                        ScrollView(.horizontal) {
                            HStack {
                                ForEach(page.breadcrumbs) { crumb in
                                    Image(systemName: "chevron.right")
                                    NavigationLink(crumb.title) { ReaderResources(ref: crumb.ref) }
                                        .buttonStyle(ScrollTapButtonStyle())
                                }
                            }.font(.footnote)
                        }.pageSwipeExcluded()
                    }
                    if let node = page.current, node.kind != "directory" {
                        switch node.kind {
                        case "video", "audio": ReaderMedia(route: "resource/content/" + ref, video: node.kind == "video")
                        case "image": ResourceImage(route: "resource/content/" + ref)
                        default:
                            if truncated { Text("文件较大，仅展示部分内容。").font(.footnote) }
                            NarrationBar(text: text, lang: "zh")
                            ForEach(blocks.indices, id: \.self) { i in
                                ReaderBlockView(block: blocks[i], context: context) { href in
                                    let path = String(href.dropFirst("#/resource/browse/".count))
                                    guard href.hasPrefix("#/resource/browse/"),
                                          let components = URLComponents(string: path) else { return }
                                    let id = components.queryItems?.first { $0.name == "anchor" }?.value
                                    if components.percentEncodedPath == ref { scroll(proxy, to: id) }
                                    else {
                                        target = components.percentEncodedPath
                                        follow = id
                                        destination = true
                                    }
                                }.id(i)
                            }
                        }
                    } else if page.entries.isEmpty {
                        ContentUnavailableView("暂无资源", systemImage: "folder")
                    } else {
                        ForEach(page.entries) { entry in
                            NavigationLink { ReaderResources(ref: entry.ref) } label: {
                                HStack {
                                    Label(entry.title, systemImage: entry.symbol).font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(ReaderTheme.pineDark)
                                    Spacer()
                                    Text(["directory":"目录","markdown":"Markdown","text":"文本","image":"图片","audio":"音频","video":"视频"][entry.kind] ?? entry.kind)
                                        .font(.system(size: 14)).foregroundStyle(ReaderTheme.muted)
                                }.frame(minHeight: 33).readerCard(15).contentShape(Rectangle())
                            }.buttonStyle(ScrollTapButtonStyle())
                        }
                    }
                } else { ProgressView("正在读取资源") }
            }
            .onChange(of: blocks.count) { _, _ in scroll(proxy, to: anchor) }
        }.navigationBarTitleDisplayMode(.inline)
            .navigationDestination(isPresented: $destination) {
                if let target { ReaderResources(ref: target, anchor: follow) }
            }
    }

    private func scroll(_ proxy: ScrollViewProxy, to anchor: String?) {
        if let anchor, let index = blocks.firstIndex(where: { $0.anchor == anchor }) {
            proxy.scrollTo(index, anchor: .top)
        }
    }

    private func load() async {
        error = nil
        do {
            let result: ReaderDirectory = try await client.json("resource/browse" + (ref.isEmpty ? "" : "/" + ref))
            if let current = result.current, ["text", "markdown"].contains(current.kind) {
                let doc: ReaderDocument = try await client.json("resource/content/" + ref)
                let parts = await Task.detached {
                    if current.kind == "markdown" { return ReaderMarkup.read(doc.content) }
                    return doc.content.components(separatedBy: "\n\n").map { ReaderBlock(text: $0) }
                }.value
                blocks = parts
                text = parts.map(\.text).joined(separator: "\n")
                truncated = doc.truncated
            }
            page = result
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
}

struct ReaderSuggestions: View {
    @Environment(ReaderClient.self) private var client
    @State private var category = "整体体验"
    @State private var draft = ""
    @State private var requestID = ""
    @State private var inbox = false
    @State private var history: [ReaderFeedback] = []
    @State private var next: Int?
    @State private var busy = false
    @State private var error: String?
    @State private var receipt = false

    var body: some View {
        ReaderPage(context: ReaderContext(route: "/feedback", title: "反馈建议"), reload: { await load() }) {
            ReaderHeading(title: "反馈建议")
            VStack(alignment: .leading, spacing: 12) {
                Text("写下你的建议").font(ReaderTheme.title(21)).foregroundStyle(ReaderTheme.pineDark)
                Text("从选题到阅读体验，欢迎告诉我们「视角」哪里可以做得更好。")
                    .font(.system(size: 15)).lineSpacing(4).foregroundStyle(ReaderTheme.muted)
                Text("反馈类型").font(.subheadline.bold()).padding(.top, 12)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 75), spacing: 7)], alignment: .leading, spacing: 7) {
                    ForEach(["整体体验", "内容建议", "功能建议", "问题反馈", "其他"], id: \.self) { type in
                        Button { category = type } label: {
                            Text(type).font(.system(size: 13.5, weight: category == type ? .semibold : .medium))
                                .fixedSize().foregroundStyle(ReaderTheme.pineDark)
                                .frame(maxWidth: .infinity, minHeight: 38)
                                .background(category == type ? ReaderTheme.sage : ReaderTheme.surface, in: .rect(cornerRadius: 6))
                                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(category == type ? ReaderTheme.pine : ReaderTheme.line) }
                        }.buttonStyle(ScrollTapButtonStyle())
                    }
                }.disabled(busy)
                Text("反馈内容").font(.subheadline.bold()).padding(.top, 12)
                TextField("希望增加什么内容？遇到问题时，你在哪个页面、做了什么？", text: $draft, axis: .vertical)
                    .lineLimit(7...14).lineSpacing(6).padding(15).background(.white, in: .rect(cornerRadius: 8))
                    .overlay { RoundedRectangle(cornerRadius: 8).stroke(ReaderTheme.pine.opacity(0.34)) }.disabled(busy)
                    .pageSwipeExcluded()
                Text("仅自己和管理员可见。请勿填写密码等敏感信息。").font(.footnote).foregroundStyle(ReaderTheme.muted)
                Text("\(draft.utf16.count) / 2000").frame(maxWidth: .infinity, alignment: .trailing).font(.footnote)
                let disabled = busy || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.utf16.count > 2000
                Button { Task { await submit() } } label: {
                    Text(busy ? "正在提交…" : "提交反馈").padding(.horizontal, 12).readerButton(filled: true, height: 44)
                }.buttonStyle(ScrollTapButtonStyle()).disabled(disabled).opacity(disabled ? 0.55 : 1)
                if receipt { Label("已收到你的反馈", systemImage: "checkmark.circle") }
            }.readerCard()
            VStack(alignment: .leading, spacing: 12) {
            if client.admin {
                Picker("历史", selection: $inbox) {
                    Text("我的反馈").tag(false)
                    Text("全部反馈").tag(true)
                }.pickerStyle(.segmented).onChange(of: inbox) { _, _ in history = []; Task { await load() } }
            } else { Text("我的反馈").font(.headline) }
            if let error { ReaderRetry(message: error) { await load() } }
            else if history.isEmpty { Text("暂无反馈").foregroundStyle(.secondary) }
            ForEach(history) { row in
                HStack {
                    Text(row.category).bold()
                    if let owner = row.owner { Text(owner) }
                    Spacer()
                    Text(Date(timeIntervalSince1970: row.created / 1000), format: .dateTime.month().day().hour().minute())
                }.font(.footnote)
                Text(row.message).textSelection(.enabled)
                Divider()
            }
            if next != nil { Button("查看更多") { Task { await load(more: true) } } }
            }.readerCard()
        }
        .onChange(of: draft) { _, value in requestID = ""; if !value.isEmpty { receipt = false } }
        .onChange(of: category) { _, _ in requestID = "" }
    }

    private func load(more: Bool = false) async {
        let all = inbox
        error = nil
        do {
            let params: [String: Any] = more ? next.map { ["before": $0] } ?? [:] : [:]
            let result: FeedbackPage = try await client.json("journal-actions/" + (all ? "inbox" : "mine"), params)
            guard inbox == all else { return }
            let ids = Set(history.map(\.id))
            history = more ? history + result.items.filter { !ids.contains($0.id) } : result.items
            next = result.next
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }
    private func submit() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        if requestID.isEmpty { requestID = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "") }
        do {
            let _: ReaderFeedback = try await client.json("journal-actions/submit", ["category": category, "message": draft, "requestId": requestID])
            draft = ""
            category = "整体体验"
            receipt = true
            if inbox { inbox = false } else { await load() }
        } catch { client.report(error) }
    }
}
