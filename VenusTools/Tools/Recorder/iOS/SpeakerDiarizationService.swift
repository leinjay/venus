import AVFoundation
import Foundation
import MLX
import MLXAudioSTT
import SherpaOnnx

struct TimestampedSpeechSegment: Codable, Sendable {
    let start: TimeInterval
    let duration: TimeInterval
    let text: String
}

struct TimestampedSpeechTranscript: Codable, Sendable {
    let text: String
    let segments: [TimestampedSpeechSegment]
}

struct SpeakerDiarizationOutput: Sendable {
    let transcript: String
    let speakerCount: Int
    let lines: [RecordingTranscriptLine]
    let speakerProfiles: [RecordingSpeakerProfile]
}

enum RecordingForcedAlignment {
    static func align(_ transcripts: [TimestampedSpeechTranscript], audioURLs: [URL]) async throws -> [TimestampedSpeechTranscript] {
        try await LocalModelDiagnostics.run("Qwen3 文字时间对齐") {
            try await alignInternal(transcripts, audioURLs: audioURLs)
        }
    }

    private static func alignInternal(_ transcripts: [TimestampedSpeechTranscript], audioURLs: [URL]) async throws -> [TimestampedSpeechTranscript] {
        #if targetEnvironment(simulator)
        return transcripts
        #else
        guard let directory = Bundle.main.url(forResource: "Qwen3ForcedAligner06B", withExtension: nil,
                                              subdirectory: "RecorderModels"),
              FileManager.default.fileExists(atPath: directory.appendingPathComponent("verified").path) else {
            throw ModelFailure("安装包缺少本机逐字对齐模型。")
        }
        guard transcripts.contains(where: { !$0.segments.isEmpty }) else { return transcripts }
        let worker = Task.detached(priority: .userInitiated) {
            defer { MLX.Memory.clearCache() }
            // MLX reports evaluation failures through its own handler. Without a
            // scoped handler they are fatal and bypass the caller's fallback.
            let model = try await MLX.withError {
                try await Qwen3ForcedAlignerModel.fromModelDirectory(directory)
            }
            guard model.tokenizer?.encode(text: "<timestamp>") == [model.config.timestampTokenId ?? 151705] else {
                throw ModelFailure("逐字对齐模型的词表不匹配。")
            }
            return try zip(transcripts, audioURLs).map { transcript, url in
                let words = try transcript.segments.flatMap { segment -> [TimestampedSpeechSegment] in
                    try Task.checkCancellation()
                    let duration = segment.duration
                    guard duration >= 0.2, duration <= 21,
                          segment.text.contains(where: { $0.isLetter || $0.isNumber }) else { return [segment] }
                    var samples: [Float] = []
                    try RecorderAudioSamples.read(from: url, sampleRate: 16_000,
                                                  timeRange: segment.start..<(segment.start + duration)) {
                        samples.append(contentsOf: $0)
                    }
                    guard samples.count >= 3_200 else { return [segment] }
                    let result = try MLX.withError {
                        model.generate(audio: MLXArray(samples), text: segment.text, language: "Chinese")
                    }
                    let aligned = result.items.map {
                        RecordingAlignmentWord(text: $0.text, start: $0.startTime, end: $0.endTime)
                    }
                    guard let restored = RecordingAlignmentWord.restoringText(segment.text, from: aligned,
                                                                              duration: Double(samples.count) / 16_000) else {
                        return [segment]
                    }
                    return restored.map {
                        TimestampedSpeechSegment(start: segment.start + $0.start,
                                                 duration: $0.end - $0.start, text: $0.text)
                    }
                }
                return TimestampedSpeechTranscript(text: transcript.text, segments: words)
            }
        }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        #endif
    }
}

enum SpeakerDiarizationService {
    private static let sampleRate = 16_000
    static let interClipSilence = 0.6

    static func diarize(
        audioURLs: [URL],
        transcripts: [TimestampedSpeechTranscript],
        cachedIntervals: [SpeakerInterval],
        onStatus: @escaping @Sendable (String) -> Void
    ) async throws -> SpeakerDiarizationOutput {
        guard !audioURLs.isEmpty, audioURLs.count == transcripts.count else {
            throw ModelFailure("录音片段不完整，请重新尝试区分说话人。")
        }
        let totalDuration = try audioURLs.reduce(0.0) { total, url in
            total + (try duration(of: url))
        }
        guard totalDuration <= 60 * 60 else {
            throw ModelFailure("单次最多区分 60 分钟录音，请减少补录片段后重试。")
        }
        return try await Task.detached(priority: .userInitiated) {
            onStatus("正在用内置模型区分说话人…")
            return try runDiarization(audioURLs: audioURLs, transcripts: transcripts, cachedIntervals: cachedIntervals)
        }.value
    }

