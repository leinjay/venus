import SwiftUI
import UniformTypeIdentifiers
import CryptoKit

struct ReaderBooks: View {
    @Environment(ReaderClient.self) private var client
    @State private var shelf: ReaderShelf?
    @State private var query = ""
    @State private var results: ShelfSearch?
    @State private var covers: [String: UIImage] = [:]
    @State private var importing = false
    @State private var removing: ShelfTitle?
    @State private var busy: String?
    @State private var error: String?
    @State private var progress = 0.0
    @State private var uploadTask: Task<Void, Never>?

    @FocusState private var searching: Bool
    @State private var suggestions = [ReaderBlock]()
    @State private var activeSource = false
    @State private var quota: CatalogSession?
    @State private var onlineMatches: CatalogPage?
    @State private var localMatches: CatalogPage?
    @State private var download: CatalogEdition?
    @State private var remoteSearch: Task<Void, Never>?
    @State private var remoteStatus = ""
    private let classics = [
        ShelfTitle.classic("g24264", "红楼梦", "曹雪芹"),
        ShelfTitle.classic("g27166", "呐喊", "鲁迅"),
        ShelfTitle.classic("g23962", "西游记", "吴承恩"),
        ShelfTitle.classic("g1342", "Pride and Prejudice", "Jane Austen")
    ]

