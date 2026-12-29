import AppKit
import CoreText
import PDFKit
import XCTest
@testable import VenusChatCore

final class ChatFileTextTests: XCTestCase {
    private func file(_ name: String, data: Data) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func testUTF8AndUTF16PreserveBodyAndSource() throws {
        for encoding in [String.Encoding.utf8, .utf16] {
            let source = try XCTUnwrap("议程\n周五开会".data(using: encoding))
            let url = try file("notes.md", data: source)
            XCTAssertEqual(try ChatFileText.read(url), "议程\n周五开会")
            XCTAssertEqual(try Data(contentsOf: url), source)
        }
    }

    func testMarkdownSourceKeepsIndentationAndLineEndings() throws {
        let source = "    代码示例\r\n\r\n## 结论\r\n- **负责人**  \r\n"
        let url = try file("notes.md", data: Data(("\u{feff}" + source).utf8))
        XCTAssertEqual(try ChatFileText.read(url, preservingWhitespace: true), source)
        XCTAssertEqual(try ChatFileText.read(url), source.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func testRTFAndPDFProduceReadableText() throws {
        let rtf = try file("note.rtf", data: Data(#"{\rtf1\ansi Hello Venus}"#.utf8))
        XCTAssertEqual(try ChatFileText.read(rtf), "Hello Venus")

        let url = try file("note.pdf", data: Data())
        var box = CGRect(x: 0, y: 0, width: 240, height: 100)
        let pdf = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &box, nil))
        pdf.beginPDFPage(nil)
        pdf.textPosition = CGPoint(x: 10, y: 50)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "File contents"))
        CTLineDraw(line, pdf)
        pdf.endPDFPage()
        pdf.closePDF()
        XCTAssertTrue(try ChatFileText.read(url).contains("File contents"))
    }

    func testEmptyAndBinaryInputAreRejected() throws {
        for bytes in [Data(" \n".utf8), Data([0, 1, 2])] {
            let url = try file("empty.txt", data: bytes)
            XCTAssertThrowsError(try ChatFileText.read(url))
        }
    }
}