    private struct TimedSpeakerText {
        var start: TimeInterval
        var end: TimeInterval
        var text: String
        let attribution: RecordingSpeakerAttribution

        var line: RecordingTranscriptLine {
            var line = RecordingTranscriptLine(start: start, end: end, speakerID: nil, text: text)
            switch attribution {
            case .single(let id): line.speakerID = id
            case .candidates(let first, let second): line.candidateSpeakerIDs = [first, second]
            case .simultaneous(let ids): line.simultaneousSpeakerIDs = ids
            }
            return line
        }
    }

    struct SpeakerInterval: Codable, Sendable {
        var start: TimeInterval
        var end: TimeInterval
        var speaker: Int
    }

    static func identify(audioURLs: [URL]) async throws -> [SpeakerInterval] {
        try await LocalModelDiagnostics.run("Nemotron 说话人识别") {
            try validateAudio(audioURLs)
            return try await RecordingNemotron.shared.identify(audioURLs: audioURLs)
        }
    }

    private static func validateAudio(_ audioURLs: [URL]) throws {
        guard !audioURLs.isEmpty else { throw ModelFailure("录音片段不存在。") }
        let total = try audioURLs.reduce(0.0) { try $0 + duration(of: $1) }
        guard total <= 60 * 60 else { throw ModelFailure("单次最多区分 60 分钟录音。") }
    }

    static func identifyLegacy(audioURLs: [URL]) async throws -> [SpeakerInterval] {
        try await LocalModelDiagnostics.run("本机备用说话人识别") {
            try await identifyLegacyInternal(audioURLs: audioURLs)
        }
    }

