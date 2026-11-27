import CoreGraphics
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

enum RecordingDocumentPDF {
    private static let ink = CGColor(red: 0.15, green: 0.21, blue: 0.18, alpha: 1)
    private static let accent = CGColor(red: 0.19, green: 0.34, blue: 0.27, alpha: 1)
    private static let secondary = CGColor(red: 0.36, green: 0.42, blue: 0.38, alpha: 1)
    private static let keepWithNext = NSAttributedString.Key("RecordingDocumentKeepWithNext")

    static func write(_ document: RecordingGeneratedDocument, recordedAt: Date, duration: TimeInterval,
                      sections: [RecordingDocumentSection], to url: URL) throws {
        var page = CGRect(origin: .zero, size: RecordingDocumentLayout.pageSize)
        let margin = RecordingDocumentLayout.margin
        let info = [kCGPDFContextTitle as String: document.title, kCGPDFContextCreator as String: "Venus"]
        guard let graphics = CGContext(url as CFURL, mediaBox: &page, info as CFDictionary) else {
            throw ModelFailure("无法创建 PDF 文档。")
        }
        let body = CGRect(x: margin, y: 60, width: RecordingDocumentLayout.contentWidth, height: page.height - 132)
        var cursor = body.maxY
        var pageNumber = 0
        defer {
            if pageNumber > 0 { graphics.endPDFPage() }
            graphics.closePDF()
        }

        func drawLine(_ line: CTLine, x: CGFloat, y: CGFloat) {
            graphics.textMatrix = .identity
            graphics.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, graphics)
        }

        func startPage() {
            if pageNumber > 0 { graphics.endPDFPage() }
            graphics.beginPDFPage(nil)
            pageNumber += 1
            cursor = body.maxY
            graphics.setFillColor(accent)
            graphics.fill(CGRect(x: margin, y: page.height - 53, width: body.width, height: 1))
            let header = CTLineCreateWithAttributedString(RecordingDocumentTypography.text("Venus  ·  录音文档", size: 10, color: secondary))
            drawLine(header, x: margin, y: page.height - 43)
            let footer = CTLineCreateWithAttributedString(RecordingDocumentTypography.text(String(pageNumber), size: 10, color: secondary))
            let footerWidth = CTLineGetTypographicBounds(footer, nil, nil, nil)
            drawLine(footer, x: body.maxX - CGFloat(footerWidth), y: 30)
        }

        func drawText(_ text: NSAttributedString) throws {
            let framesetter = CTFramesetterCreateWithAttributedString(text)
            var offset = 0
            while offset < text.length {
                try Task.checkCancellation()
                if pageNumber == 0 || cursor <= body.minY { startPage() }
                let box = CGRect(x: body.minX, y: body.minY, width: body.width, height: cursor - body.minY)
                let path = CGPath(rect: box, transform: nil)
                var frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: 0), path, nil)
                var visible = CTFrameGetVisibleStringRange(frame)
                guard visible.length > 0 else {
                    guard cursor < body.maxY else { throw ModelFailure("文档内容无法完整排版。") }
                    startPage()
                    continue
                }
                let end = visible.location + visible.length
                if end < text.length, let lines = CTFrameGetLines(frame) as? [CTLine] {
                    var breakAt = end
                    for line in lines.reversed() {
                        let index = CTLineGetStringRange(line).location
                        guard (0..<text.length).contains(index),
                              text.attribute(keepWithNext, at: index, effectiveRange: nil) != nil else { break }
                        breakAt = index
                    }
                    if breakAt > offset && breakAt < end {
                        frame = CTFramesetterCreateFrame(framesetter, CFRange(location: offset, length: breakAt - offset), path, nil)
                        visible = CTFrameGetVisibleStringRange(frame)
                    }
                }
                graphics.saveGState()
                graphics.textMatrix = .identity
                CTFrameDraw(frame, graphics)
                graphics.restoreGState()
                offset = visible.location + visible.length

                if offset < text.length {
                    startPage()
                } else if let lines = CTFrameGetLines(frame) as? [CTLine], let last = lines.last {
                    var origin = CGPoint.zero
                    var descent: CGFloat = 0
                    CTFrameGetLineOrigins(frame, CFRange(location: lines.count - 1, length: 1), &origin)
                    CTLineGetTypographicBounds(last, nil, &descent, nil)
                    cursor = box.minY + origin.y - descent
                }
            }
        }

        func drawMindMap(_ map: RecordingMeetingMapImage) {
            let captionSpace: CGFloat = 32
            let maximum = RecordingDocumentLayout.maximumMapHeight(firstPart: sections.first?.part)
            let desired = map.fittedSize(maximumHeight: maximum)
            if cursor - body.minY - captionSpace < desired.height * 0.92 { startPage() }
            let size = map.fittedSize(maximumHeight: min(desired.height, cursor - body.minY - captionSpace))
            let caption = CTLineCreateWithAttributedString(RecordingDocumentTypography.text("思维导图", size: 14, emphasized: true, color: ink))
            drawLine(caption, x: body.minX, y: cursor - 21)
            let box = CGRect(x: body.midX - size.width / 2, y: cursor - captionSpace - size.height,
                             width: size.width, height: size.height)
            graphics.draw(map.image, in: box)
            cursor = box.minY - 12
        }

        var text = NSMutableAttributedString(string: "")
        func append(_ value: String, size: CGFloat = 12, emphasized: Bool = false, color: CGColor = ink,
                    before: CGFloat = 0, after: CGFloat = 8, keepsNext: Bool = false) {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            paragraph.paragraphSpacingBefore = before
            paragraph.paragraphSpacing = after
            var attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: paragraph]
            if keepsNext { attributes[keepWithNext] = true }
            text.append(RecordingDocumentTypography.text(value + "\n", size: size, emphasized: emphasized,
                                                          color: color, attributes: attributes))
        }

        append(document.title, size: 27, emphasized: true, after: 10)
        append(document.recordingDescription(recordedAt: recordedAt, duration: duration), size: 11, color: secondary, after: 3)
        append(document.generatedDescription, size: 11, color: secondary, after: 9)
        for section in sections {
            try Task.checkCancellation()
            append(section.part.title, size: 19, emphasized: true, color: accent, before: 15, after: 5, keepsNext: true)
            if !section.cacheDescription.isEmpty { append(section.cacheDescription, size: 10, color: secondary, keepsNext: true) }

            for block in section.blocks {
                switch block {
                case .heading(let title):
                    append(title, size: 14, emphasized: true, before: 5, after: 4, keepsNext: true)
                case .text(let body):
                    append(body)
                case .entry(let label, let body, let markdown):
                    append(label, size: 11, emphasized: true, color: accent, before: 3, after: 2, keepsNext: !body.isEmpty)
                    if !body.isEmpty {
                        let value = markdown ? ChatMarkdownDocument(body).plainText.replacingOccurrences(of: "\t", with: "  |  ") : body
                        append(value)
                    }
                case .mindMap(let title, let tree):
                    let image = try RecordingMeetingMapImage.render(title: title, tree: tree)
                    try drawText(text)
                    text = NSMutableAttributedString(string: "")
                    drawMindMap(image)
                }
            }
        }
        try drawText(text)
    }
}
