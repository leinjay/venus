import XCTest
@testable import VenusRecordingCore

final class RecordingAudioQualityTests: XCTestCase {
    func testCaptureQualityUsesExpectedLibraryFileNames() {
        let id = UUID()
        XCTAssertEqual(RecordingCaptureQuality.high.fileName(for: id), "\(id.uuidString).wav")
        XCTAssertEqual(RecordingCaptureQuality.ordinary.fileName(for: id), "\(id.uuidString).m4a")
    }

    func testLegacyQualityMetadataDoesNotChangeExistingAudioReferences() throws {
        let id = UUID()
        let supplementID = UUID()
        let ordinaryFile = "\(id.uuidString).wav.ordinary.m4a"
        let originalFile = "\(supplementID.uuidString).wav"
        var original = VoiceRecording(id: id, title: "录音", createdAt: Date(timeIntervalSince1970: 100), duration: 15,
                                      audioFileName: ordinaryFile, transcript: "", summary: "", origin: .iPhone,
                                      supplementalSegments: [
                                        .init(id: supplementID, audioFileName: originalFile, duration: 5, transcript: "补录",
                                              origin: .iPhone, createdAt: Date(timeIntervalSince1970: 500))
                                      ])
        original.speakerSamples = [.init(speakerID: 2, fileName: ordinaryFile, start: 2, end: 4)]
        let encoded = try JSONEncoder().encode(original)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json["audioQuality"] = ["scheduled": ["_0": 120_000]]

        let loaded = try JSONDecoder().decode(VoiceRecording.self, from: JSONSerialization.data(withJSONObject: json))

        XCTAssertEqual(loaded, original)
        XCTAssertEqual(loaded.audioFileNames, [ordinaryFile, originalFile])
        XCTAssertEqual(RecordingStorage.recordingID(forAudioFileName: ordinaryFile), id)
        XCTAssertEqual(RecordingStorage.recordingID(forAudioFileName: originalFile), supplementID)
        let reencoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(loaded)) as? [String: Any])
        XCTAssertNil(reencoded["audioQuality"])
    }
}
