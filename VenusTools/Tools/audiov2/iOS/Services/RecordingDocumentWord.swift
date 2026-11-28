import Foundation
import zlib

enum RecordingDocumentWord {
    static func write(_ document: RecordingGeneratedDocument, recordedAt: Date, duration: TimeInterval,
                      sections: [RecordingDocumentSection], draft: RecordingDocumentDraft? = nil, to url: URL) throws {
        let elements = RecordingDocumentLayout.elements(document: document, recordedAt: recordedAt,
                                                        duration: duration, sections: sections, draft: draft)
        var body = ""
        var images: [Data] = []

        for element in elements {
            try Task.checkCancellation()
            switch element {
            case .paragraph(let spans, let style):
                body += paragraph(spans, style: style.rawValue)
            case .mindMap(let title, let tree):
                let image = try RecordingMeetingMapImage.render(title: title, tree: tree)
                images.append(try image.pngData())
                body += paragraph([.init(text: "思维导图")], style: "Heading2")
                body += drawing(image.fittedSize(maximumHeight: RecordingDocumentLayout.maximumMapHeight), title: title, index: images.count)
            }
        }

        var package = WordPackage()
        try package.add("[Content_Types].xml", xml: contentTypes)
        try package.add("_rels/.rels", xml: rootRelationships)
        try package.add("word/document.xml", xml: documentXML(body))
        try package.add("word/styles.xml", xml: styles)
        try package.add("word/header1.xml", xml: header)
        try package.add("word/footer1.xml", xml: footer)
        try package.add("word/_rels/document.xml.rels", xml: documentRelationships(imageCount: images.count))
        for (index, data) in images.enumerated() {
            try package.add("word/media/mind-map-\(index + 1).png", data: data)
        }
        try Task.checkCancellation()
        try package.write(to: url)
    }

    private static func paragraph(_ spans: [RecordingDocumentLayout.Span], style: String) -> String {
        let runs = spans.map { span in
            var properties = ""
            if span.bold { properties += "<w:b/>" }
            if span.italic { properties += "<w:i/>" }
            if !properties.isEmpty { properties = "<w:rPr>\(properties)</w:rPr>" }
            let text = span.text.replacingOccurrences(of: "\r\n", with: "\n")
                .components(separatedBy: .newlines).map {
                    "<w:t xml:space=\"preserve\">\(escaped($0))</w:t>"
                }.joined(separator: "<w:br/>")
            return "<w:r>\(properties)\(text)</w:r>"
        }.joined()
        return "<w:p><w:pPr><w:pStyle w:val=\"\(style)\"/></w:pPr>\(runs)</w:p>"
    }

