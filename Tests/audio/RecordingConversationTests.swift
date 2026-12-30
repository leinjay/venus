import XCTest
@testable import VenusRecordingCore

final class RecordingConversationTests: XCTestCase {
    func testInspectionPromptKeepsReportSectionsInOrder() {
        let template = RecordingAnalysisTemplates().selected(for: UUID())
        XCTAssertEqual(template.name, "六项考察模板")
        XCTAssertEqual(template.reportRequest, RecordingAnalysisPrompt.inspectionRequest)
        let prompt = template.systemPrompt(forReport: true)
        XCTAssertEqual(prompt, RecordingAnalysisPrompt.inspectionSystem)
        let headings = prompt.components(separatedBy: "\n").filter { $0.hasPrefix("## ") }
        XCTAssertEqual(headings, [
            "## 1、公司基本情况", "## 2、公司资质情况", "## 3、公司业绩情况",
            "## 4、经营指标", "## 5、下游资源情况（如有）", "## 6、外部资源情况（如有）"
        ])
        XCTAssertTrue(prompt.contains("标题："))
        XCTAssertTrue(prompt.contains("不输出分析过程、音频阶段、录音时间戳"))
    }

    func testCustomTemplateSelectionSurvivesReloadAndEditing() throws {
        let recording = UUID()
        let other = UUID()
        var library = RecordingAnalysisTemplates()
        var template = RecordingAnalysisTemplate(name: "会议纪要", instructions: "列出决定及负责人。")
        try library.save(template)
        library.select(template, for: recording)
        var restored = try JSONDecoder().decode(RecordingAnalysisTemplates.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(restored.selected(for: recording), template)
        XCTAssertEqual(restored.selected(for: other), .inspection)
        template.name = "行动清单"
        template.instructions = "按负责人列出任务和期限。"
        try restored.save(template)
        let selected = restored.selected(for: recording)
        XCTAssertEqual(selected, template)
        XCTAssertTrue(selected.reportRequest.contains(template.name))
        XCTAssertTrue(selected.systemPrompt(forReport: true).contains(template.instructions))
        XCTAssertFalse(selected.systemPrompt(forReport: true).contains("公司资质情况"))
        XCTAssertTrue(selected.systemPrompt(forReport: false).contains("优先遵循本轮提问"))
        restored.delete(template)
        XCTAssertEqual(restored.selected(for: recording), .inspection)
        XCTAssertEqual(restored.all, [.inspection])
    }

    func testEditBuiltInInPlaceAndRestoreAcrossReloads() throws {
        let recording = UUID()
        var library = try JSONDecoder().decode(RecordingAnalysisTemplates.self, from: Data(#"{"custom":[],"selections":[]}"#.utf8))
        var edited = library.selected(for: recording)
        edited.name = "访谈"
        edited.instructions = "## 访谈结论\n- **要点**"
        try library.save(edited)
        library = try JSONDecoder().decode(RecordingAnalysisTemplates.self, from: JSONEncoder().encode(library))
        XCTAssertEqual(library.all, [edited])
        XCTAssertEqual(library.selected(for: recording), edited)
        XCTAssertEqual(library.selected(for: UUID()), edited)
        XCTAssertTrue(edited.reportRequest.contains(edited.name))
        XCTAssertTrue(edited.systemPrompt(forReport: true).hasSuffix(edited.instructions))
        XCTAssertFalse(edited.systemPrompt(forReport: true).contains("公司资质情况"))
        library.delete(edited)
        XCTAssertEqual(library.all, [edited])
        try library.save(.inspection)
        XCTAssertEqual(library.selected(for: recording), .inspection)
    }

    func testTemplateValidationRejectsBlankOrDuplicateNames() throws {
        var library = RecordingAnalysisTemplates()
        XCTAssertThrowsError(try library.save(.init(name: "  ", instructions: "列出要点")))
        XCTAssertThrowsError(try library.save(.init(name: "摘要", instructions: "\n")))
        XCTAssertThrowsError(try library.save(.init(name: " 六项考察模板 ", instructions: "列出要点")))
        try library.save(.init(name: " 摘要 ", instructions: " 列出要点 "))
        XCTAssertThrowsError(try library.save(.init(name: "摘要", instructions: "列出结论")))
        XCTAssertEqual(library.custom.map(\.name), ["摘要"])
        XCTAssertEqual(library.custom.first?.instructions, "列出要点")
    }

    func testEditedMarkdownSurvivesReloadAndReachesReportPrompt() throws {
        let recording = UUID()
        var library = RecordingAnalysisTemplates()
        var template = RecordingAnalysisTemplate(name: "会议纪要", instructions: "## 讨论")
        try library.save(template)
        library.select(template, for: recording)
        template.instructions = "    示例\n\n## 结论\n- **负责人**  \n  - 期限\n"
        try library.save(template, preservingWhitespace: true)
        let restored = try JSONDecoder().decode(RecordingAnalysisTemplates.self, from: JSONEncoder().encode(library))
        let selected = restored.selected(for: recording)
        XCTAssertEqual(selected.instructions, template.instructions)
        XCTAssertEqual(restored.custom.count, 1)
        let prompt = selected.systemPrompt(forReport: true)
        XCTAssertTrue(prompt.contains("Markdown"))
        XCTAssertTrue(prompt.hasSuffix(template.instructions))
    }

    func testRecordingCacheKeepsLatestSnapshotPerRecordingAndPreservesFollowUps() throws {
        let recordingID = UUID()
        let report = [RecordingAnalysisMessage(role: .user, text: "生成报告"),
                      RecordingAnalysisMessage(role: .assistant, text: "旧结论")]
        let previous = RecordingAnalysisArchive(recordingID: recordingID, title: "会议", recordingCreatedAt: .distantPast,
                                                savedAt: Date(timeIntervalSince1970: 1), duration: 20,
                                                transcript: "旧转写", messages: report)
        var newer = previous
        newer.id = UUID()
        newer.savedAt = Date(timeIntervalSince1970: 2)
        newer.transcript = "新转写"
        let another = RecordingAnalysisArchive(recordingID: UUID(), title: "访谈", recordingCreatedAt: .distantPast,
                                               duration: 10, transcript: "访谈", messages: report)
        let legacy = try JSONDecoder().decode([RecordingAnalysisArchive].self, from: JSONEncoder().encode([previous, newer, another]))
        let latest = RecordingAnalysisArchive.latest(legacy)
        XCTAssertEqual(latest, [another.current, newer.current])
        XCTAssertEqual(latest.last?.id, recordingID)
        let replacement = [RecordingAnalysisMessage(role: .user, text: "重新生成"),
                           RecordingAnalysisMessage(role: .assistant, text: "新结论")]
        let followUp = [RecordingAnalysisMessage(role: .user, text: "谁负责？"),
                        RecordingAnalysisMessage(role: .assistant, text: "小王")]
        XCTAssertEqual(RecordingAnalysisArchive.cacheMessages(previous: newer, transcript: "新转写", turn: replacement,
                                                               isReport: true), replacement)
        XCTAssertEqual(RecordingAnalysisArchive.cacheMessages(previous: newer, transcript: "新转写", turn: followUp,
                                                               isReport: false), report + followUp)
        XCTAssertEqual(RecordingAnalysisArchive.cacheMessages(previous: previous, transcript: "新转写", turn: followUp,
                                                               isReport: false), followUp)
        XCTAssertEqual(RecordingAnalysisArchive.cacheMessages(previous: newer, transcript: "新转写", turn: [],
                                                               isReport: false), [])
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
