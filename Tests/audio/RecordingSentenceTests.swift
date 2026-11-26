import XCTest
@testable import VenusRecordingCore

final class RecordingSentenceTests: XCTestCase {
    func testRecordingNumbersMigrateInDateOrderAndPersistAcrossOrigins() throws {
        let phone = VoiceRecording(id: UUID(), title: "手机", createdAt: Date(timeIntervalSince1970: 1),
                                   duration: 1, audioFileName: "phone.wav", transcript: "", summary: "", origin: .iPhone)
        let watch = VoiceRecording(id: UUID(), displayID: 101, title: "手表", createdAt: Date(timeIntervalSince1970: 2),
                                    duration: 1, audioFileName: "watch.wav", transcript: "", summary: "", origin: .appleWatch)
        let call = VoiceRecording(id: UUID(), title: "通话", createdAt: Date(timeIntervalSince1970: 3),
                                   duration: 1, audioFileName: "call.m4a", transcript: "", summary: "", origin: .callRecording)
        let data = try JSONEncoder().encode(VoiceRecordingCatalog(recordings: [call, watch, phone]))
        var catalog = try JSONDecoder().decode(VoiceRecordingCatalog.self, from: data)
        XCTAssertNil(catalog.recordings[2].displayID)
        XCTAssertTrue(catalog.assignDisplayIDs())
        XCTAssertEqual(catalog.recordings.map(\.displayID), [102, 101, 100])
        XCTAssertEqual(catalog.recordings.map(\.id), [call.id, watch.id, phone.id])

        var restored = try JSONDecoder().decode(VoiceRecordingCatalog.self, from: JSONEncoder().encode(catalog))
        XCTAssertEqual(restored.recordings, catalog.recordings)
        XCTAssertFalse(restored.assignDisplayIDs())
    }

    func testLegacySpeakerTimestampsSkipInvalidRowsAndKeepStableIDs() {
        var recording = VoiceRecording(id: UUID(), title: "录音", createdAt: Date(), duration: 4_000,
                                       audioFileName: "test.wav", transcript: "纯文本", summary: "", origin: .iPhone)
        recording.speakerTranscript = """
        [00:01.25] 说话人 1：第一句
        [0:1e300] 说话人 1：超出整数范围
        [0:300000000000] 说话人 1：超出 UUID 时间字段
        [0:nan] 说话人 1：非数字
        [0::4] 说话人 1：缺少一段时间
        [0:坏:5] 说话人 1：格式错误
        [01:02:03.5] 说话人 2：第二句
        """
        let lines = recording.sourceTranscriptLines
        XCTAssertEqual(lines.map(\.text), ["第一句", "第二句"])
        XCTAssertEqual(lines.map(\.start), [1.25, 3_723.5])
        XCTAssertEqual(lines.map(\.speakerID), [0, 1])
        XCTAssertEqual(lines.map(\.id), recording.sourceTranscriptLines.map(\.id))

        recording.speakerTranscript = "[0:1e300] 说话人 1：无有效时间"
        XCTAssertEqual(recording.sourceTranscriptLines.map(\.text), ["纯文本"])
    }

    func testExtremeRecordingDurationsAndSpeakerIDsCanBeDisplayed() {
        XCTAssertEqual(RecordingTime.wholeSeconds(122.9), 122)
        for time in [-1, .nan, .infinity, Double(Int.max), Double.greatestFiniteMagnitude] {
            XCTAssertEqual(RecordingTime.wholeSeconds(time), 0)
        }
        let profile = RecordingSpeakerProfile(id: Int.max, speechDuration: 1, voiceEstimate: .unknown)
        XCTAssertEqual(profile.label, "说话人 \(UInt(Int.max) + 1)")
    }

    func testAlignmentPreservesQwenTextAcrossChineseAndEnglishWords() throws {
        let text = "「你好，Venus!」"
        let words = [
            RecordingAlignmentWord(text: "你", start: 0.16, end: 0.32),
            RecordingAlignmentWord(text: "好", start: 0.32, end: 0.56),
            RecordingAlignmentWord(text: "Venus", start: 0.72, end: 1.20),
        ]
        let result = try XCTUnwrap(RecordingAlignmentWord.restoringText(text, from: words, duration: 2))
        XCTAssertEqual(result.map(\.text).joined(), text)
        XCTAssertEqual(result.map(\.start), [0.16, 0.32, 0.72])
        XCTAssertEqual(result.last?.end, 1.2)
    }

    func testAlignmentRejectsMissingWordsAndOutOfRangeTimestamps() {
        let word = RecordingAlignmentWord(text: "好", start: 0.2, end: 0.5)
        XCTAssertNil(RecordingAlignmentWord.restoringText("你好", from: [word], duration: 1))
        XCTAssertNil(RecordingAlignmentWord.restoringText("好", from: [word], duration: 0.25))
    }

