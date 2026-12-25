import SwiftUI
import PhotosUI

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
                composer.conversationControls(session.turns.last?.run)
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
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "sparkles").font(.system(size: 29, weight: .medium))
                .foregroundStyle(AppTheme.pine).padding(.bottom, 4)
            Text("我能帮你做什么？").font(.title.bold()).foregroundStyle(AppTheme.ink)
            Text("我可以帮你查任务、整理录音或规划路线。使用本机工具前会先请你确认。")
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
