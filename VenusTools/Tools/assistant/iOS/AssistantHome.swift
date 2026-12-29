import SwiftUI
import PhotosUI

struct AssistantHome: View {
    @StateObject private var session = AssistantSession()
    @State private var guide: AssistantGuide?
    @State private var jump: ChatTurnJump?
    @State private var showingOutline = false
    @Environment(\.dynamicTypeSize) private var typeSize
    let tasks: TaskStore
    @ObservedObject var recordings: RecordingStore
    let atlas: AtlasStore
    @EnvironmentObject private var navigation: AppNavigation
    @Environment(\.scenePhase) private var scene
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var focused: Bool
    @ObservedObject private var models = ModelRegistry.shared
    @State private var historyVisible = false
    @State private var clearing = false
    @State private var picking = false
    @State private var camera = false
    @State private var photo: PhotosPickerItem?
    @State private var imageError: String?

    private var drawerAnimation: Animation? { reduceMotion ? nil : .easeInOut(duration: 0.26) }

    private func showHistory(_ visible: Bool) {
        focused = false
        historyVisible = visible
    }

    private var chatTitle: String {
        if let title = session.chats.first(where: { $0.id == session.current.id })?.title, !title.isEmpty {
            return title
        }
        if let first = session.turns.first {
            return String(ChatInput(first.question).question.prefix(40))
        }
        return "AI 助手"
    }

    private var selectedModel: ModelConfiguration? { models.selected(.dialogue, conversation: .assistant) }

    @ViewBuilder private var chat: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                if models.managerAPI != nil {
                    ChatIconButton(title: "历史对话", symbol: "line.3.horizontal") { showHistory(true) }
                        .disabled(session.busy || session.loading)
                } else {
                    ChatIconButton(title: "账户与设置", symbol: "person.crop.circle") { navigation.settings = .home }
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(chatTitle).font(.body.weight(.medium)).lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    ModelLabel(title: selectedModel?.displayTitle ?? "选择对话模型", provider: selectedModel?.displayProvider)
                        .font(.caption).foregroundStyle(.primary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                ChatIconButton(title: "对话导航", symbol: "map") {
                    focused = false
                    showingOutline = true
                }
                .disabled(session.turns.isEmpty)
                ChatIconButton(title: "新对话", symbol: "plus.message") {
                    focused = false
                    if models.managerAPI != nil { Task { await session.newChat() } }
                    else { clearing = true }
                }
                .disabled(session.turns.isEmpty || session.busy || session.loading)
                .confirmationDialog("清空本次离线对话？", isPresented: $clearing, titleVisibility: .visible) {
                    Button("开始新对话", role: .destructive) { session.clear() }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 5)
            .frame(maxWidth: 720)
            .foregroundStyle(.primary)
            if session.loading { ProgressView().controlSize(.small) }
            if let warning = session.warning {
                Button { Task { await session.reload() } } label: {
                    Label(warning, systemImage: "arrow.clockwise").font(.footnote).foregroundStyle(AppTheme.terracotta)
                }
            }
            if recordings.isRecording { recordingBanner }
            if session.turns.isEmpty { introduction }
            else { conversation }
            composer
        }
        .background(ChatColors.canvas.ignoresSafeArea())
    }

