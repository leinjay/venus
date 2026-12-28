import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

/// The service already renders Markdown into a restricted HTML fragment.
/// Parse the fragment as data. No page, CSS, scripts or network loads are involved.
struct ReaderBlock: Equatable {
    enum Kind: Equatable { case paragraph, heading, quote, code, table, image }
    struct Link: Equatable { let title: String; let href: String; var citation = false }
    var kind: Kind = .paragraph
    var text: String = ""
    var anchor: String?
    var rows: [[String]] = []
    var links: [Link] = []
    var source: String?

    static func article(_ detail: JournalDetail) -> [Self] {
        if let html = detail.markdownHtml, !html.isEmpty { return ReaderMarkup.read(html) }
        let parts = (detail.blocks ?? []).compactMap { block -> Self? in
            if let rows = block.rows, !rows.isEmpty {
                return Self(kind: .table, text: rows.map { $0.joined(separator: "  ") }.joined(separator: "\n"), rows: rows)
            }
            guard let text = block.text else { return nil }
            return Self(kind: block.kind == "heading" ? .heading : block.kind == "quote" ? .quote : .paragraph, text: text)
        }
        if !parts.isEmpty { return parts }
        return (detail.body ?? "").components(separatedBy: "\n\n").filter { !$0.isEmpty }.map { Self(text: $0) }
    }
}

final class ReaderMarkup: NSObject, XMLParserDelegate {
    private var blocks: [ReaderBlock] = []
    private var block = ReaderBlock()
    private var row = [String]()
    private var cell = ""
    private var table = false
    private var anchor: String?
    private var citation = false
    private var href: String?
    private var label = ""
    private var quote = false
    private var ignore = 0

    static func read(_ markup: String) -> [ReaderBlock] {
        guard !markup.localizedCaseInsensitiveContains("<!DOCTYPE"),
              !markup.localizedCaseInsensitiveContains("<!ENTITY") else { return [] }
        let source = markup.replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: #"<(br|hr|img)(\s[^>]*?)?(?<!/)>"#, with: "<$1$2/>", options: .regularExpression)
        let parser = XMLParser(data: Data(("<article>" + source + "</article>").utf8))
        let delegate = ReaderMarkup()
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        if parser.parse() {
            delegate.flush()
            return delegate.blocks
        }
        let plain = markup.replacingOccurrences(of: #"<[^>]+>"#, with: "\n", options: .regularExpression)
        return plain.split(whereSeparator: \.isNewline).map { ReaderBlock(text: String($0)) }
    }

    private func flush() {
        guard !table else { return }
        block.text = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !block.text.isEmpty || block.kind == .image {
            block.anchor = anchor
            anchor = nil
            blocks.append(block)
        }
        block = ReaderBlock()
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes a: [String: String]) {
        if ignore > 0 || ["script", "style", "iframe"].contains(name) { ignore += 1; return }
        if let id = a["id"], id.hasPrefix("local-heading-") { flush(); anchor = String(id.dropFirst(14)) }
        switch name {
        case "table": flush(); table = true; block.kind = .table
        case "tr": row = []
        case "th", "td": cell = ""
        case "blockquote": flush(); quote = true
        case "h1", "h2", "h3", "h4", "h5", "h6", "summary": flush(); block.kind = .heading
        case "pre": flush(); block.kind = .code
        case "li": flush(); block.text = "• "
        case "p": if !table && block.text != "• " { flush(); if quote { block.kind = .quote } }
        case "br": self.parser(parser, foundCharacters: "\n")
        case "a": href = a["href"]; label = ""; citation = a["class"]?.split(separator: " ").contains("source") == true
        case "img":
            if !table, let source = a["src"] {
                flush(); block = ReaderBlock(kind: .image, text: a["alt"] ?? "", source: source); flush()
            }
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard ignore == 0 else { return }
        if table { cell += string } else { block.text += string }
        if href != nil { label += string }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        if ignore > 0 { ignore -= 1; return }
        switch name {
        case "th", "td": row.append(cell.trimmingCharacters(in: .whitespacesAndNewlines))
        case "tr": block.rows.append(row)
        case "table":
            table = false
            block.text = block.rows.map { $0.joined(separator: "  ") }.joined(separator: "\n")
            flush()
        case "a":
            if let href { block.links.append(.init(title: label.isEmpty ? href : label, href: href, citation: citation)) }
            href = nil
        case "blockquote": flush(); quote = false
        case "li", "p", "h1", "h2", "h3", "h4", "h5", "h6", "pre", "summary": flush()
        default: break
        }
    }
}
