import SwiftUI

private enum RecordingOriginFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case iPhone
    case appleWatch

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部来源"
        case .iPhone: return "iPhone"
        case .appleWatch: return "Apple Watch"
        }
    }
}

private enum RecordingProcessingFilter: String, CaseIterable, Identifiable, Hashable {
    case all
    case pending
    case analyzed

    var id: String { rawValue }
    var title: String {
        switch self {
        case .all: return "全部"
        case .pending: return "待处理"
        case .analyzed: return "已分析"
        }
    }
}

struct RecordingView: View {
    @ObservedObject var store: RecordingStore
    @State private var searchQuery = ""
    @State private var path: [UUID] = []
    @State private var revealedRecordingID: UUID?
    @State private var recordingToDelete: VoiceRecording?
    @State private var originFilter: RecordingOriginFilter = .all
    @State private var processingFilter: RecordingProcessingFilter = .all

    private var filteredRecordings: [VoiceRecording] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.recordings.filter { item in
            let matchesOrigin = originFilter == .all
                || (originFilter == .iPhone && item.origin == .iPhone)
                || (originFilter == .appleWatch && item.origin == .appleWatch)
            let hasTranscript = !item.transcriptForAnalysis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !item.hasUntranscribedSupplement
            let hasAnalysis = !item.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            let matchesProcessing: Bool
            switch processingFilter {
            case .all: matchesProcessing = true
            case .pending: matchesProcessing = !hasTranscript || !hasAnalysis
            case .analyzed: matchesProcessing = hasTranscript && hasAnalysis
            }
            let searchableText = [item.title, item.note, item.transcript, item.speakerTranscript ?? "", item.summary]
                .joined(separator: " ")
            let matchesQuery = query.isEmpty || searchableText.localizedCaseInsensitiveContains(query)
            return matchesOrigin && matchesProcessing && matchesQuery
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    recorderCard

                    if !store.recordings.isEmpty {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack(spacing: 9) {
                                Image(systemName: "magnifyingglass").foregroundStyle(AppTheme.secondary)
                                TextField("搜索标题、转写、备注", text: $searchQuery)
                                    .submitLabel(.search)
                                if !searchQuery.isEmpty {
                                    Button { searchQuery = "" } label: {
                                        Image(systemName: "xmark.circle.fill").foregroundStyle(AppTheme.secondary)
                                    }
                                    .accessibilityLabel("清除搜索")
                                }
                            }
                            .padding(12)
                            .background(AppTheme.line.opacity(0.65), in: Capsule())

                            Picker("录音状态", selection: $processingFilter) {
                                ForEach(RecordingProcessingFilter.allCases) { filter in
                                    Text(filter.title).tag(filter)
                                }
                            }
                            .pickerStyle(.segmented)

                            HStack {
                                Menu {
                                    Picker("录音来源", selection: $originFilter) {
                                        ForEach(RecordingOriginFilter.allCases) { filter in
                                            Text(filter.title).tag(filter)
                                        }
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: "line.3.horizontal.decrease.circle")
                                        Text(originFilter.title)
                                        Image(systemName: "chevron.down").font(.caption2)
                                    }
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(AppTheme.ink)
                                    .padding(.horizontal, 12).padding(.vertical, 9)
                                    .background(AppTheme.surface, in: Capsule())
                                    .overlay { Capsule().stroke(AppTheme.line, lineWidth: 1) }
                                }
                                Spacer()
                                Text("\(filteredRecordings.count) 条录音")
                                    .font(.caption).foregroundStyle(AppTheme.secondary)
                            }

                            if filteredRecordings.isEmpty {
                                ContentUnavailableView("没有匹配录音", systemImage: "waveform", description: Text("试试其他关键词或过滤条件。"))
                                    .padding(.vertical, 18)
                            } else {
                                ForEach(filteredRecordings) { item in
                                    RecordingSwipeRow(itemID: item.id, revealedID: $revealedRecordingID,
                                                      canResume: !store.isRecording && !store.isStarting,
                                                      onOpen: { path.append(item.id) },
                                                      onResume: { Task { await store.startRecording(supplementing: item.id) } },
                                                      onDelete: { recordingToDelete = item }) {
                                        recordingRow(item)
                                    }
                                }
                            }
                        }
                    }

                    HStack(spacing: 9) {
                        Image(systemName: "applewatch").foregroundStyle(AppTheme.pine)
                        Text("手表录音同步后会出现在这里。")
                            .font(.system(size: 12)).foregroundStyle(AppTheme.secondary)
                    }
                    .padding(14)
                    .background(AppTheme.sage.opacity(0.7), in: RoundedRectangle(cornerRadius: 17))
                }
                .padding(.horizontal, 20)
                .padding(.top, 18)
                .padding(.bottom, 36)
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationDestination(for: UUID.self) { id in
                RecordingDetailView(store: store, recordingID: id)
            }
            .navigationTitle("录音")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
            }
        }
        .alert("删除这条录音？", isPresented: Binding(
            get: { recordingToDelete != nil }, set: { if !$0 { recordingToDelete = nil } }
        )) {
            if let item = recordingToDelete {
            Button("删除录音", role: .destructive) { store.delete(item); recordingToDelete = nil }
            }
            Button("取消", role: .cancel) { recordingToDelete = nil }
        } message: { Text("音频、转写和分析都会从本机移除。") }
        .alert("录音提示", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("好", role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private var recorderCard: some View {
        VStack(spacing: 18) {
            HStack {
                AccentLabel(title: store.isRecording ? "正在录音" : (store.interruptedRecordingID != nil ? "等待恢复" : "准备就绪"), color: store.isRecording ? AppTheme.terracotta : AppTheme.pine)
                Spacer()
                Image(systemName: store.isRecording ? "waveform" : "waveform.badge.mic")
                    .font(.system(size: 20, weight: .medium)).foregroundStyle(AppTheme.pine)
            }

            ZStack {
                Circle().fill(AppTheme.sage.opacity(0.78)).frame(width: 104, height: 104)
                Circle().stroke(AppTheme.pine.opacity(0.16), lineWidth: 1).frame(width: 118, height: 118)
                HStack(spacing: 4) {
                    ForEach(0..<9) { index in
                        Capsule()
                            .fill(store.isRecording ? AppTheme.terracotta : AppTheme.pine)
                            .frame(width: 4, height: 8 + CGFloat(store.isRecording ? store.audioLevel : 0.15)
                                   * CGFloat(24 + (index % 3) * 9))
                    }
                }
                    .animation(.easeOut(duration: 0.15), value: store.audioLevel)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 3)

            Text(Self.timeText(store.recordingSeconds))
                .font(.system(size: 31, weight: .medium, design: .rounded))
                .monospacedDigit().foregroundStyle(AppTheme.ink)
            Text(store.isRecording
                 ? "\(store.captionMessage) · 录音实时保存"
                 : (store.interruptedRecordingID != nil ? "录音已保存，正在等待麦克风恢复" : (store.supplementTargetTitle.map { "将补录到「\($0)」" } ?? "本机保存，录音内容不会自动发送")))
                .font(.caption).foregroundStyle(AppTheme.secondary).multilineTextAlignment(.center)

            Button {
                if store.interruptedRecordingID != nil { store.cancelRecovery() }
                else if store.isRecording { store.stopRecording() }
                else {
                    store.cancelSupplement()
                    Task { await store.startRecording() }
                }
            } label: {
                Label(store.interruptedRecordingID != nil ? "停止等待" : store.isRecording ? "暂停并转写"
                      : (store.isStarting ? "正在准备…" : "开始录音"),
                      systemImage: store.isRecording ? "pause.fill" : "record.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 15)
                    .foregroundStyle(.white)
                    .background(store.isRecording ? AppTheme.terracotta : AppTheme.pine, in: Capsule())
            }
            .disabled(store.isStarting)
            .buttonStyle(.plain)

            if store.pendingSupplementForID != nil {
                Button("取消补录") { store.cancelSupplement() }
                    .font(.caption.weight(.semibold)).foregroundStyle(AppTheme.secondary)
                    .disabled(store.isStarting)
            }

            if store.isRecording {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Circle().fill(AppTheme.terracotta).frame(width: 6, height: 6)
                        Text("Qwen 分段转写").font(.caption.weight(.semibold)).foregroundStyle(AppTheme.secondary)
                        if store.liveSpeakerCount > 0 {
                            Spacer()
                            Text("检测到 \(store.liveSpeakerCount) 位说话人")
                                .font(.caption).foregroundStyle(AppTheme.secondary)
                        }
                    }
                    Text("已转写 \(store.transcribedSeconds) 秒")
                        .font(.system(size: 15)).monospacedDigit().foregroundStyle(AppTheme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14)
                .background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 17))
            }
        }
        .surfaceCard(padding: 18)
    }

    private func recordingRow(_ item: VoiceRecording) -> some View {
        HStack(spacing: 12) {
            Image(systemName: item.origin == .appleWatch ? "applewatch" : "waveform.circle.fill")
                .font(.system(size: 23)).foregroundStyle(AppTheme.pine)
                .frame(width: 42, height: 42).background(AppTheme.sage, in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(item.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(AppTheme.ink).lineLimit(1)
                if store.activeRecordingTargetID == item.id {
                    Label("正在补录", systemImage: "waveform")
                        .font(.caption.weight(.semibold)).foregroundStyle(AppTheme.terracotta)
                        .symbolEffect(.variableColor.iterative)
                }
                Text("\(item.origin == .appleWatch ? "Apple Watch · " : "")\(item.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(Self.timeText(Int(item.duration)))\(item.supplementalSegments.isEmpty ? "" : " · 补录 \(item.supplementalSegments.count) 段")")
                    .font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                Text(item.summary.isEmpty ? (item.transcript.isEmpty ? "等待转写" : String(item.transcript.prefix(80))) : String(item.summary.prefix(100)))
                    .font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(2)
                if !item.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Label(item.note, systemImage: "note.text")
                        .font(.caption).foregroundStyle(AppTheme.pine).lineLimit(2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(13).frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppTheme.line, lineWidth: 1) }
    }

    static func timeText(_ seconds: Int) -> String {
        String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }
}

private struct RecordingSwipeRow<Content: View>: View {
    let itemID: UUID
    @Binding var revealedID: UUID?
    let canResume: Bool
    let onOpen: () -> Void
    let onResume: () -> Void
    let onDelete: () -> Void
    @ViewBuilder let content: () -> Content
    @State private var dragOffset: CGFloat = 0
    private let actionWidth: CGFloat = 72
    private var isRevealed: Bool { revealedID == itemID }

    var body: some View {
        let offset = min(0, max(-actionWidth * 2, (isRevealed ? -actionWidth * 2 : 0) + dragOffset))
        content()
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { tap() }
            .accessibilityAction(named: Text("继续录音")) { if canResume { close(); onResume() } }
            .accessibilityAction(named: Text("删除")) { close(); onDelete() }
            .offset(x: offset)
            .background(alignment: .trailing) {
                HStack(spacing: 0) {
                    Button { close(); onResume() } label: {
                        Text("继续录音").font(.caption.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: actionWidth).frame(maxHeight: .infinity).background(canResume ? AppTheme.pine : AppTheme.secondary)
                    }
                    .disabled(!canResume)
                    Button { close(); onDelete() } label: {
                        Text("删除").font(.caption.weight(.semibold)).foregroundStyle(.white)
                            .frame(width: actionWidth).frame(maxHeight: .infinity).background(.red)
                    }
                }.buttonStyle(.plain).allowsHitTesting(isRevealed).accessibilityHidden(!isRevealed)
            }
            .overlay {
                TaskCardTouchSurface(isRevealed: isRevealed, onTap: tap,
                    onSwipeChanged: { dragOffset = $0 }, onSwipeFinished: { translation in
                        withAnimation(.easeOut(duration: 0.2)) {
                            if let translation {
                                if translation <= -24 { revealedID = itemID }
                                if translation >= 24 && isRevealed { revealedID = nil }
                            }
                            dragOffset = 0
                        }
                    })
                    .padding(.trailing, -offset).accessibilityHidden(true)
            }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .onDisappear { if isRevealed { revealedID = nil } }
    }

    private func close() { withAnimation(.easeOut(duration: 0.2)) { revealedID = nil } }
    private func tap() { if revealedID != nil { close() } else { onOpen() } }
}

struct RecordingAnalysisHistoryView: View {
    @ObservedObject var store: RecordingStore
    var recordingID: UUID? = nil
    private var archives: [RecordingAnalysisArchive] {
        store.analysisHistory.filter { recordingID == nil || $0.recordingID == recordingID }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                BrandHeader(eyebrow: "VOICE LIBRARY", title: "分析历史", subtitle: "保存的转写与分析都在这里。")
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                if archives.isEmpty {
                    ContentUnavailableView("还没有分析历史", systemImage: "text.bubble", description: Text("在录音详情里完成分析并保存后，会出现在这里。"))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(archives) { archive in
                            NavigationLink {
                                RecordingAnalysisArchiveDetail(archive: archive)
                            } label: {
                                analysisHistoryRow(archive)
                            }
                            .listRowBackground(AppTheme.surface)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) { store.deleteAnalysisArchive(archive.id) } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 8)
                }
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationTitle("分析历史")
            .navigationBarTitleDisplayMode(.inline)
        }
        .alert("录音提示", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("好", role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private func analysisHistoryRow(_ archive: RecordingAnalysisArchive) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Image(systemName: "text.bubble.fill").foregroundStyle(AppTheme.pine)
                Text(archive.title).font(.system(size: 15, weight: .semibold)).foregroundStyle(AppTheme.ink).lineLimit(1)
                Spacer(minLength: 0)
                Text(archive.savedAt.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2).foregroundStyle(AppTheme.secondary)
            }
            Text(archive.analysisPreview).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(2)
            Text("转写 \(archive.transcript.count) 字 · \(RecordingView.timeText(Int(archive.duration)))")
                .font(.caption2).foregroundStyle(AppTheme.secondary)
        }
        .padding(.vertical, 7)
    }
}

