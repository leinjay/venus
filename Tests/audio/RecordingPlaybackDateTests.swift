import XCTest
@testable import VenusRecordingCore

final class RecordingPlaybackDateTests: XCTestCase {
    func testPlaybackDateClampsToRecordingAndUsesTheOriginalStart() {
        let start = Date(timeIntervalSince1970: 1_795_598_395)
        let recording = VoiceRecording(id: UUID(), title: "录音", createdAt: start, duration: 10,
                                       audioFileName: "original.wav", transcript: "", summary: "", origin: .iPhone)

        XCTAssertEqual(recording.playbackDate(at: -3), start)
        XCTAssertEqual(recording.playbackDate(at: .nan), start)
        XCTAssertEqual(recording.playbackDate(at: 6), start.addingTimeInterval(6))
        XCTAssertEqual(recording.playbackDate(at: 12), start.addingTimeInterval(10))
    }

    func testPlaybackDateFollowsEachSupplementsCaptureTime() {
        let start = Date(timeIntervalSince1970: 1_795_598_395)
        let firstSupplement = start.addingTimeInterval(86_400)
        let secondSupplement = firstSupplement.addingTimeInterval(3_600)
        let segments = [
            RecordingAudioSegment(id: UUID(), audioFileName: "first.wav", duration: 15,
                                  transcript: "", origin: .iPhone, createdAt: firstSupplement),
            RecordingAudioSegment(id: UUID(), audioFileName: "watch.m4a", duration: 20,
                                  transcript: "", origin: .appleWatch, createdAt: secondSupplement),
        ]
        let recording = VoiceRecording(id: UUID(), title: "录音", createdAt: start, duration: 45,
                                       audioFileName: "original.wav", transcript: "", summary: "", origin: .iPhone,
                                       supplementalSegments: segments)

        XCTAssertEqual(recording.playbackDate(at: 9), start.addingTimeInterval(9))
        XCTAssertEqual(recording.playbackDate(at: 10), firstSupplement)
        XCTAssertEqual(recording.playbackDate(at: 12), firstSupplement.addingTimeInterval(2))
        XCTAssertEqual(recording.playbackDate(at: 25), secondSupplement)
        XCTAssertEqual(recording.playbackDate(at: 45), secondSupplement.addingTimeInterval(20))
    }
}
