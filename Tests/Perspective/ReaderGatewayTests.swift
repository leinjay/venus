import Foundation
import XCTest
@testable import VenusPerspectiveCore

final class ReaderGatewayTests: XCTestCase {
    private let base = URL(string: "https://venus.example")!

    func testOnlySameOriginReaderPathsCanReceiveSession() {
        for route in ["data/journal/all", "dictionary?q=art&lang=en", "resource/browse/abc/%E8%AF%BB%20%E4%B9%A6"] {
            XCTAssertEqual(ReaderText.endpoint(route, origin: base)?.absoluteString, "https://venus.example/venus_perspective/" + route)
        }
        for route in ["", "https://outside.example/a", "//outside.example", "file:///path", "/oauth2/account",
                      "../account", "%2e%2e/other", "resource/browse/ab%2Fcd", "a#fragment", "x/%5cfile"] {
            XCTAssertNil(ReaderText.endpoint(route, origin: base), route)
        }
    }

    func testFragmentParsesWithoutExecutingOrLoadingEmbeddedContent() {
        let blocks = ReaderMarkup.read("""
        <h2 id="local-heading-overview">第一章</h2><p>测试 &amp; A<br>next</p>
        <script>secret</script><table><tr><th>项目</th><th>数值</th></tr><tr><td>总数</td><td>5</td></tr></table>
        <p><a href="https://example.org/">原文</a></p>
        """)
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks.first?.anchor, "overview")
        XCTAssertEqual(blocks.first?.kind, .heading)
        XCTAssertEqual(blocks[1].text, "测试 & A\nnext")
        XCTAssertEqual(blocks[2].rows, [["项目", "数值"], ["总数", "5"]])
        XCTAssertEqual(blocks.last?.links.first?.href, "https://example.org/")
        XCTAssertFalse(blocks.contains { $0.text.contains("secret") })
        XCTAssertTrue(ReaderMarkup.read("<!DOCTYPE x><x/>").isEmpty)
        XCTAssertNil(ReaderText.link("javascript:void(0)"))
        XCTAssertNil(ReaderText.link("https://name:password@venus.example"))
    }

    func testPagingAndSavedCardsUseSameIdentifiers() throws {
        let card = #"{"id":"n1","title":"A","source":"B","kind":"news","journalAt":"2026-12-23T06:30:00+08:00","coverFile":"123456789012345678901234.png"}"#
        let page = try JSONDecoder().decode(JournalPage.self, from: Data("{\"items\":[\(card)],\"next\":\"123.n1\"}".utf8))
        let saved = try JSONDecoder().decode(JournalSaved.self, from: Data("{\"items\":[{\"card\":\(card),\"vote\":1}],\"total\":1,\"next\":null}".utf8))
        XCTAssertEqual(page.items.first, saved.items.first?.card)
        XCTAssertEqual(page.items.first?.day, "2026-12-23")
        XCTAssertEqual(page.items.first?.cover, "data/covers/n1/123456789012345678901234.png")
        XCTAssertEqual(page.items.first?.byline, "06:30 · B")
        XCTAssertEqual(page.next, "123.n1")
    }

    func testListeningSelectionPreservesChoiceAndPrefersTimedAudio() throws {
        let lesson = try JSONDecoder().decode(DailyLesson.self, from: Data("""
            {"date":"2026-12-25","day":1,"levels":{
             "standard":{"listening":{"url":"a","audioUrl":"a.mp3"}},
             "support":{"listening":{"url":"b","audioUrl":"b.mp3"}},
             "stretch":{"listening":{"url":"a","audioUrl":"a.mp3"}}
            },"media":{"audioFile":"local.mp3"}}
            """.utf8))
        let replay = LessonPlayback(clips: ["b.mp3": .init(audioFile: "b.mp3", times: [[25, 80]])], pick: nil)
        XCTAssertEqual(lesson.courses.count, 3)
        XCTAssertEqual(lesson.preferredCourse(level: "standard", saved: nil, playback: nil), "standard")
        XCTAssertEqual(lesson.preferredCourse(level: "standard", saved: "unknown", playback: replay), "support")
        XCTAssertEqual(lesson.preferredCourse(level: "standard", saved: "local", playback: replay), "local")
    }

    func testListeningOffsetsIncludeSpeakerLabelsAndSkipBadWindows() {
        let lines = StudyLine.lines(["A: Don't stop.", "B: OK!"])
        XCTAssertEqual(lines.last?.offset, 3)
        let stamps: [[Int]?] = [nil, [100, 250], [250, 500], nil, [700, 900]]
        XCTAssertEqual(lines[0].window(stamps), 0.1...0.5)
        XCTAssertEqual(lines[1].window(stamps, word: 1), 0.7...0.9)
        XCTAssertNil(lines[0].window(stamps, word: 0))
        XCTAssertNil(lines[0].window([[50, 50000]], word: 0))
        XCTAssertNil(lines[1].window([]))
    }

    func testArticleTranslationBatchLimitsAndParagraphMapping() {
        let long = String(repeating: "a🌱", count: 700)
        var input = (0..<13).map { ($0, "short") }
        input += [(13, "123"), (14, long)]
        let batches = TranslationSegment.batches(input)
        XCTAssertEqual(batches.first?.count, 12)
        XCTAssertTrue(batches.allSatisfy { $0.map(\.text).joined().utf16.count <= 1000 })
        let parts = batches.flatMap { $0 }
        XCTAssertEqual(parts.filter(\.last).map(\.index), Array(0..<13) + [14])
        XCTAssertEqual(parts.filter { $0.index == 14 }.map(\.text).joined(), long)
    }

    func testSpeechAndAssistantBoundaries() {
        let input = String(repeating: "你好，world!🌱", count: 53)
        let chunks = ReaderText.chunks(input, limit: 112)
        XCTAssertEqual(chunks.joined(), input)
        XCTAssertTrue(chunks.allSatisfy { $0.utf16.count <= 112 })
        XCTAssertEqual(ReaderText.limited("abc🌱", to: 4), "abc")
        let redacted = ReaderText.redacted("password: hidden\nBearer secret\nsk-abcdefghijklmnop")
        XCTAssertFalse(redacted.contains("secret"))
        XCTAssertFalse(redacted.contains("hidden"))
        XCTAssertFalse(redacted.contains("sk-"))
    }
}

extension ReaderGatewayTests {
    func testVocabularyQuizFiltersDuplicateMeaningsAndRotates() throws {
        func entry(_ word: String, _ meanings: [String]) -> ReaderStudy.Entry {
            .init(definition: .init(word: word, phonetic: nil, meanings: meanings), context: "")
        }
        let chinese = entry("hello", ["你好"])
        XCTAssertNil(VocabularyQuestion([chinese]))
        var words = [chinese, entry("routine", ["a daily habit."]), entry("habit", ["习惯", "a daily habit"])]
        let first = try XCTUnwrap(VocabularyQuestion(words))
        XCTAssertEqual(first.word, "habit")
        XCTAssertEqual(first.answer, "a daily habit")
        XCTAssertEqual(Set(first.options).count, 4)
        XCTAssertTrue(first.options.contains(first.answer))
        XCTAssertFalse(first.options.contains("a daily habit."))
        XCTAssertEqual(VocabularyQuestion(words, excluding: first.id)?.word, "routine")
        words[2].reviewed = Date()
        XCTAssertEqual(VocabularyQuestion(words)?.word, "routine")
    }
}