private struct RecordingModelsView: View {
    var body: some View {
        List {
            Section {
                Text("录音时使用本机 Qwen 分段转写并缓存。分析服务只接收转写文字。")
                    .font(.caption).foregroundStyle(AppTheme.secondary)
                NavigationLink { ModelConfigurationEditor() } label: {
                    Label("添加在线模型配置", systemImage: "plus.circle")
                }
                NavigationLink { ModelListView() } label: {
                    Label("管理已配置的模型", systemImage: "slider.horizontal.3")
                }
                Text("添加模型后，在下面为录音转文字或录音分析选择模型，再确认发送范围。")
                    .font(.caption).foregroundStyle(AppTheme.secondary)
                ModelBindingPanel(purpose: .recordingTranscription)
                ModelBindingPanel(purpose: .recordingSummary)
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppTheme.canvas)
        .navigationTitle("录音模型")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct RecordingTranscriptionModelPicker: View {
    @Binding var selection: RecordingTranscriptionModel
    @ObservedObject private var registry = ModelRegistry.shared
    @ObservedObject private var speechModels = OfflineSpeechModels.shared
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?

    private var selectableModels: [ModelConfiguration] {
        registry.configurations.filter { config in
            config.enabled && ModelPurpose.recordingTranscription.accepts(config)
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(selectableModels) { config in transcriptionModelRow(config) }
            } header: {
                Text("语音转写模型")
            } footer: {
                Text("使用内置 Qwen3-ASR 1.7B 离线转写。")
            }
            if let error {
                Section {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppTheme.canvas)
        .navigationTitle("选择转写模型")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
        }
    }

    private func transcriptionModelRow(_ config: ModelConfiguration) -> some View {
        let isUnavailable = config.execution == .onDevice
            && ModelConfiguration.localSpeechIDs.contains(config.modelID)
            && !speechModels.isReady(config.modelID)
        let isSelected = registry.selected(.recordingTranscription)?.id == config.id
        var title = config.name
        title += config.execution == .onDevice ? " · 离线" : " · 在线"
        if isUnavailable { title += " · 未下载" }
        return Button {
            choose(.configuredService, configurationID: config.id)
        } label: {
            Label(title, systemImage: isSelected ? "checkmark.circle.fill" : "circle")
        }
        .disabled(isUnavailable)
    }

    private func choose(_ model: RecordingTranscriptionModel, configurationID: UUID?) {
        do {
            try registry.bind(configurationID, to: .recordingTranscription)
            selection = model
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

private struct RecordingDetailView: View {
    @ObservedObject var store: RecordingStore
    let recordingID: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ObservedObject private var modelRegistry = ModelRegistry.shared
    @AppStorage("recording.transcription.fullAudioModel") private var selectedModelRawValue = RecordingTranscriptionModel.configuredService.rawValue
    @State private var confirmDelete = false
    @State private var confirmRetranscription = false
    @State private var showingTranscript = true
    @State private var showingTranscriptTimeline = true
    @State private var showingModelPicker = false
    @State private var showingNotes = false
    @State private var noteError: String?
    @State private var noteDraft = ""
    @State private var lastTranscriptionChoice: String?
    @State private var analysisMessages: [RecordingAnalysisMessage] = []
    @State private var analysisDraft = ""
    @State private var isAnalyzing = false
    @State private var analysisSaved = false
    @State private var analysisError: String?
    @State private var isScrubbing = false
    @State private var scrubberValue: TimeInterval = 0

    private var item: VoiceRecording? { store.recording(recordingID) }
    private var isWorking: Bool { store.workingID == recordingID }
    private var selectedModel: RecordingTranscriptionModel {
        return .configuredService
    }
    private var selectedModelBinding: Binding<RecordingTranscriptionModel> {
        Binding(
            get: { selectedModel },
            set: { selectedModelRawValue = $0.rawValue }
        )
    }
    private var activeLineID: UUID? {
        guard store.playingID == recordingID, let item else { return nil }
        return timelineLines(for: item).first(where: { store.playbackCurrentTime >= $0.start && store.playbackCurrentTime <= max($0.end, $0.start + 0.15) })?.id
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                if let item {
                    VStack(alignment: .leading, spacing: 18) {
                        if showingTranscript {
                            transcriptPanel(item)
                        } else {
                            Button("返回转写") { showingTranscript = true }
                                .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.pine)
                            analysisPanel(item)
                        }
                    }
                    .padding(20).padding(.bottom, 24)
                } else {
                    ContentUnavailableView("录音已删除", systemImage: "waveform.slash", description: Text("返回录音列表查看其他内容。"))
                }
            }
            .background(AppTheme.canvas.ignoresSafeArea())
            .onChange(of: activeLineID) { _, id in
                guard showingTranscript, let id else { return }
                withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
            }
            .onChange(of: analysisMessages.last?.id) { _, id in
                guard !showingTranscript, let id else { return }
                proxy.scrollTo(id, anchor: .bottom)
            }
            .onChange(of: analysisMessages.last?.text) { _, _ in
                guard !showingTranscript, let id = analysisMessages.last?.id else { return }
                proxy.scrollTo(id, anchor: .bottom)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let item {
                    VStack(spacing: 0) {
                        if !showingTranscript { analysisComposer(item) }
                        playbackPanel(item)
                    }
                }
            }
        }
        .onAppear {
            if let item {
                noteDraft = item.note
                store.preparePlayback(item)
            }
        }
        .onAppear { store.ensureTranscript(for: recordingID) }
        .onChange(of: item?.audioFileNames) { _, _ in if let item { store.preparePlayback(item) } }
        .onChange(of: item?.note) { previous, current in
            guard let current, noteDraft == (previous ?? "") else { return }
            noteDraft = current
        }
        .onChange(of: item?.transcriptForAnalysis) { _, _ in
            analysisMessages = []
            analysisSaved = false
        }
        .navigationTitle("录音详情")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let item {
                    Button {
                        noteDraft = item.note
                        showingNotes = true
                    } label: {
                        Image(systemName: "note.text")
                            .overlay(alignment: .topTrailing) {
                                if !item.note.isEmpty {
                                    Circle().fill(AppTheme.pine).frame(width: 7, height: 7)
                                        .offset(x: 4, y: -4)
                                }
                            }
                    }
                    .accessibilityLabel(item.note.isEmpty ? "添加备注" : "编辑备注")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        dismiss()
                        Task { await store.startRecording(supplementing: recordingID) }
                    } label: {
                        Label("补录到这条录音", systemImage: "waveform.badge.plus")
                    }
                    .disabled(store.isRecording || store.isStarting)
                    Button(role: .destructive) { confirmDelete = true } label: {
                        Label("删除录音", systemImage: "trash")
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                .accessibilityLabel("录音操作")
            }
        }
        .alert("重新转写这条录音？", isPresented: $confirmRetranscription) {
            Button("重新转写") { store.retryTranscript(for: recordingID) }
            Button("取消", role: .cancel) {}
        } message: { Text("将使用本机 Qwen3-ASR 1.7B 重新识别，并替换现有转写结果。") }
        .alert("删除这条录音？", isPresented: $confirmDelete) {
            Button("删除录音", role: .destructive) { if let item { store.delete(item) } }
            Button("取消", role: .cancel) {}
        } message: { Text("音频、转写和分析都会从本机移除。") }
        .alert("录音提示", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("好", role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
        .alert("分析提示", isPresented: Binding(get: { analysisError != nil }, set: { if !$0 { analysisError = nil } })) {
            Button("好", role: .cancel) { analysisError = nil }
        } message: { Text(analysisError ?? "") }
        .sheet(isPresented: $showingModelPicker) {
            NavigationStack {
                RecordingTranscriptionModelPicker(selection: selectedModelBinding)
            }
        }
        .sheet(isPresented: $showingNotes) {
            if let item {
                NavigationStack {
                    recordingNotes
                        .padding(20)
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background(AppTheme.canvas.ignoresSafeArea())
                        .navigationTitle("备注")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("取消") { showingNotes = false }
                            }
                            ToolbarItem(placement: .confirmationAction) {
                                Button("保存") {
                                    do {
                                        try store.updateNote(noteDraft, for: item.id)
                                        showingNotes = false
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
        }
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

    private func transcriptPanel(_ item: VoiceRecording) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("转写文字")
                .font(.system(size: 20, weight: .semibold, design: .serif)).foregroundStyle(AppTheme.ink)

            processingControls(item)

            if isWorking, !store.workingMessage.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().tint(AppTheme.pine)
                    Text(store.workingMessage).font(.caption).foregroundStyle(AppTheme.secondary)
                }
            }

            NavigationLink {
                RecordingAnalysisHistoryView(store: store, recordingID: item.id)
            } label: {
                HStack {
                    Label("分析历史", systemImage: "clock.arrow.circlepath")
                    Spacer()
                    Text("\(store.analysisHistory.filter { $0.recordingID == item.id }.count) 条")
                    Image(systemName: "chevron.right")
                }.font(.caption.weight(.semibold)).foregroundStyle(AppTheme.pine)
            }.buttonStyle(.plain)

            Divider().overlay(AppTheme.line)
            VStack(alignment: .leading, spacing: 10) {
                Text("概览").font(.system(size: 18, weight: .semibold, design: .serif)).foregroundStyle(AppTheme.ink)
                currentModelOverview
                Text("录制时间：\(item.createdAt.formatted(date: .abbreviated, time: .shortened))")
                    .font(.caption).foregroundStyle(AppTheme.secondary)
                Text("录音时长：\(RecordingView.timeText(Int(item.duration))) · 文件大小：\(audioSizeText(for: item))")
                    .font(.caption).foregroundStyle(AppTheme.secondary)
                if item.speakerProfiles.isEmpty {
                    if let count = item.speakerCount {
                        Text("已区分 \(count) 位说话人；重新分析可生成讲话占比和声线估计。")
                            .font(.caption).foregroundStyle(AppTheme.secondary)
                    } else {
                        Text("区分人声后可查看说话人数、讲话占比和声线估计。")
                            .font(.caption).foregroundStyle(AppTheme.secondary)
                    }
                } else {
                    Text("检测到 \(item.speakerProfiles.count) 位说话人")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                    let totalSpeech = item.speakerProfiles.reduce(0) { $0 + $1.speechDuration }
                    ForEach(item.speakerProfiles) { profile in
                        let share = totalSpeech > 0 ? profile.speechDuration / totalSpeech : 0
                        HStack(spacing: 8) {
                            Text(profile.label).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.pine).frame(width: 54, alignment: .leading)
                            GeometryReader { geometry in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(AppTheme.line)
                                    Capsule().fill(AppTheme.pine).frame(width: geometry.size.width * CGFloat(share))
                                }
                            }
                            .frame(height: 5)
                            Text("\(Int((share * 100).rounded()))% · \(playerTimeText(profile.speechDuration))")
                                .font(.caption.monospacedDigit()).foregroundStyle(AppTheme.secondary)
                            Text(profile.voiceEstimate.title)
                                .font(.caption2.weight(.medium)).foregroundStyle(AppTheme.secondary)
                        }
                    }
                    Text("声线按本机音高范围粗略估计，不代表说话人的真实性别。")
                        .font(.caption2).foregroundStyle(AppTheme.secondary)
                }
            }

            Divider().overlay(AppTheme.line)
            VStack(alignment: .leading, spacing: 8) {
                let lines = timelineLines(for: item)
                HStack(spacing: 10) {
                    Button {
                        showingTranscriptTimeline.toggle()
                    } label: {
                        Label(showingTranscriptTimeline ? "查看全文" : "播放时间轴", systemImage: "waveform.path")
                            .font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 10)
                            .foregroundStyle(AppTheme.pine).background(AppTheme.sage, in: Capsule())
                    }
                    .disabled(lines.isEmpty)
                    Button {
                        showingTranscript = false
                        if analysisMessages.isEmpty {
                            if !item.summary.isEmpty {
                                analysisMessages = [RecordingAnalysisMessage(role: .assistant, text: item.summary)]
                            } else {
                                generateInitialAnalysis(for: item)
                            }
                        }
                    } label: {
                        Label("录音分析", systemImage: "bubble.left.and.bubble.right")
                            .font(.caption.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 10)
                            .foregroundStyle(.white).background(AppTheme.pine, in: Capsule())
                    }
                    .disabled(item.transcriptForAnalysis.isEmpty || item.hasUntranscribedSupplement || isWorking)
                }.buttonStyle(.plain)
                Text("已标注说话人的连续内容合并为一段；无逐字时间戳时按片段内估算时间定位。")
                    .font(.caption2).foregroundStyle(AppTheme.secondary)
                Text("转写全文").font(.system(size: 18, weight: .semibold, design: .serif)).foregroundStyle(AppTheme.ink)
                if item.transcriptLines.isEmpty, item.speakerTranscript == nil, !item.transcript.isEmpty,
                   selectedModel == .configuredService {
                    Text("自定义服务没有提供时间戳。生成说话人时间轴后，可逐句点击定位播放。")
                        .font(.caption).foregroundStyle(AppTheme.secondary)
                }
                if item.transcript.isEmpty && lines.isEmpty {
                    if store.transcriptionFailures[item.id] == nil {
                        Text(item.qwenTranscriptionCompleted && !item.qwenTranscriptionPending
                             ? "转写完成，未识别到文字。"
                             : "还没有转写文字。")
                            .font(.subheadline).foregroundStyle(AppTheme.secondary)
                    }
                } else {
                    if !showingTranscriptTimeline || lines.isEmpty {
                        if lines.contains(where: { $0.speakerLabel { String($0) } != nil }) {
                            VStack(alignment: .leading, spacing: 12) {
                                ForEach(lines) { line in
                                    transcriptLineText(line, item: item)
                                        .font(.system(size: 15))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .textSelection(.enabled)
                        } else {
                            Text(item.transcript.isEmpty ? lines.map(\.text).joined(separator: "\n") : item.transcript)
                                .font(.system(size: 15)).foregroundStyle(AppTheme.ink)
                                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        }
                    } else {
                        ForEach(lines) { line in
                            Button {
                                store.play(item, from: line.start)
                            } label: {
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack(alignment: .top, spacing: 9) {
                                        Text(playerTimeText(line.start))
                                            .font(.caption2.monospacedDigit().weight(.medium)).foregroundStyle(AppTheme.pine)
                                            .frame(width: 42, alignment: .leading)
                                        transcriptLineText(line, item: item)
                                            .font(.system(size: 15))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    GeometryReader { geometry in
                                        let trackWidth = geometry.size.width
                                        let duration = max(max(item.duration, store.playbackDuration), 0.1)
                                        let start = min(trackWidth, trackWidth * CGFloat(line.start / duration))
                                        let width = max(5, min(trackWidth - start, trackWidth * CGFloat(max(0.08, line.end - line.start) / duration)))
                                        ZStack(alignment: .leading) {
                                            Capsule().fill(AppTheme.line)
                                            Capsule().fill(activeLineID == line.id ? AppTheme.terracotta : AppTheme.pine)
                                                .frame(width: width).offset(x: start)
                                            if store.playingID == item.id {
                                                Capsule().fill(AppTheme.terracotta)
                                                    .frame(width: 2, height: 8)
                                                    .offset(x: min(trackWidth - 2, max(0, trackWidth * CGFloat(store.playbackCurrentTime / duration))))
                                            }
                                        }
                                    }
                                    .frame(height: 3).padding(.leading, 51)
                                }
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                                .background(activeLineID == line.id ? AppTheme.sage.opacity(0.45) : .clear, in: RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .id(line.id)
                            Divider().overlay(AppTheme.line.opacity(0.7))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private enum ProcessingStatus {
        case idle, queued, running, complete, failed

        var label: String {
            switch self {
            case .idle: return "尚未处理"
            case .queued: return "等待处理"
            case .running: return "处理中"
            case .complete: return "已完成"
            case .failed: return "处理失败"
            }
        }

        var symbol: String {
            switch self {
            case .idle: return "circle.dotted"
            case .queued: return "clock"
            case .running: return "clock.arrow.circlepath"
            case .complete: return "checkmark.circle.fill"
            case .failed: return "exclamationmark.circle.fill"
            }
        }

        var color: Color {
            switch self {
            case .complete, .running: return AppTheme.pine
            case .failed: return AppTheme.terracotta
            case .idle, .queued: return AppTheme.secondary
            }
        }
    }

    private func processingControls(_ item: VoiceRecording) -> some View {
        let queued = store.pendingAutomaticProcessingIDs.contains(item.id)
        let hasText = !item.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let textReady = store.completedTranscriptionID == item.id
            || (!item.qwenTranscriptionPending && !item.hasUntranscribedSupplement && (item.qwenTranscriptionCompleted || hasText))
        let speakerReady = (item.speakerCount ?? 0) > 0 || store.hasSpeakerTimeline(for: item)
        let transcriptionFailure = store.transcriptionFailures[item.id]
        let textStatus = processingStatus(
            active: store.transcribingID == item.id, queued: queued,
            failed: transcriptionFailure != nil, ready: textReady
        )
        let speakerStatus = processingStatus(
            active: store.activeSpeakerProcessingID == item.id, queued: queued && !speakerReady,
            failed: store.failedSpeakerProcessingIDs.contains(item.id), ready: speakerReady
        )
        let layout = dynamicTypeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 10)) : AnyLayout(HStackLayout(spacing: 10))
        let capturing = store.isRecording || store.isStarting
        let busy = store.workingID != nil || queued || capturing
        let analyzing = store.analyzingID == item.id
        let started = isWorking ? store.processingStartedAt : nil
        let waitingMessage: String?
        if capturing {
            waitingMessage = "暂停录音后可重新处理。"
        } else if queued {
            waitingMessage = "正在等待剩余音频处理；录音期间的转写结果会优先复用。"
        } else if analyzing {
            waitingMessage = "转写处理已结束，正在生成录音分析。"
        } else if busy && started == nil {
            waitingMessage = "其他处理正在进行，请稍候。"
        } else {
            waitingMessage = nil
        }

        return VStack(spacing: 12) {
            layout {
                processingButton("重新转写", icon: "text.bubble", status: textStatus) {
                    if hasText { confirmRetranscription = true }
                    else { store.retryTranscript(for: item.id) }
                }
                processingButton("重新区分", icon: "person.2.wave.2", status: speakerStatus) {
                    Task { await store.distinguishSpeakers(for: item.id) }
                }
            }
            .disabled(busy)
            .opacity(busy ? 0.72 : 1)

            if let transcriptionFailure {
                Text(transcriptionFailure)
                    .font(.subheadline)
                    .foregroundStyle(AppTheme.terracotta)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            processingLog(store.processingEvents[item.id] ?? [], started: started, waitingMessage: waitingMessage)
        }
    }

    private func processingStatus(active: Bool, queued: Bool, failed: Bool, ready: Bool) -> ProcessingStatus {
        if active { return .running }
        if queued { return .queued }
        if failed { return .failed }
        if ready { return .complete }
        return .idle
    }

    private func processingButton(_ title: String, icon: String, status: ProcessingStatus,
                                  action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: icon)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(AppTheme.pine)
                HStack(spacing: 5) {
                    if status == .running {
                        ProgressView().controlSize(.mini).tint(status.color)
                        Text(status.label)
                    } else {
                        Label(status.label, systemImage: status.symbol)
                    }
                }
                .font(.caption)
                .foregroundStyle(status.color)
            }
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(12)
            .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(AppTheme.line, lineWidth: 1) }
            .contentShape(RoundedRectangle(cornerRadius: 14))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(status.label)
    }

    private func processingLog(_ events: [RecordingProcessingEvent], started: Date?,
                               waitingMessage: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("处理状态").font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let started {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("已用时 \(playerTimeText(max(0, context.date.timeIntervalSince(started))))")
                            .font(.caption.monospacedDigit()).foregroundStyle(AppTheme.secondary)
                    }
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let waitingMessage {
                        Text(waitingMessage)
                            .font(.caption).foregroundStyle(AppTheme.secondary)
                    } else if events.isEmpty {
                        Text("重新处理后，进度会显示在这里。")
                            .font(.caption).foregroundStyle(AppTheme.secondary)
                    }
                    ForEach(events.reversed()) { event in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(event.time.formatted(date: .omitted, time: .standard))
                                .font(.caption2.monospacedDigit()).foregroundStyle(AppTheme.secondary)
                            if let elapsed = event.elapsed {
                                Text("\(event.message) 用时 \(playerTimeText(elapsed))")
                            } else {
                                Text(event.message)
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(event.isFailure ? AppTheme.terracotta : AppTheme.ink)
                        .accessibilityElement(children: .combine)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .id(events.first?.id)
        }
        .padding(12)
        .frame(height: 156)
        .background(AppTheme.line.opacity(0.42), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private var currentModelOverview: some View {
        Label(modelRegistry.selected(.recordingTranscription)?.name ?? "Qwen3-ASR", systemImage: modelRegistry.selected(.recordingTranscription)?.execution == .thirdParty ? "cloud" : "iphone")
            .font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.pine)
    }

    private func audioSizeText(for item: VoiceRecording) -> String {
        let sizes = RecordingStorage.audioURLs(for: item).compactMap {
            try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize
        }
        guard sizes.count == item.audioFileNames.count else { return "不可用" }
        return ByteCountFormatter.string(fromByteCount: sizes.reduce(Int64(0)) { $0 + Int64($1) }, countStyle: .file)
    }

    private func timelineLines(for item: VoiceRecording) -> [RecordingTranscriptLine] {
        let lines = transcriptSourceLines(for: item)
        if lines.contains(where: { $0.speakerLabel { String($0) } != nil }) {
            return RecordingSpeakerParagraphs.lines(lines)
        }
        return lines.flatMap { RecordingSentences.lines($0) }
    }

    private func transcriptSourceLines(for item: VoiceRecording) -> [RecordingTranscriptLine] {
        if !item.transcriptLines.isEmpty { return item.transcriptLines }
        guard let speakerTranscript = item.speakerTranscript else {
            guard !item.transcript.isEmpty else { return [] }
            return [RecordingTranscriptLine(id: item.id, start: 0, end: item.duration, speakerID: nil, text: item.transcript)]
        }
        var result: [RecordingTranscriptLine] = []
        for rawLine in speakerTranscript.components(separatedBy: .newlines) {
            guard let close = rawLine.firstIndex(of: "]"), rawLine.first == "[" else { continue }
            let timeText = String(rawLine[rawLine.index(after: rawLine.startIndex)..<close])
            let parts = timeText.split(separator: ":").compactMap { Double($0) }
            guard parts.count >= 2 else { continue }
            let start = parts.count == 2 ? parts[0] * 60 + parts[1] : parts[0] * 3600 + parts[1] * 60 + parts[2]
            let content = rawLine[rawLine.index(after: close)...].trimmingCharacters(in: .whitespaces)
            guard let separator = content.firstIndex(where: { $0 == "：" || $0 == ":" }) else { continue }
            let label = content[..<separator].trimmingCharacters(in: .whitespaces)
            let text = content[content.index(after: separator)...].trimmingCharacters(in: .whitespaces)
            let speakerID = item.speakerProfiles.first(where: { $0.label == label })?.id
                ?? (label.hasPrefix("说话人 ") ? Int(label.dropFirst("说话人 ".count)).flatMap { $0 > 0 ? $0 - 1 : nil } : nil)
            let lineID = UUID(uuidString: String(format: "00000000-0000-0000-%04X-%012llX", result.count & 0xffff, UInt64(max(0, start * 1000))))!
            result.append(RecordingTranscriptLine(id: lineID, start: start, end: start + 2, speakerID: speakerID, text: text))
        }
        for index in result.indices where index + 1 < result.count {
            result[index].end = max(result[index].start + 0.2, result[index + 1].start)
        }
        return result
    }

    private func transcriptLineText(_ line: RecordingTranscriptLine, item: VoiceRecording) -> Text {
        let label = line.speakerLabel { id in
            item.speakerProfiles.first(where: { $0.id == id })?.label ?? "说话人 \(id + 1)"
        }
        return Text(label.map { "\($0)：" } ?? "").foregroundColor(.gray)
            + Text(line.text).foregroundColor(AppTheme.ink)
    }

    private func analysisPanel(_ item: VoiceRecording) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("录音分析").font(.system(size: 20, weight: .semibold, design: .serif)).foregroundStyle(AppTheme.ink)
                    Text("围绕这段录音继续提问")
                        .font(.caption).foregroundStyle(AppTheme.secondary)
                }
                Spacer()
                Button {
                    do {
                        try store.saveAnalysisArchive(for: item, messages: analysisMessages)
                        analysisSaved = true
                    } catch { analysisError = error.localizedDescription }
                } label: {
                    Label(analysisSaved ? "已保存" : "保存此次转写和分析", systemImage: analysisSaved ? "checkmark" : "square.and.arrow.down")
                        .font(.caption.weight(.semibold)).foregroundStyle(analysisSaved ? AppTheme.secondary : AppTheme.pine)
                }
                .disabled(analysisSaved || isAnalyzing || !analysisMessages.contains(where: { $0.role == .assistant && !$0.text.isEmpty }))
            }

            if item.transcriptForAnalysis.isEmpty || item.hasUntranscribedSupplement {
                Text("先完成这条录音及补录的转写，再开始分析。")
                    .font(.subheadline).foregroundStyle(AppTheme.secondary)
            } else if analysisMessages.isEmpty {
                Text("正在准备对话…")
                    .font(.subheadline).foregroundStyle(AppTheme.secondary)
            } else {
                ForEach(analysisMessages) { message in
                    analysisMessageRow(message)
                        .id(message.id)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func analysisMessageRow(_ message: RecordingAnalysisMessage) -> some View {
        HStack {
            if message.role == .user { Spacer(minLength: 36) }
            VStack(alignment: .leading, spacing: 5) {
                Text(message.role == .user ? "你" : "录音助手")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(message.role == .user ? AppTheme.pine : AppTheme.secondary)
                if message.text.isEmpty {
                    Text("正在组织回答…").font(.system(size: 15)).foregroundStyle(AppTheme.secondary)
                } else {
                    ChatMessageContent(text: message.text,
                                       generating: isAnalyzing && message.role == .assistant && analysisMessages.last?.id == message.id)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(message.role == .user ? AppTheme.sage : AppTheme.surface,
                        in: RoundedRectangle(cornerRadius: 17, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 17, style: .continuous)
                    .stroke(message.role == .user ? .clear : AppTheme.line, lineWidth: 1)
            }
            if message.role == .assistant { Spacer(minLength: 36) }
        }
    }

    private func analysisComposer(_ item: VoiceRecording) -> some View {
        HStack(alignment: .bottom, spacing: 10) {
            TextField("继续问这段录音…", text: $analysisDraft, axis: .vertical)
                .lineLimit(1...4)
                .font(.system(size: 15))
                .padding(.horizontal, 13).padding(.vertical, 10)
                .background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                .onSubmit { submitAnalysisDraft(for: item) }
            Button { submitAnalysisDraft(for: item) } label: {
                Image(systemName: "arrow.up")
                    .font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 38, height: 38).background(AppTheme.pine, in: Circle())
            }
            .disabled(isAnalyzing || analysisDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || item.transcriptForAnalysis.isEmpty || item.hasUntranscribedSupplement)
            .opacity(isAnalyzing ? 0.6 : 1)
        }
        .padding(.horizontal, 15).padding(.top, 9).padding(.bottom, 8)
        .background(AppTheme.surface)
        .overlay(alignment: .top) { Rectangle().fill(AppTheme.line).frame(height: 1) }
    }

    private func submitAnalysisDraft(for item: VoiceRecording) {
        let prompt = analysisDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty else { return }
        analysisDraft = ""
        sendAnalysisPrompt(prompt, for: item)
    }

    private func generateInitialAnalysis(for item: VoiceRecording) {
        guard !isAnalyzing else { return }
        let reply = RecordingAnalysisMessage(role: .assistant, text: "")
        analysisMessages = [reply]
        isAnalyzing = true
        Task {
            do {
                let output = try await store.analyze(item, conversation: [], onProgress: { partial in
                    guard let index = analysisMessages.firstIndex(where: { $0.id == reply.id }) else { return }
                    analysisMessages[index].text = partial
                })
                if let index = analysisMessages.firstIndex(where: { $0.id == reply.id }) {
                    analysisMessages[index].text = output
                }
            } catch {
                analysisMessages.removeAll { $0.id == reply.id }
                analysisError = error.localizedDescription
            }
            isAnalyzing = false
        }
    }

    private func sendAnalysisPrompt(_ prompt: String, for item: VoiceRecording) {
        guard !isAnalyzing else { return }
        let userMessage = RecordingAnalysisMessage(role: .user, text: prompt)
        analysisMessages.append(userMessage)
        let requestConversation = analysisMessages
        let reply = RecordingAnalysisMessage(role: .assistant, text: "")
        analysisMessages.append(reply)
        isAnalyzing = true
        analysisSaved = false
        Task {
            do {
                let output = try await store.analyze(item, conversation: requestConversation, onProgress: { partial in
                    guard let index = analysisMessages.firstIndex(where: { $0.id == reply.id }) else { return }
                    analysisMessages[index].text = partial
                })
                if let index = analysisMessages.firstIndex(where: { $0.id == reply.id }) {
                    analysisMessages[index].text = output
                }
            } catch {
                analysisMessages.removeAll { $0.id == reply.id }
                analysisError = error.localizedDescription
            }
            isAnalyzing = false
        }
    }

    private func playbackPanel(_ item: VoiceRecording) -> some View {
        VStack(spacing: 7) {
            HStack(spacing: 14) {
                Button { store.togglePlayback(item) } label: {
                    Image(systemName: store.playbackIsPlaying && store.playingID == item.id ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(AppTheme.pine, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(store.playbackIsPlaying && store.playingID == item.id ? "暂停" : "播放")

                VStack(spacing: 0) {
                    Slider(value: Binding(
                        get: { isScrubbing ? scrubberValue : store.playbackCurrentTime },
                        set: { scrubberValue = $0 }
                    ), in: 0...max(store.playbackDuration, 0.1), onEditingChanged: { editing in
                        isScrubbing = editing
                        if !editing { store.seekPlayback(to: scrubberValue) }
                        else { scrubberValue = store.playbackCurrentTime }
                    })
                    .tint(AppTheme.pine)
                    HStack {
                        Text(playerTimeText(isScrubbing ? scrubberValue : store.playbackCurrentTime))
                        Spacer()
                        Text(playerTimeText(store.playbackDuration))
                    }
                    .font(.caption2.monospacedDigit()).foregroundStyle(AppTheme.secondary)
                }

                Menu {
                    ForEach([0.5, 0.75, 1.0, 1.25, 1.5, 2.0], id: \.self) { rate in
                        Button("\(rate.formatted(.number.precision(.fractionLength(0...2))))×") {
                            store.setPlaybackRate(Float(rate))
                        }
                    }
                } label: {
                    Text("\(store.playbackRate.formatted(.number.precision(.fractionLength(0...2))))×")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(AppTheme.pine)
                        .padding(.horizontal, 9).padding(.vertical, 7)
                        .background(AppTheme.sage, in: Capsule())
                }
                .accessibilityLabel("播放速度")
            }
        }
        .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 7)
        .background(AppTheme.surface)
        .overlay(alignment: .top) { Rectangle().fill(AppTheme.line).frame(height: 1) }
    }

    private func playerTimeText(_ time: TimeInterval) -> String {
        let seconds = max(0, Int(time))
        if seconds >= 3600 { return String(format: "%d:%02d:%02d", seconds / 3600, (seconds / 60) % 60, seconds % 60) }
        return RecordingView.timeText(seconds)
    }
}

private struct RecordingAnalysisArchiveDetail: View {
    let archive: RecordingAnalysisArchive

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    AccentLabel(title: "分析历史")
                    Text(archive.title)
                        .font(.system(size: 25, weight: .semibold, design: .serif)).foregroundStyle(AppTheme.ink)
                    Text("\(archive.recordingCreatedAt.formatted(date: .complete, time: .shortened)) · \(RecordingView.timeText(Int(archive.duration))) · 保存于 \(archive.savedAt.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(AppTheme.secondary)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("转写内容").font(.system(size: 19, weight: .semibold, design: .serif)).foregroundStyle(AppTheme.ink)
                    Text(archive.transcript)
                        .font(.system(size: 15)).foregroundStyle(AppTheme.ink)
                        .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                        .padding(14)
                        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                        .overlay { RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(AppTheme.line, lineWidth: 1) }
                }

                Divider().overlay(AppTheme.line)

                VStack(alignment: .leading, spacing: 12) {
                    Text("分析对话").font(.system(size: 19, weight: .semibold, design: .serif)).foregroundStyle(AppTheme.ink)
                    ForEach(archive.messages) { message in
                        HStack {
                            if message.role == .user { Spacer(minLength: 36) }
                            VStack(alignment: .leading, spacing: 5) {
                                Text(message.role == .user ? "你" : "录音助手")
                                    .font(.caption2.weight(.semibold)).foregroundStyle(AppTheme.secondary)
                                ChatMessageContent(text: message.text)
                            }
                            .padding(13)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(message.role == .user ? AppTheme.sage : AppTheme.surface,
                                        in: RoundedRectangle(cornerRadius: 17, style: .continuous))
                            .overlay { RoundedRectangle(cornerRadius: 17, style: .continuous).stroke(AppTheme.line, lineWidth: message.role == .user ? 0 : 1) }
                            if message.role == .assistant { Spacer(minLength: 36) }
                        }
                    }
                }
            }
            .padding(20).padding(.bottom, 36)
        }
        .background(AppTheme.canvas.ignoresSafeArea())
        .navigationTitle("分析历史")
        .navigationBarTitleDisplayMode(.inline)
    }
}
