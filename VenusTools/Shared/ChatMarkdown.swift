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

#if os(iOS)
import SwiftUI
import UIKit

struct ChatStreamHeightKey: PreferenceKey {
    static var defaultValue: CGFloat { 0 }
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ChatMessageContent: View {
    let text: String
    var generating = false
    var animate = false
    var activity = ModelResponsePhase.waiting
    var completed = false
    var completionTitle = "回复已完成"
    @State private var copiedText: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if generating || completed {
                AIResponseActivity(phase: activity, complete: completed, completionTitle: completionTitle)
            }
            AIReplyText(text: text, generating: generating, animate: animate, markdown: true)
            if !text.isEmpty && !generating {
                HStack {
                    Spacer(minLength: 0)
                    Button {
                        UIPasteboard.general.string = ChatMarkdownDocument(text).plainText
                        copiedText = text
                    } label: {
                        Label(copiedText == text ? "已复制" : "复制", systemImage: copiedText == text ? "checkmark" : "doc.on.doc")
                            .font(.caption)
                            .foregroundStyle(AppTheme.secondary)
                            .padding(.vertical, 5)
                            .padding(.horizontal, 4)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("复制消息纯文本")
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            GeometryReader { geometry in
                Color.clear.preference(key: ChatStreamHeightKey.self, value: generating ? geometry.size.height : 0)
            }
        }
    }
}

/// A single native text view allows selection across headings, lists and code blocks.
struct ChatMarkdownText: UIViewRepresentable {
    let text: String
    var streaming = false
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    final class Coordinator {
        var document = ChatMarkdownDocument("")
        var font = UIFont.systemFont(ofSize: 15)
        var width: CGFloat = 330
        var source = ""
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlainCopyTextView {
        let view = PlainCopyTextView()
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        // Dragging attributed selections would offer a third, rich-text copy path.
        view.textDragInteraction?.isEnabled = false
        return view
    }

    func updateUIView(_ view: PlainCopyTextView, context: Context) {
        let category = UITraitCollection(preferredContentSizeCategory: dynamicTypeSize.uiCategory)
        let baseFont = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 15), compatibleWith: category)
        if context.coordinator.source != text {
            context.coordinator.document = ChatMarkdownDocument(text)
            context.coordinator.source = text
        }
        context.coordinator.font = baseFont
        let rendered = Self.render(context.coordinator.document, font: baseFont, width: context.coordinator.width)
        view.setRenderedText(rendered)
        view.linkTextAttributes = [.foregroundColor: UIColor(AppTheme.pine), .underlineStyle: NSUnderlineStyle.single.rawValue]
        view.setStreamingCaret(active: streaming, reduceMotion: reduceMotion)
        view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PlainCopyTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        if context.coordinator.source != text {
            context.coordinator.document = ChatMarkdownDocument(text)
            context.coordinator.source = text
        }
        context.coordinator.width = width
        // Measurement may precede updateUIView during a stream; measure the new text.
        uiView.setRenderedText(Self.render(context.coordinator.document, font: context.coordinator.font, width: width))
        return CGSize(width: width, height: ceil(uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height))
    }

    private static func render(_ document: ChatMarkdownDocument, font: UIFont, width: CGFloat) -> NSAttributedString {
        let output = NSMutableAttributedString(string: "")
        for run in document.text.runs {
            let intents = run.presentationIntent?.components ?? []
            let inline = run.inlinePresentationIntent ?? []
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 3
            paragraph.tabStops = []
            paragraph.defaultTabInterval = font.pointSize * 7
            var size = font.pointSize
            var weight: UIFont.Weight = .regular
            var italic = false
            var monospaced = inline.contains(.code)
            var color = UIColor(AppTheme.ink)
            var codeBlock = false
            for component in intents {
                switch component.kind {
                case .header(let level):
                    size = font.pointSize * (level == 1 ? 1.45 : level == 2 ? 1.25 : 1.1)
                    weight = .bold
                case .codeBlock:
                    monospaced = true
                    codeBlock = true
                case .blockQuote:
                    paragraph.firstLineHeadIndent += 12
                    paragraph.headIndent += 12
                    color = UIColor(AppTheme.secondary)
                case .listItem:
                    paragraph.headIndent += 18
                case .tableHeaderRow:
                    weight = .bold
                case .table(let columns):
                    size = font.pointSize * 0.9
                    let columnWidth = width / CGFloat(max(1, columns.count))
                    paragraph.tabStops = columns.indices.dropFirst().map {
                        NSTextTab(textAlignment: .left, location: columnWidth * CGFloat($0))
                    }
                    paragraph.defaultTabInterval = columnWidth
                default: break
                }
            }
            if inline.contains(.stronglyEmphasized) { weight = .bold }
            if inline.contains(.emphasized) { italic = true }
            let face = monospaced ? UIFont.monospacedSystemFont(ofSize: size, weight: weight) : UIFont.systemFont(ofSize: size, weight: weight)
            let italicTraits = face.fontDescriptor.symbolicTraits.union(.traitItalic)
            let styledFont = italic
                ? (face.fontDescriptor.withSymbolicTraits(italicTraits).map { UIFont(descriptor: $0, size: size) } ?? face)
                : face
            var attributes: [NSAttributedString.Key: Any] = [
                .font: styledFont, .foregroundColor: color, .paragraphStyle: paragraph,
            ]
            if monospaced { attributes[.backgroundColor] = UIColor(AppTheme.line).withAlphaComponent(codeBlock ? 0.65 : 0.4) }
            if inline.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link, ["https", "http", "mailto", "tel"].contains(link.scheme?.lowercased() ?? "") {
                attributes[.link] = link
            }
            output.append(NSAttributedString(string: String(document.text[run.range].characters), attributes: attributes))
        }
        return output
    }
}

final class PlainCopyTextView: UITextView {
    private let streamingCaret = CALayer()
    private var streaming = false

