import XCTest
@testable import VenusTaskCore

final class TaskConversationTests: XCTestCase {
    func testUsageAnswersAreReadOnlyEvenWithoutTheTaskEnvelope() throws {
        let answer = "直接描述要做的事即可。\n\n- **示例**：明天九点交周报"
        let messageOnly = try JSONEncoder().encode(["message": answer, "basis": "任务编辑说明"])
        for output in [answer, String(decoding: messageOnly, as: UTF8.self)] {
            guard case .text(let message) = try TaskDraftReply(output) else { return XCTFail("文字回复不应产生操作") }
            XCTAssertEqual(message, answer + "\n\n仅文字回复，草稿未更改。")
        }
        // Map planning and search use the strict object decoder.
        XCTAssertThrowsError(try TaskDraftReply.parseObject(answer))
    }

    func testDraftOperationsAlwaysRequireFieldValidation() throws {
        for (raw, key) in [
            (#"{"message":"改标题","changes":{"title":"交周报"}}"#, "changes"),
            (#"{"message":"说明","tasks":[],"removeTaskIDs":[]}"#, "tasks"),
            (#"{"query_tasks":{"keyword":"周报"}}"#, "query_tasks"),
            (#"{"message":"说明","tasks":"无效"}"#, "tasks")
        ] {
            for output in [raw, "```json\n" + raw + "\n```"] {
                guard case .object(let object) = try TaskDraftReply(output) else { return XCTFail("不能绕过属性校验") }
                XCTAssertNotNil(object[key])
            }
        }
    }

    func testBrokenDraftResponsesAreNeverPresentedAsAnswers() {
        for output in ["", "null", "[]", #"[{"title":"周报"}]"#, #"{"message":"未结束"#,
                       "说明\n{\"tasks\":[]}", "```json\n未完成", "<think>隐藏内容</think>",
                       "query_tasks()", "removeTaskIDs: []"] {
            XCTAssertThrowsError(try TaskDraftReply(output), output)
        }
    }

    func testFailedTurnSkipsItsRequestAndPreservesEarlierAnswer() {
        let messages = [
            TaskMessage(isUser: true, text: "先前的问题", state: .complete),
            TaskMessage(isUser: false, text: "有效回答", state: .complete),
            TaskMessage(isUser: true, text: "中断的操作", state: .complete),
            TaskMessage(isUser: false, text: "半截回复", state: .failed)
        ]
        XCTAssertEqual(TaskConversationMemory.context(messages), "用户：先前的问题\n助手：有效回答")
    }

    func testRestoresPublicAnalysisSeparatelyFromConversationText() throws {
        let details = Data("工具结果摘要".utf8)
        let message = TaskMessage(isUser: false, text: "一条答复", state: .complete, analysisData: details)
        let decoded = try JSONDecoder().decode(TaskMessage.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(decoded.analysisData, details)
        XCTAssertFalse(TaskConversationMemory.context([decoded]).contains("工具结果摘要"))
    }

    func testArchivedMessageKeepsItsImagesAndLoadsOlderMessages() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = TaskConversationArchive(directory: directory)
        let oldMessage = try JSONDecoder().decode(TaskMessage.self, from: Data(
            #"{"id":"00000000-0000-4000-8000-000000000001","isUser":true,"text":"旧消息","state":"complete"}"#.utf8
        ))
        let image = TaskImage(filename: "image-test.jpg")
        let conversation = TaskConversation(taskID: UUID(), messages: [
            oldMessage, TaskMessage(isUser: true, text: "", state: .complete, images: [image])
        ])
        try archive.save(conversation)
        let restored = try XCTUnwrap(archive.load(conversation.taskID))
        XCTAssertNil(restored.messages.first?.images)
        XCTAssertEqual(restored.messages.last?.images, [image])
        XCTAssertTrue(TaskConversationMemory.context(restored.messages).contains("附 1 张图片"))
    }

    func testTaskDraftListPreservesSelectionOrderAndEditsAcrossReload() throws {
        var draft = TaskDraft()
        let first = ReminderItem(title: "交周报", dueAt: .now)
        let second = ReminderItem(title: "打电话", dueAt: .now)
        draft.replaceTasks([first, second], selecting: second.id)
        draft.task.title = "给小王打电话"

        let restored = try JSONDecoder().decode(TaskDraft.self, from: JSONEncoder().encode(draft))
        XCTAssertEqual(restored.task.id, second.id)
        XCTAssertEqual(restored.tasks.map(\.id), [first.id, second.id])
        XCTAssertEqual(restored.tasks.map(\.title), ["交周报", "给小王打电话"])
        XCTAssertEqual(restored.key, "new")
    }

    func testBatchProposalKeepsConcurrentEditsAndAddsIndependentTasks() {
        let first = ReminderItem(title: "交周报", dueAt: .now)
        let second = ReminderItem(title: "打电话", dueAt: .now)
        let third = ReminderItem(title: "买牛奶", dueAt: .now)
        var draft = TaskDraft()
        draft.replaceTasks([first, second], selecting: second.id)
        draft.task.title = "给小王打电话"
        var suggestion = second
        suggestion.title = "给同事打电话"
        suggestion.summary = "确认下周安排"

        XCTAssertTrue(draft.mergeTasks([first, suggestion, third], from: [first, second]))
        XCTAssertEqual(draft.task.id, second.id)
        XCTAssertEqual(draft.task.title, "给小王打电话")
        XCTAssertEqual(draft.task.summary, "确认下周安排")
        XCTAssertEqual(draft.tasks.map(\.id), [first.id, second.id, third.id])
    }

    func testRemovingTaskClearsDraftDependenciesAndKeepsRemainingTaskEditable() {
        let prerequisite = ReminderItem(title: "准备资料", dueAt: .now)
        var dependent = ReminderItem(title: "交周报", dueAt: .now)
        dependent.prerequisiteIDs = [prerequisite.id]
        var draft = TaskDraft()
        draft.replaceTasks([prerequisite, dependent], selecting: prerequisite.id)

        draft.removeTask(prerequisite.id)

        XCTAssertEqual(draft.task.id, dependent.id)
        XCTAssertEqual(draft.tasks.count, 1)
        XCTAssertTrue(draft.task.prerequisiteIDs.isEmpty)
    }

    func testMemoryRetainsEarlyInstructionsBeyondSixMessagesAndExcludesIncompleteReplies() {
        var messages = [TaskMessage(isUser: true, text: "这次对话请叫我小林，会议默认半小时", state: .complete)]
        for index in 0..<12 {
            messages.append(TaskMessage(isUser: index.isMultiple(of: 2), text: "第\(index)条补充", state: .complete))
        }
        messages.append(TaskMessage(isUser: false, text: "停止的回复不能当成已执行", state: .stopped))
        messages.append(TaskMessage(isUser: false, text: "失败的回复不能当成记忆", state: .failed))
        let context = TaskConversationMemory.context(messages)
        XCTAssertTrue(context.contains("请叫我小林"))
        XCTAssertTrue(context.contains("会议默认半小时"))
        XCTAssertTrue(context.contains("第11条补充"))
        XCTAssertFalse(context.contains("停止的回复"))
        XCTAssertFalse(context.contains("失败的回复"))
    }

    func testLongMemoryKeepsEarlyPreferencesAndLatestTurnsWithinBudget() {
        var messages = [TaskMessage(isUser: true, text: "不要安排早上七点以前的活动", state: .complete)]
        messages += (0..<40).map { TaskMessage(isUser: $0.isMultiple(of: 2), text: "第\($0)轮：" + String(repeating: "补充资料", count: 100), state: .complete) }
        messages.append(TaskMessage(isUser: true, text: "最后一轮想改成周五下午", state: .complete))
        let context = TaskConversationMemory.context(messages, budget: 4000)
        XCTAssertLessThanOrEqual(context.count, 4000)
        XCTAssertTrue(context.contains("不要安排早上七点以前"))
        XCTAssertTrue(context.contains("最后一轮想改成周五下午"))
        XCTAssertTrue(context.contains("节选"))
        XCTAssertEqual(TaskConversationMemory.context(messages, budget: 0), "")
    }

    func testDailyConversationRestoresInputPartialReplyAndKeepsDaysSeparate() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = TaskDailyConversationArchive(directory: directory)
        let first = TaskDailyConversation(day: "2026-11-23", messages: [
            TaskMessage(isUser: true, text: "先做重要的事", state: .complete),
            TaskMessage(isUser: false, text: "已经收到的部分", state: .receiving)
        ], input: "还没发送的补充")
        try archive.save(first)
        try archive.save(TaskDailyConversation(day: "2026-11-24", messages: [TaskMessage(isUser: true, text: "新一天的安排", state: .complete)]))
        let restored = try XCTUnwrap(archive.load("2026-11-23"))
        XCTAssertEqual(restored.input, first.input)
        XCTAssertEqual(restored.messages.map(\.text), first.messages.map(\.text))
        XCTAssertEqual(restored.messages.last?.state, .stopped)
        XCTAssertEqual(try archive.load("2026-11-24")?.messages.first?.text, "新一天的安排")
        XCTAssertEqual(try archive.list().map(\.day), ["2026-11-24", "2026-11-23"])
        XCTAssertNotNil(restored.messages.first?.date)
        XCTAssertFalse(TaskConversationMemory.context(restored.messages).contains("已经收到的部分"))
        XCTAssertThrowsError(try archive.load("../2026-11-23"))
        try archive.save(TaskDailyConversation(day: first.day, cleared: true))
        let cleared = try XCTUnwrap(archive.load(first.day))
        XCTAssertEqual(cleared.cleared, true)
        XCTAssertTrue(cleared.messages.isEmpty)
        XCTAssertTrue(cleared.input.isEmpty)
        XCTAssertEqual(try archive.load("2026-11-24")?.messages.first?.text, "新一天的安排")
        try archive.remove("2026-11-23")
        XCTAssertNil(try archive.load("2026-11-23"))
        XCTAssertEqual(try archive.list().map(\.day), ["2026-11-24"])
    }

    func testDailyConversationDoesNotOverwriteCorruptOrWrongDayHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = TaskDailyConversationArchive(directory: directory)
        let url = directory.appendingPathComponent("daily-conversation-2026-11-23.json")
        for bytes in [Data("broken".utf8), try JSONEncoder().encode(TaskDailyConversation(day: "2026-11-24"))] {
            try bytes.write(to: url)
            XCTAssertThrowsError(try archive.save(TaskDailyConversation(day: "2026-11-23")))
            XCTAssertEqual(try Data(contentsOf: url), bytes)
        }
    }

    func testLegacyMessagesAndDraftsDecodeWithoutNewFields() throws {
        let id = UUID()
        let message = try JSONDecoder().decode(TaskMessage.self, from: Data("{\"id\":\"\(id)\",\"isUser\":true,\"text\":\"以前的输入\"}".utf8))
        XCTAssertEqual(message.id, id); XCTAssertNil(message.state); XCTAssertNil(message.date)
        var draft = TaskDraft(); draft.messages = [message]
        let data = try JSONEncoder().encode(draft)
        let restored = try JSONDecoder().decode(TaskDraft.self, from: data)
        XCTAssertEqual(restored.messages[0].text, "以前的输入"); XCTAssertTrue(restored.audioClips.isEmpty)
    }
    func testConversationSurvivesDraftRemovalAndRetainsIdentity() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let archive = TaskConversationArchive(directory: directory)
        var conversation = TaskConversation(taskID: UUID(), messages: [TaskMessage(isUser: true, text: "明天取快递", state: .complete)])
        try archive.save(conversation)
        let draftURL = directory.appendingPathComponent("draft-new.json")
        try JSONEncoder().encode(TaskDraft()).write(to: draftURL)
        try FileManager.default.removeItem(at: draftURL)
        conversation.messages.append(TaskMessage(isUser: false, text: "已整理", state: .complete))
        try archive.save(conversation)
        let restored = try XCTUnwrap(archive.load(conversation.taskID))
        XCTAssertEqual(restored.id, conversation.id); XCTAssertEqual(restored.messages.map(\.text), ["明天取快递", "已整理"])
        var other = conversation; other.id = UUID()
        XCTAssertThrowsError(try archive.save(other))
        XCTAssertEqual(try archive.load(conversation.taskID)?.id, conversation.id)
        conversation.messages = []
        try archive.save(conversation)
        XCTAssertEqual(try archive.load(conversation.taskID)?.messages.count, 0)
        XCTAssertEqual(try archive.load(conversation.taskID)?.id, conversation.id)
        try archive.remove(conversation.taskID); XCTAssertNil(try archive.load(conversation.taskID))
    }
    func testInterruptedRepliesRecoverAsStoppedAndWrongTaskCannotLoad() throws {
        let messages = [TaskMessage(isUser: true, text: "输入", state: .complete), TaskMessage(isUser: false, text: "部分文字", state: .receiving)]
        let recovered = TaskConversation.recovered(messages)
        XCTAssertEqual(recovered.map(\.id), messages.map(\.id)); XCTAssertEqual(recovered.last?.state, .stopped)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let expected = UUID(), wrong = TaskConversation(taskID: UUID(), messages: messages)
        let file = directory.appendingPathComponent("conversation-\(expected.uuidString).json")
        let original = try JSONEncoder().encode(wrong); try original.write(to: file)
        XCTAssertThrowsError(try TaskConversationArchive(directory: directory).load(expected))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }
    func testDisabledDictationHasActionableChineseRecoveryMessage() {
        let message = TaskSpeechIssue.message(domain: "kLSRErrorDomain", code: 201)
        XCTAssertTrue(message.contains("启用听写")); XCTAssertTrue(message.contains("音频转写模型")); XCTAssertFalse(message.contains("are disabled"))
    }
    func testReadingConversationAloneDoesNotLeaveTaskLockedByAnEmptyDraft() {
        var task = ReminderItem(); task.title = "已保存任务"
        var draft = TaskDraft(); draft.task = task; draft.base = task
        draft.messages = [TaskMessage(isUser: false, text: "以前的对话", state: .complete)]
        XCTAssertFalse(draft.hasPendingEdits)
        draft.input = "新的输入"; XCTAssertTrue(draft.hasPendingEdits)
        draft.input = ""; draft.audioClips = [TaskAudio(filename: "audio-test.m4a")]; XCTAssertTrue(draft.hasPendingEdits)
        draft.audioClips = []; draft.task.title = "未保存修改"; XCTAssertTrue(draft.hasPendingEdits)
    }
    func testLegacyRetainedRecordingSurvivesAddingAndRemovingANewRecording() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let savedClip = TaskAudio(filename: "audio-saved.m4a", transcript: "上次的录音")
        var legacyDraft = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(TaskDraft())) as? [String: Any])
        legacyDraft["audio"] = try JSONSerialization.jsonObject(with: encoder.encode(savedClip))
        var draft = try decoder.decode(TaskDraft.self, from: JSONSerialization.data(withJSONObject: legacyDraft))
        XCTAssertEqual(draft.audioClips, [savedClip])

        let newClip = TaskAudio(filename: "audio-new.m4a")
        draft.audioClips.append(newClip)
        var restored = try decoder.decode(TaskDraft.self, from: encoder.encode(draft))
        XCTAssertEqual(restored.audioClips, [savedClip, newClip])
        restored.audioClips.removeAll { $0.id == savedClip.id }
        XCTAssertEqual(try decoder.decode(TaskDraft.self, from: encoder.encode(restored)).audioClips, [newClip])
    }
}
