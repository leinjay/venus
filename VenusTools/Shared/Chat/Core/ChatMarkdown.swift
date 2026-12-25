import Foundation

/// Reveal grapheme clusters, preserving the already visible prefix between SSE packets.
struct ChatTextRevealBuffer {
    private(set) var visible = ""
    private(set) var target = ""
    var pending: Bool { visible != target }

    mutating func reset() { visible = ""; target = "" }
    mutating func update(_ text: String, immediately: Bool) {
        target = text
        // Corrections and cancellation must never leave stale words on screen.
        if immediately || !text.hasPrefix(visible) { visible = text }
    }
    mutating func advance() {
        let remaining = target.count - visible.count
        guard remaining > 0 else { return }
        let step = min(64, max(2, remaining / 4))
        visible = String(target.prefix(visible.count + min(step, remaining)))
    }
}

/// The rendered characters are also the only content used by both copy paths.
struct ChatMarkdownDocument {
    let text: AttributedString
    var plainText: String { String(text.characters) }

    /// Only strip a standalone heading or a leading label from assistant output.
    /// Keep the original message intact for history and subsequent prompts.
    static func replyBody(_ source: String) -> String {
        // Match both **结论：** and **结论**： without consuming emphasis in the body.
        let label = #"^(?:[ \t]*\r?\n)* {0,3}(?:#{1,6}[ \t]+)?(\*\*|__|)(?:分析结果|分析结论|最终结论|结论|最终回答|最终答复|最终答案|回答|答复|分析|结果)(?:[：:]\1|\1[ \t]*(?:[：:]|\r?\n))[ \t]*(?:\r?\n)*"#
        guard let prefix = source.range(of: label, options: .regularExpression),
              prefix.upperBound < source.endIndex else { return source }
        return String(source[prefix.upperBound...])
    }

    init(_ source: String) {
        guard let parsed = try? AttributedString(markdown: source, options: .init(
            interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible
        )) else {
            text = AttributedString(source)
            return
        }
        var result = AttributedString()
        var previous: PresentationIntent?
        var seenListItems = Set<Int>()
        for run in parsed.runs {
            let intent = run.presentationIntent
            if intent?.components.first?.identity != previous?.components.first?.identity {
                if !result.characters.isEmpty {
                    let separator: String
                    if let table = Self.identity(in: intent, matching: { if case .table = $0 { return true }; return false }),
                       table == Self.identity(in: previous, matching: { if case .table = $0 { return true }; return false }) {
                        let row: (PresentationIntent.Kind) -> Bool = {
                            switch $0 { case .tableRow, .tableHeaderRow: return true; default: return false }
                        }
                        separator = Self.identity(in: intent, matching: row) == Self.identity(in: previous, matching: row) ? "\t" : "\n"
                    } else if Self.hasListItem(intent) && Self.hasListItem(previous) {
                        separator = "\n"
                    } else {
                        separator = result.characters.last == "\n" ? "\n" : "\n\n"
                    }
                    var spacing = AttributedString(separator)
                    if separator == "\t" { spacing.presentationIntent = intent }
                    result.append(spacing)
                }
                if let components = intent?.components,
                   let item = components.first(where: { if case .listItem = $0.kind { return true }; return false }),
                   case .listItem(let ordinal) = item.kind, seenListItems.insert(item.identity).inserted {
                    let depth = components.filter { if case .listItem = $0.kind { return true }; return false }.count
                    let ordered = components.first(where: {
                        switch $0.kind { case .orderedList, .unorderedList: return true; default: return false }
                    })?.kind == .orderedList
                    var prefix = AttributedString(String(repeating: "  ", count: max(0, depth - 1)) + (ordered ? "\(ordinal). " : "• "))
                    prefix.presentationIntent = intent
                    result.append(prefix)
                }
            }
            var content = AttributedString(parsed[run.range])
            if run.inlinePresentationIntent?.contains(.softBreak) == true {
                content = AttributedString("\n", attributes: run.attributes)
            }
            result.append(content)
            previous = intent
        }
        text = result
    }

    private static func hasListItem(_ intent: PresentationIntent?) -> Bool {
        identity(in: intent) { if case .listItem = $0 { return true }; return false } != nil
    }

    private static func identity(in intent: PresentationIntent?, matching predicate: (PresentationIntent.Kind) -> Bool) -> Int? {
        intent?.components.first(where: { predicate($0.kind) })?.identity
    }
}