    private static func escaped(_ text: String) -> String {
        var result = ""
        result.reserveCapacity(text.utf8.count)
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x26: result += "&amp;"
            case 0x3C: result += "&lt;"
            case 0x3E: result += "&gt;"
            case 0x22: result += "&quot;"
            case 0x27: result += "&apos;"
            case 0x9, 0xA, 0xD, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF:
                result.unicodeScalars.append(scalar)
            default: break
            }
        }
        return result
    }

    private static func drawing(_ size: CGSize, title: String, index: Int) -> String {
        let width = Int((size.width * 12_700).rounded())
        let height = Int((size.height * 12_700).rounded())
        return """
        <w:p><w:pPr><w:keepLines/><w:spacing w:after="180"/><w:jc w:val="center"/></w:pPr><w:r><w:drawing>
          <wp:inline distT="0" distB="0" distL="0" distR="0">
            <wp:extent cx="\(width)" cy="\(height)"/>
            <wp:docPr id="\(index)" name="思维导图 \(index)" descr="\(escaped(title))"/>
            <wp:cNvGraphicFramePr><a:graphicFrameLocks noChangeAspect="1"/></wp:cNvGraphicFramePr>
            <a:graphic><a:graphicData uri="http://schemas.openxmlformats.org/drawingml/2006/picture">
              <pic:pic>
                <pic:nvPicPr><pic:cNvPr id="\(index)" name="mind-map-\(index).png"/><pic:cNvPicPr/></pic:nvPicPr>
                <pic:blipFill><a:blip r:embed="rIdMap\(index)"/><a:stretch><a:fillRect/></a:stretch></pic:blipFill>
                <pic:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="\(width)" cy="\(height)"/></a:xfrm>
                  <a:prstGeom prst="rect"><a:avLst/></a:prstGeom></pic:spPr>
              </pic:pic>
            </a:graphicData></a:graphic>
          </wp:inline>
        </w:drawing></w:r></w:p>
        """
    }

    private static func documentXML(_ body: String) -> String {
        let size = RecordingDocumentLayout.pageSize
        let margin = Int(RecordingDocumentLayout.margin * 20)
        let top = Int(RecordingDocumentLayout.topMargin * 20)
        let bottom = Int(RecordingDocumentLayout.bottomMargin * 20)
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"
                    xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"
                    xmlns:wp="http://schemas.openxmlformats.org/drawingml/2006/wordprocessingDrawing"
                    xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main"
                    xmlns:pic="http://schemas.openxmlformats.org/drawingml/2006/picture">
          <w:body>\(body)<w:sectPr>
            <w:headerReference w:type="default" r:id="rIdHeader"/>
            <w:footerReference w:type="default" r:id="rIdFooter"/>
            <w:pgSz w:w="\(Int(size.width * 20))" w:h="\(Int(size.height * 20))"/>
            <w:pgMar w:top="\(top)" w:right="\(margin)" w:bottom="\(bottom)" w:left="\(margin)" w:header="540" w:footer="540" w:gutter="0"/>
          </w:sectPr></w:body>
        </w:document>
        """
    }

    private static let contentTypes = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
      <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
      <Default Extension="xml" ContentType="application/xml"/>
      <Default Extension="png" ContentType="image/png"/>
      <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
      <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
      <Override PartName="/word/header1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.header+xml"/>
      <Override PartName="/word/footer1.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.footer+xml"/>
    </Types>
    """

    private static let rootRelationships = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      <Relationship Id="rIdDocument" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
    </Relationships>
    """

    private static func documentRelationships(imageCount: Int) -> String {
        let images = (0..<imageCount).map { index in
            let id = index + 1
            return """
            <Relationship Id="rIdMap\(id)" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/image" Target="media/mind-map-\(id).png"/>
            """
        }.joined()
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rIdStyles" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
          <Relationship Id="rIdHeader" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/header" Target="header1.xml"/>
          <Relationship Id="rIdFooter" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/footer" Target="footer1.xml"/>
          \(images)
        </Relationships>
        """
    }

    private static let header = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:hdr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      \(paragraph([.init(text: "Venus  /  录音文档")], style: "RunningHeader"))
    </w:hdr>
    """

    private static let footer = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:ftr xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      <w:p><w:pPr><w:pStyle w:val="PageNumber"/></w:pPr>
        <w:fldSimple w:instr="PAGE"><w:r><w:t>1</w:t></w:r></w:fldSimple>
      </w:p>
    </w:ftr>
    """

    private static let styles = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      <w:docDefaults>
        <w:rPrDefault><w:rPr><w:rFonts w:ascii="Calibri" w:hAnsi="Calibri" w:eastAsia="Microsoft YaHei" w:hint="eastAsia"/>
          <w:color w:val="000000"/><w:sz w:val="23"/><w:szCs w:val="23"/><w:lang w:val="en-US" w:eastAsia="zh-CN"/>
        </w:rPr></w:rPrDefault>
        <w:pPrDefault><w:pPr><w:widowControl/><w:spacing w:after="120" w:line="276" w:lineRule="auto"/></w:pPr></w:pPrDefault>
      </w:docDefaults>
      <w:style w:type="paragraph" w:default="1" w:styleId="Normal"><w:name w:val="Normal"/><w:qFormat/></w:style>
      <w:style w:type="paragraph" w:styleId="Title">
        <w:name w:val="Title"/><w:basedOn w:val="Normal"/><w:next w:val="Metadata"/><w:qFormat/>
        <w:pPr><w:keepNext/><w:keepLines/><w:spacing w:after="240" w:line="252" w:lineRule="auto"/></w:pPr>
        <w:rPr><w:b/><w:sz w:val="62"/><w:szCs w:val="62"/></w:rPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="Metadata">
        <w:name w:val="Metadata"/><w:basedOn w:val="Normal"/>
        <w:pPr><w:keepNext/><w:spacing w:after="80"/></w:pPr>
        <w:rPr><w:color w:val="595959"/><w:sz w:val="20"/></w:rPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="Heading1">
        <w:name w:val="heading 1"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>
        <w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="340" w:after="140"/><w:outlineLvl w:val="0"/></w:pPr>
        <w:rPr><w:b/><w:sz w:val="38"/></w:rPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="Heading2">
        <w:name w:val="heading 2"/><w:basedOn w:val="Normal"/><w:next w:val="Normal"/><w:qFormat/>
        <w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="180" w:after="100"/><w:outlineLvl w:val="1"/></w:pPr>
        <w:rPr><w:b/><w:sz w:val="28"/></w:rPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="Entry">
        <w:name w:val="Entry"/><w:basedOn w:val="Normal"/>
        <w:pPr><w:keepNext/><w:keepLines/><w:spacing w:before="100" w:after="60"/></w:pPr>
        <w:rPr><w:b/><w:color w:val="305745"/><w:sz w:val="22"/></w:rPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="ListText">
        <w:name w:val="List Text"/><w:basedOn w:val="Normal"/>
        <w:pPr><w:spacing w:after="80"/><w:ind w:left="440" w:hanging="300"/></w:pPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="RunningHeader">
        <w:name w:val="Running Header"/><w:basedOn w:val="Normal"/>
        <w:pPr><w:pBdr><w:bottom w:val="single" w:sz="6" w:space="6" w:color="CCD9CF"/></w:pBdr><w:spacing w:after="0"/></w:pPr>
        <w:rPr><w:b/><w:sz w:val="18"/></w:rPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="PageNumber">
        <w:name w:val="Page Number"/><w:basedOn w:val="Normal"/>
        <w:pPr><w:pBdr><w:top w:val="single" w:sz="6" w:space="6" w:color="CCD9CF"/></w:pBdr><w:spacing w:after="0"/><w:jc w:val="right"/></w:pPr>
        <w:rPr><w:color w:val="595959"/><w:sz w:val="18"/></w:rPr>
      </w:style>
    </w:styles>
    """
}

private struct WordPackage {
    private var files = Data()
    private var directory = Data()
    private var count: UInt16 = 0

    mutating func add(_ path: String, xml: String) throws {
        try add(path, data: Data(xml.utf8))
    }

    mutating func add(_ path: String, data: Data) throws {
        let name = Data(path.utf8)
        guard let size = UInt32(exactly: data.count), let offset = UInt32(exactly: files.count),
              let nameLength = UInt16(exactly: name.count), count < UInt16.max else {
            throw ModelFailure("Word 文档超出文件大小限制。")
        }
        let checksum = data.withUnsafeBytes { bytes in
            UInt32(crc32(0, bytes.bindMemory(to: UInt8.self).baseAddress, size))
        }
        let utf8Flag: UInt16 = 0x0800
        let archiveDate: UInt16 = 0x0021
        var descriptor = Data()
        descriptor.appendLittleEndian(utf8Flag)
        descriptor.appendLittleEndian(UInt16(0)) // Entries are stored without compression.
        descriptor.appendLittleEndian(UInt16(0))
        descriptor.appendLittleEndian(archiveDate)
        descriptor.appendLittleEndian(checksum)
        descriptor.appendLittleEndian(size)
        descriptor.appendLittleEndian(size)
        descriptor.appendLittleEndian(nameLength)
        descriptor.appendLittleEndian(UInt16(0))

        files.appendLittleEndian(UInt32(0x04034B50))
        files.appendLittleEndian(UInt16(20))
        files.append(descriptor)
        files.append(name)
        files.append(data)

        directory.appendLittleEndian(UInt32(0x02014B50))
        directory.appendLittleEndian(UInt16(20))
        directory.appendLittleEndian(UInt16(20))
        directory.append(descriptor)
        directory.append(Data(repeating: 0, count: 10)) // No comment, disk number, or file attributes.
        directory.appendLittleEndian(offset)
        directory.append(name)
        count += 1
    }

    mutating func write(to url: URL) throws {
        guard let offset = UInt32(exactly: files.count), let size = UInt32(exactly: directory.count) else {
            throw ModelFailure("Word 文档超出文件大小限制。")
        }
        files.append(directory)
        files.appendLittleEndian(UInt32(0x06054B50))
        files.appendLittleEndian(UInt32(0))
        files.appendLittleEndian(count)
        files.appendLittleEndian(count)
        files.appendLittleEndian(size)
        files.appendLittleEndian(offset)
        files.appendLittleEndian(UInt16(0))
        try files.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

private extension Data {
    mutating func appendLittleEndian<Integer: FixedWidthInteger>(_ value: Integer) {
        var encoded = value.littleEndian
        Swift.withUnsafeBytes(of: &encoded) { append(contentsOf: $0) }
    }
}
