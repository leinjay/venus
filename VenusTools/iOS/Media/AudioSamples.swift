import AVFoundation

enum AudioSamples {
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
