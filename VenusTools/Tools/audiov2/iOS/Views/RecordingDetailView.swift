import SwiftUI
import UIKit

struct RecordingDetailView: View {
    @ObservedObject var store: RecordingStore
    @ObservedObject var tasks: TaskStore
    let recordingID: UUID

    private enum Page: String, CaseIterable {
        case transcript = "转写"
        case analysis = "分析"
        case meeting = "成果"
        case documents = "生成"
    }

    private enum DetailSheet: String, Identifiable {
        case notes, audio

        var id: Self { self }
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var page = Page.transcript
    @State private var confirmDelete = false
    @State private var sheet: DetailSheet?
    @State private var noteError: String?
    @State private var noteDraft = ""
    @State private var meetingExtraction: MeetingExtraction?
    @State private var meetingCacheReadFailed = false
    @State private var audioShareTask: Task<Void, Never>?
    @State private var audioShareURL: URL?

    private var item: VoiceRecording? { store.recording(recordingID) }

    var body: some View {
        VStack(spacing: 0) {
            if let item {
                let available = store.canUseTranscription(for: item)
                Picker("录音详情页签", selection: $page) {
                    ForEach(Page.allCases, id: \.self) { page in Text(page.rawValue).tag(page) }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 18).padding(.vertical, 10)

                RecordingTranscriptView(store: store, item: item)
                    .frame(maxHeight: page == .transcript ? .infinity : 0)
                    .opacity(page == .transcript ? 1 : 0)
                    .accessibilityHidden(page != .transcript)
                    .allowsHitTesting(page == .transcript)

                RecordingAnalysisView(store: store, item: item, isVisible: page == .analysis, transcriptionAvailable: available)
                    .modifier(transcriptionGate(for: item, available: available, isVisible: page == .analysis))
                    .frame(maxHeight: page == .analysis ? .infinity : 0)
                    .opacity(page == .analysis ? 1 : 0)
                    .accessibilityHidden(page != .analysis)
                    .allowsHitTesting(page == .analysis)

                RecordingMeetingView(tasks: tasks, store: store, item: item, transcriptionAvailable: available,
                                     cacheReadFailed: meetingCacheReadFailed, extraction: $meetingExtraction) { time in
                    page = .transcript
                    store.play(item, from: time)
                }
                .modifier(transcriptionGate(for: item, available: available, isVisible: page == .meeting))
                .frame(maxHeight: page == .meeting ? .infinity : 0)
                .opacity(page == .meeting ? 1 : 0)
                .accessibilityHidden(page != .meeting)
                .allowsHitTesting(page == .meeting)

                RecordingDocumentsView(store: store, item: item, isVisible: page == .documents,
                                       meetingExtraction: $meetingExtraction) { part in
                    switch part {
                    case .transcript: page = .transcript
                    case .analysis: page = .analysis
                    case .meeting: page = .meeting
                    }
                }
                .frame(maxHeight: page == .documents ? .infinity : 0)
                .opacity(page == .documents ? 1 : 0)
                .accessibilityHidden(page != .documents)
                .allowsHitTesting(page == .documents)
            } else {
                ContentUnavailableView("录音已删除", systemImage: "waveform.slash")
            }
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .navigationTitle("录音详情")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: item?.id, initial: true) { _, id in
            meetingExtraction = nil
            meetingCacheReadFailed = false
            guard let id else { return }
            do { meetingExtraction = try MeetingExtraction.load(for: id) }
            catch { meetingCacheReadFailed = true }
        }
        .onChange(of: item?.audioFileNames) { _, _ in
            if store.playingID == recordingID, let item { store.preparePlayback(item) }
        }
        .onDisappear { audioShareTask?.cancel() }
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 7) {
                    Text("录音详情").font(.headline)
                    if let number = item?.displayID {
                        TaskNumberLabel(number: number, accessibilityTitle: "录音编号")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let item {
                    Button {
                        noteDraft = item.note
                        sheet = .notes
                    } label: {
                        Image(systemName: "note.text")
                            .overlay(alignment: .topTrailing) {
                                if !item.note.isEmpty {
                                    Circle().fill(AppTheme.pine).frame(width: 7, height: 7)
                                        .offset(x: 4, y: -4)
                                }
                            }
                    }
                    .disabled(audioShareTask != nil)
                    .accessibilityLabel(item.note.isEmpty ? "添加备注" : "编辑备注")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if let item { recordingMenu(for: item) }
            }
        }
        .alert("删除这条录音？", isPresented: $confirmDelete) {
            Button("删除录音", role: .destructive) { if let item { store.delete(item) } }
            Button("取消", role: .cancel) {}
        } message: { Text("本机的音频、转写、分析、成果和生成文件都会删除。") }
        .alert("录音提示", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("好", role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
        .sheet(item: $sheet, onDismiss: discardAudioShare) { sheet in
            switch sheet {
            case .notes:
                if let item { notesSheet(for: item) }
            case .audio:
                if let audioShareURL { RecordingAudioShareSheet(file: audioShareURL) }
            }
        }
    }

    private func recordingMenu(for item: VoiceRecording) -> some View {
        Menu {
            Button { shareAudio(item) } label: {
                Label("共享录音", systemImage: "square.and.arrow.up")
            }
            Button {
                store.prepareSupplement(for: recordingID)
                dismiss()
            } label: {
                Label("补录到这条录音", systemImage: "waveform.badge.plus")
            }
            .disabled(store.isRecording || store.isStarting || store.interruptedRecordingID != nil)
            Button(role: .destructive) { confirmDelete = true } label: {
                Label("删除录音", systemImage: "trash")
            }
        } label: {
            if audioShareTask == nil { Image(systemName: "ellipsis.circle") }
            else { ProgressView() }
        }
        .disabled(audioShareTask != nil)
        .accessibilityLabel(audioShareTask == nil ? "录音操作" : "正在准备共享录音")
    }

    private func shareAudio(_ item: VoiceRecording) {
        guard audioShareTask == nil else { return }
        audioShareTask = Task {
            defer { audioShareTask = nil }
            do {
                let url = try await RecordingAudioShare.prepare(from: RecordingStorage.audioURLs(for: item), title: item.title)
                guard !Task.isCancelled, store.recording(item.id) != nil else {
                    RecordingAudioShare.discard(url)
                    return
                }
                audioShareURL = url
                sheet = .audio
            } catch {
                if !Task.isCancelled { store.errorMessage = "无法共享录音。\(error.localizedDescription)" }
            }
        }
    }

    private func discardAudioShare() {
        guard let audioShareURL else { return }
        RecordingAudioShare.discard(audioShareURL)
        self.audioShareURL = nil
    }

    private func notesSheet(for item: VoiceRecording) -> some View {
        NavigationStack {
            recordingNotes
                .padding(20)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(AppTheme.canvas.ignoresSafeArea())
                .navigationTitle("备注")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("取消") { sheet = nil }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("保存") {
                            do {
                                try store.updateNote(noteDraft, for: item.id)
                                sheet = nil
                            } catch {
                                noteError = error.localizedDescription
                            }
                        }
                        .disabled(noteDraft == item.note)
                    }
                }
                .alert("备注保存失败", isPresented: Binding(get: { noteError != nil }, set: { if !$0 { noteError = nil } })) {
                    Button("好", role: .cancel) { noteError = nil }
                } message: { Text(noteError ?? "") }
        }
        .presentationDetents([.medium, .large])
    }