    func setStreamingCaret(active: Bool, reduceMotion: Bool) {
        streaming = active
        if streamingCaret.superlayer == nil {
            streamingCaret.cornerRadius = 1.5
            layer.addSublayer(streamingCaret)
        }
        streamingCaret.backgroundColor = UIColor(AppTheme.pine).cgColor
        streamingCaret.isHidden = !active
        if active && !reduceMotion {
            if streamingCaret.animation(forKey: "breathe") == nil {
                let pulse = CABasicAnimation(keyPath: "opacity")
                pulse.fromValue = 0.35; pulse.toValue = 1; pulse.duration = 0.65
                pulse.autoreverses = true; pulse.repeatCount = .infinity
                streamingCaret.add(pulse, forKey: "breathe")
            }
        } else { streamingCaret.removeAnimation(forKey: "breathe") }
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard streaming else { return }
        let rect = caretRect(for: endOfDocument)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        streamingCaret.frame = CGRect(x: min(rect.minX + 1, max(0, bounds.width - 3)), y: rect.minY + 2,
                                      width: 2.5, height: max(10, rect.height - 4))
        CATransaction.commit()
    }

    func setRenderedText(_ rendered: NSAttributedString) {
        guard !attributedText.isEqual(to: rendered) else { return }
        let selection = selectedRange
        attributedText = rendered
        if selection.location != NSNotFound, NSMaxRange(selection) <= rendered.length {
            selectedRange = selection
        }
        invalidateIntrinsicContentSize()
    }

    override func copy(_ sender: Any?) {
        guard selectedRange.location != NSNotFound, selectedRange.length > 0,
              NSMaxRange(selectedRange) <= attributedText.length else { return }
        UIPasteboard.general.string = (attributedText.string as NSString).substring(with: selectedRange)
    }
}

private extension DynamicTypeSize {
    var uiCategory: UIContentSizeCategory {
        switch self {
        case .xSmall: return .extraSmall
        case .small: return .small
        case .medium: return .medium
        case .large: return .large
        case .xLarge: return .extraLarge
        case .xxLarge: return .extraExtraLarge
        case .xxxLarge: return .extraExtraExtraLarge
        case .accessibility1: return .accessibilityMedium
        case .accessibility2: return .accessibilityLarge
        case .accessibility3: return .accessibilityExtraLarge
        case .accessibility4: return .accessibilityExtraExtraLarge
        case .accessibility5: return .accessibilityExtraExtraExtraLarge
        @unknown default: return .large
        }
    }
}
#endif