    func testPendingTranscriptionPersistsAndOlderRecordingsRemainReadable() throws {
        var recording = VoiceRecording(id: UUID(), title: "录音", createdAt: Date(), duration: 1, audioFileName: "test.wav", transcript: "字幕", summary: "", origin: .iPhone)
        recording.qwenTranscriptionPending = true
        recording.qwenTranscriptionCompleted = true
        let encoded = try JSONEncoder().encode(recording)
        let restored = try JSONDecoder().decode(VoiceRecording.self, from: encoded)
        XCTAssertTrue(restored.qwenTranscriptionPending)
        XCTAssertTrue(restored.qwenTranscriptionCompleted)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "qwenTranscriptionPending")
        object.removeValue(forKey: "qwenTranscriptionCompleted")
        let legacy = try JSONSerialization.data(withJSONObject: object)
        let oldRecording = try JSONDecoder().decode(VoiceRecording.self, from: legacy)
        XCTAssertFalse(oldRecording.qwenTranscriptionPending)
        XCTAssertFalse(oldRecording.qwenTranscriptionCompleted)
    }
    func testNaturalSentencesPreserveDecimalAndText() {
        XCTAssertEqual(RecordingSentences.split("预算3.5万元。明天确认！可以吗？"), ["预算3.5万元。", "明天确认！", "可以吗？"])
    }
    func testEstimatedSentenceTimesCoverOriginalWindowAndKeepSpeaker() {
        let line = RecordingTranscriptLine(start: 20, end: 40, speakerID: 2, text: "第一句。第二句更长。")
        let result = RecordingSentences.lines(line)
        XCTAssertEqual(result.count, 2)
        XCTAssertEqual(result.first?.start, 20)
        XCTAssertEqual(result.last?.end, 40)
        XCTAssertEqual(result[0].end, result[1].start)
        XCTAssertTrue(result.allSatisfy { $0.speakerID == 2 })
        XCTAssertEqual(result.map(\.id), RecordingSentences.lines(line).map(\.id))
        XCTAssertEqual(Set(result.map(\.id)).count, 2)
    }
}

final class RecordingTranscriptFusionTests: XCTestCase {
    func testOverlapRemovalAndConservativeShortMatch() {
        XCTAssertEqual(RecordingTranscriptFusion.append("今天的天气很好", to: "我们看看今天的天"), "我们看看今天的天气很好")
        XCTAssertEqual(RecordingTranscriptFusion.append("好好休息", to: "他说好"), "他说好好好休息")
        XCTAssertEqual(RecordingTranscriptFusion.append("", to: "内容"), "内容")
    }
}

final class RecordingSpeakerParagraphTests: XCTestCase {
    func testConsecutiveSpeakerMergesAcrossSentencesAndPausesWithoutChangingSource() {
        let source = [
            RecordingTranscriptLine(start: 1, end: 3, speakerID: 0, text: "陕西有一家"),
            RecordingTranscriptLine(start: 4, end: 6, speakerID: 0, text: "餐饮连锁店，"),
            RecordingTranscriptLine(start: 9, end: 12, speakerID: 0, text: "叫“味加凉皮”。第二句。"),
        ]
        let result = RecordingSpeakerParagraphs.lines(source)
        XCTAssertEqual(result.count, 1)
        XCTAssertEqual(result.first?.text, "陕西有一家餐饮连锁店，叫“味加凉皮”。第二句。")
        XCTAssertEqual(result.first?.id, source.first?.id)
        XCTAssertEqual(result.first?.start, 1)
        XCTAssertEqual(result.first?.end, 12)
        XCTAssertEqual(result.first?.speakerLabel { "说话人\($0)" }, "说话人0")
        XCTAssertEqual(source.count, 3)
        XCTAssertEqual(source[0].end, 3)
        XCTAssertEqual(result, RecordingSpeakerParagraphs.lines(source))
    }

    func testSpeakerChangesAndUnknownSpeechBreakParagraphs() {
        let source = [
            RecordingTranscriptLine(start: 0, end: 1, speakerID: 0, text: "A。"),
            RecordingTranscriptLine(start: 1, end: 2, speakerID: 1, text: "B。"),
            RecordingTranscriptLine(start: 2, end: 3, speakerID: 0, text: "A回来。"),
            RecordingTranscriptLine(start: 3, end: 4, speakerID: nil, text: "未知。"),
            RecordingTranscriptLine(start: 4, end: 5, speakerID: nil, text: "仍未知。"),
            RecordingTranscriptLine(start: 5, end: 6, speakerID: 0, text: "A最后。"),
        ]
        XCTAssertEqual(RecordingSpeakerParagraphs.lines(source), source)
        XCTAssertTrue(RecordingSpeakerParagraphs.lines([]).isEmpty)
    }

