import XCTest
@testable import VenusRecordingCore

final class RecordingConversationTests: XCTestCase {
    func testInspectionPromptKeepsReportSectionsInOrder() {
        let prompt = RecordingAnalysisPrompt.inspectionSystem
        let headings = prompt.components(separatedBy: "\n").filter { $0.hasPrefix("## ") }
        XCTAssertEqual(headings, [
            "## 1、公司基本情况", "## 2、公司资质情况", "## 3、公司业绩情况",
            "## 4、经营指标", "## 5、下游资源情况（如有）", "## 6、外部资源情况（如有）"
        ])
        XCTAssertTrue(prompt.contains("标题："))
        XCTAssertTrue(prompt.contains("不输出分析过程、音频阶段、录音时间戳"))
    }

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
