import SwiftUI

struct JournalView: View {
    @Environment(ReaderClient.self) private var client
    @Environment(\.readerActive) private var active
    @Environment(\.scenePhase) private var scene
    @Binding var offline: Bool
    @State private var scope: JournalScope = .all
    @State private var pages: [JournalScope: JournalPage] = [:]
    @State private var checked: [JournalScope: Date] = [:]
    @State private var error: String?
    @State private var busy = false
    @State private var generation = UUID()

    private var cards: [JournalCard] {
        let rows = pages[scope]?.items ?? []
        return scope == .saved ? rows.filter { client.marks[$0.id]?.saved != 0 } : rows
    }

    var body: some View {
        let items = cards
        ReaderPage(context: ReaderContext(route: scope.route, title: "视角 · " + scope.title,
                                         text: scope == .saved ? "" : items.prefix(48).map(\.title).joined(separator: "\n")),
                   reload: { await load() }) {
            ReaderHeading(title: "视角")
            ScrollView(.horizontal) {
                HStack(spacing: 7) {
                    ForEach(JournalScope.allCases) { choice in
                        ReaderPill(title: choice.title, selected: scope == choice) {
                            guard scope != choice else { return }
                            scope = choice
                            error = nil
                            Task { await loadIfNeeded() }
                        }
                    }
                }.padding(.vertical, 4)
            }.scrollIndicators(.hidden).pageSwipeExcluded().padding(.vertical, -8)
            Divider()
            if let error {
                ReaderRetry(message: error) { await load() }
                Button("离线阅读") { offline = true }.frame(maxWidth: .infinity)
            }
            if items.isEmpty && error == nil {
                if busy || pages[scope] == nil {
                    ProgressView("正在加载期刊").frame(maxWidth: .infinity).padding()
                } else {
                    ContentUnavailableView(scope == .saved ? "还没有收藏的文章" : "这个栏目暂无可阅读的内容", systemImage: "newspaper")
                }
            }
            let counts = Dictionary(grouping: items, by: \.day).mapValues(\.count)
            ForEach(Array(items.enumerated()), id: \.element.id) { i, card in
                if i == 0 || (scope != .saved && items[i - 1].day != card.day) {
                    HStack {
                        Text(scope == .saved ? "我的收藏" : card.day == PerspectiveDate.edition() ? "今日更新" : PerspectiveDate.heading(for: card.day))
                            .font(ReaderTheme.title(20)).foregroundStyle(ReaderTheme.pineDark)
                        Spacer()
                        Text("\(scope == .saved ? items.count : counts[card.day, default: 0]) 篇").font(.caption).foregroundStyle(ReaderTheme.muted)
                    }
                    Divider()
                }
                JournalRow(card: card)
            }
            if pages[scope]?.next != nil {
                Button(scope == .saved ? "查看更多收藏" : "查看更早文章") {
                    Task { await load(more: true) }
                }.buttonStyle(.bordered).disabled(busy).frame(maxWidth: .infinity)
            }
        }
        .onChange(of: scene == .active && active) { _, visible in
            if visible { Task { await loadIfNeeded() } }
        }
    }

    private func loadIfNeeded() async {
        if scope == .saved || Date().timeIntervalSince(checked[scope] ?? .distantPast) >= 300 { await load() }
    }

    private func load(more: Bool = false) async {
        let key = scope, token = UUID()
        generation = token
        busy = true
        error = nil
        defer { if generation == token { busy = false } }
        let prior = more ? pages[key] : nil
        do {
            let page: JournalPage
            if key == .saved {
                let body: [String: Any] = prior?.next.flatMap(Int.init).map { ["before": $0] } ?? [:]
                let saved: JournalSaved = try await client.json("journal-actions/saved", body)
                page = JournalPage(items: saved.items.map(\.card), next: saved.next.map(String.init))
                for item in saved.items where !client.pending.contains(item.card.id) {
                    client.marks[item.card.id] = JournalMark(id: item.card.id, vote: item.vote, saved: 1)
                }
            } else {
                let suffix = prior?.next.map { "/" + $0 } ?? ""
                page = try await client.json("data/journal/" + key.rawValue + suffix)
            }
            guard token == generation, key == scope else { return }
            var ids = Set<String>()
            let merged = ((prior?.items ?? []) + page.items).filter { PerspectiveItem.isValidID($0.id) && ids.insert($0.id).inserted }
            pages[key] = JournalPage(items: merged, next: page.next)
            checked[key] = .now
            if key != .saved && !page.items.isEmpty {
                let old = client.marks
                let result: JournalMarks = try await client.json("journal-actions/state", ["ids": page.items.map(\.id)])
                for mark in result.states where !client.pending.contains(mark.id) &&
                    old[mark.id]?.vote == client.marks[mark.id]?.vote && old[mark.id]?.saved == client.marks[mark.id]?.saved {
                    client.marks[mark.id] = mark
                }
            }
        } catch {
            if !Task.isCancelled && generation == token && key == scope { self.error = error.localizedDescription }
        }
    }
}

