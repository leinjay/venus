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
