import SwiftUI

struct RecordingTranscriptView: View {
    @ObservedObject var store: RecordingStore
    let item: VoiceRecording

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.timeZone) private var timeZone
    @State private var showTimeline = true
    @State private var confirmRetranscription = false
    @State private var isScrubbing = false
    @State private var scrubberValue: TimeInterval = 0
    @State private var sizeText = "—"

    @State private var lines: [RecordingTranscriptLine] = []
    private var isWorking: Bool { store.workingID == item.id }
    private var isQueued: Bool { store.pendingAutomaticProcessingIDs.contains(item.id) }
    private var hasTranscript: Bool { item.qwenTranscriptionCompleted && !item.qwenTranscriptionPending || !item.transcript.isEmpty }
    private var activeLineID: UUID? {
        guard store.playingID == item.id else { return nil }
        return lines.first { store.playbackCurrentTime >= $0.start && store.playbackCurrentTime <= max($0.end, $0.start + 0.15) }?.id
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 15) {
                    overview
                    processingCard
                    if !item.speakerProfiles.isEmpty { speakers }
                    if !item.transcript.isEmpty || !lines.isEmpty { transcript }
                    else if hasTranscript && !item.qwenTranscriptionPending && !isWorking {
                        ContentUnavailableView("未识别到语音", systemImage: "waveform.slash")
                    }
                }
                .padding(18)
            }
            .onChange(of: activeLineID) { _, id in
                guard showTimeline, let id else { return }
                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { proxy.scrollTo(id, anchor: .center) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { playbackPanel(item) }
        }
        .onAppear { store.loadProcessingEvents(for: item.id) }
        .onChange(of: item.transcriptLines.last?.id, initial: true) { _, _ in lines = item.playbackLines }
        .onChange(of: item.transcriptForAnalysis) { _, _ in lines = item.playbackLines }
        .task(id: item.audioFileNames) {
            sizeText = "—"
            let size = await RecordingStorage.audioFileSize(for: item.audioFileNames)
            guard !Task.isCancelled else { return }
            sizeText = size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—"
        }
        .alert("重新转写这条录音？", isPresented: $confirmRetranscription) {
            Button("重新转写") { store.retryTranscript(for: item.id, force: true) }
            Button("取消", role: .cancel) {}
        } message: { Text("将完整音频上传至阿里云百炼。新的转写完成后会替换当前结果。") }
    }

    private var overview: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: item.origin.symbol)
                    .font(.title3.weight(.semibold)).foregroundStyle(AppTheme.pine)
                    .frame(width: 42, height: 42)
                    .background(AppTheme.sage, in: RoundedRectangle(cornerRadius: 14))
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.title).font(.title3.weight(.semibold)).foregroundStyle(AppTheme.ink)
                    Text(item.createdAt.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(AppTheme.secondary)
                }
                Spacer(minLength: 0)
                if hasTranscript && !isWorking && !isQueued && !item.qwenTranscriptionPending {
                    Button { confirmRetranscription = true } label: { Image(systemName: "arrow.clockwise") }
                        .accessibilityLabel("重新转写")
                        .disabled(store.activeRecordingTargetID == item.id)
                }
            }
            if hasTranscript || !lines.isEmpty || item.confirmedTranscribedFileCount > 0 {
                let date = item.transcriptionCachedAt ?? store.processingEvents[item.id]?.last {
                    !$0.isFailure && ($0.message == "转写完成" || $0.message == "本次转写完成，后续补录待处理")
                }?.time
                RecordingCacheStamp(date: date, previousTranscript: item.qwenTranscriptionPending)
            }
            HStack(spacing: 8) {
                metric("时长", value: playerTimeText(item.duration))
                metric("文件大小", value: sizeText)
                metric("来源", value: item.origin.title)
            }
            if !item.note.isEmpty {
                Label(item.note, systemImage: "note.text")
                    .font(.subheadline).foregroundStyle(AppTheme.secondary).textSelection(.enabled)
            }
        }
        .surfaceCard(padding: 16)
        .accessibilityElement(children: .contain)
    }

    private func metric(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption2).foregroundStyle(AppTheme.secondary)
            Text(value).font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(AppTheme.ink)
                .lineLimit(1).minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(9).background(AppTheme.canvas, in: RoundedRectangle(cornerRadius: 11))
        .accessibilityElement(children: .combine)
    }

    private var processingCard: some View {
        let failure = store.transcriptionFailures[item.id]
        let active = isWorking || isQueued
        let finished = !item.qwenTranscriptionPending && hasTranscript
        let title = isWorking ? store.cloudStage.title : isQueued ? "等待转写" : failure != nil ? "转写失败"
            : finished ? "转写完成" : "等待转写"

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                if active {
                    Image(systemName: "waveform")
                        .symbolEffect(.variableColor.iterative, isActive: !reduceMotion)
                } else {
                    Image(systemName: failure != nil ? "exclamationmark.circle" : finished ? "checkmark.circle.fill" : "text.bubble")
                }
                Text(title).font(.headline).contentTransition(.opacity)
                Spacer()
            }
            .foregroundStyle(failure == nil ? AppTheme.pine : AppTheme.terracotta)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: title)

            if active {
                if isWorking, let progress = store.cloudStage.uploadProgress {
                    ProgressView(value: progress).accessibilityLabel("上传进度")
                } else {
                    ProgressView().progressViewStyle(.linear).accessibilityLabel("转写进行中")
                }
            } else if failure != nil || !finished {
                Button(failure == nil ? "上传并转写" : "重试转写") {
                    if item.cloudTranscription == nil, item.confirmedTranscribedFileCount == item.audioFileNames.count {
                        confirmRetranscription = true
                    } else {
                        store.retryTranscript(for: item.id)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.activeRecordingTargetID == item.id || store.interruptedRecordingID == item.id)
            }

            processingLog(store.processingEvents[item.id] ?? [], started: isWorking ? store.processingStartedAt : nil)
        }
        .surfaceCard(padding: 16)
    }

    private func processingLog(_ events: [RecordingProcessingEvent], started: Date?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("处理状态").font(.subheadline.weight(.semibold)).foregroundStyle(AppTheme.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let started {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text("已用时 \(playerTimeText(context.date.timeIntervalSince(started)))")
                            .font(.caption.monospacedDigit()).foregroundStyle(AppTheme.secondary)
                    }
                }
            }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 8) {
                    if events.isEmpty {
                        Text("转写开始后，处理进度和耗时会显示在这里。")
                            .font(.caption).foregroundStyle(AppTheme.secondary)
                    }
                    ForEach(events.reversed()) { event in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(event.time.formatted(date: Calendar.current.isDateInToday(event.time) ? .omitted : .abbreviated,
                                                      time: .standard))
                                .font(.caption2.monospacedDigit()).foregroundStyle(AppTheme.secondary)
                            if let elapsed = event.elapsed {
                                Text("\(event.message) · 用时 \(playerTimeText(elapsed))")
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
            .id(events.last?.id)
        }
        .padding(12)
        .frame(minHeight: 156, idealHeight: 156, maxHeight: 156)
        .background(AppTheme.line.opacity(0.42), in: RoundedRectangle(cornerRadius: 14))
    }

    private var speakers: some View {
        let total = item.speakerProfiles.reduce(0) { $0 + max(0, $1.speechDuration) }
        return VStack(alignment: .leading, spacing: 12) {
            Label("\(item.speakerProfiles.count) 位说话人", systemImage: "person.2")
                .font(.headline).foregroundStyle(AppTheme.ink)
            ForEach(item.speakerProfiles) { profile in
                let duration = profile.speechDuration
                let share = total.isFinite && total > 0 && duration.isFinite ? max(0, duration) / total : 0
                HStack(spacing: 10) {
                    Text(profile.label).font(.caption.weight(.semibold)).foregroundStyle(AppTheme.pine)
                    ProgressView(value: share).tint(AppTheme.pine).accessibilityHidden(true)
                    Text("\(Int((share * 100).rounded()))% · \(playerTimeText(profile.speechDuration))")
                        .font(.caption.monospacedDigit()).foregroundStyle(AppTheme.secondary)
                    if profile.voiceEstimate != .unknown {
                        Text(profile.voiceEstimate.title).font(.caption2).foregroundStyle(AppTheme.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
        .surfaceCard(padding: 16)
    }

    private var transcript: some View {
        let isTimeline = showTimeline && !lines.isEmpty
        return Section {
            if isTimeline {
                ForEach(lines) { line in timelineRow(line) }
            } else {
                fullTranscript
            }
        } header: {
            HStack {
                Text(isTimeline ? "播放时间轴" : "转写全文")
                    .font(isTimeline ? .headline : .system(size: 18, weight: .semibold, design: .serif))
                    .foregroundStyle(AppTheme.ink)
                Spacer()
                if !lines.isEmpty {
                    Button {
                        showTimeline.toggle()
                    } label: {
                        Label(showTimeline ? "查看全文" : "播放时间轴", systemImage: showTimeline ? "text.alignleft" : "waveform.path")
                            .font(.caption.weight(.semibold))
                    }.buttonStyle(.bordered).buttonBorderShape(.capsule)
                }
            }
        }
    }

    private var fullTranscript: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if lines.contains(where: { $0.speakerLabel(name: item.speakerName) != nil }) {
                ForEach(lines) { line in
                    let label = line.speakerLabel(name: item.speakerName).map { "\($0)：" } ?? ""
                    Text("\(Text(label).foregroundColor(.gray))\(line.text)")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                Text(item.transcript.isEmpty ? lines.map(\.text).joined(separator: "\n") : item.transcript)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: 15))
        .foregroundStyle(AppTheme.ink)
        .textSelection(.enabled)
    }

    private func timelineRow(_ line: RecordingTranscriptLine) -> some View {
        let selected = activeLineID == line.id
        return Button {
            store.play(item, from: line.start)
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(playbackDateText(at: line.start))
                        .font(.caption2.monospacedDigit().weight(.semibold)).foregroundStyle(AppTheme.pine)
                        .padding(.vertical, 4).padding(.horizontal, 6)
                        .background(AppTheme.sage, in: RoundedRectangle(cornerRadius: 6))
                    if let name = line.speakerLabel(name: item.speakerName) {
                        Text(name).font(.caption.weight(.semibold)).foregroundStyle(AppTheme.pine)
                    }
                    Text(line.text).font(.subheadline).foregroundStyle(AppTheme.ink)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                GeometryReader { geometry in
                    let width = geometry.size.width
                    let duration = max(store.playingID == item.id ? store.playbackDuration : item.duration, 0.1)
                    let start = max(0, min(width - 3, width * line.start / duration))
                    let length = min(width - start, max(3, width * (line.end - line.start) / duration))
                    ZStack(alignment: .leading) {
                        Capsule().fill(AppTheme.line)
                        Capsule().fill(selected ? AppTheme.terracotta : AppTheme.pine)
                            .frame(width: length).offset(x: start)
                        if store.playingID == item.id {
                            Capsule().fill(AppTheme.terracotta).frame(width: 2, height: 8)
                                .offset(x: min(width - 2, max(0, width * store.playbackCurrentTime / duration)))
                        }
                    }
                }
                .frame(height: 3)
                .accessibilityHidden(true)
            }
            .padding(13)
            .background(selected ? AppTheme.sage.opacity(0.6) : AppTheme.surface, in: RoundedRectangle(cornerRadius: 14))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("从此处播放")
        .id(line.id)
    }

    private func playbackPanel(_ item: VoiceRecording) -> some View {
        let isCurrent = store.playingID == item.id
        let isPlaying = isCurrent && store.playbackIsPlaying
        let duration = isCurrent ? store.playbackDuration : item.duration
        let currentTime = isCurrent ? store.playbackCurrentTime : 0
        let visibleTime = isScrubbing ? scrubberValue : currentTime
        let position = playbackDateText(at: visibleTime)
        let end = playbackDateText(at: duration)

        return VStack(spacing: 7) {
            HStack(spacing: 14) {
                Button { store.togglePlayback(item) } label: {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 42, height: 42)
                        .background(AppTheme.pine, in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isPlaying ? "暂停" : "播放")

                Slider(value: Binding(
                    get: { isScrubbing ? scrubberValue : currentTime },
                    set: { time in
                        if isScrubbing { scrubberValue = time }
                        else { store.seekPlayback(in: item, to: time) }
                    }
                ), in: 0...max(duration, 0.1), onEditingChanged: { editing in
                    isScrubbing = editing
                    if editing { scrubberValue = currentTime }
                    else { store.seekPlayback(in: item, to: scrubberValue) }
                })
                .tint(AppTheme.pine)
                .disabled(duration <= 0 || store.isRecording || store.isStarting)
                .accessibilityLabel("播放进度")
                .accessibilityValue(position)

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
            ViewThatFits(in: .horizontal) {
                HStack {
                    playbackPositionLabel(position)
                    Spacer(minLength: 10)
                    playbackEndLabel(end)
                }
                VStack(alignment: .leading, spacing: 3) {
                    playbackPositionLabel(position)
                    playbackEndLabel(end)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(AppTheme.secondary)
        }
        .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 7)
        .background(AppTheme.surface)
        .overlay(alignment: .top) { Rectangle().fill(AppTheme.line).frame(height: 1) }
    }

    private func playbackPositionLabel(_ text: String) -> some View {
        Text(text).accessibilityLabel("播放位置 \(text)")
    }

    private func playbackEndLabel(_ text: String) -> some View {
        Text(text).accessibilityLabel("录音结束 \(text)")
    }

    private func playbackDateText(at time: TimeInterval) -> String {
        let format = Date.VerbatimFormatStyle(
            format: "\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits)",
            locale: Locale(identifier: "en_US_POSIX"), timeZone: timeZone, calendar: Calendar(identifier: .gregorian)
        )
        return item.playbackDate(at: time).formatted(format)
    }
}

func playerTimeText(_ time: TimeInterval) -> String {
    let seconds = RecordingTime.wholeSeconds(time)
    if seconds >= 3600 { return String(format: "%ld:%02ld:%02ld", seconds / 3600, (seconds / 60) % 60, seconds % 60) }
    return RecordingView.timeText(seconds)
}

extension VoiceRecording {
    var playbackLines: [RecordingTranscriptLine] {
        let lines = sourceTranscriptLines
        if lines.contains(where: { $0.speakerLabel { String($0) } != nil }) {
            return RecordingSpeakerParagraphs.lines(lines)
        }
        return transcriptLines.isEmpty ? lines.flatMap { RecordingSentences.lines($0) } : lines
    }

    var analysisContext: String {
        let lines = sourceTranscriptLines
        guard !lines.isEmpty else { return transcriptForAnalysis }
        return lines.map { line in
            let name = line.speakerLabel { id in
                let label = speakerName(id)
                if let estimate = speakerProfiles.first(where: { $0.id == id })?.voiceEstimate, estimate != .unknown {
                    return "\(label)（\(estimate.title)）"
                }
                return label
            } ?? "未标注说话人"
            let start = String(format: "%.3f", line.start)
            let end = String(format: "%.3f", line.end)
            return "[\(start)–\(end) 秒｜\(name)] \(line.text)"
        }.joined(separator: "\n")
    }

    var canAnalyze: Bool {
        !qwenTranscriptionPending && !hasUntranscribedSupplement && !transcriptForAnalysis.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func speakerName(_ id: Int) -> String {
        speakerProfiles.first(where: { $0.id == id })?.label ?? "说话人 \(RecordingSpeakerProfile.ordinal(id))"
    }

}
