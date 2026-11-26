import AVFoundation
import Foundation

enum RecordingUploadAudio {
    static func prepare(from urls: [URL], skipping prefixCount: Int, previousLines: [RecordingTranscriptLine],
                        samples: [SpeakerSampleFusion.Sample], at destination: URL) throws -> RecordingCloudInput {
        guard let mono = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let output = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 8_192) else {
            throw ModelFailure("无法准备单声道转写音频。")
        }
        var sources: [SpeakerSampleFusion.Source] = []
        var start: TimeInterval = 0
        for url in urls {
            let input = try AVAudioFile(forReading: url)
            let duration = Double(input.length) / input.processingFormat.sampleRate
            guard duration.isFinite, duration >= 0 else { throw ModelFailure("录音文件时长无法读取。") }
            sources.append(.init(fileName: url.lastPathComponent, start: start, duration: duration))
            start += duration
        }
        guard sources.indices.contains(prefixCount) else { throw ModelFailure("没有待转写的录音。") }

        let file = try AVAudioFile(forWriting: destination, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: mono.sampleRate,
            AVNumberOfChannelsKey: mono.channelCount,
            AVEncoderBitRateKey: 48_000
        ])
        var writtenFrames: AVAudioFramePosition = 0
        for url in urls.dropFirst(prefixCount) {
            writtenFrames += try append(url, to: file, buffer: output)
        }
        guard writtenFrames > 0 else { throw ModelFailure("录音没有可转写的音频。") }
        let contentDuration = Double(writtenFrames) / mono.sampleRate
        var references: [SpeakerSampleFusion.Reference] = []
        if prefixCount > 0 {
            let earlierSources = Array(sources.prefix(prefixCount))
            let earlierURLs = Dictionary(zip(earlierSources.map(\.fileName), urls.prefix(prefixCount)), uniquingKeysWith: { first, _ in first })
            let referencesToAppend = SpeakerSampleFusion.samples(from: previousLines, sources: earlierSources, keeping: samples)
            // Keep each sample separate from the original speech and other samples.
            let gap = AVAudioFrameCount(mono.sampleRate * 0.7)
            guard let silence = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: gap),
                  let channel = silence.floatChannelData?[0] else { throw ModelFailure("无法准备样本间隔。") }
            silence.frameLength = gap
            channel.update(repeating: 0, count: Int(gap))
            for sample in referencesToAppend {
                guard let source = earlierURLs[sample.fileName], sample.start < sample.end else { continue }
                try file.write(from: silence)
                writtenFrames += AVAudioFramePosition(gap)
                let begin = Double(writtenFrames) / mono.sampleRate
                let frames = try append(source, range: sample.start..<sample.end, to: file, buffer: output)
                writtenFrames += frames
                guard frames > 0 else { continue }
                references.append(.init(speakerID: sample.speakerID, start: begin, end: Double(writtenFrames) / mono.sampleRate))
            }
        }
        return RecordingCloudInput(start: sources[prefixCount].start, sources: sources,
                                   layout: .init(contentDuration: contentDuration, references: references))
    }

    private static func append(_ source: URL, range: Range<TimeInterval>? = nil, to file: AVAudioFile,
                               buffer output: AVAudioPCMBuffer) throws -> AVAudioFramePosition {
        let input = try AVAudioFile(forReading: source)
        let format = input.processingFormat
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0,
              let converter = AVAudioConverter(from: format, to: output.format),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_192) else {
            throw ModelFailure("录音格式无法转换。")
        }
        let end: AVAudioFramePosition
        if let range {
            guard range.lowerBound.isFinite, range.upperBound.isFinite, range.lowerBound >= 0 else { return 0 }
            func frame(at time: TimeInterval) -> AVAudioFramePosition {
                let position = time * format.sampleRate
                guard position < Double(input.length) else { return input.length }
                return AVAudioFramePosition(position)
            }
            input.framePosition = frame(at: range.lowerBound)
            end = frame(at: range.upperBound)
        } else {
            end = input.length
        }
        var total: AVAudioFramePosition = 0
        var readError: Error?
        while true {
            try Task.checkCancellation()
            var conversionError: NSError?
            let status = converter.convert(to: output, error: &conversionError) { requested, state in
                let remaining = end - input.framePosition
                guard remaining > 0 else {
                    state.pointee = .endOfStream
                    return nil
                }
                guard requested > 0 else {
                    state.pointee = .noDataNow
                    return nil
                }
                do {
                    let count = min(AVAudioFramePosition(min(requested, buffer.frameCapacity)), remaining)
                    try input.read(into: buffer, frameCount: AVAudioFrameCount(count))
                    state.pointee = buffer.frameLength > 0 ? .haveData : .endOfStream
                    return buffer.frameLength > 0 ? buffer : nil
                } catch {
                    readError = error
                    state.pointee = .endOfStream
                    return nil
                }
            }
            if let readError { throw readError }
            if let conversionError { throw conversionError }
            guard status != .error else { throw ModelFailure("录音转换失败。") }
            if output.frameLength > 0 {
                try file.write(from: output)
                total += AVAudioFramePosition(output.frameLength)
            }
            if status == .endOfStream { return total }
            guard output.frameLength > 0 else { throw ModelFailure("录音转换没有产生数据。") }
        }
    }
}
