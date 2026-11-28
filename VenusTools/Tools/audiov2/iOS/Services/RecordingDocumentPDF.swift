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
    private static let rule = CGColor(red: 0.80, green: 0.85, blue: 0.81, alpha: 1)
    private static let keepWithNext = NSAttributedString.Key("RecordingDocumentKeepWithNext")

    static func write(_ document: RecordingGeneratedDocument, recordedAt: Date, duration: TimeInterval,
                      sections: [RecordingDocumentSection], draft: RecordingDocumentDraft? = nil, to url: URL) throws {
        var page = CGRect(origin: .zero, size: RecordingDocumentLayout.pageSize)
        let margin = RecordingDocumentLayout.margin
        let info = [kCGPDFContextTitle as String: document.title, kCGPDFContextCreator as String: "Venus"]
        guard let graphics = CGContext(url as CFURL, mediaBox: &page, info as CFDictionary) else {
            throw ModelFailure("无法创建 PDF 文档。")
        }
        let bottom = RecordingDocumentLayout.bottomMargin
        let body = CGRect(x: margin, y: bottom, width: RecordingDocumentLayout.contentWidth,
                          height: page.height - bottom - RecordingDocumentLayout.topMargin)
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
            graphics.setFillColor(rule)
            graphics.fill(CGRect(x: margin, y: page.height - 48, width: body.width, height: 0.75))
            graphics.fill(CGRect(x: margin, y: 44, width: body.width, height: 0.75))
            let header = CTLineCreateWithAttributedString(RecordingDocumentTypography.text("Venus  /  录音文档", size: 9, emphasized: true, color: accent))
            drawLine(header, x: margin, y: page.height - 38)
            let footer = CTLineCreateWithAttributedString(RecordingDocumentTypography.text(String(pageNumber), size: 9, color: secondary))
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
                    if breakAt == offset && cursor < body.maxY {
                        startPage()
                        continue
                    } else if breakAt > offset && breakAt < end {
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
            let desired = map.fittedSize(maximumHeight: RecordingDocumentLayout.maximumMapHeight)
            if cursor - body.minY - captionSpace < desired.height * 0.92 { startPage() }
            let size = map.fittedSize(maximumHeight: min(desired.height, cursor - body.minY - captionSpace))
            let caption = CTLineCreateWithAttributedString(RecordingDocumentTypography.text("思维导图", size: 14, emphasized: true, color: ink))
            drawLine(caption, x: body.minX, y: cursor - 21)
            let box = CGRect(x: body.midX - size.width / 2, y: cursor - captionSpace - size.height,
                             width: size.width, height: size.height)
            graphics.draw(map.image, in: box)
            cursor = box.minY - 12
        }

        func append(_ spans: [RecordingDocumentLayout.Span], style: RecordingDocumentLayout.TextStyle,
                    to text: NSMutableAttributedString) {
            let layout = typography(style)
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4.5
            paragraph.paragraphSpacingBefore = layout.before
            paragraph.paragraphSpacing = layout.after
            if style == .list {
                paragraph.firstLineHeadIndent = 7
                paragraph.headIndent = 22
            }
            var attributes: [NSAttributedString.Key: Any] = [.paragraphStyle: paragraph]
            if layout.emphasized || style == .metadata { attributes[keepWithNext] = true }
            for span in spans + [.init(text: "\n")] {
                text.append(RecordingDocumentTypography.text(span.text, size: layout.size,
                                                              emphasized: layout.emphasized || span.bold, italic: span.italic,
                                                              color: layout.color, attributes: attributes))
            }
        }

        let elements = RecordingDocumentLayout.elements(document: document, recordedAt: recordedAt,
                                                        duration: duration, sections: sections, draft: draft)
        let text = NSMutableAttributedString(string: "")
        for element in elements {
            try Task.checkCancellation()
            switch element {
            case .paragraph(let spans, let style):
                append(spans, style: style, to: text)
            case .mindMap(let title, let tree):
                let image = try RecordingMeetingMapImage.render(title: title, tree: tree)
                try drawText(text)
                text.mutableString.setString("")
                drawMindMap(image)
            }
        }
        try drawText(text)
    }

    private static func typography(_ style: RecordingDocumentLayout.TextStyle)
        -> (size: CGFloat, emphasized: Bool, color: CGColor, before: CGFloat, after: CGFloat) {
        switch style {
        case .title: return (31, true, ink, 0, 12)
        case .metadata: return (10, false, secondary, 0, 4)
        case .section: return (19, true, accent, 17, 7)
        case .heading: return (14, true, ink, 9, 5)
        case .entry: return (11, true, accent, 5, 3)
        case .body: return (11.5, false, ink, 0, 8)
        case .list: return (11.5, false, ink, 0, 4)
        }
    }
}
