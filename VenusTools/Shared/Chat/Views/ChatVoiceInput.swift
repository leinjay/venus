#if os(iOS)
import SwiftUI
import UIKit

struct ChatComposerTouchSurface: UIViewRepresentable {
    let onTap: () -> Void
    let onHold: (UIGestureRecognizer.State, CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(surface: self) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        let coordinator = context.coordinator
        let hold = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.held(_:)))
        hold.minimumPressDuration = 0.35
        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.tapped))
        tap.require(toFail: hold)
        view.addGestureRecognizer(hold)
        view.addGestureRecognizer(tap)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.surface = self
    }

    final class Coordinator: NSObject {
        var surface: ChatComposerTouchSurface

        init(surface: ChatComposerTouchSurface) { self.surface = surface }

        @objc func tapped() { surface.onTap() }

        @objc func held(_ recognizer: UILongPressGestureRecognizer) {
            surface.onHold(recognizer.state, recognizer.location(in: recognizer.view))
        }
    }
}

struct ChatVoiceInput<Field: View>: View {
    @Binding var text: String
    let focused: FocusState<Bool>.Binding
    let available: Bool
    @ViewBuilder var field: () -> Field

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var recorder = TaskAudioRecorder()
    @State private var hold = TaskVoiceHold()
    @State private var tapToEnd = false
    @State private var fileURL: URL?
    @State private var startTask: Task<Void, Never>?
    @State private var transcription: Task<Void, Never>?
    @State private var error: String?

    private var canRecord: Bool { available && isEnabled }
    private var isTranscribing: Bool { transcription != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 3) {
                field()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .overlay {
                        if hold.isActive || (canRecord && text.isEmpty && !focused.wrappedValue) {
                            ChatComposerTouchSurface(onTap: { focused.wrappedValue = true }, onHold: handleHold)
                                .accessibilityHidden(true)
                        }
                    }
                    .overlay {
                        if hold.isActive || isTranscribing {
                            HStack(spacing: 5) {
                                if recorder.starting || isTranscribing { ProgressView().controlSize(.mini) }
                                Text(status)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(hold.cancelsOnRelease ? AppTheme.terracotta : ChatColors.accent)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .background(ChatColors.canvas)
                            .allowsHitTesting(false)
                            .accessibilityLabel(status)
                        }
                    }
                if canRecord || hold.isActive || isTranscribing {
                    Image(systemName: hold.isActive ? "waveform" : "mic")
                        .foregroundStyle(hold.isActive ? ChatColors.accent : Color.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .overlay { ChatComposerTouchSurface(onTap: toggleListening, onHold: handleHold).accessibilityHidden(true) }
                        .accessibilityLabel(hold.isActive ? "结束录音并转文字" : "语音输入")
                        .accessibilityHint("按住录音，松手后由阿里云转写为可编辑文字")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityAction { toggleListening() }
                        .accessibilityAction(named: Text("取消录音")) { cancel() }
                }
            }
            if let error {
                Text(error).font(.caption).foregroundStyle(AppTheme.terracotta)
                HStack {
                    if let fileURL {
                        Button("重试转文字") { transcribe(fileURL) }.disabled(!canRecord)
                    }
                    Button("关闭语音提示") { cancel() }.accessibilityLabel("关闭语音提示")
                }
                .font(.caption.weight(.medium))
                .buttonStyle(.plain)
            }
        }
        .onChange(of: recorder.seconds) { _, elapsed in
            if elapsed >= 120, hold.isActive { finish() }
        }
        .onChange(of: canRecord) { _, enabled in if !enabled { cancel() } }
        .onChange(of: scenePhase) { _, phase in if phase == .background { cancel() } }
        .onDisappear { cancel() }
    }

    private var status: String {
        if isTranscribing { return "正在转文字…" }
        if hold.cancelsOnRelease { return "松开取消" }
        if recorder.starting { return "正在开启麦克风…" }
        return tapToEnd ? "点按麦克风结束" : "松开转文字 · 上滑取消"
    }

    private func handleHold(_ state: UIGestureRecognizer.State, location: CGPoint) {
        switch state {
        case .began: start()
        case .changed: move(location)
        case .ended: move(location); finish()
        case .cancelled: if hold.isActive { cancel() }
        default: break
        }
    }

    private func move(_ point: CGPoint) {
        let wasCancelling = hold.cancelsOnRelease
        hold.updateCancellation(point.y < -44)
        if wasCancelling != hold.cancelsOnRelease { UISelectionFeedbackGenerator().selectionChanged() }
    }

    private func toggleListening() {
        if hold.isActive { finish() }
        else { start(tapToEnd: true) }
    }

    private func start(tapToEnd: Bool = false) {
        guard canRecord, !hold.isActive, !recorder.starting, !isTranscribing else { return }
        cancel()
        self.tapToEnd = tapToEnd
        let token = hold.begin()
        let url = AppCacheMaintenance.chatVoiceURL()
        fileURL = url
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        startTask = Task {
            do {
                try await recorder.start(at: url)
            } catch {
                guard hold.accepts(token), fileURL == url else { return }
                cancel()
                if !(error is CancellationError) { self.error = error.localizedDescription }
            }
        }
    }

    private func finish() {
        guard hold.isActive else { return }
        guard hold.release(), !recorder.starting, recorder.recording || recorder.seconds >= 120, let fileURL else {
            cancel()
            return
        }
        recorder.stop()
        startTask = nil
        transcribe(fileURL)
    }

    private func transcribe(_ url: URL) {
        guard canRecord, fileURL == url, !hold.isActive, !isTranscribing else { return }
        error = nil
        transcription = Task {
            defer { if fileURL == url { transcription = nil } }
            do {
                let speech = try await ConfiguredModelService.shared.transcribe(audio: url)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                try Task.checkCancellation()
                guard fileURL == url else { return }
                guard !speech.isEmpty else { throw ModelFailure("没有识别到文字，可以重试或重新录音。") }
                let draft = text.isEmpty ? speech : text + "\n" + speech
                guard draft.count <= ChatInput.limit else { throw ModelFailure("转写后超过 8,000 字。请删减当前文字后再试。") }
                text = draft
                discardFile()
                transcription = nil
            } catch {
                guard fileURL == url, !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
        }
    }

    private func discardFile() {
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
    }

    private func cancel() {
        hold.cancel()
        startTask?.cancel()
        startTask = nil
        transcription?.cancel()
        transcription = nil
        recorder.stop()
        discardFile()
        error = nil
    }
}
#endif