    var body: some View {
        GeometryReader { geometry in
            let width = min(360, geometry.size.width * 0.8)
            ZStack(alignment: .leading) {
                if historyVisible {
                    ChatLibrary(session: session, close: { showHistory(false) })
                        .frame(width: width)
                        .transition(.move(edge: .leading))
                        .zIndex(0)
                }
                chat
                    .frame(width: geometry.size.width, height: geometry.size.height)
                    .allowsHitTesting(!historyVisible)
                    .accessibilityHidden(historyVisible)
                    .overlay {
                        if historyVisible {
                            Button { showHistory(false) } label: {
                                Color.black.opacity(0.09).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("关闭历史对话")
                            .gesture(DragGesture(minimumDistance: 20).onEnded { value in
                                if value.translation.width < -40 { showHistory(false) }
                            })
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: historyVisible ? 26 : 0, style: .continuous))
                    .shadow(color: .black.opacity(historyVisible ? 0.12 : 0), radius: 14, x: -2)
                    .offset(x: historyVisible ? width : 0)
                    .simultaneousGesture(DragGesture(minimumDistance: 18).onEnded { value in
                        if !historyVisible, models.managerAPI != nil, !session.busy, !session.loading,
                           value.startLocation.x < 25, value.translation.width > 60,
                           abs(value.translation.height) < value.translation.width {
                            showHistory(true)
                        }
                    })
                    .zIndex(1)
            }
            .animation(drawerAnimation, value: historyVisible)
        }
        .background(ChatColors.canvas.ignoresSafeArea())
        .toolbar(historyVisible ? .hidden : .automatic, for: .tabBar)
        .task(id: models.managerAPI?.cookie) { await session.bind() }
        .onChange(of: models.managerAPI?.cookie) { _, _ in showHistory(false) }
        .sheet(isPresented: $showingOutline) {
            NavigationStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 16) {
                        ForEach(session.turns) { turn in
                            Button {
                                jump = ChatTurnJump(turn.id)
                                showingOutline = false
                            } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    Label(ChatInput(turn.question).question, systemImage: "person")
                                        .font(.subheadline.weight(.medium)).lineLimit(2)
                                    if !turn.answer.isEmpty {
                                        Text(ChatMarkdownDocument(turn.answer).plainText)
                                            .font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                                    }
                                }
                                .multilineTextAlignment(.leading)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(14)
                                .background(ChatColors.bubble, in: RoundedRectangle(cornerRadius: 14))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(16)
                }
                .background(ChatColors.canvas)
                .navigationTitle("对话导航").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("关闭") { showingOutline = false } }
            }
            .presentationDetents([.medium, .large])
        }
        .sheet(item: $guide) { item in
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        ForEach(item.questions, id: \.title) { entry in
                            VStack(alignment: .leading, spacing: 10) {
                                Text(entry.title).font(.headline).foregroundStyle(AppTheme.ink)
                                Text(entry.answer).font(.subheadline).lineSpacing(5)
                                    .foregroundStyle(AppTheme.ink.opacity(0.8)).textSelection(.enabled)
                            }.frame(maxWidth: .infinity, alignment: .leading).surfaceCard()
                        }
                        Button {
                            guide = nil
                            navigation.selectedTab = item.tab
                        } label: {
                            Label("前往" + item.tab.rawValue, systemImage: "arrow.right.circle").frame(maxWidth: .infinity)
                        }.buttonStyle(.borderedProminent).controlSize(.large)
                    }.padding(20)
                }
                .background(AppTheme.canvas)
                .navigationTitle(item.tab.rawValue + "常见问题").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("完成") { guide = nil } }
            }
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .photosPicker(isPresented: $picking, selection: $photo, matching: .images)
        .task(id: photo) {
            guard let selected = photo else { return }
            let data = try? await selected.loadTransferable(type: Data.self)
            guard !Task.isCancelled else { return }
            attach(data)
            photo = nil
        }
        .fullScreenCover(isPresented: $camera) {
            TaskCamera(onImage: { attach($0.jpegData(compressionQuality: 0.9)) },
                       onUnavailable: { imageError = "此设备无法使用相机" })
                .ignoresSafeArea()
        }
        .tint(ChatColors.accent)
        .onDisappear { showHistory(false); session.stop() }
        .onChange(of: scene) { _, value in if value == .background { session.stop() } }
    }

    private var conversation: some View {
        ChatTimeline(generating: session.busy, hasMessages: !session.turns.isEmpty, jump: jump) { _ in
            LazyVStack(alignment: .leading, spacing: 26) {
                ForEach(session.turns) { turn in
                    AssistantReply(turn: turn, busy: session.busy, canEdit: session.input.isEmpty && session.image == nil,
                                   open: open, edit: {
                        guard session.input.isEmpty, session.image == nil else { return }
                        session.input = turn.question
                        session.image = turn.image
                        focused = true
                    })
                    .id(turn.id)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: 700, alignment: .leading)
        }
        .id(session.current.id)
        .chatTranscript(draft: $session.input, focused: $focused, busy: session.busy)
    }

    private var introduction: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ChatIntroduction(title: "今天想做什么？") {
                    if session.input.isEmpty && session.image == nil {
                        VStack(alignment: .leading, spacing: 8) {
                            suggestion("今天有哪些待办？", icon: "checklist")
                            suggestion("整理最近一次会议的行动项", icon: "waveform")
                            suggestion("帮我规划一条多站路线", icon: "map")
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("常见问题").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                    let columns = Array(repeating: GridItem(.flexible(), spacing: 12),
                                        count: typeSize >= .xxLarge ? 1 : 2)
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(AssistantGuide.all) { item in
                            Button { guide = item } label: {
                                VStack(alignment: .leading, spacing: 14) {
                                    HStack {
                                        Image(systemName: item.tab.symbol)
                                            .frame(width: 26, height: 26)
                                        Text(item.tab.rawValue).font(.subheadline.weight(.medium))
                                        Spacer(minLength: 0)
                                        Image(systemName: "arrow.up.right").font(.caption)
                                    }.foregroundStyle(ChatColors.accent)
                                    Text(item.questions[0].title)
                                        .font(.subheadline).foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                        .frame(minHeight: 36, alignment: .topLeading)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .padding(12)
                                .background(ChatColors.bubble, in: RoundedRectangle(cornerRadius: 16))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Text("助手会直接执行明确的操作请求。问题、附图、近期对话和相关查询结果会发送给所选模型。")
                    .font(.footnote).foregroundStyle(.secondary).lineSpacing(3)
            }
            .padding(.horizontal, 20).padding(.vertical, 14).frame(maxWidth: 780)
        }.scrollDismissesKeyboard(.interactively)
    }

    private func suggestion(_ text: String, icon: String) -> some View {
        Button {
            session.input = text
            focused = true
        } label: {
            HStack(spacing: 8) {
                Label(text, systemImage: icon)
                Image(systemName: "arrow.up.left").font(.caption)
            }
            .font(.subheadline)
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(ChatColors.bubble, in: Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    private var recordingBanner: some View {
        Button {
            navigation.recordingPath = []
            navigation.selectedTab = .recordings
        } label: {
            HStack {
                Image(systemName: "waveform")
                Text("录音中 \(recordings.recordingSeconds / 60):\(String(format: "%02d", recordings.recordingSeconds % 60))")
                    .monospacedDigit()
                Spacer()
                Text("前往拾音")
                Image(systemName: "chevron.right").font(.caption)
            }
            .foregroundStyle(AppTheme.terracotta).font(.subheadline.weight(.medium))
            .padding(.horizontal, 18).padding(.vertical, 10)
            .background(AppTheme.terracotta.opacity(0.08))
        }
    }

    private func open(_ link: AssistantDestination) {
        switch link {
        case .task(let id, _): navigation.openTask(id)
        case .recording(let id, _): navigation.openRecording(id)
        case .map(let link, let preview): navigation.openAtlas(link, preview: preview)
        }
    }

    private var composer: some View {
        ChatComposer(purpose: .dialogue, conversation: .assistant, draftText: $session.input,
                     generating: session.busy, canSend: session.busy || (session.canSend && photo == nil),
                     optionsDisabled: session.busy || session.loading || photo != nil,
                     scope: .assistant, disabledTools: $session.tools.disabled, toolSettings: $session.tools, onSend: {
            if session.busy { session.stop() }
            else {
                focused = false
                imageError = nil
                session.send(tasks: tasks, recordings: recordings, atlas: atlas)
            }
        }) {
            if let imageError { Text(imageError).font(.footnote).foregroundStyle(AppTheme.terracotta) }
            if photo != nil { ProgressView("正在读取图片").font(.footnote) }
            if let data = session.image, let image = UIImage(data: data) {
                Button { session.image = nil } label: {
                    Image(uiImage: image).resizable().scaledToFill().frame(width: 58, height: 58)
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .overlay(alignment: .topTrailing) {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.white, .black.opacity(0.65))
                        }
                }.accessibilityLabel("移除图片")
            }
        } actions: {
            Button("从相册添加图片", systemImage: "photo") { picking = true }
            Button("拍摄", systemImage: "camera") { camera = true }
        } input: {
            ChatComposerField(placeholder: "问点什么…", text: $session.input, focused: $focused,
                              voiceEnabled: !session.busy && !recordings.isRecording && !recordings.isStarting)
                .disabled(session.busy)
        }
    }

    private func attach(_ data: Data?) {
        guard let data else { imageError = "无法读取图片，请重试"; return }
        do {
            session.image = try TaskImageReader.validatedJPEG(data)
            imageError = nil
        } catch { imageError = error.localizedDescription }
    }
}

private struct AssistantReply: View {
    let turn: AssistantTurn
    let busy: Bool
    let canEdit: Bool
    let open: (AssistantDestination) -> Void
    let edit: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ChatMessageCard(text: turn.question, isUser: true, date: turn.askedAt,
                            edit: !busy && canEdit ? edit : nil) {
                if let data = turn.image, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 180, maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                } else if turn.hadImage {
                    Label("图片已从内存释放", systemImage: "photo")
                        .font(.footnote).foregroundStyle(AppTheme.secondary)
                }
            }
            let run = turn.run
            ChatMessageCard(text: run.trace.active ? run.preview : turn.answer, isUser: false,
                            date: turn.answeredAt, trace: turn.savedSources == .none ? run.trace : nil,
                            savedAuthor: turn.savedAuthor, savedSources: turn.savedSources, links: run.destinations, open: busy ? nil : open) {
                if run.trace.state == .failed || run.trace.state == .stopped {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(turn.failure ?? "已停止回答。").foregroundStyle(AppTheme.terracotta)
                        if run.committed { Text("已执行的操作仍然有效。").foregroundStyle(AppTheme.secondary) }
                        Button("重新编辑", systemImage: "pencil", action: edit).disabled(busy || !canEdit)
                    }.font(.subheadline)
                }
            }
        }
    }
}


private struct AssistantGuide: Identifiable {
    struct Question {
        let title: String
        let answer: String
    }

    let tab: AppTab
    let questions: [Question]
    var id: AppTab { tab }

    static let context = all.flatMap { item in
        item.questions.map { item.tab.rawValue + " · " + $0.title + " " + $0.answer }
    }.joined(separator: "\n")

    static let all = [
        AssistantGuide(tab: .tasks, questions: [
            Question(title: "如何查看今日待办？", answer: "打开庶务，点「今日概览」旁的「查看详情」。也可以切到「日历」，选中今天，再筛选「未完成」。"),
            Question(title: "误删的任务能恢复吗？", answer: "点右上角的省略号，进入「回收站」，找到任务后选择恢复。已永久删除的任务无法从回收站恢复。")
        ]),
        AssistantGuide(tab: .recordings, questions: [
            Question(title: "录音怎么转文字？", answer: "在拾音点「开始录音」，结束时点「暂停并转写」。录音保存在本机，音频会上传到百炼。打开这条录音，在「转写」里查看进度和结果。"),
            Question(title: "怎么导入已有的音频？", answer: "点拾音右上角的向下箭头，从文件里选择音频。导入后可在「通话录音」中找到，原文件会保留。")
        ]),
        AssistantGuide(tab: .perspective, questions: [
            Question(title: "如何离线读期刊？", answer: "登录后在「今日期刊」打开文章，应用会缓存最近 50 篇可提取的正文。点右上角头像，在设置里选「离线阅读」。退出登录后，视角仍会列出本机缓存。"),
            Question(title: "在哪里复习生词？", answer: "登录后点任一页右上角的头像，选择「我的生词本」。保存了英文释义的单词可以用来做词汇测验。")
        ]),
        AssistantGuide(tab: .atlas, questions: [
            Question(title: "如何规划多站路线？", answer: "点四隅右上角的星光按钮，打开「AI 地图助手」。写下出发地、途经点、终点和出行方式，确认地点检索和路线计算后查看路线。"),
            Question(title: "保存的路线在哪里？", answer: "在路线详情中点「保存路线」。返回四隅，点右上角的书签按钮，进入「收藏与路线」查看。")
        ])
    ]
}

@MainActor
private struct AssistantTurn: Identifiable {
    let id = UUID()
    let question: String
    var image: Data?
    let hadImage: Bool
    let run: ConversationRun
    var askedAt: Date?
    var answeredAt: Date?
    var savedAuthor: MemoryMessage?
    var savedSources: ChatSourceStatus = .none
    var answer = ""
    var failure: String?
}

@MainActor
private final class AssistantSession: ObservableObject {
    @Published var input = ""
    @Published var tools = AssistantToolSettings() {
        didSet { if !loading && tools != oldValue { saveTools() } }
    }
    @Published var image: Data?
    @Published private(set) var turns: [AssistantTurn] = []
    @Published var chats: [MemoryReply.Chat] = []
    @Published var current = AssistantConversation("")
    @Published var loading = false
    @Published var warning: String?
    private var bound = false
    private var active: Task<Void, Never>?
    private var toolOwner: String?
    private var drafts: [String: (text: String, image: Data?)] = [:]

    private func toolFile(_ id: String) -> URL {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let key = Data(((toolOwner ?? "local") + "/" + id).utf8).venusDigest
        return root.appendingPathComponent("AssistantTools", isDirectory: true).appendingPathComponent(key + ".json")
    }

    private func saveTools() {
        let url = toolFile(current.id)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(tools).write(to: url, options: [.atomic, .completeFileProtection])
        } catch { warning = "无法保存对话工具设置" }
    }

    private func loadTools() {
        let file = toolFile(current.id)
        guard FileManager.default.fileExists(atPath: file.path) else { tools = .init(); return }
        do { tools = try JSONDecoder().decode(AssistantToolSettings.self, from: Data(contentsOf: file)) }
        catch {
            tools = .init(disabled: Set(AssistantAction.allCases))
            warning = "无法读取对话工具设置"
        }
    }

    func bind() async {
        if bound && current.api?.cookie == ModelRegistry.shared.managerAPI?.cookie { return }
        bound = true
        clear()
        drafts.removeAll()
        chats = []
        warning = nil
        loading = false
        current = AssistantConversation("")
        toolOwner = ModelRegistry.shared.sessionOwner
        loadTools()
        if current.api != nil { await reload() }
    }

    func reload() async {
        await manage {
            chats = try await current.list()
            let key = chats.first { $0.id == current.id }?.id ?? chats.first?.id
            try await select(key)
        }
    }

    private func manage(_ work: () async throws -> Void) async {
        guard !busy && !loading else { return }
        let owner = current.api?.cookie
        loading = true
        warning = nil
        defer { if owner == current.api?.cookie { loading = false } }
        do { try await work() }
        catch {
            if owner == ModelRegistry.shared.managerAPI?.cookie { warning = "对话同步失败，点此重试" }
        }
    }

    private func select(_ key: String?) async throws {
        let next = AssistantConversation(key ?? "")
        let rows = key == nil ? [] : try await next.history()
        try next.checkOwner()
        if !current.id.isEmpty && (!input.isEmpty || image != nil) {
            drafts[current.id] = (input, image)
        }
        clear()
        current = next
        loadTools()
        if let draft = drafts.removeValue(forKey: next.id) {
            input = draft.text
            image = draft.image
        }
        turns = rows.map { row in
            let run = ConversationRun(.dialogue, .assistant, memory: next)
            run.finish(.complete)
            let author = row.messages?.last(where: { $0.role == "assistant" })
            let confirmed = author?.searched == true
            let askedAt = row.messages?.first(where: { $0.role == "user" }).map { Date(timeIntervalSince1970: Double($0.at) / 1000) }
            let answeredAt = row.messages?.last(where: { $0.role == "assistant" }).map { Date(timeIntervalSince1970: Double($0.at) / 1000) }
            return AssistantTurn(question: row.question, image: nil, hadImage: row.image, run: run,
                                 askedAt: askedAt ?? row.created.map { Date(timeIntervalSince1970: $0 / 1000) },
                                 answeredAt: answeredAt, savedAuthor: author, savedSources: confirmed ? .confirmed : .historical, answer: row.answer)
        }
    }

    func open(_ id: String) async { await manage { try await select(id) } }
    func newChat() async {
        guard !turns.isEmpty else { return }
        await manage {
            let next = try await current.create()
            let list = try await next.list()
            try await select(next.id)
            chats = list
        }
    }
    func rename(_ id: String, _ title: String) async {
        await manage {
            try await AssistantConversation(id).rename(title)
            chats = try await current.list()
        }
    }
    func remove(_ id: String) async {
        await manage {
            try await AssistantConversation(id).delete()
            drafts.removeValue(forKey: id)
            let file = toolFile(id)
            if let bytes = try? Data(contentsOf: file), let settings = try? JSONDecoder().decode(AssistantToolSettings.self, from: bytes) {
                for server in settings.servers where server.hasToken { ModelKeychain.delete(server.credentialRef) }
                try? FileManager.default.removeItem(at: file)
            }
            chats.removeAll { $0.id == id }
            if id == current.id { clear(); current = AssistantConversation(""); try await select(chats.first?.id) }
        }
    }
    var busy: Bool { turns.last?.run.trace.active == true }
    var canSend: Bool {
        !busy && !loading && current.api?.cookie == ModelRegistry.shared.managerAPI?.cookie && input.count <= ChatInput.limit && (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || image != nil)
    }

    func send(tasks: TaskStore, recordings: RecordingStore, atlas: AtlasStore) {
        guard canSend else { return }
        let question = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.api != nil && current.id.isEmpty {
            Task {
                await manage {
                    let draft = toolFile(current.id)
                    current = try await current.create()
                    saveTools()
                    try? FileManager.default.removeItem(at: draft)
                }
                if !current.id.isEmpty && canSend { send(tasks: tasks, recordings: recordings, atlas: atlas) }
            }
            return
        }
        let run = ConversationRun(.dialogue, .assistant, memory: current, toolSettings: tools)
        let turn = AssistantTurn(question: question.isEmpty ? "请分析这张图片。" : question,
                                 image: image, hadImage: image != nil, run: run, askedAt: .now)
        let history = turns.filter { $0.run.trace.state == .complete && $0.run.fingerprint == run.fingerprint }.suffix(4)
            .map { "用户：\($0.question.prefix(450))\n助手：\($0.answer.prefix(900))" }.joined(separator: "\n")
        input = ""
        image = nil
        turns.append(turn)
        if turns.count > 24 { turns.removeFirst() }
        if turns.count > 2 { turns[turns.count - 3].image = nil }
        let workspace = AssistantWorkspace(tasks: tasks, recordings: recordings, atlas: atlas)
        active = Task { [weak self] in
            do {
                let answer = try await run.answer(turn.question, history: history, guide: AssistantGuide.context,
                                                  image: turn.image, workspace: workspace)
                try Task.checkCancellation()
                guard let self, self.turns.last?.id == turn.id, self.busy else { return }
                let repliedAt = Date()
                self.turns[self.turns.count - 1].answer = answer
                self.turns[self.turns.count - 1].answeredAt = repliedAt
                try await run.remember(turn.question, answer, image: turn.hadImage, repliedAt: repliedAt)
                guard self.turns.last?.id == turn.id, self.busy else { return }
                run.finish(.complete)
                self.active = nil
                if let list = try? await self.current.list() { self.chats = list }
            } catch {
                guard let self, self.turns.last?.id == turn.id, self.busy else { return }
                self.stop(error: error)
            }
        }
    }

    func stop(error: Error? = nil) {
        guard busy, let run = turns.last?.run else { return }
        active?.cancel()
        active = nil
        let index = turns.count - 1
        turns[index].answer = run.preview
        turns[index].answeredAt = .now
        if let error, !(error is CancellationError) {
            turns[index].failure = error.localizedDescription
            run.finish(.failed)
        } else {
            run.finish(.stopped)
        }
    }

    func clear() {
        stop()
        if current.api == nil && !loading {
            for server in tools.servers where server.hasToken { ModelKeychain.delete(server.credentialRef) }
            tools = .init()
        }
        turns = []
        input = ""
        image = nil
    }
}

