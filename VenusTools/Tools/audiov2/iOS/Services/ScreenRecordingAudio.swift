import AVFoundation
import CoreMedia
import Foundation

@MainActor
protocol DeviceAudioCapture: AnyObject {
    var id: UUID { get }
    var format: AVAudioFormat { get }
    func start(includingMicrophone: Bool, receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws
    func replaceReceiver(_ receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void)
    func finishReceiving()
    func stop() async
}

#if compiler(>=6.4) && canImport(ScreenCaptureKit)
import ScreenCaptureKit

@available(iOS 27, *)
@MainActor
final class ScreenRecordingAudio: NSObject, DeviceAudioCapture, SCContentSharingPickerObserver {
    let id: UUID
    let format: AVAudioFormat
    private let output: ScreenRecordingAudioOutput
    private var stream: SCStream?
    private var pickerContinuation: CheckedContinuation<SCContentFilter, Error>?
    private var priorPickerConfiguration: SCContentSharingPickerConfiguration?
    private var pickerWasActive = false
    private var pickerActivated = false

    init(id: UUID, onStopped: @escaping @Sendable (Error) -> Void) {
        self.id = id
        let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1)!
        self.format = format
        output = ScreenRecordingAudioOutput(format: format, onStopped: onStopped)
    }

    func start(includingMicrophone: Bool, receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void) async throws {
        let filter = try await selectDisplay(includingMicrophone: includingMicrophone)
        try Task.checkCancellation()
        guard !includingMicrophone || filter.isMicrophoneEnabled else {
            throw ModelFailure("请选择「全部声音」并在系统提示中打开麦克风。")
        }

        let configuration = SCStreamConfiguration()
        configuration.capturesAudio = true
        configuration.sampleRate = Int(format.sampleRate)
        configuration.channelCount = Int(format.channelCount)

        let stream = SCStream(filter: filter, configuration: configuration, delegate: output)
        self.stream = stream
        output.setReceiver(receive, mixing: includingMicrophone)
        try stream.addStreamOutput(output, type: .audio, sampleHandlerQueue: output.queue)
        if includingMicrophone {
            try stream.addStreamOutput(output, type: .microphone, sampleHandlerQueue: output.queue)
        }
        try await stream.startCapture()
    }

    func replaceReceiver(_ receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void) {
        output.setReceiver(receive)
    }

    func finishReceiving() {
        output.finishReceiving()
    }

    func stop() async {
        finishSelection(.failure(CancellationError()))
        finishReceiving()
        if let stream {
            self.stream = nil
            try? await stream.stopCapture()
        }
        restorePickerActivation()
    }

    private func selectDisplay(includingMicrophone: Bool) async throws -> SCContentFilter {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                pickerContinuation = continuation
                let picker = SCContentSharingPicker.shared
                pickerWasActive = picker.isActive
                priorPickerConfiguration = picker.defaultConfiguration
                var configuration = SCContentSharingPickerConfiguration()
                configuration.showsMicrophoneControl = includingMicrophone
                picker.defaultConfiguration = configuration
                picker.add(self)
                picker.isActive = true
                pickerActivated = true
                picker.present()
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishSelection(.failure(CancellationError())) }
        }
    }

    private func finishSelection(_ result: Result<SCContentFilter, Error>) {
        guard let continuation = pickerContinuation else { return }
        pickerContinuation = nil
        let picker = SCContentSharingPicker.shared
        picker.remove(self)
        if let priorPickerConfiguration { picker.defaultConfiguration = priorPickerConfiguration }
        priorPickerConfiguration = nil
        if case .failure = result { restorePickerActivation() }
        continuation.resume(with: result)
    }

    private func restorePickerActivation() {
        guard pickerActivated else { return }
        SCContentSharingPicker.shared.isActive = pickerWasActive
        pickerActivated = false
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didCancelFor stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor in self.finishSelection(.failure(CancellationError())) }
    }

    nonisolated func contentSharingPicker(_ picker: SCContentSharingPicker, didUpdateWith filter: SCContentFilter, for stream: SCStream?) {
        guard stream == nil else { return }
        Task { @MainActor in self.finishSelection(.success(filter)) }
    }

    nonisolated func contentSharingPickerStartDidFailWithError(_ error: Error) {
        Task { @MainActor in self.finishSelection(.failure(error)) }
    }
}

