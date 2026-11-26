import AVFoundation

final class LiveRecordingWaveform: @unchecked Sendable {
    static let columnCount = 64
    private static let historyCount = columnCount * 2
    // Keep a small lead so the display can move between audio callbacks, which arrive in batches.
    private static let displayDelay = Duration.milliseconds(120)
    private let sampleRate: Double
    private let framesPerColumn: Int
    private let secondsPerColumn: Double
    private let lock = NSLock()
    private var peaks = Array(repeating: Float.zero, count: historyCount)
    private var completedColumns = 0
    private var pendingPeak: Float = 0
    private var pendingFrames = 0
    private var audioStart: ContinuousClock.Instant?
    private var lastAudio: ContinuousClock.Instant?

    init(sampleRate: Double) {
        self.sampleRate = sampleRate
        framesPerColumn = max(1, Int((sampleRate * 0.0075).rounded()))
        secondsPerColumn = Double(framesPerColumn) / sampleRate
    }

    func append(_ buffer: AVAudioPCMBuffer, at now: ContinuousClock.Instant = .now) {
        guard let channels = buffer.floatChannelData, buffer.frameLength > 0 else { return }
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        let stride = buffer.stride
        lock.lock()
        defer { lock.unlock() }

        if audioStart == nil || (lastAudio?.duration(to: now) ?? .zero) >= .milliseconds(500) {
            audioStart = now - .seconds(Double(frameCount) / sampleRate)
            completedColumns = 0
            pendingPeak = 0
            pendingFrames = 0
        }
        lastAudio = now

        for frame in 0..<frameCount {
            for channel in 0..<channelCount {
                let sample = channels[channel][frame * stride]
                guard sample.isFinite else { continue }
                pendingPeak = max(pendingPeak, abs(sample))
            }
            pendingFrames += 1
            if pendingFrames == framesPerColumn {
                peaks[completedColumns % Self.historyCount] = pendingPeak
                completedColumns += 1
                pendingPeak = 0
                pendingFrames = 0
            }
        }
    }

    func amplitudes(at now: ContinuousClock.Instant = .now) -> [Float] {
        lock.lock()
        defer { lock.unlock() }
        guard let audioStart, completedColumns > 0 else { return [] }

        let elapsed = (audioStart.duration(to: now) - Self.displayDelay).components
        let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
        let position = seconds / secondsPerColumn - Double(Self.columnCount)
        let first = Int(position.rounded(.down))
        let oldest = max(0, completedColumns - Self.historyCount)
        guard first + Self.columnCount >= oldest, first < completedColumns else { return [] }

        let fraction = Float(position - Double(first))
        func peak(at index: Int) -> Float {
            guard index >= oldest, index < completedColumns else { return 0 }
            return peaks[index % Self.historyCount]
        }
        return (0..<Self.columnCount).map { offset in
            let left = peak(at: first + offset)
            let right = peak(at: first + offset + 1)
            return left + (right - left) * fraction
        }
    }
}
