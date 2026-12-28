import SwiftUI
import PhotosUI

struct AssistantHome: View {
    @StateObject private var session = AssistantSession()
    @State private var guide: AssistantGuide?
    @Environment(\.dynamicTypeSize) private var typeSize
    let tasks: TaskStore
    @ObservedObject var recordings: RecordingStore
    let atlas: AtlasStore
    @EnvironmentObject private var navigation: AppNavigation
    @Environment(\.scenePhase) private var scene
    @FocusState private var focused: Bool
    @State private var follow = true
    @State private var contentHeight: CGFloat = 0
    @State private var viewportHeight: CGFloat = 0
    @State private var clearing = false
    @State private var picking = false
    @State private var camera = false
    @State private var photo: PhotosPickerItem?
    @State private var imageError: String?

    var body: some View {
        VStack(spacing: 0) {
            TabHeader(tab: .assistant) {
                if !session.turns.isEmpty {
                    Button { clearing = true } label: { TabActionIcon(symbol: "square.and.pencil") }
                        .disabled(session.busy)
                        .accessibilityLabel("新对话")
                        .confirmationDialog("要清空本次对话吗？", isPresented: $clearing, titleVisibility: .visible) {
                            Button("开始新对话", role: .destructive) {
                                session.clear()
                                follow = true
                            }
                        } message: { Text("已保存的任务和录音会保留。") }
                }
            }
            if recordings.isRecording { recordingBanner }
            if session.turns.isEmpty { introduction }
            else { conversation }
            composer
        }
        .background(AppTheme.canvas.ignoresSafeArea())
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
        .tint(AppTheme.pine)
        .onDisappear { focused = false; session.stop() }
        .onChange(of: scene) { _, value in if value == .background { session.stop() } }
    }

    private var conversation: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    if session.turns.isEmpty {
                        introduction
                    } else {
                        ForEach(session.turns) { turn in
                            AssistantReply(turn: turn, busy: session.busy, open: open, edit: {
                                session.input = turn.question
                                session.image = turn.image
                                focused = true
                            })
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                .frame(maxWidth: 700, alignment: .leading)
                .background(GeometryReader { geo in
                    Color.clear.preference(key: ChatStreamHeightKey.self, value: geo.size.height)
                })
                Color.clear.frame(height: 1).id("latest")
            }
            .chatTranscript(draft: $session.input, focused: $focused, busy: session.busy)
            .background(GeometryReader { geo in
                Color.clear
                    .onChange(of: geo.size.height, initial: true) { _, height in
                        viewportHeight = height
                        if follow && !session.turns.isEmpty { proxy.scrollTo("latest", anchor: .bottom) }
                    }
            })
            .simultaneousGesture(DragGesture(minimumDistance: 12).onChanged { gesture in
                if contentHeight > viewportHeight && gesture.translation.height > 10 { follow = false }
            })
            .onPreferenceChange(ChatStreamHeightKey.self) { height in
                contentHeight = height
                if height <= viewportHeight { follow = true }
                if follow && session.busy { proxy.scrollTo("latest", anchor: .bottom) }
            }
            .onChange(of: session.busy) { _, busy in
                if busy || follow { proxy.scrollTo("latest", anchor: .bottom) }
            }
            .overlay(alignment: .bottom) {
                if !follow {
                    ChatJumpToLatestButton {
                        follow = true
                        proxy.scrollTo("latest", anchor: .bottom)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var introduction: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("今天想做什么？").font(.title2.bold()).foregroundStyle(AppTheme.ink)
                    Text("可以问我今天有哪些待办，或让我整理最近一次会议的行动项。")
                        .font(.subheadline).lineSpacing(4).foregroundStyle(AppTheme.ink.opacity(0.72))
                }
                VStack(alignment: .leading, spacing: 12) {
                    Text("常见问题").font(.headline).foregroundStyle(AppTheme.ink)
                    let columns = Array(repeating: GridItem(.flexible(), spacing: 12),
                                        count: typeSize >= .xxLarge ? 1 : 2)
                    LazyVGrid(columns: columns, spacing: 12) {
                        ForEach(AssistantGuide.all) { item in
                            Button { guide = item } label: {
                                VStack(alignment: .leading, spacing: 14) {
                                    HStack {
                                        Image(systemName: item.tab.symbol)
                                            .frame(width: 32, height: 32).background(AppTheme.sage, in: Circle())
                                        Text(item.tab.rawValue).font(.subheadline.bold())
                                        Spacer(minLength: 0)
                                        Image(systemName: "arrow.up.right").font(.caption)
                                    }.foregroundStyle(AppTheme.pine)
                                    Text(item.questions[0].title)
                                        .font(.body.weight(.medium)).foregroundStyle(AppTheme.ink)
                                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                                        .frame(minHeight: 46, alignment: .topLeading)
                                }
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                .surfaceCard(padding: 15)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Label("常见问题可离线查看。助手会直接执行请求，并将问题、附图、近期对话和相关查询结果发给所选模型。", systemImage: "lock")
                    .font(.footnote).foregroundStyle(AppTheme.ink.opacity(0.68)).lineSpacing(3)
            }
            .padding(.horizontal, 20).padding(.vertical, 14).frame(maxWidth: 780)
        }.scrollDismissesKeyboard(.interactively)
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
                     optionsDisabled: session.busy || photo != nil, onSend: {
            if session.busy { session.stop() }
            else {
                focused = false
                follow = true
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
    let open: (AssistantDestination) -> Void
    let edit: () -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ChatMessageCard(text: turn.question, isUser: true) {
                if let data = turn.image, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 180, maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                } else if turn.hadImage {
                    Label("图片已从内存释放", systemImage: "photo")
                        .font(.footnote).foregroundStyle(AppTheme.secondary)
                }
            }
            let run = turn.run
            ChatMessageCard(text: run.trace.active ? run.preview : turn.answer, isUser: false, trace: run.trace,
                            links: run.destinations, open: busy ? nil : open) {
                if run.trace.state == .failed || run.trace.state == .stopped {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(turn.failure ?? "已停止回答。").foregroundStyle(AppTheme.terracotta)
                        if run.committed { Text("已执行的操作仍然有效。").foregroundStyle(AppTheme.secondary) }
                        Button("重新编辑", systemImage: "pencil", action: edit).disabled(busy)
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
    var answer = ""
    var failure: String?
}

@MainActor
private final class AssistantSession: ObservableObject {
    @Published var input = ""
    @Published var image: Data?
    @Published private(set) var turns: [AssistantTurn] = []
    private var active: Task<Void, Never>?
    var busy: Bool { turns.last?.run.trace.active == true }
    var canSend: Bool {
        !busy && input.count <= ChatInput.limit && (!input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || image != nil)
    }

    func send(tasks: TaskStore, recordings: RecordingStore, atlas: AtlasStore) {
        guard canSend else { return }
        let question = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let run = ConversationRun(.dialogue, .assistant)
        let turn = AssistantTurn(question: question.isEmpty ? "请分析这张图片。" : question,
                                 image: image, hadImage: image != nil, run: run)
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
                self.turns[self.turns.count - 1].answer = answer
                run.finish(.complete)
                self.active = nil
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
        if let error, !(error is CancellationError) {
            turns[index].failure = error.localizedDescription
            run.finish(.failed)
        } else {
            run.finish(.stopped)
        }
    }

    func clear() {
        stop()
        turns = []
        input = ""
        image = nil
    }
}
