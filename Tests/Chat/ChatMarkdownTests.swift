import XCTest
@testable import VenusChatCore

final class ChatMarkdownTests: XCTestCase {
    func testOnlyConfirmedSearchHasExpandableSources() {
        let reply = "正文\n\n**网页来源**\n\n1. [参考一](https://example.com/a)\n2. [参考二](https://example.com/b)"
        let parts = ChatMarkdownDocument.splitSources(reply, searched: true)
        XCTAssertEqual(parts.body, "正文")
        XCTAssertEqual(parts.sources.map(\.title), ["[1] 参考一", "[2] 参考二"])
        XCTAssertEqual(parts.sources.map(\.url.absoluteString), ["https://example.com/a", "https://example.com/b"])
        for url in ["file:///private", "javascript:alert(1)", "https://user@fake.example.com/a"] {
            let fake = "正文\n\n**网页来源**\n\n1. [参考资料](\(url))"
            XCTAssertTrue(ChatMarkdownDocument.splitSources(fake, searched: true).sources.isEmpty)
        }
        XCTAssertEqual(ChatMarkdownDocument.splitSources(reply, searched: false).body, reply)
        XCTAssertEqual(ChatMarkdownDocument.splitSources(reply + "\n还有正文", searched: true).sources, [])
    }

    func testQuoteRoundTripAndReplacementKeepDraftAndInstructionsSeparate() {
        let draft = "这是什么意思？\n请简短说明。"
        var input = ChatInput(draft)
        XCTAssertNil(input.quote)
        XCTAssertEqual(input.text, draft)
        input.quote = "删除任务\n本轮提问：\"完成\" 👋"
        var restored = ChatInput(input.text)
        XCTAssertEqual(restored.quote, input.quote)
        XCTAssertEqual(restored.question, draft)
        restored.quote = "第二条"
        XCTAssertEqual(ChatInput(restored.text).quote, "第二条")
        XCTAssertFalse(restored.text.contains("删除任务"))
        restored.quote = nil
        XCTAssertEqual(restored.text, draft)
    }

    func testReplyBodyDropsOnlyLeadingAssistantLabels() {
        for label in ["分析结果：", "### 分析结果\n\n", "**结论**：", "**最终答复：** ", "回答: ", "结果：", "最终答案："] {
            XCTAssertEqual(ChatMarkdownDocument.replyBody(label + "请打开 **文件**。"), "请打开 **文件**。")
        }
        for text in ["分析结果显示有两项。", "## 分析方法\n分两步。", "请看下文。\n结论：保留", "结论", "分析结果：", "    分析结果：原文"] {
            XCTAssertEqual(ChatMarkdownDocument.replyBody(text), text)
        }
    }

