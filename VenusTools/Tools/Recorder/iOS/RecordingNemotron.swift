import AVFoundation
import FluidAudio
import Foundation

/// Core ML scratch buffers and each recording's speaker state stay on this actor.
actor RecordingNemotron {
    static let shared = RecordingNemotron()
    static let modelVersion = "nemotron3-fast128-25a90f9"
    static let sampleRate = 16_000

    struct Snapshot: Sendable {
        let intervals: [SpeakerDiarizationService.SpeakerInterval]
        let audioDuration: TimeInterval
        let processedDuration: TimeInterval
    }

    // The loader transfers ownership to this actor. Model predictions are serialized here.
    private struct LoadedModels: @unchecked Sendable {
        let value: Nemotron3Models
    }

    private final class Session {
        let diarizer: Nemotron3Diarizer
        var probabilities: [Float] = []
        var sampleCount = 0

        init(models: Nemotron3Models) {
            diarizer = Nemotron3Diarizer(config: .fast128, models: models)
        }

        func collect(_ chunks: [Nemotron3ChunkResult]) {
            for chunk in chunks { probabilities.append(contentsOf: chunk.probabilities) }
        }

        func snapshot() -> Snapshot {
            let duration = Double(sampleCount) / Double(RecordingNemotron.sampleRate)
            let frames = min(diarizer.streamedFrameCount, Int((duration * 100).rounded(.up)))
            let intervals = Nemotron3Diarizer.segments(probabilities: probabilities, frameCount: frames,
                                                       numSpeakers: diarizer.config.numSpeakers)
                .compactMap { segment -> SpeakerDiarizationService.SpeakerInterval? in
                    let start = Double(segment.startSeconds)
                    let end = min(duration, Double(segment.endSeconds))
                    guard end > start else { return nil }
                    return .init(start: start, end: end, speaker: segment.speakerIndex)
                }
            return Snapshot(intervals: intervals, audioDuration: duration, processedDuration: min(duration, Double(frames) / 100))
        }
    }

    private var modelLoad: Task<LoadedModels, Error>?
    private var pendingBegins = 0
    private var sessions: [UUID: Session] = [:]

    func begin(_ id: UUID) async throws {
        pendingBegins += 1
        defer { pendingBegins -= 1 }
        if modelLoad == nil {
            modelLoad = Task.detached(priority: .userInitiated) {
                guard let directory = Bundle.main.url(forResource: "Nemotron3Diarization", withExtension: nil,
                                                       subdirectory: "RecorderModels"),
                      FileManager.default.fileExists(atPath: directory.appendingPathComponent("verified").path) else {
                    throw ModelFailure("安装包缺少 Nemotron 3 模型。")
                }
                #if targetEnvironment(simulator)
                let models = try await Nemotron3Models.load(config: .fast128, directory: directory, computeUnits: .cpuOnly)
                #else
                let models = try await Nemotron3Models.load(config: .fast128, directory: directory)
                #endif
                return LoadedModels(value: models)
            }
        }
        guard let modelLoad else { return }
        let models: LoadedModels
        do { models = try await LocalModelDiagnostics.run("Nemotron 模型加载") { try await modelLoad.value } }
        catch {
            self.modelLoad = nil
            throw error
        }
        try Task.checkCancellation()
        sessions[id] = Session(models: models.value)
    }

    func append(_ samples: [Float], to id: UUID, preview: Bool = false) throws -> Snapshot? {
        try Task.checkCancellation()
        guard let session = sessions[id] else { throw CancellationError() }
        guard !samples.isEmpty else { return nil }
        session.sampleCount += samples.count
        session.diarizer.appendAudio(samples)
        let chunks = try session.diarizer.processBufferedAudio()
        session.collect(chunks)
        return preview && !chunks.isEmpty ? session.snapshot() : nil
    }

    func finish(_ id: UUID) throws -> Snapshot {
        try Task.checkCancellation()
        guard let session = sessions.removeValue(forKey: id) else { throw CancellationError() }
        session.collect(try session.diarizer.finishStream())
        return session.snapshot()
    }

    func discard(_ id: UUID) {
        sessions.removeValue(forKey: id)
    }

    func releaseIdleModel() {
        guard pendingBegins == 0, sessions.isEmpty else { return }
        modelLoad = nil
    }

    func identify(audioURLs: [URL]) async throws -> [SpeakerDiarizationService.SpeakerInterval] {
        let id = UUID()
        try await begin(id)
        defer { discard(id) }
        for (index, url) in audioURLs.enumerated() {
            try Task.checkCancellation()
            try RecorderAudioSamples.read(from: url, sampleRate: Self.sampleRate) { samples in
                _ = try append(samples, to: id)
            }
            if index + 1 < audioURLs.count {
                let gap = Int(SpeakerDiarizationService.interClipSilence * Double(Self.sampleRate))
                _ = try append(Array(repeating: 0, count: gap), to: id)
            }
            await Task.yield()
        }
        return try finish(id).intervals
    }
}

