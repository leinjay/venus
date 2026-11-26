import Foundation
import Combine
import AVFoundation

@MainActor
final class TaskAudioRecorder: ObservableObject {
    @Published private(set) var recording = false
    @Published private(set) var starting = false
    @Published private(set) var seconds = 0
    @Published private(set) var level = 0.0
    private var recorder: AVAudioRecorder?
    private var timer: Task<Void, Never>?
    private var identity = UUID()

    func start(at url: URL) async throws {
        guard !starting && !recording else { return }
        identity = UUID(); let token = identity; starting = true
        defer { starting = false }
        let allowed = await withCheckedContinuation { continuation in AVAudioApplication.requestRecordPermission { continuation.resume(returning: $0) } }
        try Task.checkCancellation()
        guard token == identity else { throw CancellationError() }
        guard allowed else { throw TaskFailure("请在 iPhone 设置中允许 Venus 使用麦克风；音频模型转写不需要开启 Siri。") }
        do {
            try AudioSessionAccess.activate(for: self, category: .record, mode: .default)
            guard AVAudioSession.sharedInstance().isInputAvailable else { throw TaskFailure("麦克风暂不可用，请检查是否有通话或其他应用正在使用麦克风。") }
            let recorder = try AVAudioRecorder(url: url, settings: [AVFormatIDKey: Int(kAudioFormatMPEG4AAC), AVSampleRateKey: 44100, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 64000])
            recorder.isMeteringEnabled = true
            guard recorder.prepareToRecord() else { throw TaskFailure("无法准备录音，请检查麦克风是否被占用以及设备存储空间后重试。") }
            guard recorder.record() else { throw TaskFailure("麦克风未能开始录音，请检查是否有通话或其他应用正在使用麦克风后重试。") }
            self.recorder = recorder; seconds = 0; recording = true
            timer = Task { [weak self] in
                for tick in 1...1200 {
                    do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                    guard let self, token == self.identity else { return }
                    recorder.updateMeters()
                    self.level = AudioLevel.normalized(decibels: Double(recorder.averagePower(forChannel: 0)))
                    self.seconds = tick / 10
                }
                self?.stop()
            }
        } catch { stop(); throw error }
    }
    func stop() {
        identity = UUID(); timer?.cancel(); timer = nil
        recorder?.stop(); recorder = nil; recording = false; level = 0
        AudioSessionAccess.deactivate(for: self)
    }
}
