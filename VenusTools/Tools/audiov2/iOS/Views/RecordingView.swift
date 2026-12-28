import SwiftUI
import UniformTypeIdentifiers

struct RecordingView: View {
    private enum ScrollAnchor: Hashable { case recorder }

    @ObservedObject var store: RecordingStore
    @ObservedObject var tasks: TaskStore
    @EnvironmentObject private var navigation: AppNavigation
    @Environment(\.calendar) private var calendar
    @State private var searchQuery = ""
    @FocusState private var searchFocused: Bool
    @State private var showsSmartSearch = false
    @State private var smartSearchSelection: UUID?
    @State private var smartSearch = SmartSearchConversation(scope: .recordings)
    @State private var revealedRecordingID: UUID?
    @State private var recordingToDelete: VoiceRecording?
    @State private var originFilter: RecordingOrigin?
    @State private var showsAudioImporter = false
    @State private var isImportingAudio = false
    @AppStorage(SyncedPreference.highQuality.rawValue) private var highQuality = false

    private var filteredRecordings: [VoiceRecording] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return store.recordings.filter { item in
            guard originFilter == nil || originFilter == item.origin else { return false }
            guard !query.isEmpty else { return true }
            return item.searchableText.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack(path: $navigation.recordingPath) {
            recordingList
            .background(AppTheme.canvas.ignoresSafeArea())
            .navigationDestination(for: UUID.self) { id in
                RecordingDetailView(store: store, tasks: tasks, recordingID: id)
            }
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .top, spacing: 0) {
                TabHeader(tab: .recordings) {
                    Button { showsAudioImporter = true } label: {
                        if isImportingAudio { ProgressView().frame(width: 44, height: 44) }
                        else { TabActionIcon(symbol: "square.and.arrow.down") }
                    }
                    .accessibilityLabel(isImportingAudio ? "正在导入…" : "导入音频")
                    .disabled(isImportingAudio)
                }
            }
        }
        .fileImporter(isPresented: $showsAudioImporter, allowedContentTypes: [.audio, .mpeg4Audio]) { result in
            switch result {
            case .success(let url):
                isImportingAudio = true
                Task {
                    defer { isImportingAudio = false }
                    if await store.importAudioFile(url) { navigation.showSharedRecordings() }
                }
            case .failure(let error):
                store.errorMessage = "无法打开音频文件：\(error.localizedDescription)"
            }
        }
        .onChange(of: navigation.sharedAudioRequestPending, initial: true) { _, isPending in
            guard isPending else { return }
            searchQuery = ""
            originFilter = .callRecording
            navigation.consumeSharedAudioRequest()
        }
        .sheet(isPresented: $showsSmartSearch, onDismiss: openSmartSearchSelection) {
            SmartSearchSheet(scope: .recordings, conversation: smartSearch, match: { filters, _ in
                try filters.matchRecordings(store.recordings, calendar: calendar)
            }, onOpen: { id in
                smartSearchSelection = id
                showsSmartSearch = false
            })
        }
        .alert("删除这条录音？", isPresented: Binding(
            get: { recordingToDelete != nil }, set: { if !$0 { recordingToDelete = nil } }
        )) {
            if let item = recordingToDelete {
            Button("删除录音", role: .destructive) { store.delete(item); recordingToDelete = nil }
            }
            Button("取消", role: .cancel) { recordingToDelete = nil }
        } message: { Text("本机的音频、转写、分析、成果和生成文件都会删除。") }
        .alert("录音提示", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("好", role: .cancel) { store.errorMessage = nil }
        } message: { Text(store.errorMessage ?? "") }
    }

    private func openSmartSearchSelection() {
        guard let id = smartSearchSelection else { return }
        smartSearchSelection = nil
        if store.recording(id) != nil { navigation.openRecording(id) }
        else { store.errorMessage = "该录音已删除或不存在" }
    }

    private var recordingList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    recorderCard.id(ScrollAnchor.recorder)

                    VStack(alignment: .leading, spacing: 12) {
                        SmartSearchBar(placeholder: "搜索编号、标题、转写、备注", text: $searchQuery, focused: $searchFocused) {
                            smartSearch.seed(with: searchQuery)
                            showsSmartSearch = true
                        }
                        if !store.recordings.isEmpty {
                            Picker("录音来源", selection: $originFilter) {
                                Text("全部").tag(nil as RecordingOrigin?)
                                ForEach(RecordingOrigin.allCases, id: \.self) { origin in
                                    Text(origin.title).tag(Optional(origin))
                                }
                            }
                            .pickerStyle(.segmented)

                            Text("\(filteredRecordings.count) 条录音")
                                .font(.caption).foregroundStyle(AppTheme.secondary)
                                .frame(maxWidth: .infinity, alignment: .trailing)

                            if filteredRecordings.isEmpty {
                                ContentUnavailableView("没有匹配录音", systemImage: "waveform", description: Text("试试其他关键词或过滤条件。"))
                                    .padding(.vertical, 18)
                            } else {
                                LazyVStack(spacing: 12) {
                                    ForEach(filteredRecordings) { item in
                                        RecordingSwipeRow(itemID: item.id, revealedID: $revealedRecordingID,
                                                          canResume: canConfigureRecording,
                                                          onOpen: { navigation.openRecording(item.id) },
                                                          onResume: {
                                                              store.prepareSupplement(for: item.id)
                                                              proxy.scrollTo(ScrollAnchor.recorder, anchor: .top)
                                                          },
                                                          onDelete: { recordingToDelete = item }) {
                                            recordingRow(item)
                                        }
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
                .padding(.top, 10)
                .padding(.bottom, 36)
                .frame(maxWidth: 780)
            }
            .onChange(of: navigation.recordingPath.isEmpty, initial: true) { _, isAtRoot in
                if isAtRoot, store.pendingSupplementForID != nil {
                    proxy.scrollTo(ScrollAnchor.recorder, anchor: .top)
                }
            }
        }
    }

    private var canConfigureRecording: Bool {
        !store.isRecording && !store.isStarting && store.interruptedRecordingID == nil
    }

    private var recorderCard: some View {
        let target = store.supplementTarget
        let status = if store.isRecording { target == nil ? "正在录音" : "正在补录" }
                     else if store.interruptedRecordingID != nil { "等待恢复" }
                     else { target == nil ? "准备就绪" : "准备补录" }
        return VStack(spacing: 18) {
            HStack {
                AccentLabel(title: status, color: store.isRecording ? AppTheme.terracotta : AppTheme.pine)
                Spacer()
                Image(systemName: store.isRecording ? "waveform" : "waveform.badge.mic")
                    .font(.system(size: 20, weight: .medium)).foregroundStyle(AppTheme.pine)
            }

            if let target { RecordingSupplementSummary(item: target) }

            RecordingWaveformView(waveform: store.isRecording ? store.waveform : nil)

            Text(Self.timeText(store.recordingSeconds))
                .font(.system(size: 31, weight: .medium, design: .rounded))
                .monospacedDigit().foregroundStyle(AppTheme.ink)
            Text(store.isRecording
                 ? "录音实时保存，暂停后上传百炼转写"
                 : (store.interruptedRecordingID != nil ? "录音已保存，正在等待麦克风恢复" : "录音本机保存，暂停后上传百炼转写"))
                .font(.caption).foregroundStyle(AppTheme.secondary).multilineTextAlignment(.center)

            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("音频途径")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                    Spacer()
                    Picker("音频途径", selection: $store.captureSource) {
                        ForEach(RecordingCaptureSource.allCases) { source in
                            Label(source.title, systemImage: source.systemImage).tag(source)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(AppTheme.pine)
                    .disabled(!canConfigureRecording)
                }

                if !store.isRecording, let instructions = store.captureSource.instructions {
                    Text(instructions)
                        .font(.caption)
                        .foregroundStyle(AppTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Divider()
                HStack {
                    Text("保存品质")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(AppTheme.ink)
                    Spacer()
                    Picker("保存品质", selection: $highQuality) {
                        ForEach(RecordingCaptureQuality.allCases) { quality in
                            Text(quality.title).tag(quality == .high)
                        }
                    }
                    .pickerStyle(.menu)
                    .tint(AppTheme.pine)
                    .disabled(!canConfigureRecording)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 17))

            Button {
                if store.interruptedRecordingID != nil { store.cancelRecovery() }
                else if store.isRecording { store.stopRecording() }
                else { Task { await store.startRecording() } }
            } label: {
                Label(store.interruptedRecordingID != nil ? "停止等待" : store.isRecording ? "暂停并转写"
                      : (store.isStarting ? "正在准备…" : target != nil ? "开始补录" : "开始录音"),
                      systemImage: store.isRecording ? "pause.fill" : "record.circle")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(maxWidth: .infinity).padding(.vertical, 15)
                    .foregroundStyle(.white)
                    .background(store.isRecording ? AppTheme.terracotta : AppTheme.pine, in: Capsule())
            }
            .disabled(store.isStarting || (!store.isRecording && store.interruptedRecordingID == nil && !store.captureSource.isAvailable))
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
                        Text("分段保存").font(.caption.weight(.semibold)).foregroundStyle(AppTheme.secondary)
                    }
                    Text("已保存 \(store.cachedSeconds) 秒")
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
        let isPlaying = store.nowPlayingRecordingID == item.id && store.playbackIsPlaying
        return HStack(spacing: 12) {
            Group {
                if isPlaying {
                    RecordingPlaybackIndicator(isPlaying: true)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("正在播放")
                } else {
                    Image(systemName: item.origin.symbol)
                        .font(.system(size: 23))
                }
            }
            .foregroundStyle(AppTheme.pine)
            .frame(width: 42, height: 42).background(AppTheme.sage, in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    if let number = item.displayID { TaskNumberLabel(number: number, accessibilityTitle: "录音编号") }
                    Text(item.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(AppTheme.ink).lineLimit(1)
                    Spacer(minLength: 0)
                    RecordingFileSizeBadge(fileNames: item.audioFileNames)
                }
                if store.activeRecordingTargetID == item.id {
                    Label("正在补录", systemImage: "waveform")
                        .font(.caption.weight(.semibold)).foregroundStyle(AppTheme.terracotta)
                        .symbolEffect(.variableColor.iterative)
                }
                Text("\(item.origin.title) · \(item.createdAt.formatted(date: .abbreviated, time: .shortened)) · \(Self.timeText(RecordingTime.wholeSeconds(item.duration)))\(item.supplementalSegments.isEmpty ? "" : " · 补录 \(item.supplementalSegments.count) 段")")
                    .font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(1)
                Text(item.summary.isEmpty ? (item.transcript.isEmpty ? transcriptionPreview(item) : String(item.transcript.prefix(80))) : String(item.summary.prefix(100)))
                    .font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(2)
                if !item.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Label(item.note, systemImage: "note.text")
                        .font(.caption).foregroundStyle(AppTheme.pine).lineLimit(2)
                }
            }
        }
        .padding(13).frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(AppTheme.line, lineWidth: 1) }
    }

    private func transcriptionPreview(_ item: VoiceRecording) -> String {
        if store.workingID == item.id { return store.cloudStage.title }
        if store.transcriptionFailures[item.id] != nil { return "转写待重试" }
        if item.qwenTranscriptionCompleted && !item.qwenTranscriptionPending { return "未识别到语音" }
        return "等待转写"
    }

    static func timeText(_ seconds: Int) -> String {
        String(format: "%02ld:%02ld", seconds / 60, seconds % 60)
    }
}

private struct RecordingSupplementSummary: View {
    let item: VoiceRecording

    var body: some View {
        let preview = item.summary.isEmpty ? item.transcript : item.summary
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: item.origin.symbol)
                .font(.subheadline.weight(.medium)).foregroundStyle(AppTheme.pine)
                .frame(width: 30, height: 30)
                .background(AppTheme.sage, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("补录到").font(.caption).foregroundStyle(AppTheme.secondary)
                HStack(spacing: 6) {
                    if let number = item.displayID { TaskNumberLabel(number: number, accessibilityTitle: "录音编号") }
                    Text(item.title).font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink).lineLimit(2)
                }
                Text("\(item.createdAt.formatted(date: .abbreviated, time: .shortened)) · 已录 \(RecordingView.timeText(RecordingTime.wholeSeconds(item.duration)))")
                    .font(.caption).foregroundStyle(AppTheme.secondary)
                if !preview.isEmpty {
                    Text(String(preview.prefix(100))).font(.caption).foregroundStyle(AppTheme.secondary).lineLimit(2)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

private struct RecordingWaveformView: View {
    let waveform: LiveRecordingWaveform?

    var body: some View {
        let color = AppTheme.pine.opacity(waveform == nil ? 0.48 : 1)
        TimelineView(.animation(minimumInterval: 1.0 / 60, paused: waveform == nil)) { _ in
            let amplitudes = waveform?.amplitudes() ?? []
            Canvas { context, size in
                let center = size.height / 2
                let barCount = LiveRecordingWaveform.columnCount
                let spacing = size.width / CGFloat(barCount)
                let maximumHeight = center - 6
                let bars = Path { path in
                    for index in 0..<barCount {
                        let x = (CGFloat(index) + 0.5) * spacing
                        let peak = amplitudes.isEmpty ? 0 : CGFloat(amplitudes[index])
                        let height = max(1, sqrt(min(1, peak)) * maximumHeight)
                        path.move(to: CGPoint(x: x, y: center - height))
                        path.addLine(to: CGPoint(x: x, y: center + height))
                    }
                }
                context.stroke(bars, with: .color(color), style: StrokeStyle(lineWidth: 1, lineCap: .round))
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: 272)
        .frame(height: 68)
        .background(AppTheme.sage.opacity(0.65), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityHidden(true)
    }
}

private struct RecordingFileSizeBadge: View {
    let fileNames: [String]
    @State private var bytes: Int64?

    var body: some View {
        let size = bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        AccentLabel(title: size ?? "—", color: AppTheme.secondary)
            .fixedSize()
            .accessibilityLabel("文件大小")
            .accessibilityValue(size ?? "未知")
            .task(id: fileNames) {
                let size = await RecordingStorage.audioFileSize(for: fileNames)
                guard !Task.isCancelled else { return }
                bytes = size
            }
    }
}