    private func transcriptionGate(for item: VoiceRecording, available: Bool, isVisible: Bool) -> TranscriptionGate {
        let active = store.workingID == item.id || store.pendingAutomaticProcessingIDs.contains(item.id)
        let title: String
        let detail: String
        if store.transcriptionFailures[item.id] != nil {
            title = "语音转换未完成"
            detail = "返回转写页查看处理记录并重试。"
        } else if !active, item.qwenTranscriptionCompleted, !item.qwenTranscriptionPending, !item.canAnalyze {
            title = "未识别到可分析的文字"
            detail = "返回转写页查看录音和识别结果。"
        } else {
            title = "等待语音转换成文字"
            detail = "全部录音转写完成后即可使用。"
        }
        return TranscriptionGate(locked: !available, isVisible: isVisible, active: active, title: title, detail: detail,
                                 reduceMotion: reduceMotion) { page = .transcript }
    }

    private var recordingNotes: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("添加背景、结论或待办备注…", text: $noteDraft, axis: .vertical)
                .lineLimit(3...7)
                .font(.system(size: 15))
                .padding(12)
                .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 15, style: .continuous).stroke(AppTheme.line, lineWidth: 1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

}

private struct RecordingAudioShareSheet: UIViewControllerRepresentable {
    let file: URL
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        controller.completionWithItemsHandler = { _, _, _, _ in dismiss() }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct TranscriptionGate: ViewModifier {
    let locked: Bool
    let isVisible: Bool
    let active: Bool
    let title: String
    let detail: String
    let reduceMotion: Bool
    var onOpenTranscript: () -> Void

    func body(content: Content) -> some View {
        ZStack {
            content
                .blur(radius: locked ? 7 : 0)
                .disabled(locked)
                .allowsHitTesting(!locked)
                .accessibilityElement(children: .contain)
                .accessibilityHidden(locked)

            if locked && isVisible {
                Rectangle().fill(.ultraThinMaterial)
                    .overlay {
                        VStack(spacing: 12) {
                            Image(systemName: "waveform.badge.magnifyingglass")
                                .font(.title2)
                                .foregroundStyle(AppTheme.pine)
                                .symbolEffect(.variableColor.iterative, isActive: active && !reduceMotion)
                                .accessibilityHidden(true)
                            Text(title).font(.headline).foregroundStyle(AppTheme.ink)
                                .accessibilityAddTraits(.isHeader)
                            Text(detail).font(.subheadline).foregroundStyle(AppTheme.secondary)
                            Button("返回转写", action: onOpenTranscript)
                                .buttonStyle(.bordered)
                        }
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .surfaceCard(padding: 18)
                        .padding(20)
                    }
            }
        }
    }
}

struct RecordingCacheStamp: View {
    let date: Date?
    var previousTranscript = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(date.map { "缓存于 \($0.formatted(date: .numeric, time: .shortened))" } ?? "已缓存 · 时间未知",
                  systemImage: "clock")
            if previousTranscript { Text("来自上一次转写") }
        }
        .font(.caption)
        .foregroundStyle(AppTheme.secondary)
        .accessibilityElement(children: .combine)
    }
}