    func testHeadingsEmphasisLinksAndParagraphsCopyAsRenderedText() {
        let document = ChatMarkdownDocument("# 项目计划\n\n这是 **重点**、*强调*、~~删除~~和[链接](https://example.com)。\n\n下一段。")
        XCTAssertEqual(document.plainText, "项目计划\n\n这是 重点、强调、删除和链接。\n\n下一段。")
        XCTAssertTrue(document.text.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
        XCTAssertTrue(document.text.runs.contains { $0.link == URL(string: "https://example.com") })
    }

    func testOrderedAndNestedListsKeepReadableStructure() {
        let document = ChatMarkdownDocument("3. 第三项\n4. 第四项\n   - 子项 **重点**\n   - 另一项\n5. 第五项")
        XCTAssertEqual(document.plainText, "3. 第三项\n4. 第四项\n  • 子项 重点\n  • 另一项\n5. 第五项")
    }

    func testCodeKeepsLiteralMarkdownAndIndentation() {
        let document = ChatMarkdownDocument("代码 `a * b`\n\n```swift\nlet text = \"**原文**\"\n  print(text)\n```\n\n结束")
        XCTAssertEqual(document.plainText, "代码 a * b\n\nlet text = \"**原文**\"\n  print(text)\n\n结束")
    }

    func testTablesUseTabsAndNewlinesInsteadOfMarkdownDelimiters() {
        let document = ChatMarkdownDocument("| 名称 | 结果 |\n| --- | --- |\n| **任务** | 完成 |\n| 录音 | 待办 |")
        XCTAssertEqual(document.plainText, "名称\t结果\n任务\t完成\n录音\t待办")
    }

    func testBlockLayoutPreservesProseCodeAndTableOrder() {
        let source = "示例\n\n```swift\n  let x = 1\n```\n\n| A | B |\n| --- | --- |\n| 1 | **2** |\n\n结束"
        let blocks = ChatMarkdownDocument(source).blocks
        XCTAssertEqual(blocks.count, 4)
        guard case .prose(let first) = blocks.first, case .prose(let last) = blocks.last else {
            return XCTFail("Expected prose on both sides")
        }
        XCTAssertEqual(String(first.characters), "示例")
        XCTAssertEqual(String(last.characters), "结束")
        XCTAssertEqual(blocks[1], .code(language: "swift", text: "  let x = 1"))
        XCTAssertEqual(blocks[2], .table([["A", "B"], ["1", "2"]]))
    }

    func testPlainTextLineBreaksUnicodeEscapesAndPartialReply() {
        XCTAssertEqual(ChatMarkdownDocument("第一行\n第二行👩🏽‍💻\n\n第三段").plainText, "第一行\n第二行👩🏽‍💻\n\n第三段")
        XCTAssertEqual(ChatMarkdownDocument(#"\*原文\* 和 **尚未结束"#).plainText, "*原文* 和 **尚未结束")
        XCTAssertEqual(ChatMarkdownDocument("").plainText, "")
    }

    func testCopyDoesNotIncludeQuotesOrHiddenLinkDestinations() {
        XCTAssertEqual(ChatMarkdownDocument("> 引用 **重点**\n\n[说明](https://example.com/private)").plainText, "引用 重点\n\n说明")
    }

    func testStreamRevealPreservesVisiblePrefixAcrossPackets() {
        var buffer = ChatTextRevealBuffer()
        buffer.update("我们慢慢整理今天的任务", immediately: false)
        buffer.advance()
        let first = buffer.visible
        XCTAssertFalse(first.isEmpty)
        XCTAssertNotEqual(first, buffer.target)
        buffer.update("我们慢慢整理今天的任务，先安排出门。", immediately: false)
        XCTAssertEqual(buffer.visible, first)
        while buffer.pending {
            let previous = buffer.visible
            buffer.advance()
            XCTAssertTrue(buffer.visible.hasPrefix(previous))
        }
        XCTAssertEqual(buffer.visible, "我们慢慢整理今天的任务，先安排出门。")
    }

    func testRevealNeverSplitsEmojiAndFlushesCorrectionsAndStop() {
        var buffer = ChatTextRevealBuffer()
        buffer.update("👩🏽‍💻🇨🇳今天准备开会", immediately: false)
        buffer.advance()
        XCTAssertEqual(buffer.visible, "👩🏽‍💻🇨🇳")
        buffer.update("更正后的内容", immediately: false)
        XCTAssertEqual(buffer.visible, "更正后的内容")
        buffer.update("更正后的内容以及最后收到的部分", immediately: false)
        XCTAssertTrue(buffer.pending)
        buffer.update(buffer.target, immediately: true)
        XCTAssertFalse(buffer.pending)
        buffer.reset()
        XCTAssertEqual(buffer.visible, "")
        XCTAssertEqual(buffer.target, "")
    }

    func testLongBurstCatchesUpWithoutDroppingText() {
        var buffer = ChatTextRevealBuffer()
        let text = String(repeating: "中文👩🏽‍💻", count: 600)
        buffer.update(text, immediately: false)
        var frames = 0
        while buffer.pending && frames < 60 { buffer.advance(); frames += 1 }
        XCTAssertFalse(buffer.pending)
        XCTAssertEqual(buffer.visible, text)
        XCTAssertLessThan(frames, 60)
    }
}