/// Copies only data that can be queued. If the queue overruns, the saved WAV
/// supplies the complete audio for the final pass.
final class RecordingLiveSpeakerCapture: Sendable {
    private struct Packet: @unchecked Sendable {
        let buffer: AVAudioPCMBuffer
    }
    private let continuation: AsyncStream<Packet>.Continuation
    let result: Task<RecordingNemotron.Snapshot, Error>

    init(format: AVAudioFormat, onUpdate: @escaping @Sendable (RecordingNemotron.Snapshot) -> Void) {
        let (stream, continuation) = AsyncStream<Packet>.makeStream(bufferingPolicy: .bufferingOldest(512))
        self.continuation = continuation
        result = Task.detached(priority: .utility) {
            try await LocalModelDiagnostics.run("Nemotron 实时说话人识别") {
            let id = UUID()
            let model = RecordingNemotron.shared
            do {
                let converter = try StreamingPCMConverter(format: format)
                try await model.begin(id)
                for await packet in stream {
                    try Task.checkCancellation()
                    let samples = try converter.consume(packet.buffer)
                    if let snapshot = try await model.append(samples, to: id, preview: true) {
                        onUpdate(snapshot)
                    }
                }
                try Task.checkCancellation()
                _ = try await model.append(converter.consume(nil), to: id)
                return try await model.finish(id)
            } catch {
                continuation.finish()
                await model.discard(id)
                throw error
            }
            }
        }
    }

    // The captured buffer is immutable after the copy, including across tasks.
    func append(_ copy: AVAudioPCMBuffer?) {
        guard !result.isCancelled else { return }
        guard let copy else { cancel(); return }
        if case .dropped = continuation.yield(Packet(buffer: copy)) { cancel() }
    }

    func finish() { continuation.finish() }

    func cancel() {
        result.cancel()
        continuation.finish()
    }
}

private final class StreamingPCMConverter {
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat

    init(format: AVAudioFormat) throws {
        guard let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                               sampleRate: Double(RecordingNemotron.sampleRate),
                                               channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: format, to: outputFormat) else {
            throw ModelFailure("录音格式无法转换为 Nemotron 所需的单声道音频。")
        }
        self.outputFormat = outputFormat
        self.converter = converter
    }

    // Feed each input buffer once and retain the converter's resampling state.
    func consume(_ input: AVAudioPCMBuffer?) throws -> [Float] {
        let expected = input.map { Double($0.frameLength) * outputFormat.sampleRate / $0.format.sampleRate } ?? 0
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(expected.rounded(.up)) + 256)
        else { throw ModelFailure("无法分配人声处理缓冲区。") }
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            guard let input else { inputStatus.pointee = .endOfStream; return nil }
            guard !supplied else { inputStatus.pointee = .noDataNow; return nil }
            supplied = true
            inputStatus.pointee = .haveData
            return input
        }
        if let error { throw error }
        guard status != .error, let samples = output.floatChannelData?[0] else {
            throw ModelFailure("人声音频转换失败。")
        }
        return Array(UnsafeBufferPointer(start: samples, count: Int(output.frameLength)))
    }
}