private struct ChatLibrary: View {
    @ObservedObject var session: AssistantSession
    let close: () -> Void
    @EnvironmentObject private var remote: RemoteAccount
    @EnvironmentObject private var navigation: AppNavigation
    @State private var search = ""
    @State private var matches: Set<String> = []
    @State private var searchFailed = false
    @State private var title = ""
    @State private var editing: MemoryReply.Chat?
    @State private var removing: MemoryReply.Chat?

    private enum Period: String, CaseIterable {
        case today = "今天", yesterday = "昨天", week = "7 天内", month = "30 天内", earlier = "更早"

        init(days: Int) {
            switch days {
            case ...0: self = .today
            case 1: self = .yesterday
            case 2..<7: self = .week
            case 7..<30: self = .month
            default: self = .earlier
            }
        }
    }

    private var query: String { String(search.trimmingCharacters(in: .whitespacesAndNewlines).prefix(100)) }

    private var groups: [Period: [MemoryReply.Chat]] {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: .now)
        let filtered = session.chats.filter { query.isEmpty || matches.contains($0.id) ||
            $0.label.localizedCaseInsensitiveContains(query) }
        return Dictionary(grouping: filtered) { chat in
            let date = calendar.startOfDay(for: Date(timeIntervalSince1970: chat.touched / 1000))
            return Period(days: calendar.dateComponents([.day], from: date, to: today).day ?? 0)
        }
    }

    var body: some View {
        let grouped = groups
        VStack(spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(AppTheme.secondary)
                TextField("搜索对话内容…", text: $search)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .submitLabel(.search)
                if !search.isEmpty {
                    Button { search = "" } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(AppTheme.secondary)
                    }.accessibilityLabel("清空搜索")
                }
            }
            .padding(.horizontal, 15).frame(minHeight: 46)
            .background(ChatColors.bubble, in: Capsule())
            .padding(.horizontal, 16).padding(.top, 14)
            if let warning = session.warning {
                Text(warning).foregroundStyle(AppTheme.terracotta).font(.footnote)
            }
            if searchFailed { Text("暂时只能搜索标题").font(.footnote).foregroundStyle(AppTheme.secondary) }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    Button {
                        Task { await session.newChat(); if session.warning == nil { close() } }
                    } label: {
                        Label("新对话", systemImage: "square.and.pencil")
                            .font(.body.weight(.medium)).foregroundStyle(AppTheme.pine)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .padding(.horizontal, 12).contentShape(Rectangle())
                    }
                    if grouped.isEmpty {
                        Text(query.isEmpty ? "还没有历史对话" : "没有匹配的对话")
                            .font(.subheadline).foregroundStyle(AppTheme.secondary).padding(12)
                    }
                    ForEach(Period.allCases, id: \.self) { period in
                        if let chats = grouped[period] {
                            Text(period.rawValue).font(.subheadline).foregroundStyle(AppTheme.secondary)
                                .padding(.horizontal, 12).padding(.top, 16).padding(.bottom, 4)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(chats) { chat in chatRow(chat) }
                        }
                    }
                }
                .padding(.horizontal, 10).padding(.bottom, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .refreshable { await session.reload() }
            .disabled(session.loading)
            account
        }
        .buttonStyle(.plain)
        .background(ChatColors.canvas)
        .task(id: query) { await findChats(query) }
        .alert("重命名对话", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } }), presenting: editing) { chat in
            TextField("对话标题", text: $title)
            Button("取消", role: .cancel) {}
            Button("保存") { Task { await session.rename(chat.id, String(title.prefix(40))) } }
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .confirmationDialog("删除对话和对应的场景记忆？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { chat in
            Button("删除", role: .destructive) { Task { await session.remove(chat.id) } }
        } message: { _ in Text("已归纳的长期偏好会保留。") }
    }

    private func findChats(_ term: String) async {
        matches = []
        searchFailed = false
        guard !term.isEmpty else { return }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let results = try await session.current.list(query: term)
            try Task.checkCancellation()
            matches = Set(results.map(\.id))
        } catch {
            if !Task.isCancelled { searchFailed = true }
        }
    }

    private func chatRow(_ chat: MemoryReply.Chat) -> some View {
        let selected = chat.id == session.current.id
        return HStack(spacing: 0) {
            Button {
                if selected { close(); return }
                Task { await session.open(chat.id); if session.warning == nil { close() } }
            } label: {
                Text(chat.label).lineLimit(1).foregroundStyle(selected ? ChatColors.accent : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                    .padding(.leading, 12).contentShape(Rectangle())
            }
            .accessibilityAddTraits(selected ? .isSelected : [])
            Menu {
                Button("重命名", systemImage: "pencil") { editing = chat; title = chat.title }
                Button("删除", systemImage: "trash", role: .destructive) { removing = chat }
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 46).foregroundStyle(AppTheme.secondary)
            }.accessibilityLabel(chat.label + "的更多操作")
        }
        .background(selected ? ChatColors.activity : Color.clear, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var account: some View {
        Button {
            close()
            navigation.settings = .home
        } label: {
            HStack(spacing: 12) {
                if let reader = remote.reader { ReaderAvatar(client: reader, size: 36) }
                else { Image(systemName: "person.crop.circle").font(.title2) }
                Text(remote.reader?.displayName ?? remote.owner?.username ?? "账户与设置").lineLimit(1)
                Spacer()
                Image(systemName: "ellipsis").foregroundStyle(AppTheme.secondary)
            }
            .foregroundStyle(.primary).padding(.horizontal, 20).frame(minHeight: 52)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("账户与设置")
    }
}
