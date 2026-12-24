import SwiftUI
import PhotosUI
import AIElementsUI

struct AssistantView: View {
    @ObservedObject var session: AssistantSession
    let tasks: TaskStore
    @ObservedObject var recordings: RecordingStore
    let atlas: AtlasStore
    @EnvironmentObject private var navigation: AppNavigation
    @Environment(\.dismiss) private var dismiss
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
        NavigationStack {
            VStack(spacing: 0) {
                if recordings.isRecording { recordingBanner }
                conversation
                if let approval = session.approval {
                    confirmation(approval)
                } else {
                    composer
                }
            }
            .background(AppTheme.canvas)
            .navigationTitle("Venus 助手")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("新对话", systemImage: "square.and.pencil") { clearing = true }
                        .disabled(session.turns.isEmpty || session.busy)
                        .confirmationDialog("要清空本次对话吗？", isPresented: $clearing, titleVisibility: .visible) {
                            Button("开始新对话", role: .destructive) {
                                session.clear()
                                follow = true
                            }
                        } message: {
                            Text("已保存的任务和录音会保留。")
                        }
                }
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
        }
        .tint(AppTheme.pine)
        .onDisappear { session.stop() }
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
            .scrollDismissesKeyboard(.interactively)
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
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "sparkles").font(.system(size: 29, weight: .medium))
                .foregroundStyle(AppTheme.pine).padding(.bottom, 4)
            Text("我能帮你做什么？").font(.title.bold()).foregroundStyle(AppTheme.ink)
            Text("我会先规划步骤，调用本机工具前请你确认，再根据结果给出结论。")
                .font(.subheadline).foregroundStyle(AppTheme.secondary).lineSpacing(4)
            VStack(spacing: 0) {
                suggestion(.tasks, "看看今天的待办，建议我先做哪件事")
                Divider()
                suggestion(.recordings, "从最近一次录音中整理出行动项")
                Divider()
                suggestion(.route, "从上海虹桥站到外滩，开车要多久？")
            }
            .padding(.horizontal, 14)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            .padding(.vertical, 10)
            Label("问题、附图和近期对话会发给所选模型。", systemImage: "lock")
                .font(.footnote).foregroundStyle(AppTheme.secondary)
        }
        .padding(.top, 38)
    }

    private func suggestion(_ action: AssistantAction, _ question: String) -> some View {
        Button {
            session.input = question
            focused = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: action.symbol).foregroundStyle(AppTheme.pine).frame(width: 22)
                Text(question).foregroundStyle(AppTheme.ink).multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "arrow.up.left").font(.caption).foregroundStyle(AppTheme.secondary)
            }
            .font(.subheadline)
            .padding(.vertical, 17)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var recordingBanner: some View {
        Button {
            dismiss()
            navigation.recordingPath = []
            navigation.selectedTab = 1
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
        dismiss()
        switch link {
        case .task(let id, _): navigation.openTask(id)
        case .recording(let id, _): navigation.openRecording(id)
        case .map(let link, let preview): navigation.openAtlas(link, preview: preview)
        }
    }

    private func confirmation(_ item: AssistantSession.Approval) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(item.action.title, systemImage: item.action.symbol)
                .font(.headline).foregroundStyle(AppTheme.pine)
            ViewThatFits(in: .vertical) {
                Text(item.detail).fixedSize(horizontal: false, vertical: true)
                ScrollView { Text(item.detail).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(height: 110)
            }
            .font(.subheadline).foregroundStyle(AppTheme.ink).lineSpacing(3)
            .frame(maxHeight: 120, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                Button { session.resolve(false, id: item.id) } label: {
                    Text("拒绝").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button { session.resolve(true, id: item.id) } label: {
                    Text(item.action.writes ? "确认执行" : "允许一次").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(16)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(AppTheme.line) }
        .padding(.horizontal, 12).padding(.bottom, 6)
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
    @State private var disclosure: Bool?
    @State private var copied = false
    private var expanded: Bool { disclosure ?? (turn.state != .complete) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .trailing, spacing: 8) {
                if let data = turn.image, let image = UIImage(data: data) {
                    Image(uiImage: image).resizable().scaledToFit().frame(maxWidth: 180, maxHeight: 160)
                        .clipShape(RoundedRectangle(cornerRadius: 16))
                }
                if turn.hadImage && turn.image == nil {
                    Label("图片已从内存释放", systemImage: "photo")
                        .font(.footnote).foregroundStyle(AppTheme.secondary)
                }
                Text(turn.question)
                    .textSelection(.enabled).foregroundStyle(AppTheme.ink)
                    .padding(.horizontal, 15).padding(.vertical, 11)
                    .background(AppTheme.sage, in: RoundedRectangle(cornerRadius: 18))
            }
            .padding(.leading, 32)
            .frame(maxWidth: .infinity, alignment: .trailing)
            analysis
            if !turn.answer.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Label(turn.inProgress || turn.state == .complete ? "结论" : "未完成的答复", systemImage: "sparkles")
                        .font(.headline).foregroundStyle(AppTheme.pine)
                    AIResponse(turn.answer)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if turn.state == .complete {
                        if !expanded { destinations(shortcuts) }
                        HStack {
                            Text(turn.model).lineLimit(1)
                            Spacer()
                            Button {
                                UIPasteboard.general.string = turn.answer
                                copied = true
                            } label: {
                                Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                                    .frame(minHeight: 36)
                            }
                            .buttonStyle(.plain)
                            .task(id: copied) {
                                guard copied else { return }
                                try? await Task.sleep(for: .seconds(2))
                                copied = false
                            }
                        }
                        .font(.caption).foregroundStyle(AppTheme.secondary)
                    }
                }
            }
            if turn.state == .failed || turn.state == .stopped {
                VStack(alignment: .leading, spacing: 8) {
                    Text(turn.failure ?? "已停止回答。")
                        .foregroundStyle(AppTheme.terracotta)
                    if turn.committed { Text("已执行的操作仍然有效。").foregroundStyle(AppTheme.secondary) }
                    Button("重新编辑", systemImage: "pencil", action: edit).disabled(busy)
                }
                .font(.subheadline)
            }
        }
    }

    private var analysis: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                disclosure = !expanded
            } label: {
                HStack(spacing: 8) {
                    if turn.inProgress && turn.state != .waiting {
                        ProgressView().controlSize(.small).tint(AppTheme.pine).frame(width: 20)
                    } else {
                        Image(systemName: "list.bullet.clipboard").frame(width: 20)
                    }
                    Text("分析").fontWeight(.semibold)
                    Text(turn.status).font(.subheadline).foregroundStyle(AppTheme.secondary)
                    Spacer()
                    Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption.weight(.medium))
                }
                .foregroundStyle(AppTheme.pine)
                .frame(minHeight: 32).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded ? "已展开" : "已折叠")
            if expanded {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(turn.steps) { step in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: step.failed ? "exclamationmark.circle" : "checkmark.circle.fill")
                                .foregroundStyle(step.failed ? AppTheme.terracotta : AppTheme.pine).frame(width: 18)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(step.action.title).fontWeight(.medium).foregroundStyle(AppTheme.ink)
                                Text(step.summary)
                                destinations(step.links)
                            }
                        }
                    }
                    ForEach(Array(turn.plan.enumerated()), id: \.offset) { index, action in
                        Label(action.title, systemImage: action.symbol)
                            .foregroundStyle(index == 0 ? AppTheme.pine : AppTheme.secondary)
                    }
                    if turn.plan.isEmpty && turn.steps.isEmpty {
                        Text(turn.inProgress ? (turn.state == .planning ? "正在判断是否需要本机工具…" : "根据问题直接回答。") : "本轮未调用本机工具。")
                    }
                }
                .font(.subheadline)
                .foregroundStyle(AppTheme.secondary)
                .padding(.leading, 18)
                .overlay(alignment: .leading) { Rectangle().fill(AppTheme.line).frame(width: 1) }
                .padding(.leading, 9)
            }
            if !turn.basis.isEmpty {
                Text(turn.basis).font(.subheadline).lineSpacing(3).foregroundStyle(AppTheme.secondary)
                    .textSelection(.enabled)
            }
        }
    }

    private var shortcuts: [AssistantDestination] {
        var seen = Set<UUID>()
        return Array(turn.steps.reversed().flatMap(\.links).filter { seen.insert($0.id).inserted }.prefix(3))
    }

    @ViewBuilder private func destinations(_ links: [AssistantDestination]) -> some View {
        if !links.isEmpty {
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
                        .disabled(busy)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
        }
    }
}