// ScreenCaptureKit delivers both streams on one queue. The mixer uses their common
// presentation clock so that microphone and device samples overlap rather than alternate.
@available(iOS 27, *)
private final class ScreenRecordingAudioOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.venus.recording.device-audio")
    private let format: AVAudioFormat
    private let onStopped: @Sendable (Error) -> Void
    private var receive: (@Sendable (AVAudioPCMBuffer) -> Void)?
    private var mixer: ScreenAudioMixer?
    private var converters: [SCStreamOutputType: AVAudioConverter] = [:]

    init(format: AVAudioFormat, onStopped: @escaping @Sendable (Error) -> Void) {
        self.format = format
        self.onStopped = onStopped
    }

    func setReceiver(_ receive: @escaping @Sendable (AVAudioPCMBuffer) -> Void, mixing: Bool? = nil) {
        queue.sync {
            self.receive = receive
            if let mixing { mixer = mixing ? ScreenAudioMixer(format: format) : nil }
        }
    }

    func finishReceiving() {
        queue.sync {
            if let receive { mixer?.flush(to: receive) }
            receive = nil
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio || type == .microphone, let receive, sample.isValid, CMSampleBufferDataIsReady(sample) else { return }
        do {
            let pcm = try audioBuffer(from: sample, type: type)
            guard pcm.frameLength > 0 else { return }
            if let mixer {
                mixer.append(pcm, at: sample.presentationTimeStamp, to: receive)
            } else {
                receive(pcm)
            }
        } catch {
            mixer?.flush(to: receive)
            self.receive = nil
            onStopped(error)
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStopped(error)
    }

    private func audioBuffer(from sample: CMSampleBuffer, type: SCStreamOutputType) throws -> AVAudioPCMBuffer {
        let frameCount = sample.numSamples
        guard frameCount > 0, frameCount <= Int32.max, let description = sample.formatDescription else {
            throw ModelFailure("无法读取系统音频的采样格式。")
        }
        let inputFormat = AVAudioFormat(cmAudioFormatDescription: description)
        guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(frameCount)) else {
            throw ModelFailure("无法创建系统音频缓冲区。")
        }
        input.frameLength = AVAudioFrameCount(frameCount)
        let result = CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frameCount), into: input.mutableAudioBufferList)
        guard result == noErr else { throw ModelFailure("无法读取系统音频样本（\(result)）。") }
        if input.format == format { return input }

        let converter: AVAudioConverter
        if let cached = converters[type], cached.inputFormat == inputFormat {
            converter = cached
        } else {
            guard let newConverter = AVAudioConverter(from: inputFormat, to: format) else {
                throw ModelFailure("无法转换系统音频格式。")
            }
            // Presentation timestamps already locate each sample on the capture clock.
            newConverter.primeMethod = .none
            converters[type] = newConverter
            converter = newConverter
        }
        let capacity = AVAudioFrameCount(ceil(Double(input.frameLength) * format.sampleRate / inputFormat.sampleRate)) + 32
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw ModelFailure("无法创建系统音频缓冲区。")
        }
        var suppliedInput = false
        var conversionError: NSError?
        let status = converter.convert(to: converted, error: &conversionError) { _, result in
            guard !suppliedInput else { result.pointee = .noDataNow; return nil }
            suppliedInput = true
            result.pointee = .haveData
            return input
        }
        if status == .error { throw conversionError ?? ModelFailure("系统音频转换失败。") }
        return converted
    }
}
#endif

private final class ScreenAudioMixer {
    private let format: AVAudioFormat
    private let windowSize: Int64 = 2_400 // 50 ms at 48 kHz.
    private let holdback: Int64 = 7_200 // Allow the two capture queues to arrive 150 ms apart.
    private var windows: [Int64: [Float]] = [:]
    private var nextWindow: Int64?
    private var latestFrame: Int64?
    private var firstUnwrittenWindow: Int64?

    init(format: AVAudioFormat) {
        self.format = format
    }

    func append(_ input: AVAudioPCMBuffer, at timestamp: CMTime, to receive: (AVAudioPCMBuffer) -> Void) {
        guard timestamp.isNumeric, let samples = input.floatChannelData?[0] else { return }
        let start = timestamp.convertScale(Int32(format.sampleRate), method: .roundHalfAwayFromZero).value
        guard start >= 0 else { return }
        if let latestFrame, start - latestFrame > Int64(format.sampleRate * 2) {
            flush(to: receive)
            firstUnwrittenWindow = nil
        }

        let limit = start + Int64(input.frameLength)
        var frame = max(start, (firstUnwrittenWindow ?? 0) * windowSize)
        if frame < limit {
            nextWindow = min(nextWindow ?? frame / windowSize, frame / windowSize)
        }
        while frame < limit {
            let index = frame / windowSize
            let offset = frame % windowSize
            let count = min(windowSize - offset, limit - frame)
            var window = windows.removeValue(forKey: index) ?? Array(repeating: 0, count: Int(windowSize))
            for sample in 0..<Int(count) {
                window[Int(offset) + sample] += samples[Int(frame - start) + sample]
            }
            windows[index] = window
            frame += count
        }
        latestFrame = max(latestFrame ?? limit, limit)
        if let latestFrame { emit(until: max(0, latestFrame - holdback), flushPartialWindow: false, to: receive) }
    }

    func flush(to receive: (AVAudioPCMBuffer) -> Void) {
        if let latestFrame { emit(until: latestFrame, flushPartialWindow: true, to: receive) }
        windows.removeAll(keepingCapacity: true)
        nextWindow = nil
        latestFrame = nil
        firstUnwrittenWindow = nil
    }

    private func emit(until limit: Int64, flushPartialWindow: Bool, to receive: (AVAudioPCMBuffer) -> Void) {
        guard var index = nextWindow else { return }
        while index * windowSize < limit {
            let count = min(windowSize, limit - index * windowSize)
            guard count == windowSize || flushPartialWindow else { break }
            if let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(count)),
               let destination = buffer.floatChannelData?[0] {
                buffer.frameLength = AVAudioFrameCount(count)
                if let window = windows.removeValue(forKey: index) {
                    for sample in 0..<Int(count) { destination[sample] = min(1, max(-1, window[sample])) }
                } else {
                    destination.update(repeating: 0, count: Int(count))
                }
                receive(buffer)
            }
            index += 1
        }
        nextWindow = index
        firstUnwrittenWindow = index
    }
}
