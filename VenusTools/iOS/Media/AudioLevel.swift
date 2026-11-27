import AVFoundation

enum AudioLevel {
    static func normalized(decibels: Double) -> Double {
        guard decibels.isFinite else { return 0 }
        return min(1, max(0, (decibels + 55) / 55))
    }
    static func measure(_ buffer: AVAudioPCMBuffer) -> Double {
        guard buffer.format.channelCount > 0, buffer.frameLength > 0,
              let samples = buffer.floatChannelData?[0] else { return 0 }
        var sum = 0.0, count = 0.0
        for index in stride(from: 0, to: Int(buffer.frameLength), by: 8) {
            let sample = Double(samples[index]); sum += sample * sample; count += 1
        }
        return normalized(decibels: 20 * log10(max(0.00001, sqrt(sum / count))))
    }
}

// Capture and playback share one system session. Only the current owner can reconfigure it.
@MainActor
enum AudioSessionAccess {
    private static weak var owner: AnyObject?

    static func activate(for owner: AnyObject, category: AVAudioSession.Category, mode: AVAudioSession.Mode,
                         options: AVAudioSession.CategoryOptions = []) throws {
        guard self.owner == nil || self.owner === owner else {
            throw ModelFailure("Venus 正在录音、听写或播放。请先结束当前音频操作后重试。")
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(category, mode: mode, options: options)
        try session.setActive(true)
        self.owner = owner
    }

    static func deactivate(for owner: AnyObject, options: AVAudioSession.SetActiveOptions = [.notifyOthersOnDeactivation]) {
        guard self.owner === owner else { return }
        self.owner = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: options)
    }

    static func microphoneFormat(for input: AVAudioInputNode) throws -> AVAudioFormat {
        guard AVAudioSession.sharedInstance().isInputAvailable,
              input.numberOfInputs > 0, input.numberOfOutputs > 0 else {
            throw ModelFailure("麦克风暂不可用，请稍后重试。")
        }
        let hardware = input.inputFormat(forBus: 0)
        let output = input.outputFormat(forBus: 0)
        guard [hardware, output].allSatisfy({ $0.sampleRate.isFinite && $0.sampleRate > 0 && $0.channelCount > 0 }) else {
            throw ModelFailure("麦克风暂不可用，请稍后重试。")
        }
        return output
    }
}
