#if os(iOS)
import SwiftUI
import UIKit

struct ChatMarkdownText: UIViewRepresentable {
    let text: String
    var streaming = false
    var compact = false
    var allowsLinks = true
    var plain = false
    var quote: ((String) -> Void)?
    var citations: [ChatMarkdownDocument.Source] = []
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    final class Coordinator: NSObject, UITextViewDelegate {
        var document = ChatMarkdownDocument("")
        var font = UIFont.systemFont(ofSize: 15)
        var width: CGFloat = 330
        var source = ""
        var quote: ((String) -> Void)?

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange,
                      suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let quote, range.location != NSNotFound, range.length > 0,
                  NSMaxRange(range) <= textView.attributedText.length else { return nil }
            let selection = (textView.attributedText.string as NSString).substring(with: range)
            guard !selection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let action = UIAction(title: "引用到当前对话", image: UIImage(systemName: "text.quote")) { [weak textView] _ in
                textView?.resignFirstResponder()
                quote(selection)
            }
            return UIMenu(children: [action] + suggestedActions)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> PlainCopyTextView {
        let view = PlainCopyTextView()
        view.delegate = context.coordinator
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
        context.coordinator.quote = quote
        let category = UITraitCollection(preferredContentSizeCategory: dynamicTypeSize.uiCategory)
        let baseFont = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 15), compatibleWith: category)
        if !plain && context.coordinator.source != text {
            context.coordinator.document = ChatMarkdownDocument(text)
            context.coordinator.source = text
        }
        context.coordinator.font = baseFont
        let rendered = render(context.coordinator.document, font: baseFont, width: context.coordinator.width)
        view.setRenderedText(rendered)
        view.linkTextAttributes = [.foregroundColor: UIColor(AppTheme.pine), .underlineStyle: NSUnderlineStyle.single.rawValue]
        view.setStreamingCaret(active: streaming, reduceMotion: reduceMotion)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: PlainCopyTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        if !plain && context.coordinator.source != text {
            context.coordinator.document = ChatMarkdownDocument(text)
            context.coordinator.source = text
        }
        context.coordinator.width = width
        let category = UITraitCollection(preferredContentSizeCategory: dynamicTypeSize.uiCategory)
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 15), compatibleWith: category)
        context.coordinator.font = font
        let rendered = render(context.coordinator.document, font: font, width: width)
        // Measurement must not replace the live UITextView's text or invalidate layout.
        // SwiftUI can probe several widths in one pass, especially for the first reply.
        let storage = NSTextStorage(attributedString: rendered)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)
        let bounds = layout.usedRect(for: container)
        let fittedWidth = compact && !text.contains("\n") ? min(width, ceil(bounds.maxX) + 2) : width
        return CGSize(width: fittedWidth, height: ceil(max(font.lineHeight, bounds.height)))
    }

    private func render(_ document: ChatMarkdownDocument, font: UIFont, width: CGFloat) -> NSAttributedString {
        if plain {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineSpacing = 4
            return NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: UIColor(AppTheme.ink), .paragraphStyle: paragraph
            ])
        }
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
                    size = font.pointSize * (level <= 2 ? 1.14 : 1.06)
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
            if allowsLinks, let link = run.link, ["https", "http", "mailto", "tel"].contains(link.scheme?.lowercased() ?? "") {
                attributes[.link] = link
            }
            let characters = String(document.text[run.range].characters)
            let start = output.length
            output.append(NSAttributedString(string: characters, attributes: attributes))
            // Only the app's verified source list may supply a tappable URL.
            if !citations.isEmpty && !monospaced && run.link == nil {
                for match in characters.matches(of: #/\[([1-6])\]/#) {
                    guard let number = Int(match.1), citations.indices.contains(number - 1) else { continue }
                    var range = NSRange(match.range, in: characters)
                    range.location += start
                    output.addAttributes([
                        .link: citations[number - 1].url,
                        .font: UIFont.systemFont(ofSize: size * 0.8, weight: .medium),
                        .baselineOffset: size * 0.18,
                        .backgroundColor: UIColor(AppTheme.sage)
                    ], range: range)
                }
            }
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
        setNeedsLayout()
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
