import Foundation
import Combine
import Speech
import AVFoundation

@MainActor
final class TaskVoiceInput: ObservableObject {
    @Published var text = ""
    @Published var error: String?
    @Published private(set) var needsSettings = false
    @Published private(set) var recording = false
    @Published private(set) var starting = false
    @Published private(set) var finalizing = false
    @Published private(set) var level = 0.0
    private lazy var engine = AVAudioEngine()
    private var recognition: SFSpeechRecognitionTask?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var timer: Task<Void, Never>?
    private var finalTimer: Task<Void, Never>?
    private var hasTap = false
    private var identity = UUID()

    func start() async {
        guard !starting, !recording else { return }
        cancel()
        error = nil; needsSettings = false
        let identity = self.identity
        starting = true
        defer { starting = false }
        let authorized = await withCheckedContinuation { continuation in SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0 == .authorized) } }
        guard identity == self.identity, !Task.isCancelled else { return }
        let microphone = await withCheckedContinuation { continuation in AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) } }
        guard identity == self.identity, !Task.isCancelled else { return }
        guard authorized, microphone else { needsSettings = true; error = "请在 iPhone 设置中允许 Venus 使用麦克风与语音识别。也可改选音频转写模型；当前文字已保留。"; return }
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-CN")), recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            error = "当前设备暂不支持普通话离线识别，请使用文字输入"; return
        }
        text = ""; error = nil
        do {
            try AudioSessionAccess.activate(for: self, category: .record, mode: .measurement)
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true; request.shouldReportPartialResults = true
            self.request = request
            let node = engine.inputNode
            let format = try AudioSessionAccess.microphoneFormat(for: node)
            node.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
                guard buffer.frameLength > 0, buffer.format == format else { return }
                request.append(buffer)
                let level = AudioLevel.measure(buffer)
                Task { @MainActor in
                    guard let self, identity == self.identity, self.recording else { return }
                    self.level = level
                }
            }; hasTap = true
            recognition = recognizer.recognitionTask(with: request) { result, failure in
                Task { @MainActor in
                    guard identity == self.identity else { return }
                    if let result { self.text = result.bestTranscription.formattedString }
                    if result?.isFinal == true || failure != nil {
                        self.stop()
                        self.recognition = nil; self.request = nil
                        if let failure {
                            let issue = failure as NSError
                            if issue.domain == "kLSRErrorDomain", issue.code == 301 { return }
                            self.needsSettings = issue.code == 201 || issue.code == 1700
                            self.error = TaskSpeechIssue.message(domain: issue.domain, code: issue.code)
                        }
                    }
                }
            }
            engine.prepare(); try engine.start(); recording = true
            timer = Task { try? await Task.sleep(for: .seconds(120)); if !Task.isCancelled { self.finish() } }
        } catch { cancel(); self.error = error.localizedDescription }
    }
    func stop() {
        if hasTap || recording { engine.stop(); if hasTap { engine.inputNode.removeTap(onBus: 0); hasTap = false } }
        request?.endAudio(); recording = false; level = 0; timer?.cancel(); timer = nil
        finalizing = false; finalTimer?.cancel(); finalTimer = nil
        AudioSessionAccess.deactivate(for: self)
    }
    func finish() {
        guard !finalizing else { return }
        stop()
        guard recognition != nil else { return }
        finalizing = true; let token = identity
        finalTimer = Task {
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard token == identity, finalizing else { return }
            cancel()
            if text.isEmpty { error = "没有识别到文字，请重新按住说话，或选择语音转写模型。" }
        }
    }
    func cancel() { identity = UUID(); stop(); recognition?.cancel(); recognition = nil; request = nil }
}
