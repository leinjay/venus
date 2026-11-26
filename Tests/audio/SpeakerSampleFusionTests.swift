import XCTest
@testable import VenusRecordingCore

final class SpeakerSampleFusionTests: XCTestCase {
    func testMalformedPreviousSamplesAreReplacedWithValidRanges() {
        let source = SpeakerSampleFusion.Source(fileName: "a.wav", start: 0, duration: 10)
        let line = RecordingTranscriptLine(start: 1, end: 4, speakerID: 0, text: "已有可用语音。")
        let invalid = [
            SpeakerSampleFusion.Sample(speakerID: 0, fileName: "a.wav", start: 5, end: 2),
            .init(speakerID: 0, fileName: "a.wav", start: 2, end: 2),
            .init(speakerID: 0, fileName: "a.wav", start: .infinity, end: 2),
            .init(speakerID: 0, fileName: "a.wav", start: 2, end: .nan),
        ]
        let expected = SpeakerSampleFusion.Sample(speakerID: 0, fileName: "a.wav", start: 1, end: 4)
        for sample in invalid {
            XCTAssertEqual(SpeakerSampleFusion.samples(from: [line], sources: [source], keeping: [sample]), [expected])
        }
    }

    func testSamplesKeepExistingRangesAndChooseSingleSpeakerSpeechForNewVoices() {
        let prior = SpeakerSampleFusion.Sample(speakerID: 0, fileName: "a.wav", start: 1, end: 4)
        let lines = [
            RecordingTranscriptLine(start: 1, end: 4, speakerID: 0, text: "已经保存。"),
            RecordingTranscriptLine(start: 8, end: 13, speakerID: 1, text: "跨两个录音。"),
            RecordingTranscriptLine(start: 13, end: 19, speakerID: 1, text: "位置更靠后，且包含足够多的发言。"),
            RecordingTranscriptLine(start: 14, end: 16, speakerID: 2, text: "同时说话。"),
            RecordingTranscriptLine(start: 20, end: 23, speakerID: 1, text: "没有重叠的一句。")
        ]
        let sources: [SpeakerSampleFusion.Source] = [
            .init(fileName: "a.wav", start: 0, duration: 10),
            .init(fileName: "b.wav", start: 10, duration: 15)
        ]
        let samples = SpeakerSampleFusion.samples(from: lines, sources: sources, keeping: [prior])
        XCTAssertEqual(samples, [prior, .init(speakerID: 1, fileName: "b.wav", start: 10, end: 13)])
    }

    func testReferencesRestoreExistingIDsAndAreExcludedFromTranscript() {
        let layout = SpeakerSampleFusion.Layout(contentDuration: 8, references: [
            .init(speakerID: 0, start: 8.7, end: 11.7),
            .init(speakerID: 1, start: 12.4, end: 15.4)
        ])
        let output = SpeakerSampleFusion.fuse([
            sentence(0, 2, 5, "旧 B 的补录"),
            sentence(2, 4, 9, "新说话人"),
            sentence(4, 7.5, 3, "旧 A 的补录"),
            sentence(8.9, 11.6, 3, "A 的样本"),
            sentence(12.5, 15, 5, "B 的样本")
        ], layout: layout, existingSpeakerIDs: [0, 1])

        XCTAssertEqual(output.map(\.speakerID), [1, 2, 0])
        XCTAssertEqual(output.map(\.text), ["旧 B 的补录", "新说话人", "旧 A 的补录"])
        XCTAssertEqual(output.map(\.start), [0, 2, 4])
    }

    func testMergedCloudClusterDoesNotClaimEitherReferenceSpeaker() {
        let layout = SpeakerSampleFusion.Layout(contentDuration: 4, references: [
            .init(speakerID: 0, start: 5, end: 7),
            .init(speakerID: 1, start: 8, end: 10)
        ])
        let lines = SpeakerSampleFusion.fuse([
            sentence(0, 3, 7, "补录文字"),
            sentence(5, 7, 7, "样本 A"),
            sentence(8, 10, 7, "样本 B")
        ], layout: layout, existingSpeakerIDs: [0, 1])
        XCTAssertEqual(lines.map(\.speakerID), [2])
    }

    func testSentenceCrossingTheCutOnlyKeepsContentWords() {
        let layout = SpeakerSampleFusion.Layout(contentDuration: 4, references: [
            .init(speakerID: 0, start: 4.7, end: 7)
        ])
        var combined = sentence(3, 7, 8, "补录。旧样本。")
        combined.words = [
            .init(start: 3, end: 3.8, text: "补录。"),
            .init(start: 4.9, end: 6.9, text: "旧样本。")
        ]
        let lines = SpeakerSampleFusion.fuse([combined], layout: layout, existingSpeakerIDs: [0])
        XCTAssertEqual(lines.map(\.text), ["补录。"])
        XCTAssertEqual(lines.map(\.end), [3.8])
        XCTAssertTrue(SpeakerSampleFusion.fuse([sentence(3, 7, 8, "混合文字")], layout: layout,
                                              existingSpeakerIDs: [0]).isEmpty)
    }

    private func sentence(_ start: Double, _ end: Double, _ speaker: Int, _ text: String) -> SpeakerSampleFusion.Sentence {
        .init(line: .init(start: start, end: end, speakerID: speaker, text: text))
    }
}