    private static func identifyLegacyInternal(audioURLs: [URL]) async throws -> [SpeakerInterval] {
        try validateAudio(audioURLs)
        let paths = try modelPaths()
        let task = Task.detached(priority: .userInitiated) {
            var samples: [Float] = []
            for (index, url) in audioURLs.enumerated() {
                try Task.checkCancellation()
                try RecorderAudioSamples.read(from: url, sampleRate: sampleRate) { samples.append(contentsOf: $0) }
                if index + 1 < audioURLs.count {
                    samples.append(contentsOf: repeatElement(0, count: Int(Double(sampleRate) * interClipSilence)))
                }
            }
            guard !samples.isEmpty else { throw ModelFailure("录音没有可分析的音频数据。") }
            return try detect(in: samples, modelPaths: paths)
        }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private static func modelPaths() throws -> (segmentation: URL, embedding: URL) {
        guard let segmentation = Bundle.main.url(forResource: "segmentation.int8", withExtension: "onnx", subdirectory: "RecorderModels"),
              let embedding = Bundle.main.url(forResource: "speaker-embedding.zh", withExtension: "onnx", subdirectory: "RecorderModels") else {
            throw ModelFailure("安装包缺少内置说话人模型。")
        }
        return (segmentation, embedding)
    }

    private static func runDiarization(
        audioURLs: [URL],
        transcripts: [TimestampedSpeechTranscript],
        cachedIntervals: [SpeakerInterval]
    ) throws -> SpeakerDiarizationOutput {
        let durations = try audioURLs.map { try duration(of: $0) }
        let totalDuration = durations.reduce(0, +)

        var estimatedFrames = Int(totalDuration * Double(sampleRate))
        if audioURLs.count > 1 { estimatedFrames += Int(Double(sampleRate) * interClipSilence * Double(audioURLs.count - 1)) }
        var samples = [Float]()
        samples.reserveCapacity(estimatedFrames)
        var clipOffsets: [TimeInterval] = []
        for (index, url) in audioURLs.enumerated() {
            clipOffsets.append(Double(samples.count) / Double(sampleRate))
            try RecorderAudioSamples.read(from: url, sampleRate: sampleRate) { samples.append(contentsOf: $0) }
            if index < audioURLs.count - 1 {
                samples.append(contentsOf: repeatElement(0, count: Int(Double(sampleRate) * interClipSilence)))
            }
        }
        guard !samples.isEmpty else { throw ModelFailure("录音没有可分析的音频数据。") }

        let intervals = cachedIntervals.filter { $0.speaker >= 0 && $0.start.isFinite && $0.end.isFinite && $0.end > $0.start }
        guard !intervals.isEmpty else { throw ModelFailure("没有检测到可用于标注的说话人。") }
        let allSpeakers = intervals.map { (start: $0.start, end: $0.end, id: $0.speaker) }
        let speakers = Set(intervals.map(\.speaker))

        var recognized: [TimedSpeakerText] = []
        for clipIndex in transcripts.indices {
            let playbackOffset = durations.prefix(clipIndex).reduce(0, +)
            let clipStart = clipOffsets[clipIndex]
            let clipEnd = clipStart + durations[clipIndex]
            let clipSpeakers = intervals.filter { $0.end > clipStart && $0.start < clipEnd }
                .map { (start: max($0.start, clipStart), end: min($0.end, clipEnd), id: $0.speaker) }
            for word in transcripts[clipIndex].segments {
                guard !word.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
                let start = word.start.isFinite ? max(0, min(durations[clipIndex], word.start)) : 0
                let duration = word.duration.isFinite ? max(0, word.duration) : 0
                let end = min(durations[clipIndex], start + duration)
                let paddedStart = clipStart + start
                let paddedEnd = clipStart + min(durations[clipIndex], max(end, start + 0.05))
                guard let attribution = RecordingSpeakerAttribution.classify(
                    start: paddedStart, end: paddedEnd, speakers: clipSpeakers.isEmpty ? allSpeakers : clipSpeakers
                ) else {
                    throw ModelFailure("没有检测到可用于标注的说话人。")
                }
                recognized.append(TimedSpeakerText(start: playbackOffset + start, end: playbackOffset + end,
                                                   text: word.text, attribution: attribution))
            }
        }
        guard !recognized.isEmpty else { throw ModelFailure("本机离线识别没有找到可对齐的文字。") }
        return makeOutput(recognized, samples: samples, intervals: intervals, speakers: speakers)
    }

    private static func detect(in samples: [Float], modelPaths: (segmentation: URL, embedding: URL)) throws -> [SpeakerInterval] {
        guard !samples.isEmpty else { return [] }
        let pyannote = sherpaOnnxOfflineSpeakerSegmentationPyannoteModelConfig(
            model: modelPaths.segmentation.path,
            windowShiftRatio: 0.1
        )
        let segmentation = sherpaOnnxOfflineSpeakerSegmentationModelConfig(
            pyannote: pyannote,
            numThreads: 2,
            provider: "cpu"
        )
        let embedding = sherpaOnnxSpeakerEmbeddingExtractorConfig(
            model: modelPaths.embedding.path,
            numThreads: 2,
            provider: "cpu"
        )
        let clustering = sherpaOnnxFastClusteringConfig(numClusters: -1, threshold: 0.5)
        var config = sherpaOnnxOfflineSpeakerDiarizationConfig(
            segmentation: segmentation,
            embedding: embedding,
            clustering: clustering,
            minDurationOn: 0.3,
            minDurationOff: 0.5
        )
        let diarizer = withUnsafePointer(to: &config) {
            SherpaOnnxOfflineSpeakerDiarizationWrapper(config: $0)
        }
        guard diarizer.sampleRate == sampleRate else { throw ModelFailure("说话人模型采样率不匹配。") }
        return diarizer.process(samples: samples).map {
            SpeakerInterval(start: TimeInterval($0.start), end: TimeInterval($0.end), speaker: Int($0.speaker))
        }
    }

    private static func makeOutput(_ recognized: [TimedSpeakerText], samples: [Float], intervals: [SpeakerInterval], speakers: Set<Int>) -> SpeakerDiarizationOutput {
        var turns: [TimedSpeakerText] = []
        for word in recognized {
            if let last = turns.indices.last,
               turns[last].attribution == word.attribution,
               word.start - turns[last].end <= 0.65,
               turns[last].text.count + word.text.count <= 80,
               !"。！？.!?；;".contains(turns[last].text.last(where: { !$0.isWhitespace }) ?? " ") {
                turns[last].text += word.text
                turns[last].end = max(turns[last].end, word.end)
            } else {
                turns.append(word)
            }
        }
        let profiles = speakers.sorted().map { speaker in
            let duration = intervals.filter { $0.speaker == speaker }.reduce(0.0) { $0 + max(0, $1.end - $1.start) }
            return RecordingSpeakerProfile(
                id: speaker,
                speechDuration: duration,
                voiceEstimate: estimateVoice(in: samples, intervals: intervals, speaker: speaker)
            )
        }
        let profileByID = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        let lines = turns.flatMap { RecordingSentences.lines($0.line) }
        let formatted = lines.map { line in
            let speakerLabel = line.speakerLabel { profileByID[$0]?.label ?? "说话人 \($0 + 1)" }
            return "[\(timeLabel(line.start))] " + (speakerLabel.map { "\($0)：" } ?? "") + line.text
        }.joined(separator: "\n")
        return SpeakerDiarizationOutput(transcript: formatted, speakerCount: speakers.count, lines: lines, speakerProfiles: profiles)
    }

    static func duration(of url: URL) throws -> TimeInterval {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.sampleRate > 0 else { throw ModelFailure("录音采样率无法读取。") }
        return Double(file.length) / file.processingFormat.sampleRate
    }

    private static func estimateVoice(in samples: [Float], intervals: [SpeakerInterval], speaker: Int) -> RecordingVoiceEstimate {
        let frameSize = 512
        let frameDuration = Double(frameSize) / Double(sampleRate)
        var pitches: [Double] = []
        for interval in intervals where interval.speaker == speaker && interval.end - interval.start >= frameDuration {
            let available = max(1, Int((interval.end - interval.start) / 0.7))
            let sampleCount = min(3, available)
            for index in 0..<sampleCount {
                let center = interval.start + (Double(index + 1) / Double(sampleCount + 1)) * (interval.end - interval.start)
                let start = max(0, Int((center - frameDuration / 2) * Double(sampleRate)))
                guard start + frameSize <= samples.count else { continue }
                if let pitch = pitch(in: samples[start..<(start + frameSize)]) { pitches.append(pitch) }
                if pitches.count >= 60 { break }
            }
            if pitches.count >= 60 { break }
        }
        guard !pitches.isEmpty else { return .unknown }
        pitches.sort()
        let median = pitches[pitches.count / 2]
        if median < 150 { return .masculine }
        if median > 185 { return .feminine }
        return .unknown
    }

    private static func pitch(in frame: ArraySlice<Float>) -> Double? {
        let values = Array(frame)
        let mean = values.reduce(0.0) { $0 + Double($1) } / Double(values.count)
        let centered = values.map { Double($0) - mean }
        let energy = centered.reduce(0.0) { $0 + $1 * $1 }
        guard energy > 0.0001 else { return nil }
        let minimumLag = sampleRate / 350
        let maximumLag = min(sampleRate / 70, centered.count / 2)
        var bestLag = 0
        var bestScore = 0.0
        for lag in minimumLag...maximumLag {
            var product = 0.0
            var leftEnergy = 0.0
            var rightEnergy = 0.0
            for index in 0..<(centered.count - lag) {
                let left = centered[index]
                let right = centered[index + lag]
                product += left * right
                leftEnergy += left * left
                rightEnergy += right * right
            }
            let score = product / sqrt(max(0.0000001, leftEnergy * rightEnergy))
            if score > bestScore { bestScore = score; bestLag = lag }
        }
        guard bestLag > 0, bestScore >= 0.4 else { return nil }
        return Double(sampleRate) / Double(bestLag)
    }

    private static func timeLabel(_ time: TimeInterval) -> String {
        let totalSeconds = max(0, Int(time))
        if totalSeconds >= 3600 { return String(format: "%d:%02d:%02d", totalSeconds / 3600, (totalSeconds / 60) % 60, totalSeconds % 60) }
        return String(format: "%02d:%02d", totalSeconds / 60, totalSeconds % 60)
    }

}

enum RecorderAudioSamples {
    static func read(from url: URL, sampleRate: Int, timeRange: Range<TimeInterval>? = nil,
                     consume: ([Float]) throws -> Void) throws {
        let input = try AVAudioFile(forReading: url)
        let inputRate = input.processingFormat.sampleRate
        let limit: AVAudioFramePosition
        if let timeRange {
            input.framePosition = min(input.length, AVAudioFramePosition((timeRange.lowerBound * inputRate).rounded()))
            limit = min(input.length, AVAudioFramePosition((timeRange.upperBound * inputRate).rounded()))
            guard input.framePosition < limit else { return }
        } else {
            limit = input.length
        }
        guard let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(sampleRate), channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: input.processingFormat, to: outputFormat) else {
            throw ModelFailure("录音格式无法转换为离线模型需要的音频格式。")
        }
        var finished = false
        while !finished {
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: 16_384) else {
                throw ModelFailure("无法分配音频缓冲区。")
            }
            var conversionError: NSError?
            var readError: Error?
            let status = converter.convert(to: output, error: &conversionError) { requested, inputStatus in
                guard input.framePosition < limit else {
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                let remaining = limit - input.framePosition
                let framesToRead = AVAudioFrameCount(min(Int64(requested), remaining))
                guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: framesToRead) else {
                    readError = ModelFailure("无法读取录音片段")
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                do {
                    try input.read(into: buffer, frameCount: framesToRead)
                } catch {
                    readError = error
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                guard buffer.frameLength > 0 else {
                    readError = ModelFailure("录音文件意外结束。")
                    inputStatus.pointee = .endOfStream
                    return nil
                }
                inputStatus.pointee = .haveData
                return buffer
            }
            if let readError { throw readError }
            if let conversionError { throw conversionError }
            if status == .error { throw ModelFailure("音频转换失败。") }
            if let channel = output.floatChannelData?.pointee, output.frameLength > 0 {
                try consume(Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength))))
            }
            if status == .endOfStream {
                finished = true
            } else if output.frameLength == 0 {
                throw ModelFailure("音频转换没有产生数据。")
            }
        }
    }
}