private struct JournalRow: View {
    let card: JournalCard
    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            NavigationLink {
                JournalReader(card: card)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 13) {
                        JournalImage(card: card).frame(width: 72, height: 67).clipShape(.rect(cornerRadius: 8))
                        VStack(alignment: .leading, spacing: 4) {
                            Text(card.label).font(.caption.weight(.semibold)).foregroundStyle(ReaderTheme.pine)
                            Text(card.title).font(ReaderTheme.title(17)).foregroundStyle(ReaderTheme.ink).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if let preview = card.preview {
                        Text(preview).font(.subheadline).lineSpacing(4).lineLimit(3).fixedSize(horizontal: false, vertical: true).foregroundStyle(ReaderTheme.ink.opacity(0.76))
                    }
                    Text(card.byline).font(.footnote).foregroundStyle(ReaderTheme.muted)
                }.contentShape(Rectangle())
            }.buttonStyle(ScrollTapButtonStyle())
            JournalButtons(card: card)
            Divider()
        }
    }
}

struct JournalImage: View {
    @Environment(ReaderClient.self) private var client
    let card: JournalCard
    @State private var image: UIImage?
    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Color(hex: card.kind == "news" ? 0xe9dfcd : card.kind == "poem" ? 0xe4e8d7 : 0xdfe8dd)
                VStack(spacing: 5) {
                    Rectangle().frame(width: 38, height: 2)
                    Text(card.kind == "news" ? "闻" : card.kind == "poem" ? "诗" : "文").font(ReaderTheme.title(19))
                    Rectangle().frame(width: 38, height: 1)
                }.foregroundStyle(ReaderTheme.muted)
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else if card.cover == nil, let link = ReaderText.link(card.coverUrl) {
                    AsyncImage(url: link) { phase in phase.image?.resizable().scaledToFill() }
                }
            }.frame(width: proxy.size.width, height: proxy.size.height).clipped()
        }
        .task(id: card.id) {
            guard let route = card.cover, let bytes = try? await client.data(route), !Task.isCancelled else { return }
            image = UIImage(data: bytes)
        }.accessibilityHidden(true)
    }
}

struct JournalButtons: View {
    @Environment(ReaderClient.self) private var client
    let card: JournalCard
    var body: some View {
        HStack(spacing: 10) {
            mark(1, "点赞", "hand.thumbsup")
            mark(-1, "点踩", "hand.thumbsdown")
            mark(0, "收藏", "bookmark")
            if card.language == "en" {
                NavigationLink { JournalReader(card: card, initial: .parallel) } label: {
                    Label("翻译", systemImage: "character.bubble").font(.footnote)
                }.buttonStyle(ScrollTapButtonStyle())
            }
        }
    }
    private func mark(_ value: Int, _ label: String, _ symbol: String) -> some View {
        let state = client.marks[card.id]
        let on = value == 0 ? state?.saved == 1 : state?.vote == value
        return Button {
            guard client.pending.insert(card.id).inserted else { return }
            Task {
                defer { client.pending.remove(card.id) }
                do {
                    let data: [String: Any] = value == 0 ? ["id": card.id, "value": !on] : ["id": card.id, "value": on ? 0 : value]
                    let result: JournalMark = try await client.json("journal-actions/" + (value == 0 ? "save" : "vote"), data)
                    client.marks[card.id] = result
                } catch { client.report(error) }
            }
        } label: {
            Label(on ? ["已踩", "已收藏", "已赞"][value + 1] : label, systemImage: symbol + (on ? ".fill" : ""))
                .font(.footnote.weight(.medium)).padding(.horizontal, 6).frame(minHeight: 38)
                .foregroundStyle(on ? ReaderTheme.pineDark : ReaderTheme.ink.opacity(0.72))
                .background(on ? ReaderTheme.sage : .clear, in: .rect(cornerRadius: 7))
        }.buttonStyle(ScrollTapButtonStyle())
            .disabled(client.pending.contains(card.id) || client.marks[card.id] == nil)
    }
}