    private var searchPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text("我的书架").font(ReaderTheme.title(28)).foregroundStyle(ReaderTheme.pineDark)
                if let shelf { Text("\(shelf.books.count) 本").font(.subheadline).foregroundStyle(ReaderTheme.muted) }
            }.padding(.top, 16).padding(.bottom, 13)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(ReaderTheme.muted)
                TextField("输入书名或作者", text: $query).focused($searching).submitLabel(.search)
                    .onSubmit { Task { await search() } }
                if !query.isEmpty {
                    Button("清除", systemImage: "xmark.circle.fill") { clear() }.labelStyle(.iconOnly)
                }
            }.padding(.horizontal, 11).frame(height: 46)
                .background(ReaderTheme.surface, in: .rect(cornerRadius: 9))
                .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(ReaderTheme.pine.opacity(0.25)) }
                .pageSwipeExcluded()
            HStack(spacing: 6) {
                Button { Task { await search() } } label: {
                    Text("搜索").frame(maxWidth: .infinity).readerButton(filled: true)
                }
                Button { Task { await search(ai: true) } } label: {
                    Text("✧ AI 联网找书").padding(.horizontal, 24).frame(maxWidth: .infinity).readerButton()
                }.accessibilityHint("使用 AI 联网查找电子书，可能产生费用")
            }.buttonStyle(ScrollTapButtonStyle()).disabled(busy != nil).padding(.top, 6)
            ReaderTheme.pine.frame(height: 2).padding(.top, 13)
            Button { importing = true } label: { Text("＋ 导入电子书").readerButton(height: 36) }
                .buttonStyle(ScrollTapButtonStyle()).disabled(busy != nil).padding(.top, 8)
            Text("支持未加密的文字版 EPUB、AZW3、PDF，单本最多 256 MB，可拖放导入")
                .font(.footnote).foregroundStyle(ReaderTheme.muted).lineSpacing(3).padding(.vertical, 8)
            if let session = quota {
                Button { activeSource = true } label: {
                    Text(session.expires == nil ? "连接 Z-Library" : "管理 Z-Library").readerButton(height: 36)
                }.buttonStyle(ScrollTapButtonStyle())
                Button { Task { await refreshQuota() } } label: {
                    Text((session.expires == nil ? "游客共享 · 参考 5 本/天 · 本站今日已下载 \(session.guestToday ?? 0) 本" : session.label) + "  ↻")
                        .font(.footnote).padding(.horizontal, 10).frame(minHeight: 34).background(ReaderTheme.sage, in: .rect(cornerRadius: 8))
                }.padding(.top, 6)
            }
        }
    }

    private func clear() {
        remoteSearch?.cancel()
        results = nil; query = ""; suggestions = []; onlineMatches = nil; localMatches = nil; remoteStatus = ""
    }

    private func refreshQuota() async {
        guard let quota else { return }
        if quota.expires == nil { await load(); return }
        do { self.quota = try await client.json("books/zlibrary-session", ["op": "quota", "version": quota.version]) }
        catch { client.report(error) }
    }

    private func card(_ book: ShelfTitle, first: Bool) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            NavigationLink { BookReader(title: book) } label: {
                HStack(spacing: 16) {
                    cover(book).frame(width: 84)
                    VStack(alignment: .leading, spacing: 6) {
                        Text((first ? (book.opened == 1 ? "最近阅读 · " : "新加入 · ") : "") + book.sourceLabel)
                            .font(.footnote).foregroundStyle(ReaderTheme.muted)
                        Text(book.title).font(ReaderTheme.title(20)).foregroundStyle(ReaderTheme.pineDark)
                        Text(book.author ?? "").font(.subheadline).foregroundStyle(ReaderTheme.muted)
                        ProgressView(value: Double(book.chapter ?? 0), total: Double(max(1, book.chapters ?? 1))).padding(.top, 8)
                        Text("第 \((book.chapter ?? 0) + 1) / \(book.chapters ?? 1) 节").font(.footnote)
                    }
                }.contentShape(Rectangle())
            }.buttonStyle(ScrollTapButtonStyle())
            Divider()
            HStack {
                NavigationLink { BookReader(title: book) } label: {
                    Text(book.opened == 1 ? "继续阅读   →" : "开始阅读   →").font(.subheadline.bold())
                }
                Spacer()
                Button("移出") { removing = book }.foregroundStyle(ReaderTheme.muted).font(.footnote)
            }.buttonStyle(ScrollTapButtonStyle())
        }.readerCard(18)
    }

    private func shelfContents(_ shelf: ReaderShelf) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if shelf.books.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("从第一本书开始").font(ReaderTheme.title(22))
                    Text("搜索书名，或者用 AI 描述你想读的内容。\n在手机和电脑上都能接着读、接着听。").font(.subheadline).lineSpacing(5)
                    Button("找一本书  →") { searching = true }.bold()
                }.readerCard()
            }
            ForEach(shelf.books) { book in card(book, first: book.id == shelf.books.first?.id) }
            let available = classics.filter { book in !shelf.books.contains { $0.id == book.id } }
            if !available.isEmpty {
                Text("经典选读").font(ReaderTheme.title(22)).foregroundStyle(ReaderTheme.pineDark).padding(.top, 14)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 132), spacing: 16)], spacing: 24) {
                    ForEach(available) { book in
                        VStack(spacing: 7) {
                            cover(book).frame(width: 84)
                            Text(book.sourceLabel).font(.caption)
                            Text(book.title).font(ReaderTheme.title(17)).multilineTextAlignment(.center).lineLimit(2)
                            Text(book.author ?? "").font(.footnote)
                            Button { Task { await change(book, adding: true) } } label: { Text("＋ 加入书架").readerButton(height: 34) }
                                .buttonStyle(ScrollTapButtonStyle()).disabled(busy != nil)
                        }
                    }
                }.readerCard()
            }
        }.padding(.top, 7)
    }

    @ViewBuilder private var catalogMatches: some View {
        if !remoteStatus.isEmpty { Text(remoteStatus).font(.footnote).foregroundStyle(ReaderTheme.muted) }
        let live = onlineMatches?.records ?? []
        let seen = Set(live.map(\.id))
        let records = live + (localMatches?.records ?? []).filter { !seen.contains($0.id) }
        if !records.isEmpty {
            Text("Z-Library · \(records.count) 条书目").font(ReaderTheme.title(20))
            ForEach(records) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.title).font(.headline)
                    Text([entry.author, entry.publisher, entry.year, entry.format].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(ReaderTheme.muted)
                    HStack {
                        if let url = ReaderText.link(entry.link) { Link("原站书目", destination: url) }
                        Spacer()
                        if entry.owned != nil { Text("已在书架") }
                        else if entry.offer != nil { Button("下载到书架") { download = entry }.disabled(busy != nil) }
                        else { Text(entry.reason ?? "仅书目") }
                    }.font(.subheadline)
                }.readerCard()
            }
        }
    }

    private func downloadOffer(_ item: CatalogEdition) async {
        guard let offer = item.offer, busy == nil else { return }
        busy = "正在下载…"
        defer { busy = nil }
        do {
            _ = try await client.data("books/zlibrary-download", ["offer": offer])
            clear()
            await load()
        } catch { client.report(error) }
    }


    var body: some View {
        ReaderPage(context: ReaderContext(route: "/books", title: "我的书架"), reload: load) {
            searchPanel
            if let busy {
                HStack {
                    ProgressView()
                    Text(busy).font(.footnote)
                    if let uploadTask { Spacer(); Button("取消") { uploadTask.cancel() } }
                }
                if uploadTask != nil { ProgressView(value: progress) }
            }
            if let error { ReaderRetry(message: error, retry: load) }
            if let results {
                let matches = results.results ?? []
                let previews = results.previews ?? []
                HStack {
                    Text("搜索结果").font(.headline)
                    Spacer()
                    Button("返回书架") { clear() }
                }
                ForEach(suggestions.indices, id: \.self) { i in
                    ReaderBlockView(block: suggestions[i], context: nil)
                }
                if matches.isEmpty && previews.isEmpty && suggestions.isEmpty { Text("没有找到匹配的书籍").foregroundStyle(.secondary) }
                ForEach(matches) { book in
                    HStack {
                        bookLabel(book)
                        if shelf?.books.contains(where: { $0.id == book.id }) == true {
                            NavigationLink("阅读") { BookReader(title: book) }
                        } else {
                            Button("加入书架") { Task { await change(book, adding: true) } }.disabled(busy != nil)
                        }
                    }.buttonStyle(ScrollTapButtonStyle())
                    Divider()
                }
                ForEach(previews) { book in
                    if let link = ReaderText.link(book.link) { Link(book.title + " · 查看书目", destination: link) }
                    else if book.id.range(of: #"^d[0-9]+$"#, options: .regularExpression) != nil,
                            let url = URL(string: "https://book.douban.com/subject/" + book.id.dropFirst() + "/") {
                        Link(book.title + " · 豆瓣书目", destination: url)
                    }
                }
                catalogMatches
            } else if let shelf {
                if let last = shelf.lastPlayed, last.finished == 0,
                   let book = shelf.books.first(where: { $0.id == last.id }) {
                    NavigationLink {
                        BookReader(title: book, listen: true)
                    } label: {
                        HStack {
                            Image(systemName: "play.circle.fill").font(.largeTitle)
                            VStack(alignment: .leading) {
                                Text("继续收听 · " + book.title).font(.headline).lineLimit(1)
                                Text(last.chapterName).font(.footnote).lineLimit(1)
                            }
                            Spacer()
                        }.padding(14).background(ReaderTheme.sage, in: .rect(cornerRadius: 14))
                    }.buttonStyle(ScrollTapButtonStyle())
                }
                shelfContents(shelf)
            } else { ProgressView("正在读取书架") }
            HStack {
                Button("查词翻译") { client.lookup = .init(text: "", context: "") }
                Spacer()
                Button("✦ AI 助手") { client.assistant = .init(route: "/books", title: "我的书架") }
            }.buttonStyle(.bordered)
            if quota != nil {
                Text("搜索和 AI 联网找书会同时向 Z-Library 查询书名或关键词。游客额度可能由同一网络出口共享。")
                    .font(.footnote).foregroundStyle(ReaderTheme.muted)
            }
        }
        .confirmationDialog("移出《\(removing?.title ?? "")》？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { book in
            Button("移出书架", role: .destructive) { Task { await change(book, adding: false) } }
            Button("取消", role: .cancel) {}
        } message: { _ in Text("阅读进度和个人导入的书籍副本会被删除。") }
        .sheet(isPresented: $activeSource) {
            if let session = quota {
                NavigationStack {
                    BookCatalog(initial: session, query: query, connectOnOpen: true) { await load() }
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { activeSource = false } } }
                }
            }
        }
        .confirmationDialog("下载到书架", isPresented: Binding(get: { download != nil }, set: { if !$0 { download = nil } }), presenting: download) { item in
            Button("确认下载") { Task { await downloadOffer(item) } }
        } message: { item in
            Text("《\(item.title)》将使用\(quota?.expires == nil ? "游客共享" : "个人")额度。请确认你有权使用此版本。")
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let url = urls.first, url.isFileURL, busy == nil else { return false }
            upload(url)
            return true
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf, .epub, UTType(filenameExtension: "azw3") ?? .data]) { result in
            do { upload(try result.get()) } catch { client.report(error) }
        }
    }

    private func bookLabel(_ book: ShelfTitle) -> some View {
        HStack {
            cover(book).frame(width: 52)
            VStack(alignment: .leading, spacing: 5) {
                Text(book.title).font(.headline).lineLimit(2)
                Text([book.author, book.source, book.year].compactMap { $0 }.joined(separator: " · ")).font(.caption)
            }
            Spacer()
        }
    }

    private func cover(_ book: ShelfTitle) -> some View {
        let palette = [0x315744, 0x8c4939, 0x46566b, 0x806239, 0x57465d] as [UInt]
        let shade = ["g24264": 1, "g23962": 3, "g27166": 0, "g1342": 2][book.id] ?? book.title.utf16.reduce(0) { ($0 + Int($1)) % palette.count }
        let color = palette[shade]
        return Rectangle().fill(Color(hex: color)).aspectRatio(0.7, contentMode: .fit)
            .overlay {
                if let cover = covers[book.id] { Image(uiImage: cover).resizable().scaledToFill() }
                else {
                    Rectangle().strokeBorder(Color(hex: 0xe1c488).opacity(0.7)).padding(7)
                    Rectangle().strokeBorder(Color(hex: 0xe1c488).opacity(0.5)).padding(10)
                    Text(book.title).font(ReaderTheme.title(16)).multilineTextAlignment(.center)
                        .foregroundStyle(.white).padding(12).minimumScaleFactor(0.55)
                }
            }.clipShape(.rect(cornerRadius: 5)).shadow(color: .black.opacity(0.12), radius: 3, y: 3)
    }

    private func load() async {
        error = nil
        do {
            let reply: ReaderShelf = try await client.json("books/shelf", [:])
            shelf = reply
            quota = reply.online
            await thumbnails(reply.books + classics)
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func thumbnails(_ books: [ShelfTitle]) async {
        let ids = books.map(\.id).filter { covers[$0] == nil }
        for start in stride(from: 0, to: ids.count, by: 5) {
            if Task.isCancelled { return }
            let group = Array(ids[start..<min(start + 5, ids.count)])
            let result: [String: String]? = try? await client.json("books/covers", ["ids": group])
            for (id, encoded) in result ?? [:] {
                if let data = Data(base64Encoded: encoded) { covers[id] = UIImage(data: data) }
            }
        }
    }

    private func search(ai: Bool = false) async {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard busy == nil else { return }
        guard !term.isEmpty, term.utf16.count <= 100 else { searching = true; return }
        searching = false
        busy = ai ? "AI 助手正在联网找书…" : "正在搜索…"
        suggestions = []; onlineMatches = nil; localMatches = nil
        remoteSearch?.cancel()
        remoteStatus = ""
        if let session = quota {
            remoteStatus = "正在检索其他书源…"
            remoteSearch = Task {
                let local: CatalogPage? = try? await client.json("books/zlibrary", ["query": term])
                guard !Task.isCancelled else { return }
                localMatches = local
                do {
                    let result: CatalogPage = try await client.json("books/zlibrary-online", ["query": term, "version": session.version])
                    guard !Task.isCancelled else { return }
                    onlineMatches = result
                    if let online = result.online { quota = online }
                    remoteStatus = ""
                } catch { if !Task.isCancelled { remoteStatus = error.localizedDescription } }
            }
        }
        defer { busy = nil }
        do {
            let reply: ShelfSearch = try await client.json("books/search", ["queries": [term]])
            guard query.trimmingCharacters(in: .whitespacesAndNewlines) == term else { return }
            results = reply
            if ai {
                let (matches, blocks) = try await client.discoverBooks(term, local: reply)
                guard query.trimmingCharacters(in: .whitespacesAndNewlines) == term else { return }
                results = matches
                suggestions = blocks
            }
            let matches = results?.results ?? []
            Task { await thumbnails(matches) }
        } catch { client.report(error) }
    }


    private func change(_ book: ShelfTitle, adding: Bool) async {
        guard busy == nil else { return }
        busy = adding ? "正在整理章节…" : "正在移出书架…"
        defer { busy = nil }
        do {
            _ = try await client.data("books/" + (adding ? "add" : "remove"), ["id": book.id])
            await load()
        } catch { client.report(error) }
    }

    private func upload(_ url: URL) {
        guard busy == nil else { return }
        progress = 0
        busy = "正在上传并整理章节…"
        uploadTask = Task {
            defer { busy = nil; uploadTask = nil }
            do {
                _ = try await client.importBook(url) { progress = $0 }
                progress = 1
                results = nil
                query = ""
                await load()
            } catch { client.report(error) }
        }
    }
}

private struct BookReader: View {
    @Environment(\.readerActive) private var active
    @Environment(ReaderClient.self) private var client
    @Environment(\.scenePhase) private var scene
    @AppStorage("venus.perspective.book.font") private var fontSize = 18.0
    @State private var directory = false
    @State private var search = ""
    let title: ShelfTitle
    var listen = false
    @State private var book: ShelfBook?
    @State private var chapter = 0
    @State private var segments: [String] = []
    @State private var segment = 0
    @State private var offset = 0.0
    @State private var rate = 1.0
    @State private var voice = "melo"
    @State private var seq = 0
    @State private var player = ReaderAudio()
    @State private var voices = false
    @State private var error: String?
    @State private var locating: Int?
    @State private var loading = false
    @State private var status = ""
    @State private var visible: Int?
    @State private var readingSave: Task<Void, Never>?

    private var context: ReaderContext {
        ReaderContext(route: "/books/" + title.id, title: title.title,
                      text: segments.dropFirst(segment).prefix(80).joined(separator: "\n"))
    }

    var body: some View {
        ScrollViewReader { proxy in
            ReaderPage(context: context, reload: open, scrollID: $visible) {
                if let error { ReaderRetry(message: error, retry: open) }
                if let book, book.chapters.indices.contains(chapter) {
                    Text("第 \(chapter + 1) / \(book.chapters.count) 节").font(.footnote).foregroundStyle(ReaderTheme.muted).padding(.top)
                    Text(book.chapters[chapter]).font(ReaderTheme.title(25))
                    if loading { ProgressView("正在加载章节") }
                    ForEach(segments.indices, id: \.self) { i in
                        ReaderSelectable(text: segments[i], fontSize: fontSize) { selection in
                            var page = context
                            page.quote = selection
                            client.assistant = page
                        }
                        .padding(.vertical, 5)
                        .background(segment == i ? ReaderTheme.sage : .clear)
                        .overlay(alignment: .leading) {
                            if segment == i { ReaderTheme.pine.frame(width: 3).offset(x: -9) }
                        }
                        .id(i)
                        .contextMenu {
                            Button("从这里听") { segment = i; offset = 0; play() }
                            Button("保存阅读位置") { player.stop(); segment = i; offset = 0; save() }
                        }
                    }
                    chapterButtons(book)
                } else if error == nil { ProgressView("正在打开书籍") }
            }
            .onChange(of: locating) { _, index in
                if let index { proxy.scrollTo(index, anchor: .top); locating = nil }
            }
            .onChange(of: player.index) { _, i in if player.playing { proxy.scrollTo(i, anchor: .center) } }
        }
        .safeAreaInset(edge: .top) {
            if let book { controls(book) }
        }
        .navigationTitle(title.title).navigationBarTitleDisplayMode(.inline)
        .onChange(of: scene) { _, phase in if phase != .active { save() } }
        .onChange(of: visible) { _, value in
            guard let value, !loading, !player.playing, locating == nil,
                  segments.indices.contains(value), segment != value else { return }
            segment = value
            offset = 0
            readingSave?.cancel()
            readingSave = Task {
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled && !player.playing { save() }
            }
        }
        .onChange(of: active) { _, visible in
            if !visible && player.playing && !player.paused { player.toggle(); save() }
        }
        .onDisappear { readingSave?.cancel(); save(); player.stop() }
        .sheet(isPresented: $voices) {
            if let book { VoicePicker(voices: book.voices, lang: "zh", selection: $voice) }
        }
        .onChange(of: voice) { _, _ in if !loading { player.stop(); save() } }
    }

    private func chapterButtons(_ book: ShelfBook) -> some View {
        HStack {
            Button("上一章") { Task { await read(chapter - 1) } }.disabled(chapter == 0)
            Spacer()
            Button("回到顶部") { locating = 0 }.font(.footnote)
            Spacer()
            Button("下一章") { Task { await read(chapter + 1) } }.disabled(chapter + 1 == book.chapters.count)
        }.disabled(loading)
    }

    private func controls(_ book: ShelfBook) -> some View {
        VStack(spacing: 7) {
            HStack {
                Button("上一段", systemImage: "chevron.left") { move(-1) }
                    .labelStyle(.iconOnly).disabled(segment == 0)
                Spacer()
                Button {
                    if player.playing { player.toggle(); save() } else { play() }
                } label: {
                    Text(player.playing ? (player.paused ? "▶ 继续" : "Ⅱ 暂停") : "▶ 听书").readerButton(filled: true, height: 36)
                }
                Spacer()
                Button("下一段", systemImage: "chevron.right") { move(1) }
                    .labelStyle(.iconOnly).disabled(segment + 1 >= segments.count)
                Spacer()
                Button("音色", systemImage: "waveform") { stopAtPosition(); voices = true }
                Spacer()
                Menu(String(format: "%g×", rate)) {
                    ForEach([0.85, 1, 1.15, 1.3, 1.5], id: \.self) { r in
                        Button(String(format: "%g×", r)) { stopAtPosition(); rate = r; save() }
                    }
                }
                Spacer()
                Button("Aa") { fontSize = fontSize >= 24 ? 16 : fontSize + 2 }.accessibilityLabel("切换字号")
            }.font(.subheadline.bold()).disabled(loading || segments.isEmpty)
            HStack {
                Text(book.voices.first { $0.id == voice }?.name ?? "朗读").lineLimit(1).foregroundStyle(ReaderTheme.muted)
                Spacer()
                Button("目录") { directory = true }
                Button("查词") { client.lookup = .init(text: "", context: context.text) }
                Button("✦ AI 助手") { client.assistant = context }
            }.font(.footnote.bold()).buttonStyle(.bordered)
            if segments.count > 1 {
                HStack {
                    Slider(value: Binding(get: { Double(segment) }, set: {
                        player.stop(); segment = Int($0); offset = 0; locating = segment
                    }), in: 0...Double(segments.count - 1), step: 1, onEditingChanged: { if !$0 { save() } })
                    Text("\(segment + 1) / \(segments.count)").font(.caption.monospacedDigit())
                }
            }
            if !status.isEmpty { Text(status).font(.caption) }
        }.padding(.horizontal).padding(.vertical, 7).background(ReaderTheme.surface)
            .sheet(isPresented: $directory) {
                NavigationStack {
                    List(book.chapters.indices.filter { search.isEmpty || book.chapters[$0].localizedCaseInsensitiveContains(search) }, id: \.self) { i in
                        Button {
                            directory = false
                            Task { await read(i) }
                        } label: {
                            HStack {
                                Text(book.chapters[i])
                                Spacer()
                                if chapter == i { Image(systemName: "checkmark") }
                            }
                        }
                    }.searchable(text: $search, prompt: "查找章节")
                        .navigationTitle("目录 · \(book.chapters.count) 节").navigationBarTitleDisplayMode(.inline)
                        .toolbar { Button("关闭") { directory = false } }
                }
            }
    }

    private func move(_ delta: Int) {
        guard segments.indices.contains(segment + delta) else { return }
        let resume = player.playing && !player.paused
        player.stop()
        segment += delta; offset = 0; locating = segment
        if resume { play() } else { save() }
    }

    private func stopAtPosition() {
        if player.playing { offset = player.fraction; save() }
        player.stop()
    }


    private func open() async {
        guard !loading else { return }
        error = nil
        loading = true
        player.stop()
        do {
            let result: ShelfBook = try await client.json("books/open", ["id": title.id, "listen": listen])
            book = result
            rate = result.rate
            voice = result.voice
            seq = 0
            await read(result.chapter, at: result.segment, fraction: result.fraction, start: listen)
        } catch { loading = false; if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func read(_ number: Int, at index: Int = 0, fraction: Double = 0, start: Bool = false) async {
        guard let book, book.chapters.indices.contains(number) else { loading = false; return }
        player.stop()
        loading = true
        error = nil
        defer { loading = false }
        do {
            let response: ShelfChapter = try await client.json("books/chapter", ["id": title.id, "chapter": number])
            guard response.chapter == number, response.segments.indices.contains(index) else { throw ReaderFailure.invalid }
            chapter = number
            segments = response.segments
            segment = index
            locating = index
            offset = fraction
            if start && active { play() } else if number != book.chapter || index != book.segment { save() }
        } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
    }

    private func play() {
        guard let book else { return }
        let current = chapter
        player.start(client: client, count: segments.count, from: segment, fraction: offset, progress: { i, fraction in
            segment = i
            offset = fraction
            if fraction < 1 { save(heard: "heard") }
        }, finished: {
            if current + 1 < book.chapters.count { Task { await read(current + 1, start: true) } }
            else { save(heard: "finished") }
        }) { i in
            let payload: [String: Any] = ["id": title.id, "chapter": current, "segment": i]
            let chapterTitle = book.chapters[current]
            let prefix = i == 0 && chapterTitle.utf16.count <= 38 && !segments[i].hasPrefix(chapterTitle) ? chapterTitle + "。\n" : ""
            return try await client.speech(text: prefix + segments[i], voice: voice, lang: "zh", book: payload, rate: rate)
        }
    }

    private func save(heard: String? = nil) {
        guard let book, segments.indices.contains(segment) else { return }
        seq += 1
        let order = seq
        var body: [String: Any] = ["id": title.id, "ticket": book.ticket, "seq": order, "chapter": chapter,
                                   "segment": segment, "fraction": player.playing ? player.fraction : offset,
                                   "rate": rate, "voice": voice]
        if let heard { body["playback"] = heard }
        else if player.playing { body["playback"] = "heard" }
        Task {
            struct Result: Decodable { let saved: Bool }
            do {
                let reply: Result = try await client.json("books/progress", body)
                if order == seq { status = reply.saved ? "" : "这本书已在其他页面打开，请刷新后继续同步。" }
            } catch { if order == seq { status = "进度尚未同步，请检查网络。" } }
        }
    }
}

private struct BookCatalog: View {
    @Environment(ReaderClient.self) private var client
    @State private var session: CatalogSession
    @State private var query: String
    let reload: () async -> Void
    @State private var entries: [CatalogEdition] = []
    @State private var status = ""
    @State private var busy = false
    @State private var login = false
    @State private var disconnect = false
    @State private var download: CatalogEdition?
    @State private var email = ""
    @State private var password = ""
    @State private var loginError = ""

    init(initial: CatalogSession, query: String, connectOnOpen: Bool, reload: @escaping () async -> Void) {
        _session = State(initialValue: initial)
        _login = State(initialValue: connectOnOpen && initial.expires == nil)
        _query = State(initialValue: query)
        self.reload = reload
    }

    var body: some View {
        List {
            Section("Z-Library") {
                HStack {
                    Button(session.label) { Task { await update("quota") } }
                    Spacer()
                    Button(session.expires == nil ? "连接账号" : "断开") {
                        if session.expires == nil { login = true } else { disconnect = true }
                    }
                }.buttonStyle(.borderless).font(.subheadline)
                TextField("书名、作者", text: $query).onSubmit { Task { await search(live: false) } }
                HStack {
                    Button("搜索本机书目") { Task { await search(live: false) } }
                    Spacer()
                    Button("实时搜索") { Task { await search(live: true) } }
                }.buttonStyle(.borderless).disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if busy { ProgressView() }
            if !status.isEmpty { Text(status).font(.footnote) }
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.title).font(.headline)
                    Text([entry.author, entry.publisher, entry.year, entry.format].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                    HStack {
                        if let url = ReaderText.link(entry.link) { Link("原站书目", destination: url) }
                        Spacer()
                        if entry.owned != nil { Text("已在书架") }
                        else if entry.offer != nil { Button("下载到书架") { download = entry } }
                        else { Text(entry.reason ?? "仅书目").foregroundStyle(.secondary) }
                    }.buttonStyle(.borderless).font(.subheadline)
                }
            }
        }.disabled(busy)
        .navigationTitle("更多书源").navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("断开账号连接？已下载的书会保留。", isPresented: $disconnect) {
            Button("断开连接", role: .destructive) { Task { await update("disconnect") } }
        }
        .confirmationDialog("下载到书架", isPresented: Binding(get: { download != nil }, set: { if !$0 { download = nil } }), presenting: download) { item in
            Button("确认下载") { Task { await add(item) } }
        } message: { item in
            Text("《\(item.title)》将使用\(session.expires == nil ? "游客共享" : "个人")额度。请确认你有权使用此版本。")
        }
        .sheet(isPresented: $login, onDismiss: { password = ""; email = ""; loginError = "" }) {
            NavigationStack {
                Form {
                    Section {
                        TextField("电子邮箱", text: $email).keyboardType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled()
                        SecureField("密码", text: $password)
                    } header: { Text("通过 Venus Remotes 登录 Z-Library") } footer: {
                        Text("凭据将加密发送到你的 Venus Remotes，由服务器向书源登录并保留会话。")
                    }
                    if !loginError.isEmpty { Text(loginError) }
                    Button("连接") { Task { await connect() } }.disabled(email.isEmpty || password.isEmpty || busy)
                }.toolbar { Button("取消") { login = false }.disabled(busy) }
            }.interactiveDismissDisabled(busy)
        }
    }

    private func search(live: Bool) async {
        guard !busy else { return }
        busy = true; status = ""; entries = []
        defer { busy = false }
        do {
            var input = ["query": query.trimmingCharacters(in: .whitespacesAndNewlines)]
            if live { input["version"] = session.version }
            let result: CatalogPage = try await client.json(live ? "books/zlibrary-online" : "books/zlibrary", input)
            entries = result.records
            if let online = result.online { session = online }
            if entries.isEmpty { status = "未找到匹配的书目。" }
        } catch { status = error.localizedDescription }
    }

    private func update(_ op: String) async {
        busy = true
        defer { busy = false }
        do {
            session = try await client.json("books/zlibrary-session", ["op": op, "version": session.version])
            if op == "disconnect" { entries = []; await reload() }
        } catch { status = error.localizedDescription }
    }

    private func add(_ item: CatalogEdition) async {
        guard let offer = item.offer, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            _ = try await client.data("books/zlibrary-download", ["offer": offer])
            status = "已加入书架 · " + item.title
            entries.removeAll { $0.id == item.id }
            await reload()
        } catch { status = error.localizedDescription }
    }

    private func connect() async {
        struct Challenge: Decodable { let publicKey: Data }
        busy = true
        defer { password = ""; busy = false }
        do {
            let challenge: Challenge = try await client.json("books/zlibrary-session", ["op": "challenge"])
            let peer = try P256.KeyAgreement.PublicKey(x963Representation: challenge.publicKey)
            let device = P256.KeyAgreement.PrivateKey()
            let secret = try device.sharedSecretFromKeyAgreement(with: peer)
            let nonce = AES.GCM.Nonce()
            let salt = nonce.withUnsafeBytes { Data($0) }
            let key = secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt,
                                                    sharedInfo: Data("venus:z-login:v1".utf8), outputByteCount: 32)
            let data = try JSONEncoder().encode(["email": email.trimmingCharacters(in: .whitespacesAndNewlines), "password": password])
            password = ""
            guard let box = try AES.GCM.seal(data, using: key, nonce: nonce).combined else { throw ReaderFailure.invalid }
            session = try await client.json("books/zlibrary-session", [
                "op": "login", "peer": device.publicKey.x963Representation.base64EncodedString(), "sealed": box.base64EncodedString()
            ])
            entries = []
            login = false
            await reload()
        } catch { loginError = error.localizedDescription }
    }
}
