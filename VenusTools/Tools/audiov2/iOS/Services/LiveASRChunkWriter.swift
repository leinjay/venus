import AVFoundation

// The capture tap writes the original file independently; rotating these small ASR files
// never stops the audio engine or changes the original samples.
struct LiveChunkTiming: Codable { let start: Double; let end: Double }

final class LiveASRChunkWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let directory: URL
    private let format: AVAudioFormat
    private let onChunk: @Sendable (LiveChunkTiming) -> Void
    private var output: AVAudioFile?
    private var index = 0
    private var frames: AVAudioFramePosition = 0
    private var recent: [AVAudioPCMBuffer] = []
    private var recentFrames: AVAudioFramePosition = 0
    private var hasNewAudio = false
    private var invalid = false
    private var totalFrames: AVAudioFramePosition = 0

    init(directory: URL, format: AVAudioFormat, onChunk: @escaping @Sendable (LiveChunkTiming) -> Void) throws {
        self.directory = directory
        self.format = format
        self.onChunk = onChunk
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("open", isDirectory: true), withIntermediateDirectories: true)
    }
    private func chunkURL(_ index: Int) -> URL { directory.appendingPathComponent(String(format: "%06d.wav", index)) }
    private func openURL(_ index: Int) -> URL { directory.appendingPathComponent("open", isDirectory: true).appendingPathComponent(String(format: "%06d.wav", index)) }
    func write(_ buffer: AVAudioPCMBuffer, level: Double, retained: AVAudioPCMBuffer?) throws {
        lock.lock(); defer { lock.unlock() }
        guard !invalid else { return }
        if output == nil { output = try AVAudioFile(forWriting: openURL(index), settings: format.settings) }
        try output?.write(from: buffer)
        frames += AVAudioFramePosition(buffer.frameLength)
        totalFrames += AVAudioFramePosition(buffer.frameLength)
        hasNewAudio = true
        if let copy = retained {
            recent.append(copy); recentFrames += AVAudioFramePosition(copy.frameLength)
            let target = AVAudioFramePosition(format.sampleRate)
            while recent.count > 1, recentFrames - AVAudioFramePosition(recent[0].frameLength) >= target {
                recentFrames -= AVAudioFramePosition(recent.removeFirst().frameLength)
            }
        }
        let seconds = Double(frames) / format.sampleRate
        if seconds >= 12 || (seconds >= 8 && level < 0.08) { try rotate() }
    }
    private func rotate() throws {
        guard output != nil, hasNewAudio else { return }
        output = nil
        let completed = chunkURL(index)
        let timing = try writeMetadata(for: index)
        try FileManager.default.moveItem(at: openURL(index), to: completed)
        index += 1
        onChunk(timing)
        output = try AVAudioFile(forWriting: openURL(index), settings: format.settings)
        frames = 0
        for buffer in recent { try output?.write(from: buffer); frames += AVAudioFramePosition(buffer.frameLength) }
        hasNewAudio = false
    }
    func invalidate() { lock.lock(); invalid = true; lock.unlock() }
    private func writeMetadata(for index: Int) throws -> LiveChunkTiming {
        let metadata = LiveChunkTiming(start: Double(max(0, totalFrames - frames)) / format.sampleRate,
                                end: Double(totalFrames) / format.sampleRate)
        try JSONEncoder().encode(metadata).write(to: chunkURL(index).deletingPathExtension().appendingPathExtension("json"), options: .atomic)
        return metadata
    }
    func finish() throws {
        lock.lock(); defer { lock.unlock() }
        output = nil
        guard !invalid else { return }
        defer { invalid = true }
        if hasNewAudio {
            let timing = try writeMetadata(for: index)
            try FileManager.default.moveItem(at: openURL(index), to: chunkURL(index))
            onChunk(timing)
        } else { try? FileManager.default.removeItem(at: openURL(index)) }
        try Data().write(to: directory.appendingPathComponent("complete"), options: .atomic)
    }
    static func copy(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let result = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else { return nil }
        result.frameLength = source.frameLength
        let from = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
        let to = UnsafeMutableAudioBufferListPointer(result.mutableAudioBufferList)
        for index in 0..<min(from.count, to.count) {
            guard let src = from[index].mData, let dst = to[index].mData else { return nil }
            memcpy(dst, src, min(Int(from[index].mDataByteSize), Int(to[index].mDataByteSize)))
        }
        return result
    }
}
