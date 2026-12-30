import Foundation
import Combine
import AVFoundation
import ActivityKit
import UIKit

enum RecordingCaptureSource: CaseIterable, Identifiable, Hashable {
    case microphone
    case devicePlayback
    case allSounds

    var id: Self { self }

    var title: String {
        switch self {
        case .microphone: return "麦克风"
        case .devicePlayback: return "媒体声音"
        case .allSounds: return "全部声音"
        }
    }

    var systemImage: String {
        switch self {
        case .microphone: return "mic"
        case .devicePlayback: return "speaker.wave.2"
        case .allSounds: return "waveform"
        }
    }

    var isAvailable: Bool {
        if self == .microphone { return true }
        #if compiler(>=6.4) && canImport(ScreenCaptureKit)
        if #available(iOS 27, *) { return true }
        #endif
        return false
    }

    var instructions: String? {
        guard isAvailable else { return "采集手机播放的声音需要 iOS 27 或更新版本。" }
        switch self {
        case .microphone: return nil
        case .devicePlayback: return "开始后请确认系统屏幕共享，Venus 会保存系统允许采集的媒体声音。"
        case .allSounds: return "请在系统共享面板中打开麦克风，合并保存手机播放和现场声音。"
        }
    }
}

@MainActor
final class RecordingStore: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var recordings: [VoiceRecording] = []
    @Published private(set) var analysisHistory: [RecordingAnalysisArchive] = []
    @Published private(set) var analysisTemplates = RecordingAnalysisTemplates()
    @Published private(set) var isRecording = false
    @Published private(set) var isStarting = false
    @Published private(set) var recordingSeconds = 0
    private(set) var waveform: LiveRecordingWaveform?
    @Published private(set) var cachedSeconds = 0
    @Published private(set) var playingID: UUID?
    var nowPlayingRecordingID: UUID? { playbackIsPlaying ? playingID : nil }
    @Published private var floatingPlaybackDeadline: ContinuousClock.Instant?
    private var floatingPlaybackExpiry: Task<Void, Never>?
    var floatingPlaybackRecordingID: UUID? {
        if playbackIsPlaying { return playingID }
        guard let floatingPlaybackDeadline, ContinuousClock.now < floatingPlaybackDeadline else { return nil }
        return playingID
    }
    @Published private(set) var playbackIsPlaying = false
    @Published private(set) var playbackCurrentTime: TimeInterval = 0
    @Published private(set) var playbackDuration: TimeInterval = 0
    @Published private(set) var playbackRate: Float = 1
    @Published private(set) var workingID: UUID?
    @Published private(set) var cloudStage = RecordingCloudStage.preparing
    @Published private(set) var processingStartedAt: Date?
    @Published private(set) var processingEvents: [UUID: [RecordingProcessingEvent]] = [:]
    @Published private(set) var pendingAutomaticProcessingIDs: [UUID] = []
    @Published private(set) var transcriptionFailures: [UUID: String] = [:]
    @Published var errorMessage: String?
    @Published var captureSource = RecordingCaptureSource.microphone
    private var captureQuality: RecordingCaptureQuality {
        UserDefaults.standard.bool(forKey: SyncedPreference.highQuality.rawValue) ? .high : .ordinary
    }

    private let engine = AVAudioEngine()
    private var deviceCapture: (any DeviceAudioCapture)?
    private var deviceCaptureShutdown: Task<Void, Never>?
    private var deviceCaptureFailure: Error?
    private var audioFile: RecordingCaptureFile?
    private var recordingQuality = RecordingCaptureQuality.ordinary
    private var recordingActivity: Activity<RecordingActivityAttributes>?
    private var interruptionObserver: NSObjectProtocol?
    @Published private(set) var interruptedRecordingID: UUID?
    private var recoveryTask: Task<Void, Never>?
    private var liveChunkWriter: LiveASRChunkWriter?
    private let playbackSessionOwner = NSObject()
    private var nowPlayingControls: RecordingNowPlaying?
    private var playbackRouteObserver: NSObjectProtocol?
    private var audioPlayer: AVAudioPlayer?
    private struct PlaybackTrack {
        let urls: [URL]
        let durations: [TimeInterval]

        var duration: TimeInterval { durations.reduce(0, +) }

        func position(at time: TimeInterval) -> (index: Int, localTime: TimeInterval) {
            var offset: TimeInterval = 0
            for (index, duration) in durations.enumerated() {
                if time < offset + duration || index == durations.count - 1 {
                    return (index, time - offset)
                }
                offset += duration
            }
            return (0, 0)
        }
    }
    private var playbackTrack: PlaybackTrack?
    private var playbackIndex = 0
    private var playbackTimer: Task<Void, Never>?
    private var recordingTimer: Task<Void, Never>?
    private var recordingID: UUID?
    private var recordingTargetID: UUID?
    private var recordingStartedAt: Date?
    private var tapInstalled = false
    private var token = UUID()
    private var writable = true
    private var analysisHistoryWritable = true
    private var analysisTemplatesWritable = true
    private var watchImportObserver: NSObjectProtocol?
    private var isImportingSharedAudio = false
    private var automaticProcessingTask: Task<Void, Never>?
    private var request: Task<Void, Never>?

    @Published private(set) var pendingSupplementForID: UUID?

    var supplementTarget: VoiceRecording? {
        (recordingTargetID ?? interruptedRecordingID ?? pendingSupplementForID).flatMap { recording($0) }
    }

    var activeRecordingTargetID: UUID? { isRecording ? recordingTargetID : nil }
    func canUseTranscription(for item: VoiceRecording) -> Bool {
        item.canAnalyze && item.cloudTranscription == nil &&
            workingID != item.id && !pendingAutomaticProcessingIDs.contains(item.id) &&
            activeRecordingTargetID != item.id && interruptedRecordingID != item.id &&
            transcriptionFailures[item.id] == nil
    }

    var watchRecordingTargets: [WatchRecordingTarget] {
        recordings.prefix(40).map { WatchRecordingTarget(id: $0.id, title: $0.title, createdAt: $0.createdAt, duration: $0.duration) }
    }

    override init() {
        super.init()
        // A prior process may have been terminated while recording; its activity must not linger.
        let previousActivities = Activity<RecordingActivityAttributes>.activities
        Task {
            for activity in previousActivities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        interruptionObserver = NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] notification in
            guard let raw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            Task { @MainActor in
                guard let self else { return }
                if type == .began, self.isRecording {
                    if self.deviceCapture != nil {
                        self.stopRecording()
                        if self.errorMessage == nil {
                            self.errorMessage = "系统已中断录音，已保存此前的音频。"
                        }
                    } else {
                        self.beginRecovery()
                    }
                } else if type == .began, self.playbackIsPlaying {
                    self.pausePlayback()
                } else if type == .ended, self.interruptedRecordingID != nil {
                    self.scheduleRecovery()
                }
            }
        }
        playbackRouteObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: AVAudioSession.sharedInstance(), queue: .main
        ) { [weak self] notification in
            guard let reason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  reason == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor in
                if let self, self.playbackIsPlaying { self.pausePlayback() }
            }
        }
        do {
            try RecordingStorage.prepare()
            if FileManager.default.fileExists(atPath: RecordingStorage.catalogURL.path) {
                var loaded = try JSONDecoder().decode(VoiceRecordingCatalog.self, from: Data(contentsOf: RecordingStorage.catalogURL))
                guard loaded.schema == 1 else { throw ModelFailure("录音库版本不兼容，原文件已保留") }
                let assignedIDs = loaded.assignDisplayIDs()
                recordings = loaded.recordings.sorted { $0.createdAt > $1.createdAt }
                if assignedIDs {
                    do { try persist() }
                    catch { errorMessage = "录音目录更新失败：\(error.localizedDescription)" }
                }
            }
            if FileManager.default.fileExists(atPath: RecordingStorage.analysisHistoryURL.path) {
                do {
                    let archives = try JSONDecoder().decode([RecordingAnalysisArchive].self, from: Data(contentsOf: RecordingStorage.analysisHistoryURL))
                    analysisHistory = RecordingAnalysisArchive.latest(archives)
                } catch {
                    analysisHistoryWritable = false
                    errorMessage = "分析缓存暂时无法读取：\(error.localizedDescription)"
                }
            }
            let templatesURL = RecordingStorage.analysisTemplatesURL
            if FileManager.default.fileExists(atPath: templatesURL.path) {
                do {
                    analysisTemplates = try JSONDecoder().decode(RecordingAnalysisTemplates.self, from: Data(contentsOf: templatesURL))
                } catch {
                    analysisTemplatesWritable = false
                    errorMessage = "分析模板暂时无法读取：\(error.localizedDescription)"
                }
            }
            removeSavedRecordingChunks()
            scheduleAutomaticProcessing(for: recordings.filter { $0.cloudTranscription != nil }.map(\.id))
            importIncoming()
            watchImportObserver = NotificationCenter.default.addObserver(forName: .watchRecordingArrived, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.importIncoming() }
            }
        } catch {
            writable = false
            errorMessage = "录音库暂时无法读取：\(error.localizedDescription)"
        }
    }

    func prepareSupplement(for id: UUID) {
        guard !isRecording, !isStarting, recording(id) != nil else { return }
        pendingSupplementForID = id
    }

    func cancelSupplement() {
        guard !isRecording, !isStarting else { return }
        pendingSupplementForID = nil
    }

    func startRecording(supplementing targetID: UUID? = nil) async {
        await startRecording(supplementing: targetID, recovering: false, continuingDeviceCapture: false, quality: captureQuality)
    }

    private func startRecording(supplementing targetID: UUID?, recovering: Bool, continuingDeviceCapture: Bool,
                                quality: RecordingCaptureQuality) async {
        guard !isRecording, !isStarting else { errorMessage = "请先暂停当前录音。"; return }
        if !recovering { cancelRecovery() }
        guard writable else { errorMessage = "录音库不可写，请检查设备存储空间。"; return }
        let source = captureSource
        guard source.isAvailable else { errorMessage = source.instructions; return }
        let supplementID = targetID ?? pendingSupplementForID
        if let supplementID, recording(supplementID) == nil {
            pendingSupplementForID = nil
            errorMessage = "要补录的原录音已不存在，请返回录音列表重新选择。"
            return
        }
        if playingID != nil { finishPlayback() }
        recordingTargetID = supplementID
        isStarting = true
        errorMessage = nil
        defer {
            if !isRecording { recordingTargetID = nil }
            isStarting = false
        }
        if let deviceCaptureShutdown {
            await deviceCaptureShutdown.value
            self.deviceCaptureShutdown = nil
        }
        if !continuingDeviceCapture, source != .devicePlayback {
            let microphoneAllowed = await withCheckedContinuation { continuation in
                AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) }
            }
            guard !Task.isCancelled, !recovering || interruptedRecordingID == targetID else { return }
            guard microphoneAllowed else {
                errorMessage = "请在 iPhone 设置中允许 Venus 使用麦克风。"
                return
            }
        }

        let id = UUID()
        let currentToken = UUID()
        let fileURL = RecordingStorage.audioDirectory.appendingPathComponent(quality.fileName(for: id))
        let elapsedBase = supplementID.flatMap { recording($0)?.duration } ?? 0
        do {
            if source == .microphone {
                try AudioSessionAccess.activate(for: self, category: .playAndRecord, mode: .measurement, options: [.duckOthers, .defaultToSpeaker])
                let input = engine.inputNode
                let format = try AudioSessionAccess.microphoneFormat(for: input)
                let receive = try recordingReceiver(id: id, token: currentToken, url: fileURL, format: format,
                                                    quality: quality, elapsedBase: elapsedBase)
                input.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in receive(buffer) }
                tapInstalled = true
                engine.prepare()
                try engine.start()
            } else {
                #if compiler(>=6.4) && canImport(ScreenCaptureKit)
                if #available(iOS 27, *) {
                    if continuingDeviceCapture, let deviceCapture {
                        if let deviceCaptureFailure { throw deviceCaptureFailure }
                        let receive = try recordingReceiver(id: id, token: currentToken, url: fileURL,
                                                            format: deviceCapture.format, quality: quality, elapsedBase: elapsedBase)
                        deviceCapture.replaceReceiver(receive)
                    } else {
                        let includingMicrophone = source == .allSounds
                        if includingMicrophone {
                            try AudioSessionAccess.activate(for: self, category: .playAndRecord, mode: .default,
                                                            options: [.mixWithOthers, .defaultToSpeaker])
                        }
                        let captureID = UUID()
                        let capture = ScreenRecordingAudio(id: captureID) { [weak self] error in
                            Task { @MainActor [weak self] in self?.handleDeviceCaptureStop(error, captureID: captureID) }
                        }
                        deviceCapture = capture
                        deviceCaptureFailure = nil
                        let receive = try recordingReceiver(id: id, token: currentToken, url: fileURL,
                                                            format: capture.format, quality: quality, elapsedBase: elapsedBase)
                        try await capture.start(includingMicrophone: includingMicrophone, receive: receive)
                        if let deviceCaptureFailure { throw deviceCaptureFailure }
                    }
                } else {
                    throw ModelFailure(source.instructions ?? "系统音频采集暂不可用。")
                }
                #else
                throw ModelFailure(source.instructions ?? "系统音频采集暂不可用。")
                #endif
            }
            try Task.checkCancellation()
            let segmentStartedAt = Date.now
            recordingStartedAt = segmentStartedAt
            recordingQuality = quality
            pendingSupplementForID = nil
            isRecording = true
            if recovering { interruptedRecordingID = nil; recoveryTask = nil }
            updateRecordingActivity(startedAt: segmentStartedAt.addingTimeInterval(-elapsedBase))
            let captureStartedAt = ContinuousClock.now
            recordingTimer = Task { [weak self] in
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) } catch { return }
                    guard let self, self.token == currentToken else { return }
                    if self.deviceCapture == nil && !self.engine.isRunning {
                        self.beginRecovery()
                        return
                    }
                    let segmentSeconds = captureStartedAt.duration(to: .now).components.seconds
                    self.recordingSeconds = RecordingTime.wholeSeconds(elapsedBase + Double(segmentSeconds))
                    if segmentSeconds >= 300, let id = self.recordingTargetID ?? self.recordingID {
                        let continuing = self.deviceCapture != nil
                        self.stopRecording(submit: false, keepingDeviceCapture: continuing, keepingActivity: true)
                        let target = self.recording(id) != nil ? id : nil
                        Task { @MainActor in
                            await self.startRecording(supplementing: target, recovering: false,
                                                      continuingDeviceCapture: continuing, quality: quality)
                            if !self.isRecording {
                                self.endRecordingActivity()
                                if self.errorMessage == nil { self.errorMessage = "录音已保存，请在录音列表左滑继续。" }
                            }
                        }
                        return
                    }
                }
            }
        } catch {
            stopCapture()
            try? FileManager.default.removeItem(at: fileURL)
            try? FileManager.default.removeItem(at: Self.liveCacheDirectory(for: id))
            if !(error is CancellationError) { errorMessage = error.localizedDescription }
            if continuingDeviceCapture, let supplementID { retryTranscript(for: supplementID) }
        }
    }

    private func recordingReceiver(id: UUID, token currentToken: UUID, url: URL, format: AVAudioFormat,
                                   quality: RecordingCaptureQuality,
                                   elapsedBase: TimeInterval) throws -> @Sendable (AVAudioPCMBuffer) -> Void {
        let output = try RecordingCaptureFile(url: url, format: format, quality: quality)
        let chunkWriter = try? LiveASRChunkWriter(directory: Self.liveCacheDirectory(for: id), format: format) { [weak self] timing in
            Task { @MainActor in
                guard let self, self.recordingID == id else { return }
                self.cachedSeconds = RecordingTime.wholeSeconds(elapsedBase + timing.end)
            }
        }
        liveChunkWriter = chunkWriter
        token = currentToken
        recordingID = id
        recordingSeconds = RecordingTime.wholeSeconds(elapsedBase)
        cachedSeconds = recordingSeconds
        let waveform = LiveRecordingWaveform(sampleRate: format.sampleRate)
        self.waveform = waveform
        audioFile = output
        return { [weak self] buffer in
            guard buffer.frameLength > 0 else { return }
            do {
                try output.write(from: buffer)
            } catch {
                let message = "录音写入失败，已保存此前的内容：\(error.localizedDescription)"
                Task { @MainActor in
                    guard let self, self.token == currentToken else { return }
                    if self.isRecording {
                        self.stopRecording()
                        self.errorMessage = message
                    } else {
                        self.deviceCaptureFailure = ModelFailure(message)
                    }
                }
                return
            }
            waveform.append(buffer)
            let level = AudioLevel.measure(buffer)
            do { try chunkWriter?.write(buffer, level: level, retained: LiveASRChunkWriter.copy(buffer)) }
            catch { chunkWriter?.invalidate() }
        }
    }

    private func handleDeviceCaptureStop(_ error: Error, captureID: UUID) {
        guard deviceCapture?.id == captureID else { return }
        guard isRecording else { deviceCaptureFailure = error; return }
        stopRecording()
        if errorMessage == nil { errorMessage = "系统已停止采集，已保存此前的音频。\(error.localizedDescription)" }
    }

    private func beginRecovery() {
        guard isRecording, let id = recordingTargetID ?? recordingID else { return }
        stopRecording(submit: false)
        interruptedRecordingID = id
        scheduleRecovery()
    }

    private func scheduleRecovery() {
        guard interruptedRecordingID != nil else { return }
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let id = self.interruptedRecordingID else { return }
                if !self.isStarting && !self.isRecording {
                    await self.startRecording(supplementing: id, recovering: true, continuingDeviceCapture: false,
                                              quality: self.recordingQuality)
                    if self.isRecording { return }
                    self.errorMessage = nil
                }
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
            }
        }
    }

    func cancelRecovery() {
        recoveryTask?.cancel()
        recoveryTask = nil
        let id = interruptedRecordingID
        interruptedRecordingID = nil
        if let id { retryTranscript(for: id) }
    }

    func stopRecording(submit: Bool = true) {
        stopRecording(submit: submit, keepingDeviceCapture: false)
    }

    private func updateRecordingActivity(startedAt: Date) {
        let state = RecordingActivityAttributes.ContentState(startedAt: startedAt)
        let content = ActivityContent(state: state, staleDate: nil)
        if let recordingActivity {
            Task { await recordingActivity.update(content) }
        } else if ActivityAuthorizationInfo().areActivitiesEnabled {
            recordingActivity = try? Activity.request(attributes: RecordingActivityAttributes(), content: content, pushType: nil)
        }
    }

    private func endRecordingActivity() {
        guard let activity = recordingActivity else { return }
        recordingActivity = nil
        Task { await activity.end(nil, dismissalPolicy: .immediate) }
    }

    private func stopRecording(submit: Bool, keepingDeviceCapture: Bool, keepingActivity: Bool = false) {
        guard isRecording, let id = recordingID else { return }
        let fileName = recordingQuality.fileName(for: id)
        endAudioInput(keepingDeviceCapture: keepingDeviceCapture)
        let duration = audioFile?.finish() ?? 0
        try? liveChunkWriter?.finish()
        liveChunkWriter = nil
        audioFile = nil
        isRecording = false
        recordingSeconds = 0
        cachedSeconds = 0
        if !keepingActivity { endRecordingActivity() }
        waveform = nil
        recordingID = nil
        let supplementID = recordingTargetID
        recordingTargetID = nil
        recordingTimer?.cancel()
        recordingTimer = nil
        token = UUID()
        if !keepingDeviceCapture { AudioSessionAccess.deactivate(for: self) }

        let createdAt = recordingStartedAt ?? .now
        recordingStartedAt = nil
        guard duration.isFinite, duration > 0 else {
            try? FileManager.default.removeItem(at: RecordingStorage.audioDirectory.appendingPathComponent(fileName))
            try? FileManager.default.removeItem(at: Self.liveCacheDirectory(for: id))
            if submit, let supplementID { retryTranscript(for: supplementID) }
            if submit && supplementID == nil { errorMessage = "录音太短，未收到可保存的音频。" }
            return
        }
        let title = "录音 · " + createdAt.formatted(date: .abbreviated, time: .shortened)
        let transcript = ""
        var item = VoiceRecording(id: id, title: title, createdAt: createdAt, duration: duration, audioFileName: fileName,
                                  transcript: transcript, summary: "", origin: .iPhone, supplementForID: supplementID)
        item.qwenTranscriptionPending = true
        if submit { Self.requestTranscription(for: &item) }
        try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: RecordingStorage.audioURL(for: item).path)
        if let supplementID, let index = recordings.firstIndex(where: { $0.id == supplementID }) {
            var parent = recordings[index]
            Self.appendSupplement(item, to: &parent)
            if submit { Self.requestTranscription(for: &parent) }
            recordings[index] = parent
        } else {
            var standalone = item
            if supplementID != nil {
                standalone.supplementForID = nil
                standalone.title = "补录原条目不存在 · " + standalone.title
            }
            recordings.insert(standalone, at: 0)
        }
        do {
            try persist()
            // The catalog now points to the closed original. Cloud jobs read
            // that file directly, so its rolling capture copy can be discarded.
            removeRecordingChunks(for: RecordingStorage.audioURL(for: item), id: id)
        } catch { errorMessage = error.localizedDescription }
        if submit, let target = recording(supplementID ?? id) ?? recording(id) {
            scheduleAutomaticProcessing(for: [target.id])
        }
    }

    private func endAudioInput(keepingDeviceCapture: Bool) {
        if tapInstalled {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
        if let deviceCapture {
            deviceCapture.finishReceiving()
            if !keepingDeviceCapture {
                self.deviceCapture = nil
                self.deviceCaptureFailure = nil
                deviceCaptureShutdown = Task { await deviceCapture.stop() }
            }
        }
    }

    private func stopCapture() {
        endAudioInput(keepingDeviceCapture: false)
        liveChunkWriter = nil
        _ = audioFile?.finish()
        audioFile = nil
        isRecording = false
        token = UUID()
        recordingSeconds = 0
        cachedSeconds = 0
        waveform = nil
        recordingID = nil
        recordingTargetID = nil
        recordingStartedAt = nil
        recordingTimer?.cancel()
        recordingTimer = nil
        AudioSessionAccess.deactivate(for: self)
    }

    func importSharedAudio() async -> Bool {
        guard writable, !isImportingSharedAudio else { return false }
        isImportingSharedAudio = true
        defer { isImportingSharedAudio = false }

        var didImportAudio = false
        let batches: [URL]
        do {
            batches = try SharedAudioInbox.pendingBatches()
        } catch {
            errorMessage = "共享音频导入未完成：\(error.localizedDescription)"
            return false
        }

        let audioDirectory = RecordingStorage.audioDirectory
        for batch in batches {
            do {
                let existingIDs = Set(recordings.map(\.id))
                let items = try await Task.detached(priority: .utility) {
                    try SharedAudioInbox.stageForImport(batch, in: audioDirectory, excluding: existingIDs)
                }.value
                if !items.isEmpty {
                    try saveImportedAudio(items)
                    didImportAudio = true
                }
                SharedAudioInbox.discardBatch(batch)
            } catch {
                errorMessage = "共享音频导入未完成：\(error.localizedDescription)"
            }
        }
        return didImportAudio
    }

    func importAudioFile(_ url: URL) async -> Bool {
        guard writable else {
            errorMessage = "现有录音目录无法写入。"
            return false
        }
        let audioDirectory = RecordingStorage.audioDirectory
        do {
            let item = try await Task.detached(priority: .utility) {
                try SharedAudioInbox.importAudioFile(url, into: audioDirectory)
            }.value
            do {
                try saveImportedAudio([item])
            } catch {
                try? FileManager.default.removeItem(at: audioDirectory.appendingPathComponent(item.audioFileName))
                throw error
            }
            return true
        } catch {
            errorMessage = "音频导入失败：\(error.localizedDescription)"
            return false
        }
    }

    private func saveImportedAudio(_ items: [SharedAudioInbox.Item]) throws {
        let previous = recordings
        recordings.append(contentsOf: items.map { item in
            VoiceRecording(id: item.id, title: item.title, createdAt: item.createdAt,
                           duration: item.duration, audioFileName: item.audioFileName,
                           transcript: "", summary: "", origin: .callRecording,
                           qwenTranscriptionPending: true)
        })
        recordings.sort { $0.createdAt > $1.createdAt }
        do {
            try persist()
        } catch {
            recordings = previous
            throw error
        }
    }

    func importIncoming() {
        guard writable else { return }
        do {
            try RecordingStorage.prepare()
            let sidecars = try FileManager.default.contentsOfDirectory(at: RecordingStorage.incomingDirectory, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension.lowercased() == "json" }
            var changed = false
            var changedRecordingIDs = Set<UUID>()
            var imported: [(sidecar: URL, source: URL)] = []
            for sidecar in sidecars {
                guard let item = try? JSONDecoder().decode(VoiceRecording.self, from: Data(contentsOf: sidecar)) else { continue }
                let source = RecordingStorage.incomingDirectory.appendingPathComponent(item.audioFileName)
                let destination = RecordingStorage.audioURL(for: item)
                if FileManager.default.fileExists(atPath: source.path), !FileManager.default.fileExists(atPath: destination.path) {
                    try FileManager.default.moveItem(at: source, to: destination)
                }
                guard FileManager.default.fileExists(atPath: destination.path) else { continue }
                try? FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: destination.path)

                if let parentID = item.supplementForID {
                    if let parentIndex = recordings.firstIndex(where: { $0.id == parentID }) {
                        if !recordings[parentIndex].supplementalSegments.contains(where: { $0.id == item.id }) {
                            var parent = recordings[parentIndex]
                            Self.appendSupplement(item, to: &parent)
                            recordings[parentIndex] = parent
                            changedRecordingIDs.insert(parent.id)
                            changed = true
                        }
                    } else if !recordings.contains(where: { $0.id == item.id }) {
                        var standalone = item
                        standalone.supplementForID = nil
                        standalone.title = "补录原条目不存在 · " + standalone.title
                        recordings.append(standalone)
                        changedRecordingIDs.insert(standalone.id)
                        changed = true
                    }
                } else if !recordings.contains(where: { $0.id == item.id }) {
                    recordings.append(item)
                    changedRecordingIDs.insert(item.id)
                    changed = true
                }
                imported.append((sidecar, source))
            }
            recordings.sort { $0.createdAt > $1.createdAt }
            for index in recordings.indices where changedRecordingIDs.contains(recordings[index].id) {
                recordings[index].qwenTranscriptionPending = true
                Self.requestTranscription(for: &recordings[index])
            }
            if changed { try persist() }
            if changed { scheduleAutomaticProcessing(for: Array(changedRecordingIDs)) }
            for item in imported {
                if FileManager.default.fileExists(atPath: item.source.path) { try? FileManager.default.removeItem(at: item.source) }
                try? FileManager.default.removeItem(at: item.sidecar)
            }
        } catch { errorMessage = "手表录音导入未完成：\(error.localizedDescription)" }
    }

    private static var liveCacheRoot: URL { RecordingStorage.root.appendingPathComponent("LiveASRv2", isDirectory: true) }
    private static func liveCacheDirectory(for id: UUID) -> URL { liveCacheRoot.appendingPathComponent(id.uuidString, isDirectory: true) }
    private static var legacyCacheRoot: URL { RecordingStorage.root.appendingPathComponent("LiveASR", isDirectory: true) }

    private func removeSavedRecordingChunks() {
        let originals = Dictionary(recordings.flatMap { RecordingStorage.audioURLs(for: $0) }.compactMap { url in
            RecordingStorage.recordingID(forAudioFileName: url.lastPathComponent).map { ($0, url) }
        }, uniquingKeysWith: { first, _ in first })
        for root in [Self.liveCacheRoot, Self.legacyCacheRoot] {
            let directories = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            for directory in directories {
                guard let id = UUID(uuidString: directory.lastPathComponent), let original = originals[id] else { continue }
                removeRecordingChunks(for: original, at: directory)
            }
        }
    }

    private func removeRecordingChunks(for original: URL, id: UUID) {
        removeRecordingChunks(for: original, at: Self.liveCacheDirectory(for: id))
    }

    private func removeRecordingChunks(for original: URL, at directory: URL) {
        guard FileManager.default.fileExists(atPath: directory.path),
              let file = try? AVAudioFile(forReading: original), file.length > 0 else { return }
        try? FileManager.default.removeItem(at: directory)
    }

    func retryTranscript(for id: UUID, force: Bool = false) {
        guard writable, activeRecordingTargetID != id, interruptedRecordingID != id,
              !pendingAutomaticProcessingIDs.contains(id), workingID != id,
              let index = recordings.firstIndex(where: { $0.id == id }) else { return }
        let previous = recordings[index]
        if !force, previous.cloudTranscription == nil, previous.confirmedTranscribedFileCount == previous.audioFileNames.count {
            return
        }
        Self.requestTranscription(for: &recordings[index], forceFull: force)
        do {
            try persist()
            scheduleAutomaticProcessing(for: [id])
        } catch {
            recordings[index] = previous
            transcriptionFailures[id] = error.localizedDescription
            recordProcessingEvent(id, "转写失败：\(error.localizedDescription)", elapsed: 0, isFailure: true)
        }
    }

    private static func appendSupplement(_ segment: VoiceRecording, to parent: inout VoiceRecording) {
        parent.transcribedFileCount = parent.confirmedTranscribedFileCount
        // Jobs submitted before input layouts were saved only cover the files
        // present at submission. Record their boundary before adding any files.
        if let job = parent.cloudTranscription, job.taskID != nil, job.input == nil {
            let sources = catalogSources(for: parent)
            let layout = SpeakerSampleFusion.Layout(contentDuration: parent.duration, references: [])
            parent.cloudTranscription?.input = RecordingCloudInput(start: 0, sources: sources, layout: layout)
        }
        // Append in playback order so earlier timestamps and sample ranges stay valid.
        parent.supplementalSegments.append(.init(id: segment.id, audioFileName: segment.audioFileName, duration: segment.duration,
                                                 transcript: segment.transcript, origin: segment.origin, createdAt: segment.createdAt))
        parent.duration += segment.duration
        parent.qwenTranscriptionPending = true
        parent.summary = ""
    }

    private static func catalogSources(for item: VoiceRecording) -> [SpeakerSampleFusion.Source] {
        let baseDuration = max(0, item.duration - item.supplementalSegments.reduce(0) { $0 + $1.duration })
        var offset: TimeInterval = 0
        let durations = [baseDuration] + item.supplementalSegments.map(\.duration)
        return zip(item.audioFileNames, durations).map { name, duration in
            defer { offset += duration }
            return .init(fileName: name, start: offset, duration: duration)
        }
    }

    private static func requestTranscription(for item: inout VoiceRecording, forceFull: Bool = false) {
        if forceFull || item.cloudTranscription == nil {
            item.cloudTranscription = RecordingCloudJob(forceFull: forceFull ? true : nil)
        }
        let count = item.audioFileNames.count
        item.cloudTranscription?.requestedFileCount = count
    }

    private func scheduleAutomaticProcessing(for ids: [UUID]) {
        for id in ids where workingID != id && !pendingAutomaticProcessingIDs.contains(id) {
            transcriptionFailures[id] = nil
            pendingAutomaticProcessingIDs.append(id)
            if recording(id)?.cloudTranscription?.taskID == nil {
                recordProcessingEvent(id, "已加入转写队列")
            }
        }
        guard !pendingAutomaticProcessingIDs.isEmpty, automaticProcessingTask == nil else { return }
        automaticProcessingTask = Task { [weak self] in
            guard let self else { return }
            while let id = self.pendingAutomaticProcessingIDs.first {
                self.pendingAutomaticProcessingIDs.removeFirst()
                guard let item = self.recording(id), let job = item.cloudTranscription else { continue }
                let task = Task { await self.transcribe(item, job: job) }
                self.request = task
                await task.value
                self.request = nil
                if let next = self.recording(id)?.cloudTranscription, next.id != job.id, self.transcriptionFailures[id] == nil {
                    self.scheduleAutomaticProcessing(for: [id])
                }
            }
            self.automaticProcessingTask = nil
        }
    }

    private func transcribe(_ item: VoiceRecording, job: RecordingCloudJob) async {
        workingID = item.id
        cloudStage = job.taskID == nil ? .preparing : .queued
        let started = Date()
        processingStartedAt = started
        recordProcessingEvent(item.id, job.taskID == nil ? cloudStage.title : "继续查询百炼转写", at: started)
        defer {
            workingID = nil
            processingStartedAt = nil
        }
        let directory = AppCacheMaintenance.uploadDirectory(for: job.id)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stage: @Sendable (RecordingCloudStage) -> Void = { [weak self] value in
            Task { @MainActor in
                guard let self, self.workingID == item.id, self.recording(item.id)?.cloudTranscription?.id == job.id else { return }
                self.updateCloudStage(value, for: item.id)
            }
        }
        do {
            let service = try AliyunRecordingTranscription()
            defer { service.close() }
            let taskID: String
            let submittedAt: Date
            let input: RecordingCloudInput?
            let count = min(item.audioFileNames.count, job.requestedFileCount ?? item.audioFileNames.count)
            let prefixCount = job.forceFull == true ? 0 : min(count, item.confirmedTranscribedFileCount)
            if let existing = job.taskID, let date = job.submittedAt {
                taskID = existing
                submittedAt = date
                input = job.input
            } else {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
                let audio = directory.appendingPathComponent("\(job.id).m4a")
                let sources = Array(RecordingStorage.audioURLs(for: item).prefix(count))
                let previousLines = prefixCount == 0 ? [] : item.sourceTranscriptLines
                let samples = item.speakerSamples
                let prepare = Task.detached(priority: .utility) {
                    try RecordingUploadAudio.prepare(from: sources, skipping: prefixCount,
                                                     previousLines: previousLines, samples: samples, at: audio)
                }
                let prepared = try await withTaskCancellationHandler { try await prepare.value } onCancel: { prepare.cancel() }

                taskID = try await service.submit(audio: audio, stage: stage)
                submittedAt = .now
                input = prepared
                try updateRecording(item.id, for: job.id, notifyRemote: false) {
                    $0.cloudTranscription?.taskID = taskID
                    $0.cloudTranscription?.submittedAt = submittedAt
                    $0.cloudTranscription?.input = prepared
                }
                try? FileManager.default.removeItem(at: directory)
            }

            let completedCount = input?.sources.count ?? count
            let start = input?.start ?? 0
            let layout = input?.layout ?? .init(contentDuration: item.duration, references: [])
            let previousLines = item.sourceTranscriptLines.compactMap { old -> RecordingTranscriptLine? in
                guard old.start < start else { return nil }
                var line = old
                line.end = min(line.end, start)
                return line
            }
            let previousProfiles = start > 0 ? item.speakerProfiles : []
            let knownIDs = Set(previousProfiles.map(\.id) + previousLines.flatMap {
                [$0.speakerID].compactMap { $0 } + ($0.candidateSpeakerIDs ?? []) + ($0.simultaneousSpeakerIDs ?? [])
            })
            let result = try await service.result(for: taskID, submittedAt: submittedAt, stage: stage)
                .transcript(layout: layout, existingSpeakerIDs: knownIDs)
            try Task.checkCancellation()
            updateCloudStage(.saving, for: item.id)
            let lines = previousLines + result.lines.map { value in
                var line = value
                line.start += start
                line.end += start
                return line
            }
            let transcript = Self.appending(result.text, to: start > 0 ? item.transcript : "")
            var durations: [Int: TimeInterval] = [:]
            for line in lines {
                if let id = line.speakerID { durations[id, default: 0] += line.end - line.start }
            }
            let estimates = Dictionary(previousProfiles.map { ($0.id, $0.voiceEstimate) }, uniquingKeysWith: { first, _ in first })
            let speakers = durations.keys.sorted().map {
                RecordingSpeakerProfile(id: $0, speechDuration: durations[$0] ?? 0, voiceEstimate: estimates[$0] ?? .unknown)
            }
            let sources = input?.sources ?? Self.catalogSources(for: item)
            let samples = SpeakerSampleFusion.samples(from: lines, sources: sources,
                                                       keeping: start > 0 ? item.speakerSamples : [])
            try updateRecording(item.id, for: job.id) {
                let requestedCount = $0.cloudTranscription?.requestedFileCount ?? completedCount
                if $0.transcript != transcript || $0.transcriptLines.map(\.text) != lines.map(\.text) { $0.summary = "" }
                $0.transcript = transcript
                $0.transcriptLines = lines
                $0.speakerProfiles = speakers
                $0.speakerCount = speakers.count
                $0.speakerSamples = samples
                $0.speakerTranscript = nil
                $0.baseTranscript = nil
                $0.transcribedFileCount = completedCount
                $0.transcriptionCachedAt = .now
                $0.qwenTranscriptionPending = completedCount < $0.audioFileNames.count
                $0.qwenTranscriptionCompleted = !$0.qwenTranscriptionPending
                $0.cloudTranscription = completedCount < requestedCount ? RecordingCloudJob(requestedFileCount: requestedCount) : nil
            }
            let finished = Date()
            let message = recording(item.id)?.qwenTranscriptionPending == true
                ? "本次转写完成，后续补录待处理" : "转写完成"
            recordProcessingEvent(item.id, message, at: finished, elapsed: finished.timeIntervalSince(started))
        } catch {
            guard !Task.isCancelled, recording(item.id)?.cloudTranscription?.id == job.id else { return }
            if error is AliyunRecordingTranscription.ExpiredJob || error is AliyunRecordingTranscription.FailedJob {
                try? updateRecording(item.id, for: job.id, notifyRemote: false) { $0.cloudTranscription = nil }
            }
            transcriptionFailures[item.id] = error.localizedDescription
            let failed = Date()
            recordProcessingEvent(item.id, "转写失败：\(error.localizedDescription)", at: failed,
                                  elapsed: failed.timeIntervalSince(started), isFailure: true)
        }
    }

    private func updateCloudStage(_ stage: RecordingCloudStage, for id: UUID) {
        // Late upload progress callbacks cannot move the status backwards.
        guard stage.order >= cloudStage.order, stage != cloudStage else { return }
        if stage.order != cloudStage.order {
            recordProcessingEvent(id, stage.title)
        } else if (stage.uploadProgress ?? -1) < (cloudStage.uploadProgress ?? -1) {
            return
        }
        cloudStage = stage
    }

    func loadProcessingEvents(for id: UUID) {
        guard processingEvents[id] == nil else { return }
        let history = try? JSONDecoder().decode([RecordingProcessingEvent].self, from: Data(contentsOf: Self.processingLogURL(for: id)))
        processingEvents[id] = history ?? []
    }

    private func recordProcessingEvent(_ id: UUID, _ message: String, at time: Date = .now,
                                       elapsed: TimeInterval? = nil, isFailure: Bool = false) {
        loadProcessingEvents(for: id)
        var history = processingEvents[id] ?? []
        if let previous = history.indices.last, history[previous].elapsed == nil {
            history[previous].elapsed = max(0, time.timeIntervalSince(history[previous].time))
        }
        history.append(.init(time: time, message: message, elapsed: elapsed, isFailure: isFailure))
        if history.count > 40 { history.removeFirst(history.count - 40) }
        processingEvents[id] = history
        let url = Self.processingLogURL(for: id)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(history).write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {
            NSLog("Recording processing history could not be saved")
        }
    }

    private static func processingLogURL(for id: UUID) -> URL {
        RecordingStorage.root.appendingPathComponent("Processing", isDirectory: true).appendingPathComponent("\(id.uuidString).json")
    }

    private func updateRecording(_ id: UUID, for job: UUID, notifyRemote: Bool = true, change: (inout VoiceRecording) -> Void) throws {
        guard let index = recordings.firstIndex(where: { $0.id == id && $0.cloudTranscription?.id == job }) else {
            throw CancellationError()
        }
        let previous = recordings[index]
        change(&recordings[index])
        do { try persist(notifyRemote: notifyRemote) }
        catch { recordings[index] = previous; throw error }
    }

    func analyzedSummary(_ text: String, for id: UUID) throws -> String {
        guard let index = recordings.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
        let previous = recordings[index]
        let lines = text.components(separatedBy: .newlines)
        let first = lines.first ?? ""
        var summary = text
        if first.hasPrefix("标题：") || first.hasPrefix("标题:") {
            let title = first.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty { recordings[index].title = String(title.prefix(60)) }
            let body = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !body.isEmpty { summary = body }
        }
        recordings[index].summary = summary
        do { try persist() }
        catch { recordings[index] = previous; throw error }
        if nowPlayingRecordingID == id { updateNowPlaying() }
        return summary
    }

    func preparePlayback(_ item: VoiceRecording) {
        let urls = RecordingStorage.audioURLs(for: recording(item.id) ?? item)
        let sameRecording = playingID == item.id
        if sameRecording, playbackTrack?.urls == urls { return }
        do {
            let durations = try urls.map { url -> TimeInterval in
                let file = try AVAudioFile(forReading: url)
                let sampleRate = file.processingFormat.sampleRate
                let duration = Double(file.length) / sampleRate
                guard duration.isFinite, duration >= 0 else { throw ModelFailure("录音文件时长无法读取") }
                return duration
            }
            let track = PlaybackTrack(urls: urls, durations: durations)
            guard track.duration.isFinite, track.duration > 0 else { throw ModelFailure("录音没有可播放的音频") }
            if sameRecording, let current = playbackTrack, urls.starts(with: current.urls) {
                // A supplement appended to the track can play after the current segment.
                playbackTrack = track
                playbackDuration = track.duration
                updateNowPlaying()
                return
            }
            let resume = sameRecording && playbackIsPlaying
            let position = sameRecording ? (resume ? currentPlaybackPosition : playbackCurrentTime) : 0
            let previousDeadline = sameRecording ? floatingPlaybackDeadline : nil
            if playingID != nil { finishPlayback() }
            playbackTrack = track
            playbackIndex = 0
            playbackCurrentTime = min(position, track.duration)
            playbackDuration = track.duration
            playingID = item.id
            if resume { startPlayback() }
            else if let previousDeadline {
                setFloatingPlaybackDeadline(previousDeadline)
            }
        } catch { errorMessage = error.localizedDescription }
    }

    func togglePlayback(_ item: VoiceRecording) {
        preparePlayback(item)
        guard playingID == item.id else { return }
        if playbackIsPlaying {
            pausePlayback()
        } else {
            startPlayback()
        }
    }

    private func pausePlayback() {
        guard playbackIsPlaying else { return }
        playbackCurrentTime = currentPlaybackPosition
        audioPlayer?.pause()
        playbackIsPlaying = false
        setFloatingPlaybackDeadline(.now.advanced(by: .seconds(60)))
        playbackTimer?.cancel()
        playbackTimer = nil
        nowPlayingControls = nil
        AudioSessionAccess.deactivate(for: playbackSessionOwner, options: [])
    }

    func play(_ item: VoiceRecording, from time: TimeInterval) {
        preparePlayback(item)
        guard playingID == item.id, seekPlayback(to: time) else { return }
        if !playbackIsPlaying { startPlayback() }
    }

    private func startPlayback() {
        guard let playbackTrack else { return }
        guard !isRecording, !isStarting else {
            errorMessage = "请先暂停当前录音。"
            return
        }
        if playbackCurrentTime >= playbackDuration, playbackDuration > 0, !seekPlayback(to: 0) { return }
        do {
            try AudioSessionAccess.activate(for: playbackSessionOwner, category: .playback, mode: .default)
            if let audioPlayer, !playbackIsPlaying {
                audioPlayer.enableRate = true
                audioPlayer.rate = playbackRate
                guard audioPlayer.play() else { throw ModelFailure("录音无法播放") }
            } else {
                let position = playbackTrack.position(at: playbackCurrentTime)
                try loadPlaybackSegment(in: playbackTrack, at: position.index, localTime: position.localTime, play: true)
            }
            playbackIsPlaying = true
            setFloatingPlaybackDeadline(nil)
            presentNowPlaying()
            startPlaybackTimer()
        } catch {
            AudioSessionAccess.deactivate(for: playbackSessionOwner)
            errorMessage = error.localizedDescription
        }
    }

    private var currentPlaybackPosition: TimeInterval {
        let offset = playbackTrack?.durations.prefix(playbackIndex).reduce(0, +) ?? 0
        return min(playbackDuration, offset + (audioPlayer?.currentTime ?? 0))
    }

    private func presentNowPlaying() {
        guard let id = nowPlayingRecordingID else { return }
        if nowPlayingControls == nil {
            nowPlayingControls = RecordingNowPlaying { [weak self] command in
                guard let self, self.nowPlayingRecordingID == id else { return false }
                switch command {
                case .play:
                    if !self.playbackIsPlaying { self.startPlayback() }
                    return self.playbackIsPlaying
                case .pause:
                    self.pausePlayback()
                case .toggle:
                    if self.playbackIsPlaying {
                        self.pausePlayback()
                    } else {
                        self.startPlayback()
                        return self.playbackIsPlaying
                    }
                case .seek(let time):
                    return self.seekPlayback(to: time)
                }
                return true
            }
        }
        updateNowPlaying()
    }

    private func updateNowPlaying() {
        guard let id = nowPlayingRecordingID, let item = recording(id) else { return }
        nowPlayingControls?.update(id: id, title: item.title, duration: playbackDuration,
                                   elapsed: currentPlaybackPosition, rate: playbackRate)
    }

    private func clearPlaybackControls() {
        setFloatingPlaybackDeadline(nil)
        nowPlayingControls = nil
    }

    private func setFloatingPlaybackDeadline(_ deadline: ContinuousClock.Instant?) {
        floatingPlaybackExpiry?.cancel()
        floatingPlaybackExpiry = nil
        guard let deadline, deadline > .now, let id = playingID else {
            if floatingPlaybackDeadline != nil { floatingPlaybackDeadline = nil }
            return
        }
        floatingPlaybackDeadline = deadline
        floatingPlaybackExpiry = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline, tolerance: .zero) } catch { return }
            guard !Task.isCancelled, let self, self.playingID == id,
                  self.floatingPlaybackDeadline == deadline else { return }
            self.floatingPlaybackDeadline = nil
            self.floatingPlaybackExpiry = nil
        }
    }

    private func loadPlaybackSegment(in track: PlaybackTrack, at index: Int, localTime: TimeInterval, play: Bool) throws {
        guard track.urls.indices.contains(index) else { throw ModelFailure("录音片段不存在") }
        let player = try AVAudioPlayer(contentsOf: track.urls[index])
        player.enableRate = true
        player.rate = playbackRate
        player.currentTime = min(max(0, localTime), player.duration)
        if play {
            audioPlayer?.pause()
            guard player.play() else {
                if playbackIsPlaying, audioPlayer?.play() != true { pausePlayback() }
                throw ModelFailure("录音无法播放")
            }
        }
        audioPlayer?.delegate = nil
        audioPlayer?.stop()
        player.delegate = self
        audioPlayer = player
        playbackIndex = index
        playbackIsPlaying = play
    }

    func seekPlayback(in item: VoiceRecording, to time: TimeInterval) {
        preparePlayback(item)
        guard playingID == item.id else { return }
        seekPlayback(to: time)
    }

    @discardableResult
    private func seekPlayback(to time: TimeInterval) -> Bool {
        guard !isRecording, !isStarting, time.isFinite, let playbackTrack else { return false }
        let target = min(max(0, time), playbackDuration)
        let wasPlaying = playbackIsPlaying
        let resume = wasPlaying && target < playbackDuration
        let position = playbackTrack.position(at: target)
        do {
            try loadPlaybackSegment(in: playbackTrack, at: position.index, localTime: position.localTime, play: resume)
            playbackCurrentTime = target
            if resume {
                startPlaybackTimer()
            } else if wasPlaying {
                playbackTimer?.cancel()
                playbackTimer = nil
                AudioSessionAccess.deactivate(for: playbackSessionOwner)
            }
            if target >= playbackDuration { clearPlaybackControls() }
            else { updateNowPlaying() }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func setPlaybackRate(_ rate: Float) {
        guard rate.isFinite else { return }
        playbackRate = min(2, max(0.5, rate))
        if let audioPlayer {
            audioPlayer.enableRate = true
            audioPlayer.rate = playbackRate
        }
        updateNowPlaying()
    }

    private func startPlaybackTimer() {
        playbackTimer?.cancel()
        playbackTimer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
                guard let self, self.playbackIsPlaying else { return }
                self.playbackCurrentTime = self.currentPlaybackPosition
            }
        }
    }

    func updateAnalysisTemplates(_ change: (inout RecordingAnalysisTemplates) throws -> Void) throws {
        guard writable, analysisTemplatesWritable else { throw ModelFailure("分析模板不可写，原文件已保留") }
        var updated = analysisTemplates
        try change(&updated)
        try JSONEncoder().encode(updated).write(to: RecordingStorage.analysisTemplatesURL,
                                                options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        analysisTemplates = updated
    }

    func saveAnalysisArchive(for item: VoiceRecording, turn: [RecordingAnalysisMessage], isReport: Bool = false) throws -> RecordingAnalysisArchive {
        guard let live = recording(item.id), live.analysisContext == item.analysisContext else {
            throw ModelFailure("录音已删除或转写已更新。")
        }
        let transcript = item.analysisContext.trimmingCharacters(in: .whitespacesAndNewlines)
        // An empty archive records an explicit clear, including for legacy recordings with a summary.
        if !turn.isEmpty {
            guard !transcript.isEmpty else { throw ModelFailure("没有转写内容可保存。") }
            guard turn.contains(where: { $0.role == .assistant && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
                throw ModelFailure("先生成至少一条分析回复，再保存本次记录。")
            }
        }
        let previous = analysisHistory.first { $0.recordingID == item.id }
        let messages = RecordingAnalysisArchive.cacheMessages(previous: previous, transcript: transcript,
                                                               turn: turn, isReport: isReport)
        let archive = RecordingAnalysisArchive(
            id: item.id,
            recordingID: item.id,
            title: live.title,
            recordingCreatedAt: item.createdAt,
            duration: item.duration,
            transcript: transcript,
            messages: messages
        )
        try replaceAnalysis(archive, for: item.id, notifyRemote: true)
        return archive
    }

    func delete(_ item: VoiceRecording) {
        guard !(isRecording && recordingTargetID == item.id) else {
            errorMessage = "请先暂停这条录音，再删除。"
            return
        }
        if interruptedRecordingID == item.id { interruptedRecordingID = nil }
        guard let index = recordings.firstIndex(where: { $0.id == item.id }) else { return }
        let removed = recordings.remove(at: index)
        let archives = analysisHistory
        analysisHistory.removeAll { $0.recordingID == item.id }
        do {
            try persist()
        } catch {
            recordings.insert(removed, at: index)
            analysisHistory = archives
            errorMessage = error.localizedDescription
            return
        }
        RemoteSync.rememberDeletion("audio/" + item.id.uuidString)
        RemoteSync.rememberDeletion("analysis/" + item.id.uuidString)
        if analysisHistory != archives {
            do { try persistAnalysisHistory() } catch { errorMessage = error.localizedDescription }
        }
        if !analysisTemplates.selected(for: item.id).isBuiltIn {
            do { try updateAnalysisTemplates { $0.select(.inspection, for: item.id) } }
            catch { errorMessage = error.localizedDescription }
        }
        if workingID == item.id { request?.cancel() }
        pendingAutomaticProcessingIDs.removeAll { $0 == item.id }
        if playingID == item.id { finishPlayback() }
        for url in RecordingStorage.audioURLs(for: removed) {
            try? FileManager.default.removeItem(at: url)
            if let id = RecordingStorage.recordingID(forAudioFileName: url.lastPathComponent) {
                try? FileManager.default.removeItem(at: Self.liveCacheDirectory(for: id))
                try? FileManager.default.removeItem(at: Self.legacyCacheRoot.appendingPathComponent(id.uuidString, isDirectory: true))
            }
        }
        try? FileManager.default.removeItem(at: MeetingExtraction.url(for: item.id))
        try? FileManager.default.removeItem(at: RecordingDocumentLibrary.directory(for: item.id))
        try? FileManager.default.removeItem(at: Self.processingLogURL(for: item.id))
        processingEvents[item.id] = nil
        transcriptionFailures[item.id] = nil
    }

    func recording(_ id: UUID) -> VoiceRecording? { recordings.first { $0.id == id } }

    func updateNote(_ note: String, for id: UUID) throws {
        guard writable else { throw ModelFailure("录音库不可写，请检查设备存储空间") }
        guard let index = recordings.firstIndex(where: { $0.id == id }) else { throw ModelFailure("录音已删除，请返回列表。") }
        let previous = recordings[index]
        var updated = previous
        updated.note = note
        recordings[index] = updated
        do { try persist() }
        catch {
            recordings[index] = previous
            throw error
        }
    }

    private static func appending(_ addition: String, to base: String) -> String {
        let value = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return base }
        let existing = base.trimmingCharacters(in: .whitespacesAndNewlines)
        return existing.isEmpty ? value : existing + "\n" + value
    }

    var canSync: Bool { writable && analysisHistoryWritable }

    func applyRemoteRecording(_ value: VoiceRecording?, id: UUID) throws {
        guard activeRecordingTargetID != id, interruptedRecordingID != id, workingID != id,
              !pendingAutomaticProcessingIDs.contains(id), recording(id)?.cloudTranscription == nil else {
            throw RemoteFailure.changed
        }
        let previous = recordings
        recordings.removeAll { $0.id == id }
        if let value {
            recordings.append(value)
            recordings.sort { $0.createdAt > $1.createdAt }
        }
        do { try persist(notifyRemote: false) }
        catch { recordings = previous; throw error }
        if playingID == id { finishPlayback() }
        if value == nil, let removed = previous.first(where: { $0.id == id }) {
            let retained = Set(recordings.flatMap(\.audioFileNames))
            for url in RecordingStorage.audioURLs(for: removed) where !retained.contains(url.lastPathComponent) {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func applyRemoteAnalysis(_ value: RecordingAnalysisArchive?, id: UUID) throws {
        try replaceAnalysis(value, for: id, notifyRemote: false)
    }

    private func replaceAnalysis(_ value: RecordingAnalysisArchive?, for id: UUID, notifyRemote: Bool) throws {
        let previous = analysisHistory
        analysisHistory.removeAll { $0.recordingID == id }
        if let value {
            analysisHistory.append(value)
            analysisHistory.sort { $0.savedAt > $1.savedAt }
        }
        do { try persistAnalysisHistory(notifyRemote: notifyRemote) }
        catch { analysisHistory = previous; throw error }
    }

    private func persist(notifyRemote: Bool = true) throws {
        guard writable else { throw ModelFailure("录音库不可写，请检查设备存储空间") }
        var value = VoiceRecordingCatalog(recordings: recordings)
        let assignedIDs = value.assignDisplayIDs()
        try JSONEncoder().encode(value).write(to: RecordingStorage.catalogURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        if assignedIDs { recordings = value.recordings }
        if notifyRemote { NotificationCenter.default.post(name: .venusLibraryChanged, object: nil) }
    }

    private func persistAnalysisHistory(notifyRemote: Bool = true) throws {
        guard writable, analysisHistoryWritable else { throw ModelFailure("分析缓存不可写，原文件已保留") }
        try JSONEncoder().encode(analysisHistory).write(to: RecordingStorage.analysisHistoryURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        if notifyRemote { NotificationCenter.default.post(name: .venusLibraryChanged, object: nil) }
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        guard player === audioPlayer, playbackIsPlaying, let playbackTrack else { return }
        guard flag else {
            finishPlayback()
            errorMessage = "录音播放中断，未能播放到结尾。"
            return
        }
        if playbackIndex + 1 < playbackTrack.urls.count {
            let nextIndex = playbackIndex + 1
            do {
                try loadPlaybackSegment(in: playbackTrack, at: nextIndex, localTime: 0, play: true)
                playbackCurrentTime = currentPlaybackPosition
                updateNowPlaying()
            } catch { errorMessage = error.localizedDescription; finishPlayback() }
        } else {
            playbackTimer?.cancel()
            playbackTimer = nil
            playbackIsPlaying = false
            playbackCurrentTime = playbackDuration
            audioPlayer = nil
            clearPlaybackControls()
            AudioSessionAccess.deactivate(for: playbackSessionOwner)
        }
    }

    func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        guard player === audioPlayer else { return }
        finishPlayback()
        errorMessage = error?.localizedDescription ?? "录音解码失败，无法继续播放。"
    }

    private func finishPlayback() {
        clearPlaybackControls()
        playbackTimer?.cancel()
        playbackTimer = nil
        playbackIsPlaying = false
        playingID = nil
        audioPlayer?.delegate = nil
        audioPlayer?.stop()
        audioPlayer = nil
        playbackTrack = nil
        playbackIndex = 0
        playbackCurrentTime = 0
        playbackDuration = 0
        AudioSessionAccess.deactivate(for: playbackSessionOwner)
    }
}

private final class RecordingCaptureFile: @unchecked Sendable {
    private let format: AVAudioFormat
    private let savedSampleRate: Double
    private let lock = NSLock()
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var converted: AVAudioPCMBuffer?
    private var writtenFrames: AVAudioFramePosition = 0

    init(url: URL, format: AVAudioFormat, quality: RecordingCaptureQuality) throws {
        self.format = format
        let file: AVAudioFile
        switch quality {
        case .high:
            file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: format.commonFormat, interleaved: format.isInterleaved)
        case .ordinary:
            let sampleRates: [Double] = [8_000, 11_025, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000]
            let sampleRate = sampleRates.first { $0 >= format.sampleRate } ?? 48_000
            let channels = min(format.channelCount, 2)
            // Low-rate microphone routes support lower AAC bit rates.
            let bitRate = min(channels == 1 ? 64_000 : 96_000, Int(sampleRate * (channels == 1 ? 2 : 3)) / 1_000 * 1_000)
            file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: sampleRate,
                AVNumberOfChannelsKey: channels,
                AVEncoderBitRateKey: bitRate
            ], commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        if file.processingFormat != format {
            guard let converter = AVAudioConverter(from: format, to: file.processingFormat) else {
                throw ModelFailure("录音的音频格式无法保存")
            }
            converter.primeMethod = .none
            if format.channelCount > converter.outputFormat.channelCount {
                converter.channelMap = (0..<Int(converter.outputFormat.channelCount)).map { NSNumber(value: $0) }
            }
            self.converter = converter
        }
        savedSampleRate = file.processingFormat.sampleRate
        self.file = file
    }

    func write(from buffer: AVAudioPCMBuffer) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let file else { return }
        guard buffer.format == format else { throw ModelFailure("录音的音频格式已变更") }
        if let converter {
            let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * converter.outputFormat.sampleRate / format.sampleRate)) + 32
            if (converted?.frameCapacity ?? 0) < capacity {
                converted = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity)
            }
            guard let converted else { throw ModelFailure("无法保存录音的音频缓冲区") }
            var suppliedInput = false
            try writeConverted(file: file, converter: converter, output: converted) { _, status in
                guard !suppliedInput else { status.pointee = .noDataNow; return nil }
                suppliedInput = true
                status.pointee = .haveData
                return buffer
            }
        } else {
            try writePCM(buffer, to: file)
        }
    }

    func finish() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        if let file, let converter, let converted {
            try? writeConverted(file: file, converter: converter, output: converted) { _, status in
                status.pointee = .endOfStream
                return nil
            }
        }
        // AAC packet buffering makes AVAudioFile.length undercount until the writer is released.
        file = nil
        return Double(writtenFrames) / savedSampleRate
    }

    private func writePCM(_ buffer: AVAudioPCMBuffer, to file: AVAudioFile) throws {
        try file.write(from: buffer)
        writtenFrames += AVAudioFramePosition(buffer.frameLength)
    }

    private func writeConverted(file: AVAudioFile, converter: AVAudioConverter, output: AVAudioPCMBuffer,
                                input: @escaping AVAudioConverterInputBlock) throws {
        var status: AVAudioConverterOutputStatus
        repeat {
            output.frameLength = 0
            var conversionError: NSError?
            status = converter.convert(to: output, error: &conversionError, withInputFrom: input)
            if status == .error { throw conversionError ?? ModelFailure("录音的音频格式转换失败") }
            if output.frameLength > 0 { try writePCM(output, to: file) }
        } while status == .haveData && output.frameLength > 0
    }
}
