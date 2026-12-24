import XCTest
@testable import VenusRecordingCore

final class RecordingConversationTests: XCTestCase {
    func testNewAndLegacyRecordingRepliesRemainReadable() throws {
        var reply = RecordingAnalysisMessage(role: .assistant, text: "会议摘要")
        let old = try JSONEncoder().encode(reply)
        XCTAssertNil(try JSONDecoder().decode(RecordingAnalysisMessage.self, from: old).analysisData)
        reply.analysisData = Data("只存摘要".utf8)
        let restored = try JSONDecoder().decode(RecordingAnalysisMessage.self, from: JSONEncoder().encode(reply))
        XCTAssertEqual(restored, reply)
        XCTAssertEqual(restored.text, "会议摘要")
    }
}
