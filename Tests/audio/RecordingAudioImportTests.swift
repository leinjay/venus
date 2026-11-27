import AVFoundation
import XCTest
@testable import VenusAudioInbox

final class RecordingAudioImportTests: XCTestCase {
    private let files = FileManager.default
    private var wave: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("VenusTools/iOS/Resources/transcription-probe.wav")
    }

    private func temporaryDirectory() throws -> URL {
        let directory = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    func testDirectImportEncodesWaveAndCopiesExistingAACWithoutReencoding() throws {
        let library = try temporaryDirectory()
        let external = try temporaryDirectory().appendingPathComponent("通话.wav")
        try files.copyItem(at: wave, to: external)
        let oldData = try Data(contentsOf: external)
        let item = try SharedAudioInbox.importAudioFile(external, into: library)
        let output = library.appendingPathComponent(item.audioFileName)
        XCTAssertEqual(item.title, "通话")
        XCTAssertEqual(output.pathExtension, "m4a")
        XCTAssertEqual(try AVAudioFile(forReading: output).fileFormat.settings[AVFormatIDKey] as? AudioFormatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(try Data(contentsOf: external), oldData)
        let input = try AVAudioFile(forReading: external)
        XCTAssertEqual(item.duration, Double(input.length) / input.fileFormat.sampleRate, accuracy: 0.1)

        let copy = try SharedAudioInbox.importAudioFile(output, into: library)
        XCTAssertNotEqual(item.id, copy.id)
        XCTAssertEqual(try Data(contentsOf: library.appendingPathComponent(copy.audioFileName)), try Data(contentsOf: output))
    }

    func testM4AFilenameAloneDoesNotBypassEncoding() throws {
        let library = try temporaryDirectory()
        let source = try temporaryDirectory().appendingPathComponent("通话.m4a")
        try files.copyItem(at: wave, to: source)
        let item = try SharedAudioInbox.importAudioFile(source, into: library)
        let output = try AVAudioFile(forReading: library.appendingPathComponent(item.audioFileName))
        XCTAssertEqual(output.fileFormat.settings[AVFormatIDKey] as? AudioFormatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(try Data(contentsOf: source), try Data(contentsOf: wave))
    }

    func testAppleLosslessM4AConvertsBothChannelsToAAC() throws {
        let source = try temporaryDirectory().appendingPathComponent("通话.m4a")
        do {
            let file = try AVAudioFile(forWriting: source, settings: [
                AVFormatIDKey: kAudioFormatAppleLossless, AVSampleRateKey: 48_000,
                AVNumberOfChannelsKey: 2, AVEncoderBitDepthHintKey: 16
            ])
            let samples = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 24_000))
            samples.frameLength = samples.frameCapacity
            let channels = try XCTUnwrap(samples.floatChannelData)
            for index in 0..<Int(samples.frameLength) {
                channels[0][index] = 0.3 * sin(Float(index) * 0.1)
                channels[1][index] = 0.3 * sin(Float(index) * 0.2)
            }
            try file.write(from: samples)
        }
        let library = try temporaryDirectory()
        let item = try SharedAudioInbox.importAudioFile(source, into: library)
        let output = try AVAudioFile(forReading: library.appendingPathComponent(item.audioFileName))
        XCTAssertEqual(output.fileFormat.settings[AVFormatIDKey] as? AudioFormatID, kAudioFormatMPEG4AAC)
        XCTAssertEqual(output.processingFormat.channelCount, 2)
        let decoded = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: output.processingFormat, frameCapacity: 8192))
        try output.read(into: decoded)
        let channels = try XCTUnwrap(decoded.floatChannelData)
        for channel in 0..<2 {
            let samples = UnsafeBufferPointer(start: channels[channel], count: Int(decoded.frameLength))
            XCTAssertGreaterThan(samples.max() ?? 0, 0.1)
        }
    }

    func testInterruptedLegacyShareBatchResumesUsingItsOriginalIDs() throws {
        let library = try temporaryDirectory()
        let batch = try temporaryDirectory()
        let manifest = batch.appendingPathComponent("manifest.json")
        let first = try SharedAudioInbox.stageAudio(wave, suggestedName: "第一次通话.wav", in: batch)
        let second = try SharedAudioInbox.stageAudio(wave, suggestedName: "第二次通话.wav", in: batch)
        try JSONEncoder().encode([first, second]).write(to: manifest)
        let secondSource = batch.appendingPathComponent(second.audioFileName)
        try files.removeItem(at: secondSource)
        do {
            _ = try SharedAudioInbox.stageForImport(batch, in: library, excluding: [])
            XCTFail("A missing source should leave the batch pending")
        } catch {}

        let firstDestination = library.appendingPathComponent("\(first.id).m4a")
        let beforeRetry = try Data(contentsOf: firstDestination)
        try files.copyItem(at: wave, to: secondSource)
        let result = try SharedAudioInbox.stageForImport(batch, in: library, excluding: [])
        XCTAssertEqual(result.map(\.id), [first.id, second.id])
        XCTAssertEqual(result.map(\.audioFileName), ["\(first.id).m4a", "\(second.id).m4a"])
        XCTAssertEqual(try Data(contentsOf: firstDestination), beforeRetry)
        XCTAssertEqual(try files.contentsOfDirectory(atPath: library.path).sorted(), result.map(\.audioFileName).sorted())
        let alreadyImported = try SharedAudioInbox.stageForImport(batch, in: library, excluding: Set(result.map(\.id)))
        XCTAssertTrue(alreadyImported.isEmpty)
    }
}