    func testUncertainAndSimultaneousSpeechKeepDistinctLabelsAndText() {
        let source = [
            RecordingTranscriptLine(start: 0, end: 1, speakerID: nil, text: "Hello, ", candidateSpeakerIDs: [0, 1]),
            RecordingTranscriptLine(start: 1, end: 2, speakerID: nil, text: "world!", candidateSpeakerIDs: [1, 0]),
            RecordingTranscriptLine(start: 2, end: 3, speakerID: nil, text: "一起说。", simultaneousSpeakerIDs: [0, 1]),
            RecordingTranscriptLine(start: 3, end: 4, speakerID: nil, text: "继续。", simultaneousSpeakerIDs: [1, 0]),
            RecordingTranscriptLine(start: 4, end: 5, speakerID: nil, text: "另一组。", simultaneousSpeakerIDs: [1, 2]),
        ]
        let result = RecordingSpeakerParagraphs.lines(source)
        XCTAssertEqual(result.map(\.text), ["Hello, world!", "一起说。继续。", "另一组。"])
        XCTAssertEqual(result.map { $0.speakerLabel { "说话人\($0)" } },
                       ["可能是 说话人0 / 说话人1", "说话人0、说话人1 同时讲话", "说话人1、说话人2 同时讲话"])
        XCTAssertEqual(result.map(\.text).joined(), source.map(\.text).joined())
    }
}

final class RecordingSpeakerAlignmentTests: XCTestCase {
    func testOverlappingVoicesAreDistinctFromUncertainAttribution() {
        let overlap = [(start: 0.0, end: 2.0, id: 0), (start: 0.5, end: 1.5, id: 1), (start: 0.8, end: 1.1, id: 2)]
        XCTAssertEqual(RecordingSpeakerAttribution.classify(start: 0, end: 2, speakers: overlap), .simultaneous([0, 1, 2]))
        XCTAssertEqual(RecordingSpeakerAttribution.classify(start: 0.5, end: 0.75, speakers: overlap), .simultaneous([0, 1]))

        let turns = [(start: 0.0, end: 1.0, id: 0), (start: 1.0, end: 2.0, id: 1)]
        XCTAssertEqual(RecordingSpeakerAttribution.classify(start: 0, end: 2, speakers: turns), .candidates(0, 1))
        XCTAssertEqual(RecordingSpeakerAttribution.classify(start: 0, end: 1.1, speakers: turns), .single(0))
    }

    func testAdjacentOverlapDoesNotInventThreeWaySpeech() {
        let speakers = [(start: 0.0, end: 1.0, id: 0), (start: 0.5, end: 2.0, id: 1), (start: 1.0, end: 2.0, id: 2)]
        XCTAssertEqual(RecordingSpeakerAttribution.classify(start: 0, end: 2, speakers: speakers), .simultaneous([1, 2]))
        let repeated = [(start: 0.0, end: 1.0, id: 0), (start: 0.0, end: 1.0, id: 0), (start: 1.0, end: 2.0, id: 1)]
        XCTAssertEqual(RecordingSpeakerAttribution.classify(start: 0, end: 2, speakers: repeated), .candidates(0, 1))
    }

    func testGapUsesNearestDetectedVoices() {
        let speakers = [(start: 1.0, end: 2.0, id: 0), (start: 2.5, end: 3.0, id: 1)]
        XCTAssertEqual(RecordingSpeakerAttribution.classify(start: 2.05, end: 2.1, speakers: speakers), .single(0))
        XCTAssertEqual(RecordingSpeakerAttribution.classify(start: 2.18, end: 2.31, speakers: speakers), .candidates(0, 1))
        XCTAssertEqual(RecordingSpeakerAttribution.classify(start: 5, end: 7, speakers: speakers), .single(1))
        XCTAssertNil(RecordingSpeakerAttribution.classify(start: 0, end: 1, speakers: []))
    }

    func testSpeakerLabelsSurviveSavingAndSentenceSplitting() throws {
        let candidates = RecordingTranscriptLine(start: 1.4, end: 2.2, speakerID: nil, text: "你好。再见。", candidateSpeakerIDs: [0, 1])
        let group = RecordingTranscriptLine(start: 2.2, end: 3, speakerID: nil, text: "好。是的。", simultaneousSpeakerIDs: [1, 2, 3])
        let decoded = try JSONDecoder().decode([RecordingTranscriptLine].self, from: JSONEncoder().encode([candidates, group]))
        XCTAssertEqual(decoded, [candidates, group])
        XCTAssertEqual(RecordingSentences.lines(decoded[0]).map { $0.speakerLabel { "说话人\($0)" } },
                       ["可能是 说话人0 / 说话人1", "可能是 说话人0 / 说话人1"])
        XCTAssertEqual(RecordingSentences.lines(decoded[1]).map { $0.speakerLabel { "说话人\($0)" } },
                       ["说话人1、说话人2、说话人3 同时讲话", "说话人1、说话人2、说话人3 同时讲话"])
        let old = #"{"id":"00000000-0000-0000-0000-000000000001","start":0,"end":1,"speakerID":null,"text":"你好"}"#
        XCTAssertNil(try JSONDecoder().decode(RecordingTranscriptLine.self, from: Data(old.utf8)).speakerLabel { "说话人\($0)" })
    }
}
